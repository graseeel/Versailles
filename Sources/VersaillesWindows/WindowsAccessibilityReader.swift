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
/// recognizes. `changes(for:)` stays silent: UIA event sinks need a pumped
/// COM message loop, deferred until the Runtime loop needs live events.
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

        enum CodingKeys: String, CodingKey {
            case id, name, role, rect, enabled, focusable, focused, offscreen, password, value, depth, parent, pid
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

    /// Every pid whose windows count as the agent's own UI: this process,
    /// the console host that owns our terminal window (Windows
    /// Terminal/conhost — typing the agent's commands there would feed the
    /// shell running it), and the parent shell.
    public let ownProcessIDs: Set<Int32> = {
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
    }()

    public init() {}

    /// True when the foreground window belongs to this process, its console
    /// host, or its parent shell — input there would go to the agent itself.
    public func isOwnForegroundWindow() -> Bool {
        guard let window = foregroundWindow() else { return false }
        return isOwnWindow(pid: window.pid)
    }

    /// Console hosts are own UI by executable name as well as pid: the
    /// console window handle and the terminal's top-level window can belong
    /// to different processes (OpenConsole vs WindowsTerminal).
    private func isOwnWindow(pid: Int32) -> Bool {
        if ownProcessIDs.contains(pid) { return true }
        guard let name = processExecutableName(pid: pid) else { return false }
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
        guard let hit = try await element(at: point),
              ElementIdentity.mismatch(approved: live, live: hit) == nil else {
            throw ApprovedElementError.covered(approved.id)
        }
        return live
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

    public func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> {
        // UIA event sinks (add_AutomationEventHandler) need a pumped COM
        // apartment; until then the stream stays open and silent.
        AsyncStream { _ in }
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
            help: nil,
            frame: frame,
            isEnabled: element.enabled,
            isFocused: element.focused,
            isSelected: false,
            actions: element.focusable ? ["AXFocus"] : [],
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
