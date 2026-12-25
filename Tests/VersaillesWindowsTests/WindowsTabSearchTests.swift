import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesWindows

@Suite("Windows tab search pieces")
struct WindowsTabSearchTests {
    private let app = AppRef(bundleID: "test.browser", name: "Browser", pid: 42)

    private func item(_ title: String) -> WindowsMenuCommand.Item {
        WindowsMenuCommand.Item(title: title, enabled: true, command: 1, accelerator: nil, items: [])
    }

    @Test func openTabsFollowsTheSearchCommandInAnyLanguage() async {
        for command in TabSearch.titles {
            let menus = [WindowsMenuCommand.Menu(title: "Guia", items: [item("Duplicar"), item(command + "…"), item(""), item("Receitas"), item("Clube")])]
            let tabs = WindowsOpenTabs(read: { _ in menus })
            let titles = await tabs.openTabs(of: app, within: .seconds(1))
            #expect(titles == ["Receitas", "Clube"], "\(command)")
        }
    }

    @Test func openTabsDoesNothingWithoutTheCommandOrTime() async {
        let menus = [WindowsMenuCommand.Menu(title: "Guia", items: [item("Buscar na página"), item("Receitas")])]
        let tabs = WindowsOpenTabs(read: { _ in menus })
        #expect(await tabs.openTabs(of: app, within: .seconds(1)).isEmpty)
        #expect(await tabs.openTabs(of: app, within: .zero).isEmpty)
    }

    @Test func focusCarriesTheAXNamesAndPageMark() {
        let element = ScreenElement(id: ElementID(rawValue: "field"), role: .textField, rawRole: "AXTextField",
                                    title: "Pesquisar guias", placeholder: "Buscar", help: nil)
        let focus = WindowsTabSearchSurface.focus(element, inPage: true)
        #expect(focus.id == "field")
        #expect(focus.rawRole == "AXTextField")
        #expect(focus.names == ["Pesquisar guias", "Buscar"])
        #expect(focus.isInPage)
        #expect(focus.names.contains { $0.localizedCaseInsensitiveContains("Pesquisar") })
    }

    @Test func openTabsReadsBrowserTabStripExcludingInPageTabs() async {
        let elements = [
            ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", depth: 0),
            ScreenElement(id: ElementID(rawValue: "strip"), role: .group, rawRole: "AXTabGroup", depth: 1),
            ScreenElement(id: ElementID(rawValue: "t1"), role: .tab, rawRole: "AXRadioButton", subrole: "AXTabButton", title: "Receitas", depth: 2),
            ScreenElement(id: ElementID(rawValue: "t2"), role: .tab, rawRole: "AXRadioButton", subrole: "AXTabButton", label: "Clube", depth: 2),
            ScreenElement(id: ElementID(rawValue: "web"), role: .other, rawRole: "AXWebArea", depth: 1),
            ScreenElement(id: ElementID(rawValue: "pt"), role: .tab, rawRole: "AXRadioButton", subrole: "AXTabButton", title: "Aba da página", depth: 2),
        ]
        let snapshot = AccessibilitySnapshot(app: app, elements: elements, capturedAt: .now)
        let tabs = WindowsOpenTabs(read: { _ in nil }, readScreen: { _ in snapshot })
        #expect(await tabs.openTabs(of: app, within: .seconds(1)) == ["Receitas", "Clube"])
    }

    @Test func theShortcutGoesOnlyToEdge() async {
        let input = RecordingInput()
        let empty = WindowsMenuCommand(read: { _ in nil }, press: { _, _ in .refused })
        let menu = WindowsTabSearchMenu(menu: empty, input: input)
        let edge = AppRef(bundleID: #"c:\program files (x86)\microsoft\edge\application\msedge.exe"#, name: "Microsoft Edge", pid: 10)
        let chrome = AppRef(bundleID: #"c:\program files\google\chrome\application\chrome.exe"#, name: "Google Chrome", pid: 11)
        let firefox = AppRef(bundleID: #"c:\program files\mozilla firefox\firefox.exe"#, name: "Firefox", pid: 12)
        let notepad = AppRef(bundleID: #"c:\windows\system32\notepad.exe"#, name: "Notepad", pid: 13)

        #expect(await menu.pressMenuItem(titledAnyOf: TabSearch.titles, in: edge, timeout: .milliseconds(100)) == .pressed)
        #expect(await menu.pressMenuItem(titledAnyOf: TabSearch.titles, in: chrome, timeout: .milliseconds(100)) == .notPressed)
        #expect(await menu.pressMenuItem(titledAnyOf: TabSearch.titles, in: firefox, timeout: .milliseconds(100)) == .notPressed)
        #expect(await menu.pressMenuItem(titledAnyOf: TabSearch.titles, in: notepad, timeout: .milliseconds(100)) == .notPressed)
        #expect(await menu.pressMenuItem(titledAnyOf: ["Enter Full Screen"], in: edge, timeout: .milliseconds(100)) == .notPressed)
        #expect(input.pressed.count == 1)
        #expect(input.pressed.allSatisfy { $0.key == "a" && $0.modifiers == [.command, .shift] })
    }

    @Test func isInPageDistinguishesRealPagesFromChromiumInternalSearch() {
        let field = WindowsTabSearchSurface.Holder(id: "f", name: "Search tabs", role: "Edit", label: nil, value: nil, web: false)
        let realPage = WindowsTabSearchSurface.Holder(id: "w1", name: "Example", role: "Document", label: nil, value: "https://example.com/", web: true)
        let noURLPage = WindowsTabSearchSurface.Holder(id: "w2", name: "", role: "Document", label: nil, value: nil, web: true)
        let edgeSearch = WindowsTabSearchSurface.Holder(id: "w3", name: "Tab Search", role: "Document", label: nil, value: "edge://tab-search.top-chrome/", web: true)
        let chromeSearch = WindowsTabSearchSurface.Holder(id: "w4", name: "Tab Search", role: "Document", label: nil, value: "chrome://tab-search.top-chrome/", web: true)
        #expect(WindowsTabSearchSurface.isInPage(holders: [field, realPage]))
        #expect(WindowsTabSearchSurface.isInPage(holders: [field, noURLPage]))
        #expect(!WindowsTabSearchSurface.isInPage(holders: [field, edgeSearch]))
        #expect(!WindowsTabSearchSurface.isInPage(holders: [field, chromeSearch]))
    }

    /// As Edge lists them, down to the shortcut written beside the field.
    private func list(typed: String, open: [String], closed: [String]) -> [WindowsTabSearchSurface.Holder] {
        func one(_ role: String, _ name: String, _ depth: Int, value: String? = nil, id: String = "") -> WindowsTabSearchSurface.Holder {
            WindowsTabSearchSurface.Holder(id: id, name: name, role: role, label: nil, value: value, web: role == "Document", depth: depth)
        }
        func section(_ name: String, _ rows: [String]) -> [WindowsTabSearchSurface.Holder] {
            [one("Group", "", 1), one("Text", name, 2), one("Button", name, 3), one("Group", name, 2), one("List", name, 3)]
                + rows.map { one("ListItem", $0, 4) }
        }
        return [one("Document", "TabSearch", 0), one("Edit", "", 1, value: typed, id: "f"),
                typed == "\u{FFFC}" ? one("Text", "Ctrl+Shift+A", 1) : one("Button", "Limpar pesquisa", 1)]
            + (open.isEmpty ? [] : section("Guias abertas", open)) + (closed.isEmpty ? [] : section("Fechadas recentemente", closed))
    }

    @Test func onlyTheTabsThatAreOpenAreRows() {
        let open = ["Receitas da Ana, exemplo.com, 5 s atrás", "Bolo, torta e pão, exemplo.com, 1 h atrás"], closed = ["Clube do Livro, exemplo.com, 7 h atrás"]
        let before = list(typed: "\u{FFFC}", open: open, closed: closed)
        #expect(WindowsTabSearchSurface.openSection(beside: "f", in: before)?.name == "Guias abertas")
        #expect(WindowsTabSearchSurface.rows(of: "Guias abertas", in: before).map { WindowsTabSearchSurface.title(ofRow: $0.name) } == ["Receitas da Ana", "Bolo, torta e pão"])
        let typed = list(typed: "clube", open: [], closed: closed)
        #expect(WindowsTabSearchSurface.openSection(beside: "f", in: typed) == nil, "what is listed after typing says nothing about the first section")
        #expect(WindowsTabSearchSurface.rows(of: "Guias abertas", in: typed).isEmpty)
    }

    @Test(arguments: [
        ("Receitas and 3 more pages - Profile 1 - Microsoft\u{200B} Edge", "Receitas - Microsoft\u{200B} Edge"),
        ("Receitas e mais 1 página - Microsoft Edge", "Receitas - Microsoft Edge"),
        ("Sal - e - Pimenta e mais 12 páginas - Pessoal — Microsoft Edge", "Sal - e - Pimenta — Microsoft Edge"),
        ("Receitas - Microsoft Edge", "Receitas - Microsoft Edge"),
    ])
    func theCountOfPagesIsNotTheTitle(window: String, title: String) {
        #expect(WindowsTabSearchSurface.withoutTheCount(window) == title)
    }
}

private final class RecordingInput: InputDriver, @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [KeyCombo] = []
    var pressed: [KeyCombo] { lock.withLock { keys } }
    var userActivity: AsyncStream<UserInputEvent> { AsyncStream { $0.finish() } }
    func execute(_ primitive: InputPrimitive) async throws {
        if case let .press(combo) = primitive { lock.withLock { keys.append(combo) } }
    }
}
