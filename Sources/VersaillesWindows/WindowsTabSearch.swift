import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// The titles a browser lists after its own tab-search command. Nothing opens or is pressed.
public struct WindowsOpenTabs: OpenTabsReading, Sendable {
    private let read: @Sendable (AppRef) -> [WindowsMenuCommand.Menu]?

    public init() {
        self.init(read: { WindowsMenuCommand.readClassic($0) })
    }

    init(read: @escaping @Sendable (AppRef) -> [WindowsMenuCommand.Menu]?) {
        self.read = read
    }

    public func openTabs(of app: AppRef, within limit: Duration) async -> [String] {
        guard app.pid > 0 else { return [] }
        let deadline = ContinuousClock.now.advanced(by: limit)
        return await Task.detached(priority: .userInitiated) { [read] in
            Self.titles(in: read(app), isPastDeadline: { ContinuousClock.now >= deadline })
        }.value
    }

    static func titles(in menus: [WindowsMenuCommand.Menu]?, isPastDeadline: () -> Bool) -> [String] {
        let search = Set(TabSearch.titles.map(ScreenIntentResolver.normalizedName))
        for menu in (menus ?? []).reversed() {
            guard !isPastDeadline() else { return [] }
            let items = menu.items
            guard let command = items.firstIndex(where: { item in
                !isPastDeadline() && search.contains(ScreenIntentResolver.normalizedName(item.title))
            }) else { continue }
            return items[(command + 1)...].compactMap { item in
                isPastDeadline() ? nil : item.title.isEmpty ? nil : item.title
            }
        }
        return []
    }
}

/// The few UIA readings a tab search needs: focus, rows beside it, window title and input.
public struct WindowsTabSearchSurface: TabSearchSurface, Sendable {
    private let reader: WindowsAccessibilityReader
    private let input: any InputDriver

    public init(reader: WindowsAccessibilityReader = WindowsAccessibilityReader(), input: any InputDriver = WindowsInputDriver()) {
        self.reader = reader
        self.input = input
    }

    public func isInFront(_ app: AppRef) async -> Bool {
        guard let front = foregroundWindow() else { return false }
        return front.pid == app.pid || front.appRef.bundleID == app.bundleID && app.bundleID != nil
    }

    public func focus(in app: AppRef) async -> TabSearchFocus? {
        guard let element = await reader.focusedElement(), element.app?.pid == app.pid else { return nil }
        return Self.focus(element, inPage: await isInPage(element, in: app))
    }

    private func isInPage(_ element: ScreenElement, in app: AppRef) async -> Bool {
        guard var parent = element.parent else { return false }
        do {
            let snapshot = try await reader.snapshot(AccessibilityQuery(app: app, maxElements: 500, maxDepth: 12,
                                                                         interactiveOnly: false, includeOffscreen: true))
            for _ in 0..<60 {
                guard let current = snapshot.elements.first(where: { $0.id == parent }) else { return false }
                if current.rawRole == "AXWebArea" { return true }
                guard let next = current.parent else { return false }
                parent = next
            }
        } catch {
            return false
        }
        return false
    }

    public func rows(listedWith field: TabSearchFocus, in app: AppRef) async -> [String]? {
        guard let focused = await reader.focusedElement(), focused.id.rawValue == field.id, focused.app?.pid == app.pid else { return nil }
        guard let parent = focused.parent else { return [] }
        do {
            let snapshot = try await reader.snapshot(AccessibilityQuery(app: app, maxElements: 500, maxDepth: 8,
                                                                         interactiveOnly: false, includeOffscreen: true))
            let siblings = snapshot.elements.filter { $0.parent == parent }
            guard let place = siblings.firstIndex(where: { $0.id == focused.id }) else { return nil }
            return siblings[(place + 1)...].compactMap { element in
                guard element.rawRole == "AXStaticText" else { return nil }
                return [element.title, element.label, element.value].compactMap { $0 }.first { !$0.isEmpty }
            }
        } catch {
            return nil
        }
    }

    public func windowTitle(of app: AppRef) async -> String? {
        guard let window = largestVisibleWindow(pid: app.pid) else { return nil }
        return window.title
    }

    public func send(_ primitive: InputPrimitive) async throws {
        try await input.execute(primitive)
    }

    static func focus(_ element: ScreenElement, inPage: Bool = false) -> TabSearchFocus {
        TabSearchFocus(id: element.id.rawValue, rawRole: element.rawRole,
                       names: [element.title, element.placeholder, element.help].compactMap { $0 }.filter { !$0.isEmpty },
                       isInPage: inPage || element.rawRole == "AXWebArea")
    }
}
