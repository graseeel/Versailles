import Testing
@testable import VersaillesMac

@Suite("Open tabs, by the menu of the browser")
struct AXOpenTabsTests {
    private struct Bar: CommandMenuBar {
        struct Item { var title: String?; var items: [Item] = [] }
        var menus: [Item]?
        func topMenus() -> [Item]? { menus }
        func directItems(of topMenu: Item) -> [Item]? { topMenu.items }
        func title(of item: Item) -> String? { item.title }
        func isEnabled(_ item: Item) -> Bool { true }
        func press(_ item: Item) -> AXMenuCommand.PressAnswer {
            Issue.record("nothing is pressed to read")
            return .refused
        }
    }

    private static func bar(_ command: String) -> Bar {
        func item(_ title: String?) -> Bar.Item { .init(title: title) }
        return Bar(menus: [
            .init(title: "Apple", items: [item(command), item("Forçar Encerrar…")]), .init(title: "Arquivo", items: [item("Nova guia")]),
            .init(title: "Guia", items: [item("Duplicar guia"), item(command), item(""), item("Receitas de pão"), item(nil), item("Clube de Xadrez")]),
            .init(title: "Ajuda", items: [item("Pesquisar")]),
        ])
    }

    @Test("they follow the command that searches them", arguments: ["Pesquisar guias…", "Search Tabs…", "Pesquisar separadores"])
    func listed(command: String) {
        #expect(AXOpenTabs.titles(in: Self.bar(command), isPastDeadline: { false }) == ["Receitas de pão", "Clube de Xadrez"])
    }

    @Test func aMenuWithoutTheCommandListsNone() {
        #expect(AXOpenTabs.titles(in: Self.bar("Buscar na página"), isPastDeadline: { false }).isEmpty)
        #expect(AXOpenTabs.titles(in: Bar(menus: nil), isPastDeadline: { false }).isEmpty)
        let apple = Bar(menus: Self.bar("Search Tabs…").menus?.prefix(1).map { $0 })
        #expect(AXOpenTabs.titles(in: apple, isPastDeadline: { false }).isEmpty, "the first menu is the system's")
        #expect(AXOpenTabs.titles(in: Self.bar("Search Tabs…"), isPastDeadline: { true }).isEmpty, "out of time")
    }
}
