import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform
import CWinNative
import CWinUIA

/// UI Automation reader on Windows, over the CWinUIA COM bridge.
///
/// Element ids are UIA runtime ids joined with commas, stable for the
/// element's lifetime, so `pin` re-resolves the same element and checks it
/// with `ElementIdentity` exactly like the macOS reader. Roles and subroles
/// are given by the names macOS uses (`AXWebArea`, `AXSecureTextField`...):
/// the portable code reads tabs, pages, dialogs and secret fields by them.
/// `changes(for:)` is backed by the CWinUIA WinEvent watcher.
public final class WindowsAccessibilityReader: AccessibilityReader, @unchecked Sendable {
    private struct ElementJSON: Decodable {
        var id: String
        var name: String
        var role: String
        var rect: [Double]?
        var enabled: Bool
        var focusable: Bool
        var focused: Bool
        var offscreen: Bool
        var password: Bool
        var value: String?
        var depth: Int
        var parent: Int?
        var pid: Int
        var className: String
        var help: String?
        /// The text beside a field that has no name of its own, and what more is said of it.
        var label: String?
        var description: String?
        var selected: Bool?
        var actions: [String]?
        var framework: String
        var automationID: String
        /// The root of a web page; `value` is its address.
        var web: Bool
        var dialog: Bool
        var scrolls: Bool
        var multiline: Bool
        var readOnly: Bool?
        var takesText: Bool?
        var toggle: Int?
        /// Value, minimum and maximum.
        var range: [Double]?

        enum CodingKeys: String, CodingKey {
            case id, name, role, rect, enabled, focusable, focused, offscreen, password, value, depth, parent, pid
            case help, label, description, selected, actions, framework, web, dialog, scrolls, multiline, toggle, range
            case automationID = "automation_id"
            case readOnly = "read_only"
            case takesText = "takes_text"
            case className = "class_name"
        }
    }

    private struct SnapshotJSON: Decodable {
        var truncated: Bool
        var offscreenLeftOut: Bool
        var focusedId: String?
        var elements: [ElementJSON]

        enum CodingKeys: String, CodingKey {
            case truncated, elements
            case offscreenLeftOut = "offscreen_left_out"
            case focusedId = "focused_id"
        }
    }

    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private let watches = ChangeWatches()
    private let sweeps = PageSweeps()
    private let includeConsoleHostsAsOwn: Bool

    /// Every pid whose windows count as the agent's own UI: this process,
    /// the console host that owns our terminal window (Windows
    /// Terminal/conhost — typing the agent's commands there would feed the
    /// shell running it), and the parent shell.
    ///
    /// `includeConsoleHostsAsOwn: false` narrows this to just this process —
    /// the desktop app (`VersaillesWinApp`) uses that so user terminals are
    /// not mistaken for the agent's own UI, while the CLI keeps the full
    /// own-console protection.
    public let ownProcessIDs: Set<Int32>

    public convenience init(includeConsoleHostsAsOwn: Bool = true) {
        self.init(includeConsoleHostsAsOwn: includeConsoleHostsAsOwn, ownProcessIDs: includeConsoleHostsAsOwn
            ? Self.computeOwnProcessIDs()
            : [ProcessInfo.processInfo.processIdentifier])
    }

    /// The longest a look around a control may take. A page in Edge takes 0.1 s, and up to 0.7 s on a computer that is busy with
    /// something else; with no answer the person is asked, which takes longer.
    let longestLookAround: Duration

    /// `ownProcessIDs` none: a test reads windows of its own. It gives a longer `longestLookAround` too, not to depend on the computer.
    init(includeConsoleHostsAsOwn: Bool, ownProcessIDs: Set<Int32>, longestLookAround: Duration = .seconds(1)) {
        self.includeConsoleHostsAsOwn = includeConsoleHostsAsOwn
        self.ownProcessIDs = ownProcessIDs
        self.longestLookAround = longestLookAround
    }

    private static func computeOwnProcessIDs() -> Set<Int32> {
        var pids: Set<Int32> = [ProcessInfo.processInfo.processIdentifier]
        if let host = consoleHostPID() { pids.insert(host) }
        // Walk the whole ancestor chain (shell -> terminal -> ... -> this
        // process): a CLI launched from a VS Code integrated terminal has
        // Code.exe as an ancestor, and its terminal is our own surface too.
        var current = ProcessInfo.processInfo.processIdentifier
        for _ in 0..<10 {
            guard let parent = parentPID(of: current), parent > 0, !pids.contains(parent) else { break }
            // Stop at the desktop shell/services: explorer.exe is the usual
            // ancestor of everything, and counting it (or svchost/services
            // above it) would make all of Explorer own UI and unusable.
            if let exe = processExecutableName(pid: parent),
               ["explorer", "sihost", "svchost", "services"].contains(exe.lowercased()) {
                break
            }
            pids.insert(parent)
            current = parent
        }
        return pids
    }

    /// True when the foreground window belongs to this process, its console
    /// host, or its parent shell — input there would go to the agent itself.
    public func isOwnForegroundWindow() -> Bool {
        guard let window = foregroundWindow() else { return false }
        return isOwnWindow(pid: window.pid)
    }

    /// Console hosts are own UI by executable name as well as pid: the
    /// console window handle and the terminal's top-level window can belong
    /// to different processes (OpenConsole vs WindowsTerminal). With
    /// `includeConsoleHostsAsOwn == false` only `ownProcessIDs` counts.
    private func isOwnWindow(pid: Int32) -> Bool {
        if ownProcessIDs.contains(pid) { return true }
        guard includeConsoleHostsAsOwn, let name = processExecutableName(pid: pid) else { return false }
        return ["WindowsTerminal", "conhost", "OpenConsole"].contains(name)
    }

    public func frontmostApplication() async throws -> AppRef? {
        guard let window = foregroundWindow(), !isOwnWindow(pid: window.pid) else { return nil }
        return appRef(pid: window.pid, fallbackName: window.title)
    }

    public func frontmostResolution() async throws -> FrontmostResolution {
        guard let window = foregroundWindow() else { return .unknown }
        let app = appRef(pid: window.pid, fallbackName: window.title)
        return isOwnWindow(pid: window.pid) ? .ownProcess(app) : .external(app)
    }

    public func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot {
        let screen = WindowsOnScreen()
        let rootWindow: TopLevelWindow?
        if let app = query.app {
            rootWindow = screen.front(of: app.pid)
        } else {
            rootWindow = screen.all.first { $0.handle == screen.foreground }
            // Own console/terminal in front: report an empty snapshot of our
            // own process (like the macOS reader), never the host shell's
            // tree — the gate treats our own UI as blocked surface.
            if let rootWindow, isOwnWindow(pid: rootWindow.pid) {
                return AccessibilitySnapshot(
                    app: AppRef(bundleID: nil, name: "versailles-win", pid: ownPID),
                    windowTitle: rootWindow.title,
                    elements: [],
                    capturedAt: Date()
                )
            }
        }
        if let scopedApp = query.app, rootWindow == nil {
            throw VersaillesError.invalidInput("no visible window for pid \(scopedApp.pid)")
        }
        let jsonText: String?
        if let rootWindow {
            // An open menu, or the list under a box, is a window apart: read with the one it is over.
            let handles = ([rootWindow] + screen.popups(over: rootWindow)).map { uintptr_t($0.handle) }
            if let sweep = query.sweep {
                return try goOn(with: sweep, of: handles, query: query, title: rootWindow.title, window: rootWindow)
            }
            jsonText = Self.string(from: versailles_uia_snapshot_for_windows(
                handles, Int32(handles.count),
                Int32(clamping: max(1, query.maxElements)),
                Int32(clamping: max(0, query.maxShownInPage ?? 0)),
                Int32(clamping: max(0, query.maxDepth)),
                query.interactiveOnly ? 1 : 0,
                query.includeOffscreen ? 1 : 0,
                (query.controlsOnly ? VERSAILLES_UIA_CONTROLS_ONLY : 0) | (query.record == .nothing ? VERSAILLES_UIA_ONLY_LOOKED_AT : 0)
                    | (query.stopsAtPage ? VERSAILLES_UIA_STOP_AT_PAGE : 0)
            ))
        } else {
            jsonText = Self.string(from: versailles_uia_snapshot_desktop(
                Int32(clamping: max(1, query.maxElements)),
                Int32(clamping: max(0, query.maxShownInPage ?? 0)),
                Int32(clamping: max(0, query.maxDepth)),
                query.interactiveOnly ? 1 : 0,
                query.includeOffscreen ? 1 : 0
            ))
        }
        guard let jsonText, let data = jsonText.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(SnapshotJSON.self, from: data) else {
            // Observation failed: report it instead of an empty snapshot,
            // which would look like a genuinely empty screen to the gate.
            throw VersaillesError.system(operation: "uia.snapshot", code: 0)
        }

        var apps: [Int: AppRef] = [:]
        func appForPid(_ pid: Int) -> AppRef {
            if let cached = apps[pid] { return cached }
            let app = processAppRef(pid: Int32(pid))
            apps[pid] = app
            return app
        }

        let inTaskbar = rootWindow.map { Self.isTaskbarWindowClass($0.className) } ?? false
        var elements = Self.elements(of: decoded, inTaskbar: inTaskbar, appForPid: appForPid)
        if !query.includeOffscreen {
            // What is only partly out of sight still shows its edge: a link cut by the bottom of the window is
            // offscreen for UI Automation, and is the first result asked for.
            let windowFrame = rootWindow?.frame
            elements = zip(elements, decoded.elements).filter { element, raw in
                element.isFocused || !raw.offscreen || (windowFrame.map { window in
                    guard let frame = element.frame else { return false }
                    return frame.maxX > window.minX && frame.minX < window.maxX && frame.maxY > window.minY && frame.minY < window.maxY
                } ?? false)
            }.map(\.0)
        }
        if let roles = query.roles {
            elements = elements.filter { $0.isFocused || roles.contains($0.role) }
        }

        let rootPid = decoded.elements.first?.pid ?? Int(rootWindow?.pid ?? 0)
        let app = query.app ?? appForPid(rootPid)
        var snapshot = AccessibilitySnapshot(
            app: app,
            windowTitle: rootWindow?.title,
            elements: elements,
            capturedAt: Date(),
            truncated: decoded.truncated,
            focusedElement: decoded.focusedId.map(ElementID.init(rawValue:))
        )
        snapshot.offscreenLeftOut = decoded.offscreenLeftOut
        snapshot.pageFingerprint = Self.page(in: decoded.elements)
        snapshot.windowIdentity = rootWindow.map { UInt64($0.handle) }
        return snapshot
    }

    /// Which page a reading has: the first one, which holds the others.
    private static func page(in elements: [ElementJSON]) -> UInt64? {
        elements.first(where: \.web)?.value.flatMap(URL.init(string:)).map(PageAddress.fingerprint(of:))
    }

    /// One more part of a reading of everything, seen or not, with all that the parts before it brought. It stops at once when it is
    /// called off: somebody waits for the application.
    private func goOn(
        with id: Foundation.UUID, of handles: [uintptr_t], query: AccessibilityQuery, title: String, window: TopLevelWindow
    ) throws -> AccessibilitySnapshot {
        guard let sweep = sweeps.take(id) ?? PageSweep(of: handles) else { throw VersaillesError.system(operation: "uia.sweep", code: 0) }
        let until = ContinuousClock.now + .milliseconds(300), wanted = sweep.elements.count + max(1, query.maxElements)
        let inTaskbar = Self.isTaskbarWindowClass(window.className)
        while !sweep.isOver, sweep.elements.count < wanted, ContinuousClock.now < until, !Task.isCancelled {
            guard let text = Self.string(from: versailles_uia_sweep_next(sweep.handle, Int32(clamping: wanted - sweep.elements.count), 50)),
                  let part = try? JSONDecoder().decode(SnapshotJSON.self, from: Data(text.utf8)) else { break }
            // Something that did not answer leaves nothing more to come, and the page is not said to be whole.
            sweep.isStuck = part.truncated && part.elements.isEmpty
            sweep.isOver = !part.truncated || sweep.isStuck
            sweep.page = sweep.page ?? Self.page(in: part.elements)
            var apps: [Int: AppRef] = [:]
            for element in part.elements {
                let app = apps[element.pid] ?? processAppRef(pid: Int32(element.pid))
                apps[element.pid] = app
                let parent = element.parent.flatMap { sweep.elements.indices.contains($0) ? sweep.elements[$0].id : nil }
                // Numbered apart from the ones steps point at.
                sweep.elements.append(Self.buildElement(element, id: ElementID(rawValue: "sweep-\(sweep.elements.count + 1)"),
                                                        parent: parent, inTaskbar: inTaskbar) { _ in app })
            }
        }
        if !sweep.isOver { sweeps.keep(sweep, as: id) }
        var snapshot = AccessibilitySnapshot(
            app: query.app ?? processAppRef(pid: window.pid, fallbackName: title), windowTitle: title, elements: sweep.elements,
            capturedAt: Date(), truncated: !sweep.isOver || sweep.isStuck)
        snapshot.pageFingerprint = sweep.page
        snapshot.windowIdentity = UInt64(window.handle)
        return snapshot
    }

    /// Everything a reading brought, before anything is left out: the texts inside a row are what names it (`ListRowName`).
    private static func elements(of reading: SnapshotJSON, inTaskbar: Bool = false, appForPid: (Int) -> AppRef) -> [ScreenElement] {
        var taskbar = [Bool](repeating: false, count: reading.elements.count)
        return ListRowName.labeled(reading.elements.enumerated().map { index, element in
            let fromParent = element.parent.flatMap { taskbar.indices.contains($0) ? taskbar[$0] : nil } ?? false
            let insideTaskbar = inTaskbar || fromParent || isTaskbarWindowClass(element.className)
            taskbar[index] = insideTaskbar
            let parent = element.parent.flatMap { reading.elements.indices.contains($0) ? reading.elements[$0].id : nil }
            return buildElement(element, id: ElementID(rawValue: element.id), parent: parent.map(ElementID.init(rawValue:)),
                                inTaskbar: insideTaskbar, appForPid: appForPid)
        })
    }

    /// The heading of the page that the Settings of Windows 11 show in `window`, as "Sistema > Som". Nil while there is none, and always
    /// on Windows 10, whose Settings have no such trail.
    static func settingsHeading(in window: HWND) -> String? {
        guard let json = string(from: versailles_uia_snapshot_for_window(UInt(bitPattern: window), 200, 0, 32, 0, 0)),
              let reading = try? JSONDecoder().decode(SnapshotJSON.self, from: Data(json.utf8)) else { return nil }
        let trail = reading.elements.filter { $0.className.hasSuffix(".BreadcrumbBarItem") }.map(\.name)
        return trail.isEmpty ? nil : trail.joined(separator: " > ")
    }

    static func elements(ofReading json: String, app: AppRef) -> [ScreenElement] {
        elementsInSight(ofReading: json, app: app)?.map(\.element) ?? []
    }

    /// With whether each one is out of sight; nil when it is no reading.
    static func elementsInSight(ofReading json: String, app: AppRef) -> [(element: ScreenElement, isHidden: Bool)]? {
        (try? JSONDecoder().decode(SnapshotJSON.self, from: Data(json.utf8))).map { reading in
            zip(elements(of: reading) { _ in app }, reading.elements).map { ($0, $1.offscreen) }
        }
    }

    public func element(at point: Point) async throws -> ScreenElement? {
        guard point.x.isFinite, point.y.isFinite, abs(point.x) <= 1_000_000_000, abs(point.y) <= 1_000_000_000 else {
            return nil
        }
        versailles_win_ui_let_input_through()
        guard let text = Self.string(from: versailles_uia_element_from_point(Int32(point.x), Int32(point.y))),
              let data = text.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ElementJSON.self, from: data) else {
            return nil
        }
        let inTaskbar = Self.isTaskbarButton(decoded, at: point)
        return Self.buildElement(decoded, id: ElementID(rawValue: decoded.id), parent: nil, inTaskbar: inTaskbar, appForPid: { pid in
            processAppRef(pid: Int32(pid))
        })
    }

    public func element(at point: Point, in app: AppRef) async throws -> ScreenElement? {
        guard let hit = try await element(at: point), hit.app?.pid == app.pid else { return nil }
        return hit
    }

    /// `approved` as it is now, by its number alone.
    func liveElement(_ approved: ScreenElement) -> ScreenElement? {
        guard let decoded = Self.decode(versailles_uia_element_by_runtime_id(approved.id.rawValue)) else { return nil }
        let inTaskbar = Self.isTaskbarButton(decoded)
        return Self.named(Self.buildElement(decoded, id: approved.id, parent: approved.parent, inTaskbar: inTaskbar, appForPid: { pid in
            processAppRef(pid: Int32(pid))
        }), as: approved) {
            Self.string(from: versailles_uia_snapshot_of_element(approved.id.rawValue, Int32(ListRowName.maximumDescendants) + 1, 6))
        }
    }

    public func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        guard let live = liveElement(approved) else { throw ApprovedElementError.vanished(approved.id) }
        // Private values are hidden from whoever approves.
        if let attribute = ElementIdentity.mismatch(approved: approved, live: live, approvedValueIsRedacted: true) {
            throw ApprovedElementError.changed(approved.id, attribute: attribute)
        }
        return live
    }

    /// A row that was approved by the name its texts gave it is named again by the ones it holds now: a list that moved shows
    /// another one in the same place. `inside`: the reading of the row and what shows in it.
    static func named(_ live: ScreenElement, as approved: ScreenElement, inside: () -> String?) -> ScreenElement {
        guard approved.label != nil, ListRowName.needsName(live), let app = live.app else { return live }
        var named = live
        named.label = inside().flatMap { elements(ofReading: $0, app: app).first { $0.id == live.id }?.label }
        return named
    }

    public func pin(_ approved: ScreenElement, at point: Point) async throws -> ScreenElement {
        let live = try await pin(approved)
        guard let hit = try await element(at: point) else {
            throw ApprovedElementError.covered(approved.id)
        }
        if ElementIdentity.mismatch(approved: live, live: hit) == nil { return live }
        // A hit on a descendant (a label inside the approved button) still
        // lands inside the approved element.
        if versailles_uia_is_descendant_of(live.id.rawValue, hit.id.rawValue) != 0 { return live }
        throw ApprovedElementError.covered(approved.id)
    }

    public func perform(_ actionName: String, on element: ElementID) async throws {
        switch versailles_uia_perform(element.rawValue, actionName) {
        case 0:
            return
        case 3:
            throw AccessibilityActionError.unconfirmed(element, action: actionName)
        default:
            throw AccessibilityActionError.notSent(element, action: actionName)
        }
    }

    public func setValue(_ value: String, on element: ElementID) async throws {
        // The control of Windows itself ends its lines with two letters, and shows one alone as nothing.
        let isPlain = value.utf8.contains(0x0A) && Self.decode(versailles_uia_element_by_runtime_id(element.rawValue))?.className == "Edit"
        let value = isPlain ? ProgramLines.plain(value).replacingOccurrences(of: "\n", with: "\r\n") : value
        switch versailles_uia_set_value(element.rawValue, value) {
        case 0:
            return
        case 3:
            throw AccessibilityActionError.unconfirmed(element, action: "set-value")
        default:
            throw AccessibilityActionError.notSent(element, action: "set-value")
        }
    }

    public func select(_ element: ElementID) async throws {
        switch versailles_uia_perform(element.rawValue, "AXSelect") {
        case 0: return
        case 3: throw AccessibilityActionError.unconfirmed(element, action: "AXSelect")
        default: throw VersaillesError.unsupported("This element cannot be selected")
        }
    }

    public var readsWrittenFields: Bool { true }

    public func readWrittenField(_ element: ScreenElement) async throws -> WrittenFieldReading {
        guard let live = Self.decode(versailles_uia_element_by_runtime_id(element.id.rawValue)) else {
            throw ApprovedElementError.vanished(element.id)
        }
        return .reading(rawRole: Self.rawRole(of: live), subrole: Self.subrole(of: live), value: live.value.map(ProgramLines.plain),
                        isFocused: live.focused)
    }

    public func focusedElementNow(in app: AppRef) async throws -> ScreenElement? {
        guard let focused = await focusedElement(), focused.app?.pid == app.pid else { return nil }
        return focused
    }

    public func focusedElementBeside(_ approved: ScreenElement) async throws -> ScreenElement? {
        guard let focused = await focusedElement(), focused.app?.pid == approved.app?.pid,
              versailles_uia_same_window(approved.id.rawValue, focused.id.rawValue) != 0 else { return nil }
        return focused
    }

    /// `approved` may be gone, and then nothing tells which window it was in: only the same element or one beside it counts.
    public func pinFocused(inWindowOf approved: ScreenElement) async throws -> ScreenElement? {
        guard let focused = try await focusedElementBeside(approved),
              !WrittenFieldReading.isSecure(rawRole: focused.rawRole, subrole: focused.subrole),
              !WrittenFieldReading.isMasked(focused.value) else { return nil }
        return focused
    }

    public func windowInFront(of app: AppRef, at point: Point?) async -> Rect? {
        guard let window = foregroundWindow(), window.pid == app.pid else { return nil }
        if let point {
            guard point.x.isFinite, point.y.isFinite, abs(point.x) < 1e9, abs(point.y) < 1e9 else { return nil }
            versailles_win_ui_let_input_through()
            guard let hit = WindowFromPoint(POINT(x: LONG(point.x), y: LONG(point.y))),
                  let root = GetAncestor(hit, UINT(GA_ROOT)), handleValue(root) == handleValue(window.handle) else { return nil }
        }
        return window.frame
    }

    public func deletesForGood(in app: AppRef) async -> Bool {
        guard KnownApplications.isExplorer(app.bundleID), let window = foregroundWindow(), window.pid == app.pid else { return false }
        return versailles_win_explorer_has_no_bin(UnsafeMutableRawPointer(window.handle)) != 0
    }

    /// The address and the title of the page a browser shows, for the safety gate. Never part of a snapshot. Under a dialog, the
    /// one of the window it belongs to.
    static func page(of app: AppRef) -> (url: URL, title: String)? {
        let screen = WindowsOnScreen()
        var window = screen.front(of: app.pid)
        while let current = window {
            if let page = decode(versailles_uia_page_address(uintptr_t(current.handle))),
               let url = page.value.flatMap(URL.init(string:)), url.scheme != nil { return (url, page.name) }
            window = screen.all.first { $0.handle == current.owner }
        }
        return nil
    }

    public func signs(of elements: [ElementID]) async -> (@Sendable () async -> [ElementSigns?])? {
        let held = elements.map(HeldElement.init)
        guard held.contains(where: { $0 != nil }) else { return nil }
        return { held.map { $0?.signs() } }
    }

    public func observesChanges(of app: AppRef) -> Bool? { watches.milliseconds(of: app.pid) != nil }
    public func observationInstallMilliseconds(of app: AppRef) -> Int? { watches.milliseconds(of: app.pid) }

    public func focus(_ element: ElementID) async throws {
        switch versailles_uia_set_focus(element.rawValue) {
        case 0:
            return
        case 1:
            throw VersaillesError.elementNotFound(element)
        default:
            throw AccessibilityActionError.notSent(element, action: "focus")
        }
    }

    /// Live accessibility changes for `app` (or the whole desktop when nil),
    /// driven by the CWinUIA WinEvent watcher. Events from the agent's own
    /// windows are filtered out; scoped to an own-process app the stream
    /// finishes immediately.
    public func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        if let app, isOwnWindow(pid: app.pid) {
            return AsyncStream { $0.finish() }
        }
        return AsyncStream { continuation in
            let box = ChangeEventBox(
                continuation: continuation,
                isOwnWindow: { [weak self] pid in self?.isOwnWindow(pid: pid) ?? true },
                scopedApp: app
            )
            continuation.onTermination = { [weak box, watches] _ in
                guard let box else { return }
                watches.remove(box)
                box.terminate()
            }
            box.start(targetPid: app?.pid ?? 0)
            watches.add(box)
        }
    }

    /// The element holding keyboard focus right now, or nil when UIA reports
    /// none.
    public func focusedElement() async -> ScreenElement? {
        guard let decoded = Self.decode(versailles_uia_focused_element()) else { return nil }
        let inTaskbar = Self.isTaskbarButton(decoded)
        return Self.buildElement(decoded, id: ElementID(rawValue: decoded.id), parent: nil, inTaskbar: inTaskbar, appForPid: { pid in
            processAppRef(pid: Int32(pid))
        })
    }

    private func appRef(pid: Int32, fallbackName: String) -> AppRef {
        processAppRef(pid: pid, fallbackName: fallbackName)
    }

    private static func buildElement(_ element: ElementJSON, id: ElementID, parent: ElementID?,
                                     inTaskbar: Bool = false, appForPid: (Int) -> AppRef) -> ScreenElement {
        let frame = element.rect.flatMap { rect -> Rect? in
            guard rect.count == 4 else { return nil }
            return Rect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
        }
        // A slider's own number, with its ends; what it shows in words ("1:23") goes apart.
        let range = element.role == "Slider" ? element.range.flatMap { $0.count == 3 ? $0 : nil } : nil
        // A field tells as its help the example it shows while empty; what it says when pointed at, both ways.
        let hint = text(element.help), description = text(element.description)
        let isField = ["Edit", "ComboBox", "Document"].contains(element.role) && !element.web
        let example = isField && hint != description ? hint : nil
        // An address is private and is not text on the screen: the page's and a link's are read apart (`page(of:)`, `address(of:)`).
        let value = element.password || element.web || element.role == "Hyperlink" ? nil
            : range.map { String($0[0]) } ?? element.toggle.map(String.init) ?? element.value.map(ProgramLines.plain)
        var built = ScreenElement(
            id: id,
            role: role(of: element),
            rawRole: rawRole(of: element, inTaskbar: inTaskbar),
            subrole: subrole(of: element),
            title: element.name.isEmpty ? nil : element.name,
            label: text(element.label),
            value: value,
            placeholder: example,
            help: example == nil ? hint ?? description : description,
            frame: frame,
            isEnabled: element.enabled,
            isFocused: element.focused,
            isSelected: element.selected ?? false,
            actions: element.actions ?? (element.focusable ? ["AXFocus"] : []),
            parent: parent,
            depth: element.depth,
            app: appForPid(element.pid)
        )
        if let range {
            (built.minValue, built.maxValue) = (range[1], range[2])
            built.valueDescription = element.value
        }
        return built
    }

    private static func text(_ given: String?) -> String? { given?.isEmpty == false ? given : nil }

    static func isTaskbarWindowClass(_ name: String) -> Bool {
        name == "Shell_TrayWnd" || name == "Shell_SecondaryTrayWnd"
    }

    private static func isTaskbarWindow(_ handle: uintptr_t) -> Bool {
        guard let hwnd = HWND(bitPattern: handle) else { return false }
        return isTaskbarWindowClass(windowClass(hwnd))
    }

    private static func isTaskbarButton(_ element: ElementJSON, at point: Point? = nil) -> Bool {
        guard element.role == "Button" || element.role == "SplitButton" else { return false }
        if element.className.lowercased().contains("taskbar") { return true }
        if let point, let hit = WindowFromPoint(POINT(x: LONG(point.x), y: LONG(point.y))),
           let root = GetAncestor(hit, UINT(GA_ROOT)), isTaskbarWindowClass(windowClass(root)) {
            return true
        }
        return isTaskbarWindow(versailles_uia_window_of(element.id))
    }

    private static func rawRole(of element: ElementJSON, inTaskbar: Bool = false) -> String {
        // What no one can write in is a text: the columns of a list of files are told as fields.
        if element.role == "Edit", element.readOnly == true, !element.focusable, !element.password { return "AXStaticText" }
        // A button of the taskbar is a Dock item: pressing it opens or brings forward an application, so the
        // wait after it is the full one, as on the Mac.
        if (element.role == "Button" || element.role == "SplitButton"),
           inTaskbar || element.className.lowercased().contains("taskbar") { return "AXDockItem" }
        // A part of a page that takes text and says nothing of what it is.
        if element.role == "Group", element.takesText == true { return "AXTextArea" }
        return rawRole(controlType: element.role, isPage: element.web, isMultiline: element.multiline, scrolls: element.scrolls)
    }

    /// The macOS name of what a UI Automation control type is.
    static func rawRole(controlType: String, isPage: Bool = false, isMultiline: Bool = false, scrolls: Bool = false) -> String {
        switch controlType {
        case "Document": isPage ? "AXWebArea" : "AXTextArea"
        case "Edit": isMultiline ? "AXTextArea" : "AXTextField"
        case "Group", "Pane", "Custom": scrolls ? "AXScrollArea" : "AXGroup"
        case "Button": "AXButton"
        case "SplitButton": "AXMenuButton"
        case "Hyperlink": "AXLink"
        case "CheckBox": "AXCheckBox"
        case "RadioButton", "TabItem": "AXRadioButton"
        case "Tab": "AXTabGroup"
        case "Menu": "AXMenu"
        case "MenuBar": "AXMenuBar"
        case "MenuItem": "AXMenuItem"
        case "ToolBar": "AXToolbar"
        case "Tree": "AXOutline"
        case "List": "AXList"
        case "DataGrid", "Table": "AXTable"
        case "ListItem", "DataItem", "TreeItem": "AXRow"
        case "Header", "HeaderItem": "AXCell"
        case "Image": "AXImage"
        case "Text": "AXStaticText"
        case "Window": "AXWindow"
        case "ComboBox": "AXComboBox"
        case "Slider": "AXSlider"
        case "Spinner": "AXIncrementor"
        case "ScrollBar": "AXScrollBar"
        case "ProgressBar": "AXProgressIndicator"
        case "ToolTip": "AXHelpTag"
        default: "AXUnknown"
        }
    }

    private static func subrole(of element: ElementJSON) -> String? {
        if element.password { return "AXSecureTextField" }
        if element.role == "TabItem" { return "AXTabButton" }
        if element.dialog { return element.role == "Window" ? "AXDialog" : "AXApplicationDialog" }
        // Only the system draws these: a page can give its own button any identifier.
        guard element.role == "Button", element.framework == "Win32" else { return nil }
        return ["Close": "AXCloseButton", "Minimize": "AXMinimizeButton", "Maximize": "AXZoomButton",
                "Restore": "AXZoomButton"][element.automationID]
    }

    private static func role(of element: ElementJSON) -> ElementRole {
        switch rawRole(of: element) {
        case "AXWebArea": .other
        case "AXTextArea": .textArea
        case "AXScrollArea": .scrollArea
        case "AXStaticText": .staticText
        default: role(forControlTypeName: element.role)
        }
    }

    static func role(forControlTypeName name: String) -> ElementRole {
        switch name {
        case "Button": return .button
        case "Hyperlink": return .link
        case "Edit": return .textField
        case "Document": return .textArea
        case "CheckBox": return .checkbox
        case "RadioButton": return .radio
        case "MenuItem": return .menuItem
        case "Menu": return .menu
        case "MenuBar": return .menuBar
        case "ToolBar": return .toolbar
        case "Tree": return .list
        case "TabItem": return .tab
        // The strip that holds the tabs is not one of them.
        case "Tab": return .group
        case "List", "DataGrid": return .list
        case "ListItem", "DataItem", "HeaderItem", "TreeItem": return .row
        case "Table": return .list
        case "Header": return .cell
        case "Image": return .image
        case "Text": return .staticText
        case "Window": return .window
        case "Group", "Pane": return .group
        case "SplitButton": return .popUpButton
        case "ComboBox": return .comboBox
        case "Slider": return .slider
        default: return .other
        }
    }

    private static func decode(_ json: UnsafeMutablePointer<CChar>?) -> ElementJSON? {
        string(from: json).flatMap { try? JSONDecoder().decode(ElementJSON.self, from: Data($0.utf8)) }
    }

    static func string(from pointer: UnsafeMutablePointer<CChar>?) -> String? {
        guard let pointer else { return nil }
        defer { versailles_uia_free(pointer) }
        return String(cString: pointer)
    }
}

/// A reading of everything in a window, seen or not, that goes on a part at a time (`AccessibilityQuery.sweep`).
private final class PageSweep: @unchecked Sendable {
    let handle: UnsafeMutableRawPointer
    var elements: [ScreenElement] = []
    var page: UInt64?
    var isOver = false, isStuck = false

    init?(of windows: [uintptr_t]) {
        guard let handle = versailles_uia_sweep_start(windows, Int32(windows.count)) else { return nil }
        self.handle = handle
    }

    deinit { versailles_uia_sweep_end(handle) }
}

/// The ones cut short, the last ones asked for. One that is being read is not here: nobody else goes on with it meanwhile.
private final class PageSweeps: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [(id: Foundation.UUID, sweep: PageSweep)] = []

    func take(_ id: Foundation.UUID) -> PageSweep? {
        lock.withLock { kept.firstIndex { $0.id == id }.map { kept.remove(at: $0).sweep } }
    }

    func keep(_ sweep: PageSweep, as id: Foundation.UUID) {
        lock.withLock {
            kept.append((id, sweep))
            if kept.count > 3 { kept.removeFirst() }
        }
    }
}

/// An element of the last reading, asked again and again whether an action changed it.
final class HeldElement: @unchecked Sendable {
    struct Answer: Decodable {
        var gone: Bool
        var name: String?
        var selected: Bool?
        var state: Double?
        var address: String?
        var loaded: Bool?
    }

    private let handle: UnsafeMutableRawPointer

    init?(_ id: ElementID) {
        guard let handle = versailles_uia_hold(id.rawValue) else { return nil }
        self.handle = handle
    }

    deinit { versailles_uia_let_go(handle) }

    /// Nil when the program does not answer, which says nothing.
    func signs() -> ElementSigns? {
        WindowsAccessibilityReader.string(from: versailles_uia_signs(handle)).flatMap(Self.signs(from:))
    }

    /// What `versailles_uia_signs` said, read. Nil when it is not an answer.
    static func signs(from text: String) -> ElementSigns? {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: Data(text.utf8)) else { return nil }
        return ElementSigns(
            isGone: answer.gone, address: answer.address.flatMap(URL.init(string:)).map(PageAddress.fingerprint(of:)),
            isLoaded: answer.loaded, isSelected: answer.selected, state: answer.state, name: answer.name?.hashValue)
    }
}

/// The streams open now, by the program they listen to.
private final class ChangeWatches: @unchecked Sendable {
    private let lock = NSLock()
    private var open: [ChangeEventBox] = []

    func add(_ box: ChangeEventBox) { lock.withLock { open.append(box) } }
    func remove(_ box: ChangeEventBox) { lock.withLock { open.removeAll { $0 === box } } }

    /// How long it took until everything `pid` announces was heard; nil while it is not.
    func milliseconds(of pid: Int32) -> Int? {
        lock.withLock { open.filter { $0.pid == pid } }.lazy.compactMap(\.milliseconds).first
    }
}

/// State handed to the CWinUIA WinEvent hook thread for one
/// `changes(for:)` stream. Owns the stream continuation, resolves change
/// kinds, filters the agent's own windows, and stops the hook exactly once
/// when the stream terminates.
final class ChangeEventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var terminated = false
    private var handle: UnsafeMutableRawPointer?
    /// Set at the end of `init` once every stored property exists.
    private var context: UnsafeMutableRawPointer!
    private let continuation: AsyncStream<AccessibilityChange>.Continuation
    private let isOwnWindow: @Sendable (Int32) -> Bool
    private let scopedApp: AppRef?
    var pid: Int32? { scopedApp?.pid }
    /// How long it took to hear everything; nil while it does not.
    var milliseconds: Int? {
        lock.withLock {
            guard !terminated, let handle else { return nil }
            let took = versailles_uia_events_ready(handle)
            return took < 0 ? nil : Int(took)
        }
    }
    /// Only touched on the hook thread.
    private var apps: [Int32: AppRef] = [:]

    init(
        continuation: AsyncStream<AccessibilityChange>.Continuation,
        isOwnWindow: @escaping @Sendable (Int32) -> Bool,
        scopedApp: AppRef?
    ) {
        self.continuation = continuation
        self.isOwnWindow = isOwnWindow
        self.scopedApp = scopedApp
        self.context = Unmanaged.passRetained(self).toOpaque()
    }

    /// Starts the WinEvent watcher. If the stream already terminated (the
    /// consumer cancelled before this ran), the fresh handle is stopped
    /// immediately instead of leaking the hook thread.
    func start(targetPid: Int32) {
        let handle = versailles_uia_events_start(targetPid, Self.callback, context)
        let orphaned = lock.withLock { () -> UnsafeMutableRawPointer? in
            if terminated { return handle }
            self.handle = handle
            return nil
        }
        if let orphaned {
            versailles_uia_events_stop(orphaned)
        }
    }

    private static let callback: versailles_uia_event_callback = { kind, pid, _, context in
        guard let context else { return }
        Unmanaged<ChangeEventBox>.fromOpaque(context).takeUnretainedValue().deliver(kind: Int(kind), pid: Int32(pid))
    }

    private func deliver(kind: Int, pid: Int32) {
        guard !isOwnWindow(pid) else { return }
        let changeKind: AccessibilityChange.Kind
        switch kind {
        case 0: changeKind = .treeChanged
        case 1: changeKind = .focusChanged
        case 2: changeKind = .valueChanged
        case 3: changeKind = .windowCreated
        case 4: changeKind = .windowClosed
        case 5: changeKind = .applicationActivated
        case 6: changeKind = .applicationDeactivated
        default: return
        }
        continuation.yield(AccessibilityChange(kind: changeKind, app: appRef(forPid: pid), at: Date()))
    }

    private func appRef(forPid pid: Int32) -> AppRef? {
        if let scopedApp { return scopedApp }
        if let app = apps[pid] { return app }
        let app = processAppRef(pid: pid)
        apps[pid] = app
        return app
    }

    /// Stops the WinEvent watcher and releases the unmanaged retain. Runs
    /// from `continuation.onTermination`; safe against double invocation.
    func terminate() {
        var shouldRelease = false
        nonisolated(unsafe) let handle = lock.withLock { () -> UnsafeMutableRawPointer? in
            if terminated { return nil }
            terminated = true
            shouldRelease = true
            return self.handle
        }
        guard shouldRelease else { return }
        // The stop waits for a change being told, which may be waking the very task being cancelled here: each would wait for the other.
        DispatchQueue.global().async { [self] in
            if let handle { versailles_uia_events_stop(handle) }
            Unmanaged<ChangeEventBox>.fromOpaque(context).release()
        }
    }
}
