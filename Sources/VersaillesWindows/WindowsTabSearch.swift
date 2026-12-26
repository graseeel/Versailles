import CWinUIA
import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import WinSDK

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

/// Opens the tab search of Edge and of Chrome on Windows (`Ctrl+Shift+A`) when no classic menu item answers to `TabSearch.titles`.
/// No other browser gets it: Firefox opens its add-ons with it, and how the others list their tabs was never seen here.
public struct WindowsTabSearchMenu: MenuCommandPressing, Sendable {
    private static let searchTitles = Set(TabSearch.titles.map(ScreenIntentResolver.normalizedName))

    private let menu: any MenuCommandPressing
    private let input: any InputDriver
    private let lastOneLeaves: @Sendable (AppRef) async -> Void

    public init(menu: any MenuCommandPressing = WindowsMenuCommand(), input: any InputDriver = WindowsInputDriver()) {
        self.init(menu: menu, input: input, lastOneLeaves: WindowsTabSearchSurface.panelLeaves)
    }

    init(menu: any MenuCommandPressing, input: any InputDriver, lastOneLeaves: @escaping @Sendable (AppRef) async -> Void) {
        (self.menu, self.input, self.lastOneLeaves) = (menu, input, lastOneLeaves)
    }

    public func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome {
        let classic = await menu.pressMenuItem(titledAnyOf: titles, in: app, timeout: timeout)
        if classic != .notPressed { return classic }
        guard Self.isTabSearchCommand(titles), Self.supportsTabSearchShortcut(app),
              let combo = try? KeyCombo(key: "a", modifiers: [.command, .shift]) else { return .notPressed }
        await lastOneLeaves(app)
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
        ["msedge", "chrome"].contains(executableStem(ofPath: app.bundleID ?? app.name).lowercased())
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
        var help: String?
        var automation_id: String?
    }

    struct Row: Equatable {
        var id: String
        var title: String
    }

    /// What the last reading of the list found, kept from one step of the search to the next.
    private final class Reading: @unchecked Sendable {
        private let lock = NSLock()
        private var open: (field: String, section: String)?
        private var rows: [Row] = []
        private var down = 0
        /// Return was sent to a row and the search has not closed yet.
        private var isChoosing = false
        /// The section of Edge's open tabs that was closed, and that this search opened.
        private var opened: String?
        var openedSection: String? { lock.withLock { opened } }
        func didOpen(_ section: String?) { lock.withLock { opened = section } }
        var mayMoveKeys: Bool { lock.withLock { !isChoosing } }
        func leftTheSearch() { lock.withLock { isChoosing = false } }
        /// The window of the panel the search was last seen in.
        private var panel = 0
        var panelWindow: HWND? { lock.withLock { HWND(bitPattern: panel) } }
        func sawPanel(_ window: HWND) { lock.withLock { panel = Int(bitPattern: window) } }
        func keepOpen(_ section: String, for field: String) { lock.withLock { open = (field, section) } }
        var section: String? { lock.withLock { open?.section } }
        func openSection(for field: String) -> String? { lock.withLock { open?.field == field ? open?.section : nil } }
        func keep(rows found: [Row]) { lock.withLock { rows = found } }
        func goDown() { lock.withLock { down += 1 } }
        func takeChosen() -> Row? {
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
        if let list = Self.list(holding: holders) {
            keepPanel(of: app)
            if !["Edit", "ComboBox"].contains(holders[0].role), reading.mayMoveKeys {
                await returnTheKeys(in: list)
                return nil
            }
        } else {
            reading.leftTheSearch()
        }
        return Self.focus(element, inPage: Self.isInPage(holders: holders))
    }

    /// The page the browser draws its own search in.
    private static func list(holding holders: [Holder]) -> Holder? {
        holders.dropFirst().first(where: \.web).flatMap { page in
            ["edge://tab-search", "chrome://tab-search"].contains { page.value?.hasPrefix($0) == true } ? page : nil
        }
    }

    private static func elements(of list: Holder) -> [Holder] {
        decodeHolders(versailles_uia_snapshot_of_element(list.id, 200, 16))
    }

    @discardableResult
    private func returnTheKeys(in list: Holder) async -> Bool {
        let fields = Self.elements(of: list).filter { ["Edit", "ComboBox"].contains($0.role) }
        guard fields.count == 1 else { return false }
        return await takesTheKeys(fields[0].id)
    }

    /// The search in front of `app`, when it has the keys.
    private func openList(in app: AppRef) async -> Holder? {
        guard let element = await reader.focusedElement(), element.app?.pid == app.pid else { return nil }
        let list = Self.list(holding: Self.decodeHolders(versailles_uia_holders(element.id.rawValue)))
        if list != nil { keepPanel(of: app) }
        return list
    }

    private func keepPanel(of app: AppRef) {
        if let front = foregroundWindow(), front.pid == app.pid, Self.isPanel(front) { reading.sawPanel(front.handle) }
    }

    func listed(in app: AppRef) async -> [Holder] { await openList(in: app).map(Self.elements) ?? [] }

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
        guard let list = Self.list(holding: holders) else { return [] }
        var elements = Self.elements(of: list)
        if list.value?.hasPrefix("edge:") == true, let header = Self.openSection(beside: field.id, in: elements) {
            reading.keepOpen(header.name, for: field.id)
            // Edge keeps the section closed until someone opens it, and opening it takes the keys from the field.
            if !Self.isListed(header.name, in: elements), versailles_uia_perform(header.id, "AXExpand") == 0 {
                reading.didOpen(header.name)
                for _ in 0..<20 where !Self.isListed(header.name, in: elements) {
                    try? await Task.sleep(for: .milliseconds(20))
                    elements = Self.elements(of: list)
                }
                guard await takesTheKeys(field.id) else { return nil }
            }
        }
        let rows = Self.rows(in: elements, of: list, section: reading.openSection(for: field.id))
        reading.keep(rows: rows)
        return rows.map(\.title)
    }

    /// Edge keeps the section open for the next time, and a person who had it closed did not ask for that. Return closes the search at
    /// once, so after a change of tab it is opened again for this. Its elements answer after it closes and take the keys from the page:
    /// nothing is touched while it is not seen open.
    public func putBack(in app: AppRef) async {
        guard let section = reading.openedSection else { return }
        if !reading.mayMoveKeys { _ = await Self.settles { await openList(in: app) == nil } }
        var list = await openList(in: app)
        let isReopened = list == nil
        if isReopened {
            await leaves(app)
            guard await isInFront(app), let open = try? KeyCombo(key: "a", modifiers: [.command, .shift]),
                  (try? await input.execute(.press(open))) != nil else { return }
            _ = await Self.settles {
                list = await openList(in: app)
                return list != nil
            }
        }
        guard let list, list.value?.hasPrefix("edge:") == true else { return }
        reading.leftTheSearch()
        if await closes(section, in: list) { reading.didOpen(nil) }
        await returnTheKeys(in: list)
        guard isReopened, let escape = try? KeyCombo(key: "escape", modifiers: []) else { return }
        for _ in 0..<2 {
            guard await isInFront(app), await openList(in: app) != nil else { return }
            try? await input.execute(.press(escape))
            if await Self.settles({ await openList(in: app) == nil }) { return }
        }
    }

    /// After Return the panel is no longer in front at once, but Chromium opens no other while it still fades.
    public func leaves(_ app: AppRef) async {
        await Self.panelLeaves(app)
        _ = await Self.settles { reading.panelWindow.map { !IsWindowVisible($0) } ?? true }
    }

    /// With the animations of Windows on, the panel stays in front while it fades, a fifth of a second or more, and the keys sent
    /// meanwhile are lost.
    static func panelLeaves(_ app: AppRef) async {
        _ = await settles { foregroundWindow().map { $0.pid != app.pid || !isPanel($0) } ?? true }
    }

    /// It is a window of its own, that belongs to the one of the browser.
    private static func isPanel(_ window: WindowInfo) -> Bool { GetWindow(window.handle, UINT(GW_OWNER)) != nil }

    private func closes(_ section: String, in list: Holder) async -> Bool {
        // A name that no open tab answers to leaves the section out of the list: it comes back with the field empty.
        guard await returnTheKeys(in: list), let all = try? KeyCombo(key: "a", modifiers: [.command]), let delete = try? KeyCombo(key: "delete", modifiers: []),
              (try? await input.execute(.press(all))) != nil, (try? await input.execute(.press(delete))) != nil else { return false }
        var elements: [Holder] = [], header: Holder?
        _ = await Self.settles {
            elements = Self.elements(of: list)
            header = elements.first { $0.role == "Button" && $0.name == section }
            return header != nil
        }
        guard let header else { return false }
        if !Self.isListed(section, in: elements) { return true }
        guard versailles_uia_perform(header.id, "AXCollapse") == 0 else { return false }
        return await Self.settles { !Self.isListed(section, in: Self.elements(of: list)) }
    }

    private static func settles(_ isDone: () async -> Bool) async -> Bool {
        for _ in 0..<40 {
            if await isDone() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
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

    static func rows(of section: String, in elements: [Holder]) -> [Row] {
        guard let place = elements.firstIndex(where: { $0.role == "List" && $0.name == section }) else { return [] }
        let depth = elements[place].depth ?? 0
        return elements[(place + 1)...].prefix { ($0.depth ?? 0) > depth }.filter { $0.role == "ListItem" }
            .map { Row(id: $0.id, title: title(ofRow: $0.name)) }
    }

    /// Chrome lists the tabs that were closed among the others, and only an open one has a button to close it. The row's name runs the
    /// title into the address; the button's is what it does, which is its help, and the title.
    static func chromeRows(in elements: [Holder]) -> [Row] {
        elements.indices.compactMap { place in
            let row = elements[place], depth = row.depth ?? 0
            guard row.role == "ListItem",
                  let close = elements[(place + 1)...].prefix(while: { ($0.depth ?? 0) > depth }).first(where: { $0.automation_id == "closeButton" }),
                  let action = close.help, !action.isEmpty, close.name.hasPrefix(action + " ") else { return nil }
            let title = String(close.name.dropFirst(action.count + 1))
            return title.isEmpty || !row.name.hasPrefix(title) ? nil : Row(id: row.id, title: title)
        }
    }

    private static func rows(in elements: [Holder], of list: Holder, section: String?) -> [Row] {
        if list.value?.hasPrefix("chrome:") == true { return chromeRows(in: elements) }
        return section.map { rows(of: $0, in: elements) } ?? []
    }

    /// A row says "title, address, how long ago".
    static func title(ofRow name: String) -> String {
        let parts = name.components(separatedBy: ", ")
        return parts.count > 2 ? parts.dropLast(2).joined(separator: ", ") : name
    }

    public func windowTitle(of app: AppRef) async -> String? {
        largestVisibleWindow(pid: app.pid).map { Self.title(ofWindow: $0.title, in: app.name) }
    }

    /// "Receitas and 3 more pages - Profile 1 - Microsoft Edge" is "Receitas - msedge": the page's title and the name this system gives
    /// the program, which is what tells where the title ends.
    static func title(ofWindow title: String, in app: String) -> String {
        title.replacing(#/(?: (?:and \d+ more pages?|e mais \d+ páginas?)(?: - .*)?)? [-–—] Microsoft\u{200B}? Edge$/#, with: " - \(app)")
            .replacing(#/ - Google Chrome$/#, with: " - \(app)")
    }

    /// Return in Edge's field chooses nothing: the row takes the keys first, and the arrows would go through what is not a tab.
    public func send(_ primitive: InputPrimitive) async throws {
        switch primitive {
        case let .press(combo) where combo.key == "down" && combo.modifiers.isEmpty:
            reading.goDown()
        case let .press(combo) where combo.key == "return" && combo.modifiers.isEmpty:
            guard let chosen = reading.takeChosen(), await takesTheKeys(rowOf: chosen) else {
                reading.leftTheSearch()
                throw VersaillesError.providerUnavailable("The row of the tab did not take the keys")
            }
            try await input.execute(primitive)
        default:
            reading.startAgain()
            try await input.execute(primitive)
        }
    }

    /// The browser draws its list again while the name is typed: the row that was read may be gone, or be another tab's by now.
    private func takesTheKeys(rowOf chosen: Row) async -> Bool {
        for _ in 0..<3 {
            guard let focused = await reader.focusedElement(),
                  let list = Self.list(holding: Self.decodeHolders(versailles_uia_holders(focused.id.rawValue))) else { return false }
            func rows() -> [Row] { Self.rows(in: Self.elements(of: list), of: list, section: reading.section) }
            if let row = Self.row(for: chosen, in: rows()), await takesTheKeys(row.id), rows().contains(row) { return true }
            try? await Task.sleep(for: .milliseconds(40))
        }
        return false
    }

    static func row(for chosen: Row, in rows: [Row]) -> Row? {
        if rows.contains(chosen) { return chosen }
        let same = rows.filter { $0.title == chosen.title }
        return same.count == 1 ? same[0] : nil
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
