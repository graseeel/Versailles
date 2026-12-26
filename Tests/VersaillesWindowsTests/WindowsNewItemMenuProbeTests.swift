import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesWindows

@Suite("WindowsNewItemMenuProbe")
struct WindowsNewItemMenuProbeTests {
    private let app = AppRef(bundleID: "test.app", name: "App", pid: 42)

    private func item(_ title: String, _ accelerator: String?, items: [WindowsMenuCommand.Item] = []) -> WindowsMenuCommand.Item {
        WindowsMenuCommand.Item(title: title, enabled: true, command: 1, accelerator: accelerator, items: items)
    }

    @Test func findsCtrlNAcrossDirectItemsAndSubmenus() async {
        let menus = [WindowsMenuCommand.Menu(title: "Arquivo", items: [
            item("Abrir", "Ctrl+O"),
            item("Arquivo", nil, items: [item("Nova nota", "Ctrl+N")]),
        ])]
        let probe = WindowsNewItemMenuProbe(read: { _ in menus })
        #expect(await probe.commandNMenuItemTitle(in: app, timeout: .seconds(1)) == "Nova nota")
    }

    @Test func rejectsOtherModifiersAndMissingAccelerators() {
        #expect(WindowsNewItemMenuProbe.isCommandN("Ctrl+N"))
        #expect(WindowsNewItemMenuProbe.isCommandN("Control + n"))
        #expect(!WindowsNewItemMenuProbe.isCommandN("Ctrl+Shift+N"))
        #expect(!WindowsNewItemMenuProbe.isCommandN("Ctrl+Alt+N"))
        #expect(!WindowsNewItemMenuProbe.isCommandN("Ctrl+O"))
        #expect(!WindowsNewItemMenuProbe.isCommandN(nil))
    }

    @Test func stopsAtTheDeadline() async {
        let menus = [WindowsMenuCommand.Menu(title: "Arquivo", items: [item("Nova", "Ctrl+N")])]
        let probe = WindowsNewItemMenuProbe(read: { _ in menus })
        #expect(await probe.commandNMenuItemTitle(in: app, timeout: .zero) == nil)
    }
}
