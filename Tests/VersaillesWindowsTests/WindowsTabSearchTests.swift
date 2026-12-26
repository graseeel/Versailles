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

    @Test func theShortcutGoesOnlyToEdgeAndChrome() async {
        let input = RecordingInput()
        let empty = WindowsMenuCommand(read: { _ in nil }, press: { _, _ in .refused })
        let menu = WindowsTabSearchMenu(menu: empty, input: input)
        let edge = AppRef(bundleID: #"c:\program files (x86)\microsoft\edge\application\msedge.exe"#, name: "Microsoft Edge", pid: 10)
        let chrome = AppRef(bundleID: #"c:\program files\google\chrome\application\chrome.exe"#, name: "Google Chrome", pid: 11)
        let firefox = AppRef(bundleID: #"c:\program files\mozilla firefox\firefox.exe"#, name: "Firefox", pid: 12)
        let notepad = AppRef(bundleID: #"c:\windows\system32\notepad.exe"#, name: "Notepad", pid: 13)

        #expect(await menu.pressMenuItem(titledAnyOf: TabSearch.titles, in: edge, timeout: .milliseconds(100)) == .pressed)
        #expect(await menu.pressMenuItem(titledAnyOf: TabSearch.titles, in: chrome, timeout: .milliseconds(100)) == .pressed)
        #expect(await menu.pressMenuItem(titledAnyOf: TabSearch.titles, in: firefox, timeout: .milliseconds(100)) == .notPressed)
        #expect(await menu.pressMenuItem(titledAnyOf: TabSearch.titles, in: notepad, timeout: .milliseconds(100)) == .notPressed)
        #expect(await menu.pressMenuItem(titledAnyOf: ["Enter Full Screen"], in: edge, timeout: .milliseconds(100)) == .notPressed)
        #expect(input.pressed.count == 2)
        #expect(input.pressed.allSatisfy { $0.key == "a" && $0.modifiers == [.command, .shift] })
    }

    @Test func theShortcutWaitsForTheLastSearchToLeave() async {
        let input = RecordingInput(), pressedBefore = Locked<[Int]>([])
        let menu = WindowsTabSearchMenu(menu: WindowsMenuCommand(read: { _ in nil }, press: { _, _ in .refused }), input: input,
                                        lastOneLeaves: { _ in pressedBefore.update { $0.append(input.pressed.count) } })
        let edge = AppRef(bundleID: #"c:\program files (x86)\microsoft\edge\application\msedge.exe"#, name: "Microsoft Edge", pid: 10)
        #expect(await menu.pressMenuItem(titledAnyOf: TabSearch.titles, in: edge, timeout: .milliseconds(100)) == .pressed)
        #expect(pressedBefore.value == [0] && input.pressed.count == 1)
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
        #expect(WindowsTabSearchSurface.rows(of: "Guias abertas", in: before).map(\.title) == ["Receitas da Ana", "Bolo, torta e pão"])
        let typed = list(typed: "clube", open: [], closed: closed)
        #expect(WindowsTabSearchSurface.openSection(beside: "f", in: typed) == nil, "what is listed after typing says nothing about the first section")
        #expect(WindowsTabSearchSurface.rows(of: "Guias abertas", in: typed).isEmpty)
    }

    /// As Chrome lists them.
    @Test func inChromeOnlyWhatCanBeClosedIsARow() {
        func one(_ role: String, _ name: String, _ depth: Int, help: String = "", automation: String = "", id: String = "") -> WindowsTabSearchSurface.Holder {
            WindowsTabSearchSurface.Holder(id: id, name: name, role: role, label: nil, value: nil, web: false, depth: depth, help: help, automation_id: automation)
        }
        let list = [
            one("ComboBox", "Pesquisar guias Ctrl+Shift+A", 1, automation: "searchInput"), one("List", "", 1, automation: "tabsList"), one("Text", "Guias abertas", 2),
            one("ListItem", "Bolo, torta e pão exemplo.com há 1 s Guia aberta", 2, id: "a"),
            one("Group", "Fechar guia Bolo, torta e pão", 3, help: "Fechar guia", automation: "closeButton"),
            one("ListItem", "Outro título exemplo.com há 1 s Guia aberta", 2, id: "b"),
            one("Group", "Fechar guia Título que mudou", 3, help: "Fechar guia", automation: "closeButton"),
            one("Text", "Fechadas recentemente", 2), one("ListItem", "Clube do Livro exemplo.com há 7 h Guia fechada", 2, id: "c"),
        ]
        #expect(WindowsTabSearchSurface.chromeRows(in: list) == [.init(id: "a", title: "Bolo, torta e pão")])
    }

    @Test func aRowDrawnAgainIsFoundByItsTitleOnlyWhenNoOtherHasIt() {
        let read = WindowsTabSearchSurface.Row(id: "a", title: "Receitas")
        let other = WindowsTabSearchSurface.Row(id: "a", title: "Clube do Livro"), again = WindowsTabSearchSurface.Row(id: "b", title: "Receitas")
        #expect(WindowsTabSearchSurface.row(for: read, in: [other, read, again]) == read)
        #expect(WindowsTabSearchSurface.row(for: read, in: [other, again]) == again)
        #expect(WindowsTabSearchSurface.row(for: read, in: [other]) == nil)
        #expect(WindowsTabSearchSurface.row(for: read, in: [again, .init(id: "c", title: "Receitas")]) == nil)
    }

    @Test(arguments: [
        ("Receitas and 3 more pages - Profile 1 - Microsoft\u{200B} Edge", "Receitas - msedge"),
        ("Receitas e mais 1 página - Microsoft Edge", "Receitas - msedge"),
        ("Sal - e - Pimenta e mais 12 páginas - Pessoal — Microsoft Edge", "Sal - e - Pimenta - msedge"),
        ("Receitas - Microsoft Edge", "Receitas - msedge"),
        ("Receitas and 3 more pages - Google Chrome", "Receitas and 3 more pages - msedge"),
    ])
    func theTitleOfTheWindowEndsWithTheNameOfTheProgram(window: String, title: String) {
        #expect(WindowsTabSearchSurface.title(ofWindow: window, in: "msedge") == title)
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
