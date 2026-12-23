import AppKit
import CoreGraphics
import Testing
@testable import VersaillesMac

/// Field feedback, 20/12/2026 21h14: holding Fn+Control, he said "abre as notas, crie uma nova nota e escreve uma lista de
/// compras". Versailles' own Cmd+N ended the listening 381 ms later ("chord release lost; the keys are up"), while
/// he still held the keys and still spoke the list.
///
/// Measured on his Mac the same night (`the probe data directory`): a key event the agent posts with
/// explicit flags (Cmd+N: Command) becomes the modifier state of the whole system. `NSEvent.modifierFlags`, both
/// `CGEventSource.flagsState` tables and even `keyState` report Command, and Control up, until the person's next
/// real modifier change. So the monitor feeds these tests the same thing: real `CGEvent`s through `receive`, and
/// what the system then reports.
@Suite("AppShell hold kept during the agent's own keys", .timeLimit(.minutes(3)))
@MainActor
struct HoldDuringAgentActionTests {
    private static let fn: CGKeyCode = 0x3F, control: CGKeyCode = 0x3B, command: CGKeyCode = 0x37, n: CGKeyCode = 0x2D

    /// What the system reports, and every signal the monitor sent.
    @MainActor private final class Harness {
        var system: NSEvent.ModifierFlags = []
        /// The mouse buttons down, one bit each. Never the real ones: somebody may click while the tests run.
        var buttons = 0
        var signals: [ModifierChord.Signal] = []
        var monitor: ModifierChordMonitor!

        init() {
            monitor = ModifierChordMonitor(target: [.function, .control], systemModifiers: { [unowned self] in system },
                                           pressedMouseButtons: { [unowned self] in buttons },
                                           releaseCheckInterval: .milliseconds(10)) { [unowned self] in signals.append($0) }
        }

        /// The person's own modifier key: no agent tag. macOS updates its state with it.
        func person(_ key: CGKeyCode, _ flags: NSEvent.ModifierFlags) throws {
            system = flags
            monitor.receive(.flagsChanged, try HoldDuringAgentActionTests.event(key, .flagsChanged, flags, tagged: false))
        }

        /// The agent's own event, as `CGEventInputDriver` posts it (tagged). For a key, macOS then reports its flags.
        func agent(_ key: CGKeyCode, _ type: CGEventType, _ flags: NSEvent.ModifierFlags) throws {
            monitor.receive(type, try HoldDuringAgentActionTests.event(key, type, flags, tagged: true))
            system = flags
        }

        func pressChord() throws {
            try person(HoldDuringAgentActionTests.fn, [.function])
            try person(HoldDuringAgentActionTests.control, [.function, .control])
        }
    }

    private static func event(_ key: CGKeyCode, _ type: CGEventType, _ flags: NSEvent.ModifierFlags,
                              tagged: Bool) throws -> CGEvent {
        let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true))
        event.type = type
        event.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
        if tagged { event.setIntegerValueField(.eventSourceUserData, value: CGInputMapping.defaultAgentEventTag) }
        return event
    }

    /// About thirty release checks: far past the two the old monitor needed to give up on the keys.
    private func waitChecks() async {
        try? await Task.sleep(for: .milliseconds(300))
    }

    /// Waits for the release checks to end the hold. Under the whole suite's load the main actor can be busy far
    /// longer than a few checks, so this waits for the signal itself, with no deadline of its own.
    private func waitForRelease(_ harness: Harness) async {
        await waitWhile(every: .milliseconds(10)) { harness.signals.last != .fired }
    }

    @Test func theAgentsCommandNDoesNotEndAHold() async throws {
        let harness = Harness()
        try harness.pressChord()
        #expect(harness.signals == [.pressed])
        // Versailles presses Cmd+N in Notes while the person still holds Fn+Control and talks.
        try harness.agent(Self.n, .keyDown, [.command])
        await waitChecks()
        #expect(harness.signals == [.pressed], "the agent's own Cmd+N must not end the hold")
        // Only letting go ends it.
        try harness.person(Self.control, [.function])
        try harness.person(Self.fn, [])
        #expect(harness.signals == [.pressed, .fired])
    }

    /// Typing posts its chunks with no flags: the system then says nothing is held, and that is the agent's too.
    @Test func theAgentsTypingDoesNotEndAHold() async throws {
        let harness = Harness()
        try harness.pressChord()
        try harness.agent(0x00, .keyDown, [])
        await waitChecks()
        #expect(harness.signals == [.pressed])
        try harness.person(Self.fn, [.control])
        try harness.person(Self.control, [])
        #expect(harness.signals == [.pressed, .fired])
    }

    /// The driver hands the person's modifiers back after its shortcut (a tagged flagsChanged with the flags from
    /// before): the hold goes on, and the release ends it.
    @Test func theStateHandedBackAfterTheShortcutKeepsTheHold() async throws {
        let harness = Harness()
        try harness.pressChord()
        try harness.agent(Self.n, .keyDown, [.command])
        try harness.agent(Self.command, .flagsChanged, [.function, .control])
        await waitChecks()
        #expect(harness.signals == [.pressed])
        try harness.person(Self.control, [.function])
        try harness.person(Self.fn, [])
        #expect(harness.signals == [.pressed, .fired])
    }

    /// Fn+Control pressed to adjust a drag belongs to the drag, not to Versailles.
    @Test func draggingInterruptsTheShortcut() throws {
        let harness = Harness()
        // The button is down before the first key: the chord never counts.
        harness.buttons = 1
        try harness.pressChord()
        try harness.person(Self.control, [.function])
        try harness.person(Self.fn, [])
        #expect(harness.signals.isEmpty)
        // It goes down between the two keys: what was pressed is called off, and letting go sends nothing.
        harness.signals = []
        harness.buttons = 0
        try harness.person(Self.fn, [.function])
        harness.buttons = 1
        try harness.person(Self.control, [.function, .control])
        #expect(harness.signals == [.pressed, .cancelled])
        try harness.person(Self.control, [.function])
        try harness.person(Self.fn, [])
        #expect(harness.signals == [.pressed, .cancelled])
        // The drag is over: the shortcut works again.
        harness.signals = []
        harness.buttons = 0
        try harness.pressChord()
        try harness.person(Self.control, [.function])
        try harness.person(Self.fn, [])
        #expect(harness.signals == [.pressed, .fired])
    }

    /// The fallback still works: a release the tap never saw (secure input) after the agent's key. The person's real
    /// release rewrites the system state, which then differs from the agent's keystroke.
    @Test func aReleaseTheTapMissedAfterTheAgentsKeyStillEndsTheHold() async throws {
        let harness = Harness()
        try harness.pressChord()
        try harness.agent(Self.n, .keyDown, [.command])
        await waitChecks()
        harness.system = []
        await waitForRelease(harness)
        #expect(harness.signals == [.pressed, .fired])
    }

    /// Without any agent event, a release the tap missed still ends the hold, as before.
    @Test func aLostReleaseStillEndsTheHold() async throws {
        let harness = Harness()
        try harness.pressChord()
        harness.system = [.function]
        await waitForRelease(harness)
        #expect(harness.signals == [.pressed, .fired])
    }

    /// The person's next real modifier change makes the system state theirs again: from then on it counts.
    @Test func aRealModifierChangeAfterTheAgentsKeyMakesTheStateCountAgain() async throws {
        let harness = Harness()
        try harness.pressChord()
        try harness.agent(Self.n, .keyDown, [.command])
        // The person lets go of Control and holds Fn a moment: the release starts, and the tap saw it.
        try harness.person(Self.control, [.function])
        // The tap then misses Fn's release (secure input); the system says nothing is held.
        harness.system = []
        await waitForRelease(harness)
        #expect(harness.signals == [.pressed, .fired])
    }

    /// The agent's own events never count as the person's: not as a key joining the chord, nor as its release.
    @Test func theAgentsOwnModifierEventsNeverPressOrReleaseTheChord() async throws {
        let harness = Harness()
        try harness.agent(Self.fn, .flagsChanged, [.function])
        try harness.agent(Self.control, .flagsChanged, [.function, .control])
        #expect(harness.signals.isEmpty, "the agent's own Fn+Control is not the person's shortcut")
        try harness.pressChord()
        try harness.agent(Self.command, .flagsChanged, [])
        await waitChecks()
        #expect(harness.signals == [.pressed])
    }
}
