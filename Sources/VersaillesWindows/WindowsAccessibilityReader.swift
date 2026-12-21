import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform
import CWinUIA

/// UI Automation reader on Windows, over the CWinUIA COM bridge.
///
/// Element ids are UIA runtime ids joined with commas, stable for the
/// element's lifetime, so `pin` re-resolves the same element and checks it
/// with `ElementIdentity` exactly like the macOS reader. Password elements
/// carry subrole `secureTextField`, which the Runtime surface classifier
/// recognizes. `changes(for:)` is backed by the CWinUIA WinEvent watcher.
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

        enum CodingKeys: String, CodingKey {
            case id, name, role, rect, enabled, focusable, focused, offscreen, password, value, depth, parent, pid
            case help, selected, actions
            case className = "class_name"
        }
    }

    private struct SnapshotJSON: Decodable {
        var truncated: Bool
        var focusedId: String?
        var elements: [ElementJSON]

        enum CodingKeys: String, CodingKey {
            case truncated, elements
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
                Int32(max(1, query.maxElements)),
                Int32(max(0, query.maxDepth)),
                query.interactiveOnly ? 1 : 0
            ))
        } else {
            jsonText = Self.string(from: versailles_uia_snapshot_desktop(
                Int32(max(1, query.maxElements)),
                Int32(max(0, query.maxDepth)),
                query.interactiveOnly ? 1 : 0
            ))
        }
        guard let jsonText, let data = jsonText.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(SnapshotJSON.self, from: data) else {
            // Observation failed: report it instead of an empty snapshot,
            // which would look like a genuinely empty screen to the gate.
            throw VersaillesError.system(operation: "uia.snapshot", code: 0)
        }

        var processNames: [Int: String] = [:]
        func appForPid(_ pid: Int) -> AppRef {
            if let cached = processNames[pid] {
                return AppRef(bundleID: nil, name: cached, pid: Int32(pid))
            }
            let name = processExecutableName(pid: Int32(pid)) ?? "pid-\(pid)"
            processNames[pid] = name
            return AppRef(bundleID: nil, name: name, pid: Int32(pid))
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
            elements = elements.filter { element in
                !(decoded.elements.first(where: { $0.id == element.id.rawValue })?.offscreen ?? false)
            }
        }
        if let roles = query.roles {
            elements = elements.filter { roles.contains($0.role) }
        }
        let truncated = decoded.truncated || elements.count != decoded.elements.count

        let rootPid = decoded.elements.first?.pid ?? Int(rootWindow?.pid ?? 0)
        let app = query.app ?? appForPid(rootPid)
        return AccessibilitySnapshot(
            app: app,
            windowTitle: rootWindow?.title,
            elements: elements,
            capturedAt: Date(),
            truncated: truncated,
            focusedElement: decoded.focusedId.map(ElementID.init(rawValue:))
        )
    }

    public func element(at point: Point) async throws -> ScreenElement? {
        guard point.x.isFinite, point.y.isFinite, abs(point.x) <= 1_000_000_000, abs(point.y) <= 1_000_000_000 else {
            return nil
        }
        guard let text = Self.string(from: versailles_uia_element_from_point(Int32(point.x), Int32(point.y))),
              let data = text.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ElementJSON.self, from: data) else {
            return nil
        }
        return buildElement(decoded, id: ElementID(rawValue: decoded.id), parent: nil, appForPid: { pid in
            AppRef(bundleID: nil, name: processExecutableName(pid: Int32(pid)) ?? "pid-\(pid)", pid: Int32(pid))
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
            AppRef(bundleID: nil, name: processExecutableName(pid: Int32(pid)) ?? "pid-\(pid)", pid: Int32(pid))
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
        guard let text = Self.string(from: versailles_uia_focused_element()),
              let data = text.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(ElementJSON.self, from: data) else {
            return nil
        }
        return buildElement(decoded, id: ElementID(rawValue: decoded.id), parent: nil, appForPid: { pid in
            AppRef(bundleID: nil, name: processExecutableName(pid: Int32(pid)) ?? "pid-\(pid)", pid: Int32(pid))
        })
    }

    /// Frames of secure text fields currently on screen, for screenshot
    /// masking. Best-effort: an unavailable UIA tree yields an empty list.
    public func secureFieldRects(in app: AppRef? = nil) async -> [Rect] {
        guard let snapshot = try? await snapshot(AccessibilityQuery(
            app: app, maxElements: 400, maxDepth: 12, interactiveOnly: false, includeOffscreen: false
        )) else { return [] }
        return snapshot.elements.compactMap { element in
            element.subrole == "secureTextField" ? element.frame : nil
        }
    }

    private func appRef(pid: Int32, fallbackName: String) -> AppRef {
        AppRef(bundleID: nil, name: processExecutableName(pid: pid) ?? (fallbackName.isEmpty ? "pid-\(pid)" : fallbackName), pid: pid)
    }

    private func buildElement(_ element: ElementJSON, id: ElementID, parent: ElementID?, appForPid: (Int) -> AppRef) -> ScreenElement {
        let frame = element.rect.flatMap { rect -> Rect? in
            guard rect.count == 4 else { return nil }
            return Rect(x: rect[0], y: rect[1], width: rect[2], height: rect[3])
        }
        return ScreenElement(
            id: id,
            role: Self.role(forControlTypeName: element.role),
            rawRole: element.role,
            subrole: element.password ? "secureTextField" : nil,
            title: element.name.isEmpty ? nil : element.name,
            label: nil,
            value: element.password ? nil : element.value,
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
    }

    private static func role(forControlTypeName name: String) -> ElementRole {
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
        case "TabItem", "Tab": return .tab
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
        case "ScrollBar": return .scrollArea
        default: return .other
        }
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
    /// pid -> exe name cache; only touched on the hook thread.
    private var appNames: [Int32: String] = [:]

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
        if let name = appNames[pid] {
            return AppRef(bundleID: nil, name: name, pid: pid)
        }
        let name = processExecutableName(pid: pid) ?? "pid-\(pid)"
        appNames[pid] = name
        return AppRef(bundleID: nil, name: name, pid: pid)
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
