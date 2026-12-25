import Foundation
import Testing
@testable import VersaillesMac
import VersaillesRuntime

/// The menu step of a screen command: an item of the front app's menu bar found by title in the system's
/// language and pressed, never one of the Apple menu, never a disabled one (plan P2).
@Suite("AXMenuCommand search and press")
struct AXMenuCommandTests {
    /// A menu bar of plain values: top menus by index, items by (menu, index).
    private final class FakeBar: CommandMenuBar {
        struct Item { var title: String?; var enabled = true; var answer = AXMenuCommand.PressAnswer.done }
        let menus: [[Item]]?
        private(set) var pressed: [String] = []

        init(_ menus: [[Item]]?) { self.menus = menus }

        /// A top menu is `[menu]`, an item `[menu, index]`.
        func topMenus() -> [[Int]]? { menus.map { $0.indices.map { [$0] } } }
        func directItems(of topMenu: [Int]) -> [[Int]]? { menus.map { menus in menus[topMenu[0]].indices.map { [topMenu[0], $0] } } }
        func title(of item: [Int]) -> String? { menus?[item[0]][item[1]].title }
        func isEnabled(_ item: [Int]) -> Bool { menus?[item[0]][item[1]].enabled ?? false }
        func press(_ item: [Int]) -> AXMenuCommand.PressAnswer {
            pressed.append(menus?[item[0]][item[1]].title ?? "")
            return menus?[item[0]][item[1]].answer ?? .refused
        }
    }

    private static let enter = ScreenIntentResolver.fullScreenMenuTitles(enter: true)

    private func run(_ bar: FakeBar, titles: [String] = AXMenuCommandTests.enter, pastDeadline: Bool = false) -> AXMenuCommand.Search {
        AXMenuCommand.press(titles: titles, in: bar, isPastDeadline: { pastDeadline })
    }

    @Test("whoever was told that nothing was pressed is right, and stays right") func pressOrTimeout() {
        let late = AXMenuCommand.PressOrTimeout()
        #expect(late.timeIsUp() == .notPressed)
        #expect(!late.press())
        let first = AXMenuCommand.PressOrTimeout()
        #expect(first.press())
        #expect(first.timeIsUp() == .unconfirmed)
    }

    @Test("a command found once the time was up is not pressed") func foundTooLate() {
        let bar = FakeBar([[], [.init(title: "Apagar")]]), turn = AXMenuCommand.PressOrTimeout()
        _ = turn.timeIsUp()
        let search = AXMenuCommand.press(titles: ["apagar"], in: bar, isPastDeadline: { false }, mayPress: turn.press)
        #expect(search.result == .notPressed && search.reason == .timedOut)
        #expect(bar.pressed.isEmpty)
    }

    @Test func pressesTheItemByItsPortugueseTitle() {
        let bar = FakeBar([
            [.init(title: "Sobre este Mac")],
            [.init(title: "Navegador")],
            [.init(title: "Arquivo")],
            [.init(title: "Mostrar Barra de Favoritos"), .init(title: "Entrar em tela cheia")]
        ])
        let search = run(bar)
        #expect(search.result == .pressed)
        #expect(bar.pressed == ["Entrar em tela cheia"])
    }

    @Test func pressesTheItemByItsEnglishTitleWithAnEllipsis() {
        let bar = FakeBar([[.init(title: "About")], [.init(title: "View"), .init(title: "Enter Full Screen…")]])
        #expect(run(bar).result == .pressed)
        #expect(bar.pressed == ["Enter Full Screen…"])
    }

    @Test func neverReadsTheAppleMenu() {
        let bar = FakeBar([[.init(title: "Enter Full Screen")], [.init(title: "Other")]])
        let search = run(bar)
        #expect(search.result == .notPressed)
        #expect(search.reason == .notFound)
        #expect(bar.pressed.isEmpty)
    }

    @Test func skipsADisabledItemAndSaysSo() {
        let bar = FakeBar([[], [.init(title: "Enter Full Screen", enabled: false)]])
        let search = run(bar)
        #expect(search.result == .notPressed)
        #expect(search.reason == .disabled)
        #expect(bar.pressed.isEmpty)
    }

    @Test func aDisabledItemDoesNotHideAnEnabledOneFurtherOn() {
        let bar = FakeBar([[], [.init(title: "Enter Full Screen", enabled: false)], [.init(title: "Entrar em Tela Cheia")]])
        #expect(run(bar).result == .pressed)
        #expect(bar.pressed == ["Entrar em Tela Cheia"])
    }

    @Test func anUnclearAnswerIsUnconfirmedNotNotPressed() {
        let bar = FakeBar([[], [.init(title: "Enter Full Screen", answer: .unclear)]])
        #expect(run(bar).result == .unconfirmed)
    }

    @Test func aRefusedPressIsNotPressed() {
        let bar = FakeBar([[], [.init(title: "Enter Full Screen", answer: .refused)]])
        let search = run(bar)
        #expect(search.result == .notPressed)
        #expect(search.reason == .refused)
    }

    @Test func noMenuBarAndNoTimeLeftPressNothing() {
        #expect(run(FakeBar(nil)).reason == .noMenuBar)
        let bar = FakeBar([[], [.init(title: "Enter Full Screen")]])
        let late = run(bar, pastDeadline: true)
        #expect(late.result == .notPressed)
        #expect(late.reason == .timedOut)
        #expect(bar.pressed.isEmpty)
    }

    @Test func aTitleThatOnlyContainsTheWordsDoesNotMatch() {
        let bar = FakeBar([[], [.init(title: "Enter Full Screen Picture in Picture")]])
        #expect(run(bar).result == .notPressed)
    }

    // MARK: - What the menu offers, with nothing pressed

    @Test(arguments: [
        ("Desfazer Apagar Nota", true, true), ("Undo Delete Reminder", true, true), ("Desfazer apagar", true, true),
        ("Desfazer Digitação", true, false), ("Desfazer", true, false), ("Refazer Apagar Nota", true, false), ("Desfazer Apagar Nota", false, false),
    ])
    func offersToTakeADeletionBack(_ title: String, _ isEnabled: Bool, _ offers: Bool) {
        let bar = FakeBar([[.init(title: "Sobre este Mac")], [.init(title: "Novo")], [.init(title: nil), .init(title: title, enabled: isEnabled), .init(title: "Apagar")]])
        #expect(AXMenuCommand.offers(["desfazer apagar", "undo delete"], in: bar, isPastDeadline: { false }) == offers, "\(title)")
        #expect(bar.pressed.isEmpty)
    }

    @Test func offersNothingFromTheAppleMenuNorLateNorWithoutAMenuBar() {
        let undo = FakeBar.Item(title: "Desfazer Apagar Nota")
        #expect(!AXMenuCommand.offers(["desfazer apagar"], in: FakeBar([[undo], []]), isPastDeadline: { false }))
        #expect(!AXMenuCommand.offers(["desfazer apagar"], in: FakeBar([[], [undo]]), isPastDeadline: { true }))
        #expect(!AXMenuCommand.offers(["desfazer apagar"], in: FakeBar(nil), isPastDeadline: { false }))
    }

    // MARK: - An item of a submenu

    /// A menu bar as a tree: an item with children opens a submenu.
    private final class TreeBar: CommandMenuBar {
        struct Item { var title: String; var enabled = true; var items: [Item] = [] }
        let menus: [Item]
        private(set) var pressed: [String] = []
        init(_ menus: [Item]) { self.menus = menus }

        func topMenus() -> [Item]? { menus }
        func directItems(of topMenu: Item) -> [Item]? { topMenu.items }
        func title(of item: Item) -> String? { item.title }
        func isEnabled(_ item: Item) -> Bool { item.enabled }
        func press(_ item: Item) -> AXMenuCommand.PressAnswer {
            pressed.append(item.title)
            return .done
        }
    }

    private static func bar(_ submenu: String, _ items: [TreeBar.Item]) -> TreeBar {
        TreeBar([.init(title: "Apple", items: [.init(title: submenu, items: items)]), .init(title: "Formatar", items: [.init(title: "Esquerda"), .init(title: "Left")]),
                 .init(title: "Janela", items: [.init(title: "Minimizar"), .init(title: submenu, items: items)]), .init(title: "Ajuda")])
    }

    private func place(_ bar: TreeBar, pastDeadline: Bool = false) -> AXMenuCommand.Search {
        AXMenuCommand.press(titles: ["Left", "Esquerda", "À esquerda"], submenus: ["Move & Resize", "Mover e Redimensionar"], in: bar, isPastDeadline: { pastDeadline })
    }

    @Test(arguments: [("Mover e Redimensionar", "Esquerda"), ("Mover e redimensionar", "À esquerda"), ("Move & Resize", "Left")])
    func pressesTheItemOfTheSubmenu(_ submenu: String, _ item: String) {
        let bar = Self.bar(submenu, [.init(title: "Direita"), .init(title: item)])
        #expect(place(bar).result == .pressed)
        #expect(bar.pressed == [item])
    }

    @Test func withoutTheSubmenuNothingIsPressed() {
        let bar = Self.bar("Organizar", [.init(title: "Esquerda")])
        #expect(place(bar).reason == .notFound)
        #expect(bar.pressed.isEmpty, "the same word aligns a text in another menu")
    }

    @Test func aDisabledItemOfTheSubmenuAndNoTimeLeft() {
        #expect(place(Self.bar("Move & Resize", [.init(title: "Left", enabled: false)])).reason == .disabled)
        let bar = Self.bar("Move & Resize", [.init(title: "Left")])
        #expect(place(bar, pastDeadline: true).reason == .timedOut)
        #expect(bar.pressed.isEmpty)
    }
}
