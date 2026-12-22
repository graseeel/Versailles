import ApplicationServices
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// The few reads of a tab search (`TabSearch`): the focused element, the titles beside it and the window's title.
/// Never a walk of the tree. Each call waits a short, bounded time for the app; keys are the agent's own, tagged so
/// they are never taken for the person's.
public struct AXTabSearchSurface: TabSearchSurface {
    private static let queue = DispatchQueue(label: "dev.versailles.ax.tab-search", qos: .userInitiated)
    /// How long one accessibility call may wait for the app, in seconds.
    private static let callTimeout: Float = 0.1
    private let input: any InputDriver

    public init(input: any InputDriver = CGEventInputDriver()) {
        self.input = input
    }

    public func isInFront(_ app: AppRef) async -> Bool {
        // Asked of the app itself: the workspace answers on the main thread, which may be busy drawing.
        await read { Self.value(Self.application(app.pid), "AXFrontmost") as? Bool } == true
    }

    public func focus(in app: AppRef) async -> TabSearchFocus? {
        await read {
            guard let element = Self.focusedElement(of: app) else { return nil }
            return Self.describe(element, pid: app.pid)
        }
    }

    public func rows(listedWith field: TabSearchFocus, in app: AppRef) async -> [String]? {
        await read {
            guard let element = Self.focusedElement(of: app), Self.identifier(element, pid: app.pid) == field.id,
                  let group = Self.element(element, "AXParent") else { return nil }
            let siblings = Self.children(of: group)
            guard let place = siblings.firstIndex(where: { CFEqual($0, element) }) else { return nil }
            return siblings[(place + 1)...].compactMap { row in
                guard Self.string(row, "AXRole") == "AXStaticText" else { return nil }
                return Self.string(row, "AXTitle").flatMap { $0.isEmpty ? nil : $0 }
            }
        }
    }

    public func windowTitle(of app: AppRef) async -> String? {
        await read {
            let application = Self.application(app.pid)
            let window = Self.element(application, "AXFocusedWindow") ?? Self.element(application, "AXMainWindow")
            return window.flatMap { Self.string($0, "AXTitle") }
        }
    }

    public func send(_ primitive: InputPrimitive) async throws {
        try await input.execute(primitive)
    }

    private func read<Value: Sendable>(_ body: @escaping @Sendable () -> Value?) async -> Value? {
        guard AXIsProcessTrusted() else { return nil }
        return await withCheckedContinuation { continuation in
            Self.queue.async { continuation.resume(returning: body()) }
        }
    }

    private static func application(_ pid: pid_t) -> AXUIElement {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, callTimeout)
        return application
    }

    private static func focusedElement(of app: AppRef) -> AXUIElement? {
        guard app.pid > 0 else { return nil }
        return element(application(app.pid), "AXFocusedUIElement")
    }

    private static func describe(_ element: AXUIElement, pid: pid_t) -> TabSearchFocus {
        TabSearchFocus(id: identifier(element, pid: pid), rawRole: string(element, "AXRole") ?? "",
                       names: ["AXTitle", "AXPlaceholderValue", "AXDescription"].compactMap { string(element, $0) }
                           .filter { !$0.isEmpty },
                       isInPage: isInPage(element))
    }

    /// Whether a web area around `element` shows a page. A Chromium browser draws its own tab search as a web area
    /// too, at an internal address; a web area with no address is taken for a page.
    private static func isInPage(_ element: AXUIElement) -> Bool {
        var current = Self.element(element, "AXParent")
        for _ in 0..<60 {
            guard let found = current else { return false }
            if string(found, "AXRole") == "AXWebArea" {
                let address = (value(found, "AXURL") as? URL)?.scheme?.lowercased()
                return address.map { ["http", "https", "file", "data", "blob", "about"].contains($0) } ?? true
            }
            current = Self.element(found, "AXParent")
        }
        return false
    }

    private static func identifier(_ element: AXUIElement, pid: pid_t) -> String {
        "\(pid):\(CFHash(element))"
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(element, callTimeout)
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let found = value(element, attribute), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(found, to: AXUIElement.self)
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        (value(element, "AXChildren") as? [AnyObject] ?? []).compactMap { child in
            CFGetTypeID(child) == AXUIElementGetTypeID() ? unsafeDowncast(child, to: AXUIElement.self) : nil
        }
    }
}
