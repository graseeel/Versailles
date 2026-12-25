import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesWindows

@Suite("WindowsMenuCommand")
struct WindowsMenuCommandTests {
    private let app = AppRef(bundleID: "test.app", name: "App", pid: 42)

    private func item(_ title: String, _ command: UInt32, enabled: Bool = true, items: [WindowsMenuCommand.Item] = []) -> WindowsMenuCommand.Item {
        WindowsMenuCommand.Item(title: title, enabled: enabled, command: command, accelerator: nil, items: items)
    }

    private func command(_ menus: [WindowsMenuCommand.Menu], answer: WindowsMenuCommand.PressAnswer = .done) -> (WindowsMenuCommand, Reading) {
        let reading = Reading(answer)
        return (WindowsMenuCommand(read: { _ in menus }, press: reading.press), reading)
    }

    private final class Reading: @unchecked Sendable {
        private let lock = NSLock()
        private let answer: WindowsMenuCommand.PressAnswer
        private(set) var commands: [UInt32] = []

        init(_ answer: WindowsMenuCommand.PressAnswer) { self.answer = answer }

        func press(_: AppRef, _ command: UInt32) -> WindowsMenuCommand.PressAnswer {
            lock.withLock { commands.append(command) }
            return answer
        }

        var pressed: [UInt32] { lock.withLock { commands } }
    }

    @Test func pressesTheEnabledItemByNormalizedTitle() async {
        let menus = [WindowsMenuCommand.Menu(title: "Arquivo", items: [item("Entrar em Tela Cheia…", 10)])]
        let (command, reading) = command(menus)
        let outcome = await command.pressMenuItem(titledAnyOf: ["enter full screen", "entrar em tela cheia"], in: app, timeout: .seconds(1))
        #expect(outcome == .pressed)
        #expect(reading.pressed == [10])
    }

    @Test func skipsDisabledAndDoesNotPressAfterDeadline() async {
        let menus = [WindowsMenuCommand.Menu(title: "Arquivo", items: [item("Apagar", 11, enabled: false), item("Apagar", 12)])]
        let (command, reading) = command(menus)
        let outcome = await command.pressMenuItem(titledAnyOf: ["apagar"], in: app, timeout: .zero)
        #expect(outcome == .notPressed)
        #expect(reading.pressed.isEmpty)
    }

    @Test func pressesOnlyInsideTheAskedSubmenu() async {
        let submenu = item("Mover e Redimensionar", 20, items: [item("Esquerda", 21)])
        let menus = [WindowsMenuCommand.Menu(title: "Janela", items: [item("Esquerda", 22), submenu])]
        let (command, reading) = command(menus)
        let outcome = await command.pressMenuItem(titledAnyOf: ["Left", "Esquerda"], inSubmenuTitledAnyOf: ["Move & Resize", "Mover e Redimensionar"],
                                                  in: app, timeout: .seconds(1))
        #expect(outcome == .pressed)
        #expect(reading.pressed == [21])
    }

    @Test func anUnclearAnswerIsNeverNotPressed() async {
        let menus = [WindowsMenuCommand.Menu(title: "Arquivo", items: [item("Apagar", 30)])]
        let (command, _) = command(menus, answer: .unclear)
        let outcome = await command.pressMenuItem(titledAnyOf: ["apagar"], in: app, timeout: .seconds(1))
        #expect(outcome == .unconfirmed)
    }

    @Test func offersReadsWithoutPressing() async {
        let menus = [WindowsMenuCommand.Menu(title: "Editar", items: [item("Desfazer Apagar Nota", 40, enabled: false)])]
        let (command, reading) = command(menus)
        let offered = await command.offersMenuItem(beginningWithAnyOf: ["desfazer apagar", "undo delete"], in: app, timeout: .seconds(1))
        #expect(!offered)
        #expect(reading.pressed.isEmpty)
    }
}
