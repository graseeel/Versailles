import CWinNative
import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
import WinSDK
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

    @Test func readsClassicMenuStrippingMnemonicsAndSendsCommand() async throws {
        let host = ClassicMenuWindow()
        defer { host.close() }
        let handle = try #require(host.window)
        let json = try #require(nativeString(versailles_win_menu_bar(handle, 0)))
        let decoded = try JSONDecoder().decode([WindowsMenu].self, from: Data(json.utf8))
        let menus = decoded.map { menu in
            WindowsMenuCommand.Menu(title: menu.title, items: (menu.items ?? []).map(Self.convert))
        }
        #expect(menus.map(\.title) == ["File"])
        let titles = menus[0].items.map(\.title)
        #expect(titles == ["New Note", "Save As...", "Exit", "Delete", "Move & Resize"])

        let probe = WindowsNewItemMenuProbe(read: { _ in menus })
        #expect(await probe.commandNMenuItemTitle(in: app, timeout: .seconds(1)) == "New Note")

        let handleBits = UInt(bitPattern: handle)
        let menuCommand = WindowsMenuCommand(
            read: { _ in menus },
            press: { _, id in versailles_win_press_menu_command(HWND(bitPattern: handleBits), id) == 0 ? .done : .refused })
        #expect(await menuCommand.pressMenuItem(titledAnyOf: ["Exit"], in: app, timeout: .seconds(1)) == .pressed)
        #expect(await menuCommand.pressMenuItem(titledAnyOf: ["Left"], inSubmenuTitledAnyOf: ["Move & Resize"], in: app, timeout: .seconds(1)) == .pressed)
        #expect(await menuCommand.pressMenuItem(titledAnyOf: ["Delete"], in: app, timeout: .seconds(1)) == .notPressed)
        #expect(await host.waitForCommands([103, 105]))
    }

    /// A program greys its items only as their menu opens: "Delete" was left grey, and there is something to delete now.
    @Test func whatIsGreyIsAskedOfTheProgramNow() throws {
        let host = ClassicMenuWindow()
        defer { host.close() }
        let handle = try #require(host.window)
        func canDelete(_ limit: UInt32) throws -> Bool? {
            let json = try #require(nativeString(versailles_win_menu_bar(handle, limit)))
            return try JSONDecoder().decode([WindowsMenu].self, from: Data(json.utf8)).first?.items?.first { $0.title == "Delete" }?.enabled
        }
        #expect(try canDelete(0) == false)
        #expect(try canDelete(1_000) == true)
    }

    /// With a dialog of its own open, no click reaches the menu of a window, and neither does a command.
    @Test func aWindowBehindItsDialogTakesNoCommand() async throws {
        let host = ClassicMenuWindow()
        defer { host.close() }
        let handle = try #require(host.window)
        EnableWindow(handle, false)
        #expect(versailles_win_press_menu_command(handle, 103) == 2)
        EnableWindow(handle, true)
        #expect(versailles_win_press_menu_command(handle, 105) == 0)
        #expect(await host.waitForCommands([105]))
    }

    private static func convert(_ item: WindowsMenuItem) -> WindowsMenuCommand.Item {
        WindowsMenuCommand.Item(title: item.title, enabled: item.enabled, command: item.command,
                                accelerator: item.accelerator, items: (item.items ?? []).map(convert))
    }
}

private final class ClassicMenuWindow: @unchecked Sendable {
    nonisolated(unsafe) private static var byHandle: [Int: ClassicMenuWindow] = [:]
    private static let table = NSLock()
    private let lock = NSLock()
    private var commands: [UInt32] = []
    private(set) var window: HWND?
    private let className = "VersaillesMenuTest-\(UUID().uuidString)"

    init() {
        let ready = DispatchSemaphore(value: 0)
        Thread.detachNewThread { [self] in
            className.withWide { name in
                var kind = WNDCLASSW()
                kind.lpszClassName = name
                kind.hInstance = GetModuleHandleW(nil)
                kind.lpfnWndProc = { hwnd, message, wide, long in
                    if message == UINT(WM_COMMAND), let hwnd,
                       let owner = ClassicMenuWindow.table.withLock({ ClassicMenuWindow.byHandle[handleValue(hwnd)] }) {
                        owner.lock.withLock { owner.commands.append(UInt32(wide & 0xFFFF)) }
                        return 0
                    }
                    if message == UINT(WM_INITMENUPOPUP) {
                        EnableMenuItem(HMENU(bitPattern: UInt(wide)), 104, UINT(MF_BYCOMMAND | MF_ENABLED))
                        return 0
                    }
                    if message == UINT(WM_DESTROY) { PostQuitMessage(0) }
                    return DefWindowProcW(hwnd, message, wide, long)
                }
                RegisterClassW(&kind)
                let bar = CreateMenu(), file = CreatePopupMenu(), sub = CreatePopupMenu()
                "&Left".withWide { _ = AppendMenuW(sub, UINT(MF_STRING), 105, $0) }
                "&New Note\tCtrl+N".withWide { _ = AppendMenuW(file, UINT(MF_STRING), 101, $0) }
                _ = AppendMenuW(file, UINT(MF_SEPARATOR), 0, nil)
                "S&ave As...\tCtrl+Shift+S".withWide { _ = AppendMenuW(file, UINT(MF_STRING), 102, $0) }
                "E&xit\tCtrl+Q".withWide { _ = AppendMenuW(file, UINT(MF_STRING), 103, $0) }
                "&Delete".withWide { _ = AppendMenuW(file, UINT(MF_STRING | MF_GRAYED), 104, $0) }
                "Move && &Resize".withWide { _ = AppendMenuW(file, UINT(MF_POPUP), UINT_PTR(UInt(bitPattern: sub)), $0) }
                "&File".withWide { _ = AppendMenuW(bar, UINT(MF_POPUP), UINT_PTR(UInt(bitPattern: file)), $0) }
                window = CreateWindowExW(0, name, nil, DWORD(WS_OVERLAPPEDWINDOW), -9000, -9000, 300, 200,
                                         nil, bar, GetModuleHandleW(nil), nil)
                if let window { ClassicMenuWindow.table.withLock { ClassicMenuWindow.byHandle[handleValue(window)] = self } }
            }
            ready.signal()
            var msg = MSG()
            while GetMessageW(&msg, nil, 0, 0) {
                TranslateMessage(&msg)
                DispatchMessageW(&msg)
            }
        }
        ready.wait()
    }

    func waitForCommands(_ expected: [UInt32]) async -> Bool {
        for _ in 0..<100 {
            if lock.withLock({ commands }) == expected { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return lock.withLock { commands } == expected
    }

    func close() {
        if let window {
            ClassicMenuWindow.table.withLock { ClassicMenuWindow.byHandle[handleValue(window)] = nil }
            PostMessageW(window, UINT(WM_CLOSE), 0, 0)
        }
        className.withWide { _ = UnregisterClassW($0, GetModuleHandleW(nil)) }
    }
}
