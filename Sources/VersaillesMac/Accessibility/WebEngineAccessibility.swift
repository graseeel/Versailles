import AppKit
import ApplicationServices
import Darwin
import Foundation
import VersaillesCore

/// Turns on the accessibility tree of Chromium and Electron applications before it is read.
///
/// Chromium (Chrome, Edge, Brave, Arc…) and the apps built on it (Electron: Slack, Discord, VS Code…; CEF:
/// Spotify…) build their web content tree only once an assistive technology asks for it. VoiceOver does that
/// by itself; any other client sees a window with almost nothing in it. Chromium answers two attributes set on
/// the application element with the public `AXUIElementSetAttributeValue`: `AXManualAccessibility` (Electron's own
/// switch, for clients other than VoiceOver) and, failing that, `AXEnhancedUserInterface` (the attribute VoiceOver
/// itself sets, the one browsers take). No private API is used.
///
/// Measured on a browser nobody had read: `AXEnhancedUserInterface` answers "not implemented" and is taken all the
/// same, as its value then says, and the page comes 2 s later. Reading the role of the application element brings a
/// light tree in 80 ms: the same elements, with no `AXPress` and no placeholder. So a browser gets both, and the
/// handles read from the light tree stay good when the whole one takes its place. Another program that sets the
/// attribute to false (window managers do, to move a window) takes the page away, so its value is read again.
///
/// Detection is generic, from the application bundle: an embedded `Electron Framework` or `Chromium Embedded
/// Framework`, or a `… Helper (Renderer).app`, Chromium's renderer helper, beside the frameworks or inside one
/// of them. An application not recognised that way still gets `AXManualAccessibility` once, when its tree
/// comes back nearly empty; `AXEnhancedUserInterface` is never set on those, as it changes how some native
/// apps animate their windows.
///
/// Every answer is cached per process (pid and start time, so a pid reused by a new process is asked again),
/// and nothing runs between snapshots: no timer, no observer.
final class WebEngineAccessibility: @unchecked Sendable {
    /// A process, told apart from a later one that reuses its pid.
    struct ProcessKey: Hashable, Sendable {
        var pid: pid_t
        /// Start time in microseconds since 1970, nil when it cannot be read.
        var startedAt: UInt64?
    }

    enum Engine: Hashable, Sendable {
        case chromium
        case other
    }

    /// What was done for one process.
    enum Activation: Hashable, Sendable {
        /// Not a Chromium application: nothing set.
        case notNeeded
        /// The attribute that the application accepted.
        case enabled(attribute: String)
        /// The application accepted neither attribute.
        case refused
    }

    /// What `prepare` did on this call: whether the tree was just switched on and may need a moment to fill.
    enum Preparation: Hashable, Sendable {
        case unchanged
        case justEnabled(attribute: String)
    }

    private struct Record {
        var activation: Activation
        /// The value of the attribute read 1 once it was set, so a 0 later means that somebody took it back. Electron
        /// reads 0 even when it is on.
        var showsItsValue = false
        /// The size of the tree before it was switched on, until a wait for it gets to its end: a wait given up
        /// half way, or still going on for somebody else, leaves the application to be waited for.
        var unfilledFrom: Int?
        /// Windows that showed no page after a second try, oldest first.
        var windowsWithNoPage: [AccessibilityHandle] = []
    }

    struct Environment: Sendable {
        var processStart: @Sendable (pid_t) -> UInt64?
        var bundleURL: @Sendable (pid_t) -> URL?
        var engine: @Sendable (URL) -> Engine
        /// Sets a boolean attribute to true on the application element of `pid`.
        var setTrue: @Sendable (pid_t, String) -> AXError
        /// How many elements the application's focused window holds, counted up to a small limit.
        var treeSize: @Sendable (pid_t) -> Int
        var sleep: @Sendable (Duration) async -> Void
        /// Whether the focused window already shows a page with something in it.
        var showsPage: @Sendable (pid_t) -> Bool = { _ in false }
        /// Reads the role of the application element, which is what wakes the light tree of a browser.
        var readRole: @Sendable (pid_t) -> Void = { _ in }
        /// Whether a boolean attribute of the application element reads true; nil when it does not answer.
        var isOn: @Sendable (pid_t, String) -> Bool? = { _, _ in false }

        static let live = Environment(
            processStart: { WebEngineAccessibility.processStartMicroseconds($0) },
            bundleURL: { NSRunningApplication(processIdentifier: $0)?.bundleURL },
            engine: { WebEngineAccessibility.engine(ofBundleAt: $0) },
            setTrue: { pid, attribute in
                let application = AXUIElementCreateApplication(pid)
                _ = AXUIElementSetMessagingTimeout(application, 0.25)
                return AXUIElementSetAttributeValue(application, attribute as CFString, kCFBooleanTrue)
            },
            treeSize: { WebEngineAccessibility.focusedWindowTreeSize(pid: $0) },
            sleep: { try? await Task.sleep(for: $0) },
            showsPage: { WebEngineAccessibility.focusedWindowShowsPage(pid: $0) },
            readRole: { _ = WebEngineAccessibility.applicationAttribute("AXRole", of: $0) },
            isOn: { pid, attribute in
                let answer = WebEngineAccessibility.applicationAttribute(attribute, of: pid)
                return answer.error == .cannotComplete ? nil : (answer.value as? NSNumber)?.boolValue ?? false
            }
        )
    }

    static let manualAttribute = "AXManualAccessibility"
    static let enhancedAttribute = "AXEnhancedUserInterface"
    /// How long the tree gets to fill after being switched on, checked every `settleSlice`.
    static let settleLimit = Duration.milliseconds(300)
    static let settleSlice = Duration.milliseconds(50)
    /// A tree at or below this size, for an application with a window, is treated as not built yet.
    static let sparseTreeSize = 4
    /// Counting stops here: enough to tell a built tree from an empty one.
    static let treeSizeProbeLimit = 200
    /// Processes remembered; the oldest is forgotten beyond this.
    static let cacheLimit = 64
    /// Windows with no page remembered for each process.
    static let windowLimit = 16

    private let environment: Environment
    private let lock = NSLock()
    private var records: [ProcessKey: Record] = [:]
    private var order: [ProcessKey] = []
    /// Processes already given the one `AXManualAccessibility` try for a sparse tree.
    private var sparseTries: Set<ProcessKey> = []

    init(environment: Environment = .live) {
        self.environment = environment
    }

    /// The activation recorded for `pid`, if this process was already seen.
    func activation(for pid: pid_t) -> Activation? {
        let key = key(of: pid)
        return lock.withLock { records[key]?.activation }
    }

    /// Switches the tree of `app` on before a reading, once per process. When it was just switched on, waits up to
    /// `settleLimit` for it, and returns what was set.
    ///
    /// Once on, a browser costs one request: is the value still there. The short check of the window and the focus
    /// (`isShortCheck`), made many times in a row, does not ask.
    func prepare(_ app: AppRef, isShortCheck: Bool = false) async -> Preparation {
        let key = key(of: app.pid)
        if let record = lock.withLock({ records[key] }) {
            return isShortCheck ? .unchanged : await keepOn(record, key)
        }

        let engine = environment.bundleURL(app.pid).map(environment.engine) ?? .other
        guard engine == .chromium else {
            remember(Record(activation: .notNeeded), for: key)
            return .unchanged
        }
        // Switched on before Versailles started, or by another assistive technology: the tree is there, it will not
        // grow, and waiting for it to grow would spend the whole limit.
        let isBuilt = environment.showsPage(app.pid)
        let before = isBuilt ? 0 : environment.treeSize(app.pid)
        // Too busy to say whether it took it: the next reading asks again.
        guard var record = enable(pid: app.pid, attributes: [Self.manualAttribute, Self.enhancedAttribute]) else { return .unchanged }
        guard case let .enabled(attribute) = record.activation, !isBuilt else {
            remember(record, for: key)
            return .unchanged
        }
        record.unfilledFrom = before
        remember(record, for: key)
        await fill(key, attribute, from: before)
        return .justEnabled(attribute: attribute)
    }

    /// An application already asked: waits with whoever still waits for its tree, and asks again for one that was
    /// taken back.
    private func keepOn(_ record: Record, _ key: ProcessKey) async -> Preparation {
        guard case let .enabled(attribute) = record.activation else { return .unchanged }
        if let before = record.unfilledFrom {
            if environment.showsPage(key.pid) {
                update(key) { $0.unfilledFrom = nil }
            } else {
                await fill(key, attribute, from: before)
            }
            return .justEnabled(attribute: attribute)
        }
        // No answer is no reason to ask again: an application that is busy keeps what it had.
        guard record.showsItsValue, environment.isOn(key.pid, attribute) == false else { return .unchanged }
        environment.readRole(key.pid)
        _ = environment.setTrue(key.pid, attribute)
        // Not taken this time: nothing to wait for, and the next reading asks again.
        guard environment.isOn(key.pid, attribute) == true else { return .unchanged }
        update(key) { $0.unfilledFrom = 0 }
        await fill(key, attribute, from: 0)
        return .justEnabled(attribute: attribute)
    }

    /// A reading of `window` came back with no page, in a browser that is on: wakes it once more and waits up to
    /// `settleLimit`. True when the page is there now, and the caller reads again.
    ///
    /// Some windows have no page and never will (settings, a list of downloads). One that shows none after this is
    /// remembered and not waited for again, until a reading finds a page in it (`pageWasRead`).
    func retryForPage(_ app: AppRef, window: AXUIElement) async -> Bool {
        let key = key(of: app.pid), window = AccessibilityHandle(window)
        let isWorthIt = lock.withLock { () -> Bool in
            guard let record = records[key], record.activation == .enabled(attribute: Self.enhancedAttribute) else { return false }
            return !record.windowsWithNoPage.contains(window)
        }
        guard isWorthIt else { return false }
        environment.readRole(app.pid)
        switch await waitForPage(app.pid) {
        case .came: return true
        case .givenUp: return false
        case .never:
            update(key) { record in
                record.windowsWithNoPage.append(window)
                if record.windowsWithNoPage.count > Self.windowLimit { record.windowsWithNoPage.removeFirst() }
            }
            return false
        }
    }

    /// A page was read in `window`: should it be missing one day, it is worth waiting for.
    func pageWasRead(_ app: AppRef, window: AXUIElement) {
        let window = AccessibilityHandle(window)
        let mayHoldIt = lock.withLock { records.contains { $0.key.pid == app.pid && $0.value.windowsWithNoPage.contains(window) } }
        guard mayHoldIt else { return }
        update(key(of: app.pid)) { $0.windowsWithNoPage.removeAll { $0 == window } }
    }

    /// The second way of detecting: a tree that came back nearly empty for a window. Tries
    /// `AXManualAccessibility` once per process and reports whether it was accepted, in which case the caller
    /// reads the tree again.
    func retryIfSparse(_ app: AppRef, elementCount: Int, hasWindow: Bool) async -> Bool {
        guard hasWindow, elementCount <= Self.sparseTreeSize else { return false }
        let key = key(of: app.pid)
        let shouldTry = lock.withLock { () -> Bool in
            if case .enabled? = records[key]?.activation { return false }
            return sparseTries.insert(key).inserted
        }
        guard shouldTry else { return false }
        let before = environment.treeSize(app.pid)
        guard var record = enable(pid: app.pid, attributes: [Self.manualAttribute]),
              case let .enabled(attribute) = record.activation else { return false }
        record.unfilledFrom = before
        remember(record, for: key)
        await fill(key, attribute, from: before)
        return true
    }

    private func key(of pid: pid_t) -> ProcessKey {
        ProcessKey(pid: pid, startedAt: environment.processStart(pid))
    }

    /// Nil when the application did not say whether it took the last attribute.
    private func enable(pid: pid_t, attributes: [String]) -> Record? {
        for attribute in attributes {
            guard attribute == Self.enhancedAttribute else {
                if environment.setTrue(pid, attribute) == .success { return Record(activation: .enabled(attribute: attribute)) }
                continue
            }
            // Only browsers get here, Electron took the other one. The light tree serves until the whole one comes.
            environment.readRole(pid)
            let answer = environment.setTrue(pid, attribute)
            // Its error says nothing: the value does.
            let isOn = environment.isOn(pid, attribute)
            if answer == .success || isOn == true {
                return Record(activation: .enabled(attribute: attribute), showsItsValue: isOn == true)
            }
            if isOn == nil { return nil }
        }
        return Record(activation: .refused)
    }

    /// Waits for the tree just switched on, and notes that nobody has to wait for it again. Not when the task was
    /// cancelled on the way: its sleeps return at once, and nothing was waited for.
    private func fill(_ key: ProcessKey, _ attribute: String, from before: Int) async {
        let isOver = attribute == Self.enhancedAttribute
            ? await waitForPage(key.pid) != .givenUp : await settle(pid: key.pid, from: before)
        if isOver { update(key) { $0.unfilledFrom = nil } }
    }

    private enum PageWait { case came, never, givenUp }

    /// Waits for the page itself, within `settleLimit`: the window around it is there from the start, so the size of
    /// the tree says nothing.
    private func waitForPage(_ pid: pid_t) async -> PageWait {
        var waited = Duration.zero
        while waited < Self.settleLimit {
            await environment.sleep(Self.settleSlice)
            if Task.isCancelled { return .givenUp }
            waited += Self.settleSlice
            if environment.showsPage(pid) { return .came }
        }
        return .never
    }

    /// Waits for the tree to grow past `before`, then for one more slice in which it stops growing, within
    /// `settleLimit`. Only right after switching the tree on, never otherwise. False when the task was cancelled.
    private func settle(pid: pid_t, from before: Int) async -> Bool {
        var waited = Duration.zero
        var last = before
        while waited < Self.settleLimit {
            await environment.sleep(Self.settleSlice)
            if Task.isCancelled { return false }
            waited += Self.settleSlice
            let size = environment.treeSize(pid)
            if size > before, size == last { return true }
            last = size
        }
        return true
    }

    private func update(_ key: ProcessKey, _ change: (inout Record) -> Void) {
        lock.withLock {
            guard var record = records[key] else { return }
            change(&record)
            records[key] = record
        }
    }

    private func remember(_ record: Record, for key: ProcessKey) {
        lock.withLock {
            if records.updateValue(record, forKey: key) == nil { order.append(key) }
            while order.count > Self.cacheLimit {
                let oldest = order.removeFirst()
                records.removeValue(forKey: oldest)
                sparseTries.remove(oldest)
            }
        }
    }

    private static func applicationAttribute(_ name: String, of pid: pid_t) -> (value: CFTypeRef?, error: AXError) {
        let application = AXUIElementCreateApplication(pid)
        // As short as the requests of a reading: every reading of a browser makes this one.
        _ = AXUIElementSetMessagingTimeout(application, 0.08)
        return AccessibilityRequests.live.attribute(application, name)
    }

    // MARK: Detection

    /// Whether the application bundle at `url` embeds Chromium, looking only at file names.
    static func engine(ofBundleAt url: URL, fileManager: FileManager = .default) -> Engine {
        let frameworks = url.appendingPathComponent("Contents/Frameworks", isDirectory: true)
        guard let entries = try? fileManager.contentsOfDirectory(atPath: frameworks.path) else { return .other }
        if entries.contains(where: isChromiumMarker) { return .chromium }
        for framework in entries where framework.hasSuffix(".framework") {
            let helpers = frameworks.appendingPathComponent("\(framework)/Versions/Current/Helpers", isDirectory: true)
            if let inside = try? fileManager.contentsOfDirectory(atPath: helpers.path),
               inside.contains(where: isChromiumMarker) {
                return .chromium
            }
        }
        return .other
    }

    static func isChromiumMarker(_ name: String) -> Bool {
        name == "Electron Framework.framework"
            || name == "Chromium Embedded Framework.framework"
            || (name.hasSuffix(" Helper (Renderer).app"))
    }

    /// The start time of `pid` from the kernel (`sysctl` `KERN_PROC_PID`), in microseconds since 1970.
    static func processStartMicroseconds(_ pid: pid_t) -> UInt64? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return UInt64(start.tv_sec) * 1_000_000 + UInt64(start.tv_usec)
    }

    /// Whether the focused window of `pid` has a page with something in it, looking at no more than
    /// `treeSizeProbeLimit` elements, breadth first. Without its tree, Chromium shows an empty page or none.
    static func focusedWindowShowsPage(pid: pid_t, requests: AccessibilityRequests = .live) -> Bool {
        let application = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(application, 0.08)
        guard let window = requests.attribute(application, "AXFocusedWindow").value,
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return false }
        var queue = [window as! AXUIElement]
        var next = 0
        while next < queue.count, next < treeSizeProbeLimit {
            let element = queue[next]
            next += 1
            _ = AXUIElementSetMessagingTimeout(element, 0.08)
            guard let values = requests.attributes(element, ["AXRole", "AXChildren"]).values, values.count == 2 else { continue }
            let children = values[1] as? [AXUIElement] ?? []
            if values[0] as? String == "AXWebArea" { return !children.isEmpty }
            queue.append(contentsOf: children)
        }
        return false
    }

    /// Counts the elements of the focused window of `pid`, breadth first, up to `treeSizeProbeLimit`.
    static func focusedWindowTreeSize(pid: pid_t) -> Int {
        let application = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(application, 0.08)
        var window: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, "AXFocusedWindow" as CFString, &window) == .success,
              let window, CFGetTypeID(window) == AXUIElementGetTypeID() else { return 0 }
        var queue = [window as! AXUIElement]
        var count = 0
        while !queue.isEmpty, count < treeSizeProbeLimit {
            let element = queue.removeFirst()
            count += 1
            _ = AXUIElementSetMessagingTimeout(element, 0.08)
            var children: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, "AXChildren" as CFString, &children) == .success,
               let list = children as? [AXUIElement] {
                queue.append(contentsOf: list)
            }
        }
        return count
    }
}
