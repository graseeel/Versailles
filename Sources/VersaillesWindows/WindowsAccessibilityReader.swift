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
        var selected: Bool?
        var actions: [String]?
        var framework: String
        var automationID: String
        /// The root of a web page; `value` is its address.
        var web: Bool
        var dialog: Bool
        var scrolls: Bool
        var multiline: Bool
        var toggle: Int?
        /// Value, minimum and maximum.
        var range: [Double]?

        enum CodingKeys: String, CodingKey {
            case id, name, role, rect, enabled, focusable, focused, offscreen, password, value, depth, parent, pid
            case help, selected, actions, framework, web, dialog, scrolls, multiline, toggle, range
            case automationID = "automation_id"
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

    public init(includeConsoleHostsAsOwn: Bool = true) {
        self.includeConsoleHostsAsOwn = includeConsoleHostsAsOwn
        self.ownProcessIDs = includeConsoleHostsAsOwn
            ? Self.computeOwnProcessIDs()
            : [ProcessInfo.processInfo.processIdentifier]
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
        let windows = collectWindows()
        let rootWindow: WindowInfo?
        if let app = query.app {
            // Prefer the largest titled window of the process: console-hosted
            // GUI processes also own invisible/internal top-level windows
            // ("Internal Console Management Window") that enumerate first.
            rootWindow = largestVisibleWindow(pid: app.pid)
        } else {
            rootWindow = windows.first(where: { $0.isForeground && $0.isVisible })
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
            jsonText = Self.string(from: versailles_uia_snapshot_for_window(
                uintptr_t(bitPattern: UnsafeRawPointer(rootWindow.handle)),
                Int32(clamping: max(1, query.maxElements)),
                Int32(clamping: max(0, query.maxShownInPage ?? 0)),
                Int32(clamping: max(0, query.maxDepth)),
                query.interactiveOnly ? 1 : 0,
                query.includeOffscreen ? 1 : 0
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

        var elements = decoded.elements.enumerated().map { index, element in
            buildElement(element, id: ElementID(rawValue: element.id), parent: nil, appForPid: appForPid)
        }
        // Second pass: wire parents now that ids are known.
        for (index, element) in decoded.elements.enumerated() {
            if let parent = element.parent, elements.indices.contains(parent) {
                elements[index].parent = elements[parent].id
            }
            _ = index
        }
        if !query.includeOffscreen {
            elements = zip(elements, decoded.elements).filter { !$1.offscreen }.map(\.0)
        }
        if let roles = query.roles {
            elements = elements.filter { roles.contains($0.role) }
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
        return snapshot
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
        return buildElement(decoded, id: ElementID(rawValue: decoded.id), parent: nil, appForPid: { pid in
            processAppRef(pid: Int32(pid))
        })
    }

    public func element(at point: Point, in app: AppRef) async throws -> ScreenElement? {
        guard let hit = try await element(at: point), hit.app?.pid == app.pid else { return nil }
        return hit
    }

    public func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        guard let text = Self.string(from: versailles_uia_element_by_runtime_id(approved.id.rawValue)),
             let data = text.data(using: .utf8),
             let decoded = try? JSONDecoder().decode(ElementJSON.self, from: data) else {
            throw ApprovedElementError.vanished(approved.id)
        }
        let live = buildElement(decoded, id: approved.id, parent: approved.parent, appForPid: { pid in
            processAppRef(pid: Int32(pid))
        })
        if let attribute = ElementIdentity.mismatch(approved: approved, live: live) {
            throw ApprovedElementError.changed(approved.id, attribute: attribute)
        }
        return live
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
        return .reading(rawRole: Self.rawRole(of: live), subrole: Self.subrole(of: live), value: live.value,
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

    // What the Mac's reader answers and this one does not yet. The defaults of `AccessibilityReader` stand in: whoever asks goes on
    // as if there were nothing to know.
    // PORT: `surroundings(of:)`, the dialog, the form or what is beside the element of a step, read again when the screen was cut.
    // PORT: `address(of:)`, where a link goes, for one whose name says that it publishes.
    // PORT: `selection(in:)`, what is selected in a text or a list, before a step that would delete it or type over it.
    // PORT: `textFields(around:)`, whether something is written in the fields around a button that answers or closes.
    // PORT: `place(_:in:)`, the cursor or the selection at a place of the text ("no começo", "troca essa frase").
    // PORT: `selectedRange(in:holding:)`, the words that are selected, and where the cursor is to put it back.
    // PORT: `signs(of:)` and `observesChanges(of:)`, to notice a change without reading the whole screen again.
    // PORT: `windowCover(over:)` and `windowCover(overFrontWindowOf:)`, what another application has over a control.

    /// The address and the title of the page a browser shows, for the safety gate. Never part of a snapshot.
    static func page(of app: AppRef) -> (url: URL, title: String)? {
        guard let window = largestVisibleWindow(pid: app.pid),
              let page = decode(versailles_uia_page_address(uintptr_t(bitPattern: UnsafeRawPointer(window.handle)))),
              let url = page.value.flatMap(URL.init(string:)), url.scheme != nil else { return nil }
        return (url, page.name)
    }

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
            continuation.onTermination = { [weak box] _ in
                box?.terminate()
            }
            box.start(targetPid: app?.pid ?? 0)
        }
    }

    /// The element holding keyboard focus right now, or nil when UIA reports
    /// none.
    public func focusedElement() async -> ScreenElement? {
        guard let decoded = Self.decode(versailles_uia_focused_element()) else { return nil }
        return buildElement(decoded, id: ElementID(rawValue: decoded.id), parent: nil, appForPid: { pid in
            processAppRef(pid: Int32(pid))
        })
    }

    private func appRef(pid: Int32, fallbackName: String) -> AppRef {
        processAppRef(pid: pid, fallbackName: fallbackName)
    }

    private func buildElement(_ element: ElementJSON, id: ElementID, parent: ElementID?, appForPid: (Int) -> AppRef) -> ScreenElement {
        let frame = element.rect.flatMap { rect -> Rect? in
            guard rect.count == 4 else { return nil }
            return Rect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
        }
        // A slider's own number, with its ends; what it shows in words ("1:23") goes apart.
        let range = element.role == "Slider" ? element.range.flatMap { $0.count == 3 ? $0 : nil } : nil
        // The page's address is private and is not text on the screen: it is read apart (`page(of:)`).
        let value = element.password || element.web ? nil
            : range.map { String($0[0]) } ?? element.toggle.map(String.init) ?? element.value
        var built = ScreenElement(
            id: id,
            role: Self.role(of: element),
            rawRole: Self.rawRole(of: element),
            subrole: Self.subrole(of: element),
            title: element.name.isEmpty ? nil : element.name,
            label: nil,
            value: value,
            placeholder: nil,
            help: (element.help?.isEmpty == false) ? element.help : nil,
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

    private static func rawRole(of element: ElementJSON) -> String {
        rawRole(controlType: element.role, isPage: element.web, isMultiline: element.multiline, scrolls: element.scrolls)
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

    private static func string(from pointer: UnsafeMutablePointer<CChar>?) -> String? {
        guard let pointer else { return nil }
        defer { versailles_uia_free(pointer) }
        return String(cString: pointer)
    }
}

/// State handed to the CWinUIA WinEvent hook thread for one
/// `changes(for:)` stream. Owns the stream continuation, resolves change
/// kinds, filters the agent's own windows, and stops the hook exactly once
/// when the stream terminates.
private final class ChangeEventBox: @unchecked Sendable {
    private let lock = NSLock()
    private var terminated = false
    private var handle: UnsafeMutableRawPointer?
    /// Set at the end of `init` once every stored property exists.
    private var context: UnsafeMutableRawPointer!
    private let continuation: AsyncStream<AccessibilityChange>.Continuation
    private let isOwnWindow: @Sendable (Int32) -> Bool
    private let scopedApp: AppRef?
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
        let handle = lock.withLock { () -> UnsafeMutableRawPointer? in
            if terminated { return nil }
            terminated = true
            shouldRelease = true
            return self.handle
        }
        if let handle {
            versailles_uia_events_stop(handle)
        }
        if shouldRelease {
            Unmanaged<ChangeEventBox>.fromOpaque(context).release()
        }
    }
}
