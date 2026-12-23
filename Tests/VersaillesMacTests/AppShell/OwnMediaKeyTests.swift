import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import VersaillesMac

/// "Pausa o vídeo" while the person still holds the shortcut: Versailles sends the play/pause media key itself.
/// That key is the agent's own and must not cancel the hold. A media key the person presses still does.
@Suite("AppShell own media key during a hold")
@MainActor
struct OwnMediaKeyTests {
    private static let fn: CGKeyCode = 0x3F, control: CGKeyCode = 0x3B

    @MainActor private final class Harness {
        var system: NSEvent.ModifierFlags = []
        var signals: [ModifierChord.Signal] = []
        var monitor: ModifierChordMonitor!

        init() {
            monitor = ModifierChordMonitor(target: [.function, .control], systemModifiers: { [unowned self] in system },
                                           pressedMouseButtons: { 0 },
                                           releaseCheckInterval: .seconds(60)) { [unowned self] in signals.append($0) }
        }

        func person(_ key: CGKeyCode, _ flags: NSEvent.ModifierFlags) throws {
            system = flags
            let event = try #require(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true))
            event.type = .flagsChanged
            event.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
            monitor.receive(.flagsChanged, event)
        }

        func pressChord() throws {
            try person(OwnMediaKeyTests.fn, [.function])
            try person(OwnMediaKeyTests.control, [.function, .control])
        }
    }

    /// A play/pause media key event (`NX_SYSDEFINED`, subtype 8), as the keyboard sends it.
    private static func mediaKey(processID: Int32?, tagged: Bool) throws -> CGEvent {
        let ns = try #require(NSEvent.otherEvent(
            with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: 0xA00),
            timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: (16 << 16) | (0xA << 8), data2: -1
        ))
        let event = try #require(ns.cgEvent)
        if let processID { event.setIntegerValueField(.eventSourceUnixProcessID, value: Int64(processID)) }
        if tagged { event.setIntegerValueField(.eventSourceUserData, value: CGInputMapping.defaultAgentEventTag) }
        return event
    }

    private static let systemDefined = CGEventType(rawValue: 14)!

    @Test func theAgentsOwnMediaKeyDoesNotCancelTheHold() throws {
        let harness = Harness()
        try harness.pressChord()
        // Sent by this process; the agent's tag may not survive on a system media event.
        let own = try Self.mediaKey(processID: ProcessInfo.processInfo.processIdentifier, tagged: false)
        harness.monitor.receive(Self.systemDefined, own)
        #expect(harness.signals == [.pressed], "the agent's own play/pause must not cancel the hold")
        try harness.person(Self.control, [.function])
        try harness.person(Self.fn, [])
        #expect(harness.signals == [.pressed, .fired])
    }

    @Test func aTaggedMediaKeyDoesNotCancelTheHold() throws {
        let harness = Harness()
        try harness.pressChord()
        harness.monitor.receive(Self.systemDefined, try Self.mediaKey(processID: nil, tagged: true))
        #expect(harness.signals == [.pressed])
    }

    @Test func thePersonsMediaKeyStillCancelsTheHold() throws {
        let harness = Harness()
        try harness.pressChord()
        harness.monitor.receive(Self.systemDefined, try Self.mediaKey(processID: 0, tagged: false))
        #expect(harness.signals == [.pressed, .cancelled])
    }
}
