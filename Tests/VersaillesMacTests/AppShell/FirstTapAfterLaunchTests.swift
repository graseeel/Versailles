import AppKit
import CoreGraphics
import Testing
@testable import VersaillesMac

// Round 7d (21/12/2026): after the app opened, the first tap of Fn+Control showed its flagsChanged events in the log but
// no "chord pressed"; the second tap armed. The monitor starts from what the system says is down, and the system
// said Command: the flag of another app's synthetic ⌘W, which macOS keeps as its modifier state until the next real
// modifier change (the same effect `HoldDuringAgentActionTests` measured for the agent's own Cmd+N).
@Suite("The first tap after launch arms")
@MainActor
struct FirstTapAfterLaunchTests {
    private static let fn: CGKeyCode = 0x3F, control: CGKeyCode = 0x3B, command: CGKeyCode = 0x37

    @MainActor private final class Harness {
        var system: NSEvent.ModifierFlags
        var signals: [ModifierChord.Signal] = []
        var monitor: ModifierChordMonitor!

        init(systemAtStart: NSEvent.ModifierFlags) {
            system = systemAtStart
            monitor = ModifierChordMonitor(target: [.function, .control], systemModifiers: { [unowned self] in system },
                                           pressedMouseButtons: { 0 },
                                           releaseCheckInterval: .seconds(60)) { [unowned self] in signals.append($0) }
        }

        /// The person's own modifier key; macOS then reports its flags.
        func person(_ key: CGKeyCode, _ flags: NSEvent.ModifierFlags) throws {
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true))
            event.type = .flagsChanged
            event.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
            system = flags
            monitor.receive(.flagsChanged, event)
        }

        func tap() throws {
            try person(FirstTapAfterLaunchTests.fn, [.function])
            try person(FirstTapAfterLaunchTests.control, [.function, .control])
            try person(FirstTapAfterLaunchTests.control, [.function])
            try person(FirstTapAfterLaunchTests.fn, [])
        }
    }

    @Test func aStaleCommandAtLaunchDoesNotSpoilTheFirstTap() throws {
        let harness = Harness(systemAtStart: [.command])
        try harness.tap()
        #expect(harness.signals == [.pressed, .fired])
    }

    @Test func aCleanStartArmsTheFirstTap() throws {
        let harness = Harness(systemAtStart: [])
        try harness.tap()
        #expect(harness.signals == [.pressed, .fired])
    }

    /// Command held for real while the app opened: that press is someone else's shortcut, and only the next one counts.
    @Test func aCommandReallyHeldAtLaunchStillDoesNotArm() throws {
        let harness = Harness(systemAtStart: [.command])
        try harness.person(Self.fn, [.command, .function])
        try harness.person(Self.control, [.command, .function, .control])
        try harness.person(Self.control, [.command, .function])
        try harness.person(Self.fn, [.command])
        try harness.person(Self.command, [])
        #expect(harness.signals.isEmpty)
        try harness.tap()
        #expect(harness.signals == [.pressed, .fired])
    }
}
