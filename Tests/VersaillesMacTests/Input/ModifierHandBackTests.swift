import CoreGraphics
import Foundation
import os
import Testing
import VersaillesCore
@testable import VersaillesMac
import VersaillesPlatform

/// After its own shortcut, the agent hands the modifier state back to what it was.
///
/// Measured on the test Mac, 20/12/2026 (`the probe data directory`): a key event the agent posts with
/// explicit flags (Cmd+N: Command) becomes the modifier state of the whole system, both `CGEventSource` tables and
/// the key table included, and stays so until the person's next real modifier change. With nobody holding
/// anything, the system went on saying Command was down after Cmd+N; the next letter typed would then be a
/// shortcut. A tagged flagsChanged carrying the earlier flags puts everything back.
@Suite("Input modifier state handed back after the agent's keys")
struct ModifierHandBackTests {
    /// Every event the driver posted, in order, and its tag. Nothing reaches the system.
    private final class Sink: Sendable {
        private let events = OSAllocatedUnfairLock(initialState: [(Posted, Int64)]())
        func append(_ event: CGEvent) {
            let posted = Posted(type: event.type.rawValue, keyCode: event.getIntegerValueField(.keyboardEventKeycode),
                                flags: event.flags.intersection(CGEventInputDriver.modifierMask).rawValue)
            let tag = event.getIntegerValueField(.eventSourceUserData)
            events.withLock { $0.append((posted, tag)) }
        }
        var posted: [Posted] { events.withLock { $0.map(\.0) } }
        var tags: [Int64] { events.withLock { $0.map(\.1) } }
    }

    /// The system's modifier state as the driver reads it.
    private final class SystemState: Sendable {
        private let flags = OSAllocatedUnfairLock(initialState: CGEventFlags())
        var value: CGEventFlags {
            get { flags.withLock { $0 } }
            set { flags.withLock { $0 = newValue } }
        }
    }

    private struct Posted: Equatable, Sendable, CustomStringConvertible {
        var type: CGEventType.RawValue
        var keyCode: Int64
        var flags: CGEventFlags.RawValue
        var description: String { "type=\(type) key=\(keyCode) flags=\(String(flags, radix: 16))" }
    }

    private static let fnControl: CGEventFlags = [.maskSecondaryFn, .maskControl]
    private static let keyDown = CGEventType.keyDown.rawValue, keyUp = CGEventType.keyUp.rawValue
    private static let flagsChanged = CGEventType.flagsChanged.rawValue
    private static let command: Int64 = 0x37, shift: Int64 = 0x38, control: Int64 = 0x3B, n: Int64 = 0x2D

    private func driver(_ state: SystemState, _ sink: Sink) -> CGEventInputDriver {
        CGEventInputDriver(canPost: { true }, modifierState: { state.value }, sink: { sink.append($0) })
    }

    private func posted(_ sink: Sink) -> [Posted] { sink.posted }

    /// The case met in practice: the person holds Fn+Control to talk while Versailles presses Cmd+N in Notes.
    @Test func cmdNWhileThePersonHoldsFnControlGivesTheirKeysBack() async throws {
        let state = SystemState(), sink = Sink()
        state.value = Self.fnControl
        try await driver(state, sink).execute(.press(KeyCombo(key: "n", modifiers: [.command])))
        #expect(posted(sink) == [
            Posted(type: Self.keyDown, keyCode: Self.n, flags: CGEventFlags.maskCommand.rawValue),
            Posted(type: Self.keyUp, keyCode: Self.n, flags: CGEventFlags.maskCommand.rawValue),
            // Command comes up, and the flags are the person's own again.
            Posted(type: Self.flagsChanged, keyCode: Self.command, flags: Self.fnControl.rawValue),
        ])
        #expect(sink.tags.allSatisfy { $0 == CGInputMapping.defaultAgentEventTag })
    }

    /// Nobody holds anything: after Cmd+N the system must not go on believing Command is down.
    @Test func cmdNWithNothingHeldLetsCommandGo() async throws {
        let state = SystemState(), sink = Sink()
        try await driver(state, sink).execute(.press(KeyCombo(key: "n", modifiers: [.command])))
        #expect(posted(sink).last == Posted(type: Self.flagsChanged, keyCode: Self.command, flags: 0))
        #expect(posted(sink).count == 3)
    }

    /// Each modifier only the agent had comes up in turn; the last event carries exactly the earlier state.
    @Test func everyModifierOfTheShortcutComesUp() async throws {
        let state = SystemState(), sink = Sink()
        try await driver(state, sink).execute(.press(KeyCombo(key: "t", modifiers: [.command, .shift])))
        #expect(Array(posted(sink).dropFirst(2)) == [
            Posted(type: Self.flagsChanged, keyCode: Self.command, flags: CGEventFlags.maskShift.rawValue),
            Posted(type: Self.flagsChanged, keyCode: Self.shift, flags: 0),
        ])
    }

    /// A key without modifiers wipes the person's own modifiers from the system state: they are put back.
    @Test func aPlainKeyWhileThePersonHoldsControlPutsControlBack() async throws {
        let state = SystemState(), sink = Sink()
        state.value = .maskControl
        try await driver(state, sink).execute(.press(KeyCombo(key: "return")))
        #expect(Array(posted(sink).dropFirst(2)) == [
            Posted(type: Self.flagsChanged, keyCode: Self.control, flags: CGEventFlags.maskControl.rawValue),
        ])
    }

    /// Nothing differs, nothing extra is posted: a plain key with nothing held, or the person's own Command.
    @Test func nothingToHandBackPostsNothingMore() async throws {
        let state = SystemState(), sink = Sink()
        try await driver(state, sink).execute(.press(KeyCombo(key: "return")))
        #expect(posted(sink).count == 2)
        let held = SystemState(), heldSink = Sink()
        held.value = .maskCommand
        try await driver(held, heldSink).execute(.press(KeyCombo(key: "n", modifiers: [.command])))
        #expect(posted(heldSink).count == 2)
    }

    /// Typing posts its chunks with no flags: a person holding Control gets it back after the text.
    @Test func typingWhileThePersonHoldsControlPutsControlBack() async throws {
        let state = SystemState(), sink = Sink()
        state.value = .maskControl
        try await driver(state, sink).execute(.typeText("ok"))
        #expect(posted(sink).last == Posted(type: Self.flagsChanged, keyCode: Self.control,
                                            flags: CGEventFlags.maskControl.rawValue))
        let plain = SystemState(), plainSink = Sink()
        try await driver(plain, plainSink).execute(.typeText("ok"))
        #expect(posted(plainSink).allSatisfy { $0.type == Self.keyDown || $0.type == Self.keyUp })
    }

    /// macOS applies posted events a little later (measured: still the earlier state right after posting, the new
    /// one ~30 ms on). A second shortcut that starts meanwhile can read the agent's own Command: that is not the
    /// person's state, and the state handed back stays the person's.
    @Test func aShortcutRightAfterAnotherKeepsThePersonsState() async throws {
        let state = SystemState(), sink = Sink()
        state.value = Self.fnControl
        let driver = driver(state, sink)
        try await driver.execute(.press(KeyCombo(key: "n", modifiers: [.command])))
        // The first Cmd+N is half applied: the system says Command.
        state.value = .maskCommand
        try await driver.execute(.press(KeyCombo(key: "t", modifiers: [.command])))
        #expect(posted(sink).last == Posted(type: Self.flagsChanged, keyCode: Self.command, flags: Self.fnControl.rawValue))
    }

    /// Long after the agent's Cmd+N, Command down is the person's own key: a Cmd+T then leaves it down.
    @Test func muchLaterTheSameModifiersAreThePersons() async throws {
        let state = SystemState(), sink = Sink()
        let driver = driver(state, sink)
        try await driver.execute(.press(KeyCombo(key: "n", modifiers: [.command])))
        #expect(posted(sink).count == 3)
        try await Task.sleep(for: CGEventInputDriver.echoWindow + .milliseconds(100))
        state.value = .maskCommand
        try await driver.execute(.press(KeyCombo(key: "t", modifiers: [.command])))
        #expect(posted(sink).count == 5, "nothing to hand back: the person holds the Command the shortcut needs")
    }
}
