import Foundation
import Testing
import VersaillesRuntime
import WinSDK
@testable import VersaillesWindows

@Suite("Windows modifier-only shortcut")
struct WindowsModifierChordTests {
    @Test func twoModifiersCanCallTheApp() throws {
        let flags: WindowsModifierFlags = [.leftControl, .leftAlt]
        #expect(flags.refusal == nil)
        let chord = try #require(WindowsModifierChord(flags: flags))
        #expect(chord.shortcut == WindowsShortcut(chord: flags))
    }

    @Test func oneModifierAndTheWindowsKeyCannot() {
        #expect(WindowsModifierFlags.leftControl.refusal == .singleModifier)
        #expect(WindowsModifierFlags([.leftControl, .leftWindows]).refusal == .systemKey)
    }

    @Test func altGrNeverCallsTheApp() {
        let altGr: WindowsModifierFlags = [.leftControl, .rightAlt]
        #expect(altGr.isAltGr)
        #expect(altGr.refusal == .altGr)
        #expect(WindowsModifierChord(flags: altGr) == nil)
        #expect(WindowsModifierFlags([.leftControl, .leftAlt]).refusal == nil, "ordinary Ctrl+Alt is not AltGr")
    }

    @Test(arguments: [
        WindowsModifierFlags([.leftAlt, .leftShift]),
        WindowsModifierFlags([.rightAlt, .rightShift]),
        WindowsModifierFlags([.leftControl, .leftShift]),
        WindowsModifierFlags([.rightControl, .rightShift]),
    ]) func languageShortcutsAreRefusedAndExplained(_ flags: WindowsModifierFlags) {
        #expect(flags.changesKeyboardLanguage)
        #expect(flags.refusal == .changesKeyboardLanguage)
        #expect(WindowsModifierChord(flags: flags) == nil)
        #expect(flags.notice(preferredLanguages: ["pt-BR"])?.contains("troca o idioma do teclado") == true)
        #expect(flags.notice(preferredLanguages: ["en-US"])?.contains("changes the keyboard language") == true)
    }

    @Test func aChordPressesAndFiresThroughTheSharedRule() throws {
        var chord = try #require(WindowsModifierChord(flags: [.leftControl, .leftAlt]))
        #expect(chord.update(key: UInt32(VK_LCONTROL), flags: .leftControl) == .none)
        #expect(chord.update(key: UInt32(VK_LMENU), flags: [.leftControl, .leftAlt]) == .pressed)
        #expect(chord.isPressed)
        #expect(chord.update(key: UInt32(VK_LCONTROL), flags: .leftAlt) == .none)
        #expect(chord.update(key: UInt32(VK_LMENU), flags: []) == .fired)
        #expect(!chord.isPressed)
    }

    @Test func anotherKeyCancelsTheChord() throws {
        var chord = try #require(WindowsModifierChord(flags: [.leftControl, .leftAlt]))
        _ = chord.update(key: UInt32(VK_LCONTROL), flags: .leftControl)
        _ = chord.update(key: UInt32(VK_LMENU), flags: [.leftControl, .leftAlt])
        #expect(chord.interrupt() == .cancelled)
        #expect(chord.update(key: UInt32(VK_LCONTROL), flags: .leftAlt) == .none)
        #expect(chord.update(key: UInt32(VK_LMENU), flags: []) == .none)
    }

    @Test func aLostReleaseEndsTheChord() throws {
        var chord = try #require(WindowsModifierChord(flags: [.leftControl, .leftAlt]))
        _ = chord.update(key: UInt32(VK_LCONTROL), flags: .leftControl)
        _ = chord.update(key: UInt32(VK_LMENU), flags: [.leftControl, .leftAlt])
        #expect(chord.releaseLost(current: []) == .fired)
        #expect(chord.releaseLost(current: []) == .none)
    }

    @Test func thePhysicalMaskSurvivesSaving() throws {
        let flags: WindowsModifierFlags = [.rightControl, .rightAlt]
        let shortcut = WindowsShortcut(chord: flags)
        #expect(shortcut.text == "3,0,10")
        #expect(WindowsShortcut(shortcut.text) == shortcut)
        #expect(shortcut.physicalModifiers == flags)
    }

    @Test func legacyZeroKeyValuesKeepTheirOldMeaning() throws {
        #expect(WindowsShortcut("3,0")?.physicalModifiers == nil)
        #expect(WindowsShortcut("3,0")?.refusal(types: { _ in nil }) == .taken)
        #expect(WindowsShortcut("2,0")?.refusal(types: { _ in nil }) == .keys)
        #expect(WindowsShortcut("3,0,1") == nil, "a boolean is not a physical mask")
        #expect(WindowsShortcut("3,0,10")?.physicalModifiers == [.rightControl, .rightAlt])
        #expect(WindowsShortcut("2,0,10") == nil, "the MOD_* and physical mask must agree")
    }
}
