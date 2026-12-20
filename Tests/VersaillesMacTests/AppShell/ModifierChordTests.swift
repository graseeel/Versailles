import AppKit
import Testing
@testable import VersaillesMac

@Suite("AppShell modifier chord")
@MainActor
struct AppShellModifierChordTests {
    private static let control: UInt16 = 0x3B, option: UInt16 = 0x3A, shift: UInt16 = 0x38, fn: UInt16 = 0x3F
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
            #expect(usage.notice?.contains("“Não Fazer Nada”") == true)
        }
    }
}
