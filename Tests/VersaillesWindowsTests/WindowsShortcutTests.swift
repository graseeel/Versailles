import Foundation
import Testing
@testable import VersaillesWindows
import WinSDK

@Suite struct WindowsShortcutTests {
    @Test(arguments: ["3,32", "6,32", "2,32", "1,32", "3,75", "6,75", "5,75", "7,75", "0,112", "0,135", "3,112", "3,34", "3,97"])
    func whatCanBeTheShortcut(_ text: String) throws {
        let shortcut = try #require(WindowsShortcut(text))
        #expect(shortcut.refusal(types: { _ in nil }) == nil)
        #expect(shortcut.text == text)
    }

    /// Shift+Space, Ctrl+C, Alt+F4, A, Windows+Space, Windows+Ctrl+Alt+K, F12, Ctrl+Alt+F12, Ctrl alone, no sound, a key without a name.
    @Test(arguments: ["4,32", "2,67", "1,115", "0,65", "8,32", "11,75", "0,123", "3,123", "2,0", "0,0", "3,173", "3,254"])
    func whatBelongsToOthersCannot(_ text: String) throws { #expect(try #require(WindowsShortcut(text)).refusal(types: { _ in nil }) == .keys) }

    @Test func whatWritesCannotNorWhatNeverGotHere() throws {
        #expect(try #require(WindowsShortcut("3,69")).refusal(types: { _ in "é" }) == .types("é"))
        #expect(try #require(WindowsShortcut("3,0")).refusal() == .taken)
    }

    /// On the keyboards of the computer that runs this.
    @Test func theOnesOfTheFactoryWriteNothing() {
        #expect(WindowsShortcut.factory.allSatisfy { $0.refusal() == nil })
        #expect(WindowsShortcut(modifiers: WindowsShortcut.control | WindowsShortcut.shift, key: 69).typed == nil, "without Alt it is no AltGr")
    }

    @Test(arguments: ["", "3", "3,", "a,32", "16,32", "3,999", "3,32,1", "-3,32"]) func anythingElseIsNone(_ text: String) { #expect(WindowsShortcut(text) == nil) }

    @Test func eachKeyHasItsName() throws {
        func names(_ text: String, _ language: String = "pt-BR") -> [String]? { WindowsShortcut(text)?.names([language]) }
        #expect(names("3,32") == ["Ctrl", "Alt", "Espaço"] && names("3,32", "en-US") == ["Ctrl", "Alt", "Space"])
        #expect(names("7,75") == ["Ctrl", "Alt", "Shift", "K"] && names("0,120") == ["F9"] && names("6,49") == ["Ctrl", "Shift", "1"])
        #expect(names("6,97")?.last != "1" && names("6,97")?.count == 3, "the 1 of the numeric pad is another key")
        #expect(names("6,34")?.count == 3 && names("6,34") != names("6,99"), "Page Down is not the 3 of the pad, in the same place")
        #expect(names("3,0") == ["Ctrl", "Alt"])
    }
}

/// With keys no keyboard has, so that nothing of the person's is taken.
extension WindowsPillTests {
    @Test func aRefusedShortcutLeavesTheOneBefore() {
        let host = WindowsUIHost()
        defer { host.stop() }
        let one = WindowsShortcut(modifiers: 7, key: UInt32(VK_F24)), taken = WindowsShortcut(modifiers: 7, key: UInt32(VK_F23)), two = WindowsShortcut(modifiers: 7, key: UInt32(VK_F22))
        // As another program would ask.
        func isFree(_ shortcut: WindowsShortcut) -> Bool { RegisterHotKey(nil, 1, shortcut.modifiers, shortcut.key) && UnregisterHotKey(nil, 1) }
        #expect(RegisterHotKey(nil, 2, taken.modifiers, taken.key))
        defer { UnregisterHotKey(nil, 2) }
        #expect(host.setShortcut(one, name: "Um") && !isFree(one))
        #expect(!host.setShortcut(taken, name: "Outro") && !isFree(one))
        #expect(host.setShortcut(one, name: "Um") && !isFree(one), "the same again is no change")
        #expect(host.setShortcut(two, name: "Dois") && !isFree(two) && isFree(one))
        #expect(host.setShortcut(one, name: "Um") && !isFree(one) && isFree(two))
    }

    @Test func aRefusedShortcutLeavesThePreviousChordListenerWorking() throws {
        let host = WindowsUIHost()
        defer { host.stop() }
        let first = WindowsShortcut(chord: [.leftControl, .leftAlt])
        let second = WindowsShortcut(chord: [.rightControl, .rightAlt])
        #expect(host.setShortcut(first, name: "Primeiro"))
        let listener = try #require(host.shortcutForTest)
        #expect(listener.activeShortcut == first)

        // Another program owns this ordinary hot key, so Windows refuses the replacement.
        let taken = WindowsShortcut(modifiers: 7, key: UInt32(VK_F23))
        #expect(RegisterHotKey(nil, 2, taken.modifiers, taken.key))
        defer { UnregisterHotKey(nil, 2) }
        #expect(!host.setShortcut(taken, name: "Recusado"))
        #expect(listener.activeShortcut == first, "a refused shortcut must not replace the chord listener")

        #expect(host.setShortcut(second, name: "Segundo"))
        #expect(listener.activeShortcut == second, "an accepted chord changes the listener on the keys thread")
    }

    @Test func theShortcutPressedWhileAnotherIsRecordedIsAnAnswer() throws {
        let settings = HiddenSettings([.window(title: "Janela de teste"), .page(.shortcut, title: "Atalho"), .row("Trocar"), .recorder("record", "Gravar", recording: "Pressione")])
        defer { settings.host.stop() }
        func press() { SendMessageW(ownWindow("VersaillesKeys"), UINT(WM_HOTKEY), 0, 32 << 16 | 3) }
        press()
        #expect(settings.heard() == ["hotkey"])
        try settings.click("Gravar")
        press()
        #expect(settings.heard() == ["record=", "record=3,32"])
        press()
        #expect(settings.heard() == ["hotkey"])
    }
}
