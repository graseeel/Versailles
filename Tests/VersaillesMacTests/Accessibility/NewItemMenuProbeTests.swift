import Foundation
import Testing
@testable import VersaillesMac

private typealias Item = AXNewItemMenuProbe.MenuItemFacts

/// A menu bar in memory: each top menu by its direct items. Records what the probe read.
private final class FakeMenuBar: MenuBarReading {
    enum Element: Equatable {
        case menu(Int)
        case item(Int, Int)
    }

    let menus: [[Item]]?
    private(set) var menusRead: [Int] = []
    private(set) var itemsRead: [Element] = []

    init(_ menus: [[Item]]?) {
        self.menus = menus
    }

    func topMenus() -> [Element]? {
        menus.map { $0.indices.map(Element.menu) }
    }

    func directItems(of topMenu: Element) -> [Element]? {
        guard case let .menu(index) = topMenu, let menus else { return nil }
        menusRead.append(index)
        return menus[index].indices.map { .item(index, $0) }
    }

    func facts(of item: Element) -> Item? {
        guard case let .item(menu, index) = item, let menus else { return nil }
        itemsRead.append(item)
        return menus[menu][index]
    }
}

private func item(_ title: String, _ character: String? = nil, modifiers: Int? = 0) -> Item {
    Item(commandCharacter: character, commandModifiers: character == nil ? nil : modifiers, title: title)
}

private let separator = Item(commandCharacter: nil, commandModifiers: nil, title: nil)

/// The Command-N item is read where apps put it, by attributes only: the File menu's direct items first,
/// never the Apple menu, never a submenu, and never past the time given.
@Suite("Command-N menu probe")
struct NewItemMenuProbeTests {
    // Notes' menu bar, as far as the probe reads it: Apple, Notes, File, Edit, Format, View, Window, Help.
    private let notesBar: [[Item]] = [
        [item("Sobre Este Mac"), item("Ajustes do Sistema…"), item("Forçar Encerrar…", "n", modifiers: 2)],
        [item("Sobre o Notas"), item("Ajustes…", ",")],
        [item("Nova Nota", "n"), item("Nova Pasta", "n", modifiers: 1), separator, item("Fechar", "w")],
        [item("Desfazer", "z"), item("Copiar", "c")],
        [item("Fonte")],
        [item("Mostrar Pastas")],
        [item("Minimizar", "m")],
        [item("Ajuda do Notas")],
    ]

    @Test func theFileMenuIsReadFirstTheAppsOwnMenuLastAndTheAppleMenuNever() {
        #expect(AXNewItemMenuProbe.menuReadingOrder(topMenuCount: 8) == [2, 3, 4, 5, 6, 7, 1])
        #expect(AXNewItemMenuProbe.menuReadingOrder(topMenuCount: 3) == [2, 1])
        #expect(AXNewItemMenuProbe.menuReadingOrder(topMenuCount: 2) == [1])
        #expect(AXNewItemMenuProbe.menuReadingOrder(topMenuCount: 1) == [])
        #expect(AXNewItemMenuProbe.menuReadingOrder(topMenuCount: 0) == [])
    }

    @Test func inNotesTheFirstItemOfTheFileMenuIsTheAnswer() {
        let bar = FakeMenuBar(notesBar)
        let outcome = AXNewItemMenuProbe.commandN(in: bar, isPastDeadline: { false })
        #expect(outcome == AXNewItemMenuProbe.ReadOutcome(result: .found, title: "Nova Nota", menusRead: 1, itemsRead: 1))
        #expect(bar.menusRead == [2])
        #expect(bar.itemsRead == [.item(2, 0)])
    }

    @Test func commandNOutsideTheFileMenuIsFoundInTheMenusAfterIt() {
        // Like Terminal: the third menu ("Shell") has no Command-N alone here, a later menu has it.
        var menus = notesBar
        menus[2] = [item("Nova Pasta", "n", modifiers: 1), separator, item("Fechar", "w")]
        menus[6] = [item("Minimizar", "m"), item("Nova Janela", "n")]
        menus[1] = [item("Novo Perfil", "n")]
        let bar = FakeMenuBar(menus)
        let outcome = AXNewItemMenuProbe.commandN(in: bar, isPastDeadline: { false })
        #expect(outcome.result == .found)
        #expect(outcome.title == "Nova Janela")
        // The app's own menu, read last, is never reached here; the Apple menu is never read at all.
        #expect(bar.menusRead == [2, 3, 4, 5, 6])
        #expect(!bar.menusRead.contains(0))
    }

    @Test func onlyCommandAloneWithNIsCommandN() {
        #expect(AXNewItemMenuProbe.isCommandN(item("Nova Nota", "n")))
        #expect(AXNewItemMenuProbe.isCommandN(item("Nova Nota", "N")))
        // Shift (1), Option (2), Control (4) and "no Command" (8) are other shortcuts.
        for modifiers in [1, 2, 4, 8, 3] {
            #expect(!AXNewItemMenuProbe.isCommandN(item("Nova Pasta", "n", modifiers: modifiers)), "\(modifiers)")
        }
        #expect(!AXNewItemMenuProbe.isCommandN(item("Minimizar", "m")))
        #expect(!AXNewItemMenuProbe.isCommandN(Item(commandCharacter: "n", commandModifiers: nil, title: "Nova")))
        #expect(!AXNewItemMenuProbe.isCommandN(separator))
    }

    @Test func theReadStopsWhenTheTimeIsUp() {
        var menus = notesBar
        menus[2] = [item("Abrir…", "o"), item("Fechar", "w")]
        menus[7] = [item("Novo", "n")]
        let bar = FakeMenuBar(menus)
        var checks = 0
        let outcome = AXNewItemMenuProbe.commandN(in: bar, isPastDeadline: {
            checks += 1
            return checks > 3
        })
        #expect(outcome.result == .timedOut)
        #expect(outcome.title == nil)
        #expect(bar.itemsRead.count == 2)
    }

    @Test func withoutAMenuBarOrWithoutCommandNThereIsNoTitle() {
        let none = AXNewItemMenuProbe.commandN(in: FakeMenuBar(nil), isPastDeadline: { false })
        #expect(none == AXNewItemMenuProbe.ReadOutcome(result: .noMenuBar))

        var menus = notesBar
        menus[2] = [item("Abrir…", "o")]
        let bar = FakeMenuBar(menus)
        let outcome = AXNewItemMenuProbe.commandN(in: bar, isPastDeadline: { false })
        #expect(outcome.result == .notFound)
        #expect(outcome.title == nil)
        #expect(outcome.menusRead == 7)
        #expect(!bar.menusRead.contains(0))
    }

    @Test func theTimeGivenIsKeptBetween10And200Milliseconds() {
        #expect(AXNewItemMenuProbe.boundedSeconds(.milliseconds(150)) == 0.15)
        #expect(AXNewItemMenuProbe.boundedSeconds(.seconds(1)) == 0.2)
        #expect(AXNewItemMenuProbe.boundedSeconds(.zero) == 0.01)
    }
}
