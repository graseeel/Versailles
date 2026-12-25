import Foundation
import Testing
@testable import VersaillesRuntime

private struct TestFlags: OptionSet, ModifierFlagSet {
    let rawValue: UInt8
    init(rawValue: UInt8) { self.rawValue = rawValue }
    init() { self.init(rawValue: 0) }

    static let function = Self(rawValue: 1 << 0)
    static let leftControl = Self(rawValue: 1 << 1)
    static let rightControl = Self(rawValue: 1 << 2)
    static let leftOption = Self(rawValue: 1 << 3)
    static let rightOption = Self(rawValue: 1 << 4)
    static let leftShift = Self(rawValue: 1 << 5)
    static let rightShift = Self(rawValue: 1 << 6)
    static let command = Self(rawValue: 1 << 7)

    static let control: Self = [.leftControl, .rightControl]
    static let option: Self = [.leftOption, .rightOption]
    static let shift: Self = [.leftShift, .rightShift]
    static let relevant: Self = [.function, .control, .option, .shift, .command]
}

@Suite("Modifier chord state")
struct ModifierChordStateTests {
    private typealias Chord = ModifierChordState<TestFlags>
    private typealias Step = (TestFlags, TestFlags?)

    private func run(_ chord: inout Chord, _ steps: [Step]) -> [ModifierChordSignal] {
        steps.map { chord.update(flags: $0.0, key: $0.1) }
    }

    @Test func firesOnceWhenEveryKeyIsReleased() {
        var chord = Chord(target: [.function, .leftControl], relevant: .relevant)
        let tap: [Step] = [(.function, .function), ([.function, .leftControl], .leftControl),
                           (.function, .leftControl), ([], .function)]
        #expect(run(&chord, tap) == [.none, .pressed, .none, .fired])
        #expect(run(&chord, tap) == [.none, .pressed, .none, .fired])
        #expect(run(&chord, [([], .leftControl)]) == [.none])
    }

    @Test func eitherOrderAndIrrelevantFlagsWork() {
        var chord = Chord(target: [.function, .leftControl], relevant: .relevant)
        let caps = TestFlags(rawValue: 0x80)
        #expect(run(&chord, [(.leftControl, .leftControl), ([.leftControl, .function], .function),
                             (.function, .leftControl), ([], .function)]) == [.none, .pressed, .none, .fired])
        #expect(caps.isEmpty == false)
    }

    @Test func typingDuringTheChordCancelsIt() {
        var chord = Chord(target: [.leftControl, .leftOption], relevant: .relevant)
        #expect(run(&chord, [(.leftControl, .leftControl), ([.leftControl, .leftOption], .leftOption)]) == [.none, .pressed])
        #expect(chord.interrupt() == .cancelled)
        #expect(chord.interrupt() == .none)
        #expect(run(&chord, [(.leftControl, .leftOption), ([], .leftControl)]) == [.none, .none])
    }

    @Test func aLargerChordNeverFiresTheSmallerOne() {
        var chord = Chord(target: [.leftControl, .leftOption], relevant: .relevant)
        #expect(run(&chord, [(.leftControl, .leftControl), ([.leftControl, .leftOption], .leftOption),
                             ([.leftControl, .leftOption, .leftShift], .leftShift),
                             ([.leftControl, .leftOption], .leftShift), (.leftOption, .leftControl), ([], .leftOption)])
            == [.none, .pressed, .cancelled, .none, .none, .none])
    }

    @Test func aMissedReleaseDoesNotFireLater() {
        var chord = Chord(target: [.function, .leftControl], relevant: .relevant)
        #expect(run(&chord, [(.function, .function), ([.function, .leftControl], .leftControl),
                             (.leftControl, .leftControl), ([], .leftControl)]) == [.none, .pressed, .cancelled, .none])
    }

    @Test func keysHeldAtRegistrationAreIgnored() {
        var chord = Chord(target: [.leftControl, .leftOption], relevant: .relevant,
                          held: [.leftControl, .leftOption, .leftShift])
        #expect(run(&chord, [([.leftControl, .leftOption], .leftShift), (.leftOption, .leftControl), ([], .leftOption)])
            == [.none, .none, .none])
        #expect(run(&chord, [(.leftControl, .leftControl), ([.leftControl, .leftOption], .leftOption),
                             (.leftControl, .leftOption), ([], .leftControl)]) == [.none, .pressed, .none, .fired])
    }

    @Test func aStartReadOfAModifierNobodyHoldsDoesNotSpoilTheFirstPress() {
        var chord = Chord(target: [.function, .leftControl], relevant: .relevant, held: .command)
        let tap: [Step] = [(.function, .function), ([.function, .leftControl], .leftControl),
                           (.function, .leftControl), ([], .function)]
        #expect(run(&chord, tap) == [.none, .pressed, .none, .fired])
        #expect(chord.takeCorrectedStartRead() == .command)
        #expect(chord.takeCorrectedStartRead() == nil)
    }

    @Test func aModifierReallyDownAtTheStartStillSpoilsThePress() {
        var chord = Chord(target: [.function, .leftControl], relevant: .relevant, held: .command)
        #expect(run(&chord, [([.command, .function], .function), ([.command, .function, .leftControl], .leftControl),
                             ([.command, .function], .leftControl), (.command, .function), ([], .command)])
            == [.none, .none, .none, .none, .none])
        #expect(chord.takeCorrectedStartRead() == nil)
    }

    @Test func leftAndRightKeysAreDifferentFlags() {
        var chord = Chord(target: [.leftControl, .leftOption], relevant: .relevant)
        #expect(run(&chord, [(.leftControl, .leftControl), ([.leftControl, .rightOption], .rightOption)]) == [.none, .none])
        #expect(chord.isPressed == false)
    }
}
