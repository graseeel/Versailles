import CWinUIA
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// The titles of the tabs open in a browser window: read from its UI Automation tab strip without opening anything,
/// falling back to a classic menu when the app exposes tabs there.
public struct WindowsOpenTabs: OpenTabsReading, Sendable {
    private let readClassic: @Sendable (AppRef) -> [WindowsMenuCommand.Menu]?
    private let readScreen: @Sendable (AppRef) async -> AccessibilitySnapshot?

    public init(reader: WindowsAccessibilityReader = WindowsAccessibilityReader()) {
        self.init(
            read: { WindowsMenuCommand.readClassic($0) },
            readScreen: { app in
                var query = AccessibilityQuery(app: app, maxElements: 400, maxDepth: 14,
                                               interactiveOnly: false, includeOffscreen: true)
                query.controlsOnly = true
                query.record = .nothing
                return try? await reader.snapshot(query)
            })
    }

    init(read: @escaping @Sendable (AppRef) -> [WindowsMenuCommand.Menu]?,
         readScreen: @escaping @Sendable (AppRef) async -> AccessibilitySnapshot? = { _ in nil }) {
        self.readClassic = read
        self.readScreen = readScreen
    }

    public func openTabs(of app: AppRef, within limit: Duration) async -> [String] {
        guard app.pid > 0, limit > .zero else { return [] }
        let deadline = ContinuousClock.now.advanced(by: limit)
        let (answers, answered) = AsyncStream<[String]>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let reading = Task.detached(priority: .userInitiated) { [readScreen, readClassic] in
            if let snapshot = await readScreen(app), ContinuousClock.now < deadline {
                let shown = Self.titles(in: snapshot)
                if !shown.isEmpty {
                    answered.yield(shown)
                    answered.finish()
                    return
                }
            }
            let titles = Self.titles(in: readClassic(app), isPastDeadline: { ContinuousClock.now >= deadline })
            answered.yield(titles)
            answered.finish()
        }
        let waiting = Task {
            try? await ContinuousClock().sleep(for: limit)
            answered.finish()
        }
        defer {
            waiting.cancel()
            reading.cancel()
        }
        for await result in answers { return result }
        return []
    }

    /// Titles of the window's own tabs in an accessibility snapshot, never those of a tab strip inside a web page.
    static func titles(in snapshot: AccessibilitySnapshot) -> [String] {
        TabStrip.strips(in: snapshot).filter { !$0.isInPage }.flatMap(\.tabs).compactMap { tab in
            [tab.title, tab.label, tab.help].compactMap { $0 }.first { !$0.isEmpty }
        }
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

/// Opens Edge's tab search on Windows (`Ctrl+Shift+A`) when no classic menu item answers to `TabSearch.titles`.
/// No other browser gets it: Firefox opens its add-ons with it, and how the others list their tabs was never seen here.
public struct WindowsTabSearchMenu: MenuCommandPressing, Sendable {
    private static let searchTitles = Set(TabSearch.titles.map(ScreenIntentResolver.normalizedName))

    private let menu: any MenuCommandPressing
    private let input: any InputDriver

    public init(menu: any MenuCommandPressing = WindowsMenuCommand(), input: any InputDriver = WindowsInputDriver()) {
        self.menu = menu
        self.input = input
    }

    public func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome {
        let classic = await menu.pressMenuItem(titledAnyOf: titles, in: app, timeout: timeout)
        if classic != .notPressed { return classic }
        guard Self.isTabSearchCommand(titles), Self.supportsTabSearchShortcut(app),
              let combo = try? KeyCombo(key: "a", modifiers: [.command, .shift]) else { return .notPressed }
        do {
            try await input.execute(.press(combo))
            return .pressed
        } catch {
            return .notPressed
        }
    }

    public func pressMenuItem(
        titledAnyOf titles: [String], inSubmenuTitledAnyOf submenus: [String], in app: AppRef, timeout: Duration
    ) async -> MenuCommandOutcome {
        await menu.pressMenuItem(titledAnyOf: titles, inSubmenuTitledAnyOf: submenus, in: app, timeout: timeout)
    }

    public func offersMenuItem(beginningWithAnyOf beginnings: [String], in app: AppRef, timeout: Duration) async -> Bool {
        await menu.offersMenuItem(beginningWithAnyOf: beginnings, in: app, timeout: timeout)
    }

    static func isTabSearchCommand(_ titles: [String]) -> Bool {
        titles.contains { searchTitles.contains(ScreenIntentResolver.normalizedName($0)) }
    }

    static func supportsTabSearchShortcut(_ app: AppRef) -> Bool {
        executableStem(ofPath: app.bundleID ?? app.name).lowercased() == "msedge"
    }
}

/// The few UIA readings a tab search needs: focus, rows beside it, window title and input.
public struct WindowsTabSearchSurface: TabSearchSurface, Sendable {
    struct Holder: Decodable, Sendable {
        var id: String
        var name: String
        var role: String
        var label: String?
        var value: String?
        var web: Bool
        var depth: Int?
    }

    /// What the last reading of the list found, kept from one step of the search to the next.
    private final class Reading: @unchecked Sendable {
        private let lock = NSLock()
        private var open: (field: String, section: String)?
        private var rows: [String] = []
        private var down = 0
        /// Return was sent to a row and the search has not closed yet.
        private var isChoosing = false
        var mayMoveKeys: Bool { lock.withLock { !isChoosing } }
        func leftTheSearch() { lock.withLock { isChoosing = false } }
        func keepOpen(_ section: String, for field: String) { lock.withLock { open = (field, section) } }
        func openSection(for field: String) -> String? { lock.withLock { open?.field == field ? open?.section : nil } }
        func keep(rows found: [String]) { lock.withLock { rows = found } }
        func goDown() { lock.withLock { down += 1 } }
        func takeChosen() -> String? {
            lock.withLock {
                defer { (down, isChoosing) = (0, true) }
                return rows.indices.contains(down) ? rows[down] : nil
            }
        }
        func startAgain() { lock.withLock { down = 0 } }
    }

    private struct HolderList: Decodable {
        var elements: [Holder]
    }

    private static let pageSchemes: Set<String> = ["http", "https", "file", "data", "blob", "about"]

    private let reader: WindowsAccessibilityReader
    private let input: any InputDriver
    private let reading = Reading()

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
        let holders = Self.decodeHolders(versailles_uia_holders(element.id.rawValue))
        // Opened again, Edge's search has the keys where they were left, in a row and not in the field.
        if let list = holders.dropFirst().first(where: \.web), list.value?.hasPrefix("edge://tab-search") == true {
            if holders[0].role != "Edit", reading.mayMoveKeys {
                let fields = Self.decodeHolders(versailles_uia_snapshot_of_element(list.id, 200, 14)).filter { $0.role == "Edit" }
                if fields.count == 1 { _ = versailles_uia_perform(fields[0].id, "AXFocus") }
                return nil
            }
        } else {
            reading.leftTheSearch()
        }
        return Self.focus(element, inPage: Self.isInPage(holders: holders))
    }

    /// Whether an ancestor web area holds a real page. Chromium draws its own tab search inside a web area at an
    /// internal address (`edge://`, `chrome://`), which is part of the browser's interface; a web area with no address
    /// counts as a page.
    static func isInPage(holders: [Holder]) -> Bool {
        for holder in holders.dropFirst() where holder.web {
            let scheme = holder.value.flatMap(URL.init(string:))?.scheme?.lowercased()
            return scheme.map(pageSchemes.contains) ?? true
        }
        return false
    }

    public func rows(listedWith field: TabSearchFocus, in app: AppRef) async -> [String]? {
        guard let focused = await reader.focusedElement(), focused.id.rawValue == field.id, focused.app?.pid == app.pid else { return nil }
        let holders = Self.decodeHolders(versailles_uia_holders(focused.id.rawValue))
        guard let list = holders.dropFirst().first(where: \.web), !Self.isInPage(holders: holders) else { return [] }
        func shown() -> [Holder] { Self.decodeHolders(versailles_uia_snapshot_of_element(list.id, 200, 14)) }
        var elements = shown()
        if let header = Self.openSection(beside: field.id, in: elements) {
            reading.keepOpen(header.name, for: field.id)
            // Edge keeps the section closed until someone opens it, and opening it takes the keys from the field.
            if !Self.isListed(header.name, in: elements), versailles_uia_perform(header.id, "AXExpand") == 0 {
                for _ in 0..<20 where !Self.isListed(header.name, in: elements) {
                    try? await Task.sleep(for: .milliseconds(20))
                    elements = shown()
                }
                guard await takesTheKeys(field.id) else { return nil }
            }
        }
        guard let name = reading.openSection(for: field.id) else { return [] }
        let rows = Self.rows(of: name, in: elements)
        reading.keep(rows: rows.map(\.id))
        return rows.map { Self.title(ofRow: $0.name) }
    }

    private func takesTheKeys(_ element: String) async -> Bool {
        guard versailles_uia_perform(element, "AXFocus") == 0 else { return false }
        for _ in 0..<20 {
            if await reader.focusedElement()?.id.rawValue == element { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    private static func isListed(_ section: String, in elements: [Holder]) -> Bool {
        elements.contains { $0.role == "List" && $0.name == section }
    }

    /// The tabs closed a while ago are listed as well, in a section of the same shape, and choosing one opens its page again. With
    /// nothing typed yet, the first section is the one of the open tabs, whatever the language calls it.
    static func openSection(beside field: String, in elements: [Holder]) -> Holder? {
        guard let place = elements.firstIndex(where: { $0.id == field }),
              (elements[place].value ?? "").trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{FFFC}"))).isEmpty
        else { return nil }
        return elements[(place + 1)...].first { $0.role == "Button" && !$0.name.isEmpty }
    }

    static func rows(of section: String, in elements: [Holder]) -> [Holder] {
        guard let place = elements.firstIndex(where: { $0.role == "List" && $0.name == section }) else { return [] }
        let depth = elements[place].depth ?? 0
        return elements[(place + 1)...].prefix { ($0.depth ?? 0) > depth }.filter { $0.role == "ListItem" }
    }

    /// A row says "title, address, how long ago".
    static func title(ofRow name: String) -> String {
        let parts = name.components(separatedBy: ", ")
        return parts.count > 2 ? parts.dropLast(2).joined(separator: ", ") : name
    }

    public func windowTitle(of app: AppRef) async -> String? {
        largestVisibleWindow(pid: app.pid).map { Self.withoutTheCount($0.title) }
    }

    /// "Receitas and 3 more pages - Profile 1 - Microsoft Edge": the title of the page is what comes before the count.
    static func withoutTheCount(_ title: String) -> String {
        title.replacing(#/ (?:and \d+ more pages?|e mais \d+ páginas?)(?: - .*)?(?= [-–—] [^-–—]*$)/#, with: "")
    }

    /// Return in Edge's field chooses nothing: the row takes the keys first, and the arrows would go through what is not a tab.
    public func send(_ primitive: InputPrimitive) async throws {
        switch primitive {
        case let .press(combo) where combo.key == "down" && combo.modifiers.isEmpty:
            reading.goDown()
        case let .press(combo) where combo.key == "return" && combo.modifiers.isEmpty:
            guard let row = reading.takeChosen(), await takesTheKeys(row) else {
                reading.leftTheSearch()
                throw VersaillesError.providerUnavailable("The row of the tab did not take the keys")
            }
            try await input.execute(primitive)
        default:
            reading.startAgain()
            try await input.execute(primitive)
        }
    }

    static func focus(_ element: ScreenElement, inPage: Bool = false) -> TabSearchFocus {
        TabSearchFocus(id: element.id.rawValue, rawRole: element.rawRole,
                       names: [element.title, element.placeholder, element.help].compactMap { $0 }.filter { !$0.isEmpty },
                       isInPage: inPage || element.rawRole == "AXWebArea")
    }

    private static func decodeHolders(_ pointer: UnsafeMutablePointer<CChar>?) -> [Holder] {
        guard let pointer else { return [] }
        defer { versailles_uia_free(pointer) }
        let text = String(cString: pointer)
        return (try? JSONDecoder().decode(HolderList.self, from: Data(text.utf8)))?.elements ?? []
    }
}
