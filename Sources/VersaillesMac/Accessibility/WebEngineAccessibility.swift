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
/// the application element with the public `AXUIElementSetAttributeValue`: `AXManualAccessibility` (Chromium
/// and Electron's own switch, for clients other than VoiceOver) and, failing that, `AXEnhancedUserInterface`
/// (the attribute VoiceOver itself sets). No private API is used.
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
            showsPage: { WebEngineAccessibility.focusedWindowShowsPage(pid: $0) }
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

    private let environment: Environment
    private let lock = NSLock()
    private var activations: [ProcessKey: Activation] = [:]
    private var order: [ProcessKey] = []
    /// Processes already given the one `AXManualAccessibility` try for a sparse tree.
    private var sparseTries: Set<ProcessKey> = []

    init(environment: Environment = .live) {
        self.environment = environment
    }

    /// The activation recorded for `pid`, if this process was already seen.
    func activation(for pid: pid_t) -> Activation? {
        let key = ProcessKey(pid: pid, startedAt: environment.processStart(pid))
        return lock.withLock { activations[key] }
    }

    /// Switches the tree of `app` on before a reading, once per process. When it was just switched on, waits
    /// up to `settleLimit` for the tree to grow, and returns what was set.
    func prepare(_ app: AppRef) async -> Preparation {
        let key = ProcessKey(pid: app.pid, startedAt: environment.processStart(app.pid))
        if lock.withLock({ activations[key] }) != nil { return .unchanged }

        let engine = environment.bundleURL(app.pid).map(environment.engine) ?? .other
        guard engine == .chromium else {
            remember(.notNeeded, for: key)
            return .unchanged
        }
        // Switched on before Versailles started, or by another assistive technology: the tree is there, it will not
        // grow, and waiting for it to grow would spend the whole limit.
        let isBuilt = environment.showsPage(app.pid)
        let before = isBuilt ? 0 : environment.treeSize(app.pid)
        let activation = enable(pid: app.pid, attributes: [Self.manualAttribute, Self.enhancedAttribute])
        remember(activation, for: key)
        guard case let .enabled(attribute) = activation, !isBuilt else { return .unchanged }
        await settle(pid: app.pid, from: before)
        return .justEnabled(attribute: attribute)
    }

    /// The second way of detecting: a tree that came back nearly empty for a window. Tries
    /// `AXManualAccessibility` once per process and reports whether it was accepted, in which case the caller
    /// reads the tree again.
    func retryIfSparse(_ app: AppRef, elementCount: Int, hasWindow: Bool) async -> Bool {
        guard hasWindow, elementCount <= Self.sparseTreeSize else { return false }
        let key = ProcessKey(pid: app.pid, startedAt: environment.processStart(app.pid))
        let shouldTry = lock.withLock { () -> Bool in
            if case .enabled? = activations[key] { return false }
            return sparseTries.insert(key).inserted
        }
        guard shouldTry else { return false }
        let before = environment.treeSize(app.pid)
        let activation = enable(pid: app.pid, attributes: [Self.manualAttribute])
        guard case .enabled = activation else { return false }
        remember(activation, for: key)
        await settle(pid: app.pid, from: before)
        return true
    }

    private func enable(pid: pid_t, attributes: [String]) -> Activation {
        for attribute in attributes where environment.setTrue(pid, attribute) == .success {
            return .enabled(attribute: attribute)
        }
        return .refused
    }

    /// Waits for the tree to grow past `before`, then for one more slice in which it stops growing, within
    /// `settleLimit`. Only right after switching the tree on, never otherwise.
    private func settle(pid: pid_t, from before: Int) async {
        var waited = Duration.zero
        var last = before
        while waited < Self.settleLimit {
            await environment.sleep(Self.settleSlice)
            waited += Self.settleSlice
            let size = environment.treeSize(pid)
            if size > before, size == last { return }
            last = size
        }
    }

    private func remember(_ activation: Activation, for key: ProcessKey) {
        lock.withLock {
            if activations.updateValue(activation, forKey: key) == nil { order.append(key) }
            while order.count > Self.cacheLimit {
                let oldest = order.removeFirst()
                activations.removeValue(forKey: oldest)
                sparseTries.remove(oldest)
            }
        }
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
