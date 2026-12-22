import AppKit
import Testing
import VersaillesRuntime
@testable import VersaillesMac

@Suite("AppShell modifier chord")
@MainActor
struct AppShellModifierChordTests {
    private static let control: UInt16 = 0x3B, option: UInt16 = 0x3A, shift: UInt16 = 0x38, fn: UInt16 = 0x3F,
                       command: UInt16 = 0x37
    private static let fnControlTap: [Step] = [(fn, [.function]), (control, [.function, .control]),
                                               (control, [.function]), (fn, [])]
    private typealias Step = (UInt16, NSEvent.ModifierFlags)

    private func run(_ chord: inout ModifierChord, _ steps: [Step]) -> [ModifierChord.Signal] {
        steps.map { chord.update(flags: $0.1, keyCode: $0.0) }
    }

    @Test func firesOnceWhenEveryKeyIsReleased() {
        var chord = ModifierChord(target: [.function, .control])
        let tap: [Step] = [(Self.fn, [.function]), (Self.control, [.function, .control]),
                           (Self.fn, [.control]), (Self.control, [])]
        #expect(run(&chord, tap) == [.none, .pressed, .none, .fired])
        #expect(run(&chord, tap) == [.none, .pressed, .none, .fired])
        #expect(run(&chord, [(Self.control, [])]) == [.none])
    }

    @Test func eitherOrderAndCapsLockWork() {
        var chord = ModifierChord(target: [.function, .control])
        #expect(run(&chord, [(Self.control, [.control, .capsLock]), (Self.fn, [.control, .function, .capsLock]),
                             (Self.control, [.function, .capsLock]), (Self.fn, [.capsLock])])
            == [.none, .pressed, .none, .fired])
    }

    /// ⌃⌥V belongs to another app: a key or click between press and release cancels the chord.
    @Test func typingDuringTheChordCancelsIt() {
        var chord = ModifierChord(target: [.control, .option])
        #expect(run(&chord, [(Self.control, [.control]), (Self.option, [.control, .option])]) == [.none, .pressed])
        #expect(chord.interrupt() == .cancelled)
        #expect(chord.interrupt() == .none)
        #expect(run(&chord, [(Self.option, [.control]), (Self.control, [])]) == [.none, .none])
        // ⌃C, then ⌥ joins without letting go of ⌃.
        #expect(run(&chord, [(Self.control, [.control])]) == [.none])
        #expect(chord.interrupt() == .none)
        #expect(run(&chord, [(Self.option, [.control, .option]), (Self.control, [])]) == [.none, .none])
    }

    @Test func typingBeforeTheChordDoesNotMatter() {
        var chord = ModifierChord(target: [.control, .option])
        #expect(chord.interrupt() == .none)
        #expect(run(&chord, [(Self.control, [.control]), (Self.option, [.control, .option]), (Self.option, [.control]),
                             (Self.control, [])]) == [.none, .pressed, .none, .fired])
    }

    @Test func aLargerChordNeverFiresTheSmallerOne() {
        var chord = ModifierChord(target: [.control, .option])
        #expect(run(&chord, [(Self.control, [.control]), (Self.option, [.control, .option]),
                             (Self.shift, [.control, .option, .shift]), (Self.shift, [.control, .option]),
                             (Self.control, [.option]), (Self.option, [])])
            == [.none, .pressed, .cancelled, .none, .none, .none])
    }

    @Test func oneModifierIsNotEnough() {
        var chord = ModifierChord(target: [.function, .control])
        #expect(run(&chord, [(Self.fn, [.function]), (Self.fn, []),
                             (Self.control, [.control]), (Self.control, [])]) == [.none, .none, .none, .none])
    }

    /// A password field can hide the release. The next lone modifier must not complete the old chord.
    @Test func aMissedReleaseDoesNotFireLater() {
        var chord = ModifierChord(target: [.function, .control])
        #expect(run(&chord, [(Self.fn, [.function]), (Self.control, [.function, .control]),
                             (Self.control, [.control]), (Self.control, [])])
            == [.none, .pressed, .cancelled, .none])
    }

    @Test func keysHeldAtRegistrationAreIgnored() {
        var chord = ModifierChord(target: [.control, .option], held: [.control, .option, .shift])
        #expect(run(&chord, [(Self.shift, [.control, .option]), (Self.control, [.option]), (Self.option, [])])
            == [.none, .none, .none])
        #expect(run(&chord, [(Self.control, [.control]), (Self.option, [.control, .option]), (Self.option, [.control]),
                             (Self.control, [])]) == [.none, .pressed, .none, .fired])
    }

    /// Round 7d (21/12/2026): at launch the system said Command was down, the flag of another app's synthetic ⌘W
    /// that macOS keeps as its modifier state. The first tap did not arm; the second did.
    @Test func aStartReadOfAModifierNobodyHoldsDoesNotSpoilTheFirstPress() {
        var chord = ModifierChord(target: [.function, .control], held: [.command])
        #expect(run(&chord, Self.fnControlTap) == [.none, .pressed, .none, .fired])
        #expect(chord.takeCorrectedStartRead() == [.command])
        #expect(chord.takeCorrectedStartRead() == nil)
    }

    @Test func aStartReadOfAChordKeyNobodyHoldsDoesNotSpoilTheFirstPress() {
        var chord = ModifierChord(target: [.function, .control], held: [.function])
        #expect(run(&chord, Self.fnControlTap) == [.none, .pressed, .none, .fired])
    }

    /// Command really down while the app opened: the chord pressed with it does not count, until every key is up.
    @Test func aModifierReallyDownAtTheStartStillSpoilsThePress() {
        var chord = ModifierChord(target: [.function, .control], held: [.command])
        #expect(run(&chord, [(Self.fn, [.command, .function]), (Self.control, [.command, .function, .control]),
                             (Self.control, [.command, .function]), (Self.fn, [.command]), (Self.command, [])])
            == [.none, .none, .none, .none, .none])
        #expect(chord.takeCorrectedStartRead() == nil)
        #expect(run(&chord, Self.fnControlTap) == [.none, .pressed, .none, .fired])
    }
}

@Suite("AppShell Fn key usage")
struct AppShellFnKeyUsageTests {
    @Test func readsTheSystemValue() {
        #expect(FnKeyUsage(preference: 0) == .nothing)
        #expect(FnKeyUsage(preference: 1) == .inputSource)
        #expect(FnKeyUsage(preference: 2) == .emoji)
        #expect(FnKeyUsage(preference: 3) == .dictation)
        #expect(FnKeyUsage(preference: nil) == .unknown)
        #expect(FnKeyUsage(preference: 9) == .unknown)
    }

    @Test func warnsUnlessTheKeyDoesNothing() {
        #expect(FnKeyUsage.nothing.notice == nil)
        for usage in [FnKeyUsage.inputSource, .emoji, .dictation, .unknown] {
            #expect(usage.notice?.contains(appText("“Não Fazer Nada”", "“Do Nothing”")) == true)
        }
    }
}
