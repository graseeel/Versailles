import AppKit
import CoreGraphics
import Foundation
import os
import Testing
import VersaillesCore
@testable import VersaillesMac
import VersaillesPlatform

/// The play/pause media key has no virtual key code: macOS only takes it as a system media event
/// (`NX_SYSDEFINED`, subtype 8). The driver sends it as the keyboard does, down then up, tagged as the agent's.
@Suite("CGEventInputDriver media key")
struct MediaKeyEventTests {
    /// What one posted event carried.
    private struct Posted: Sendable {
        var type: UInt32
        var userData: Int64
        var subtype: Int16?
        var data1: Int?
    }

    private final class Sink: Sendable {
        private let events = OSAllocatedUnfairLock<[Posted]>(initialState: [])
        func post(_ event: CGEvent) {
            let ns = NSEvent(cgEvent: event)
            let posted = Posted(type: event.type.rawValue, userData: event.getIntegerValueField(.eventSourceUserData),
                                subtype: ns?.subtype.rawValue, data1: ns?.data1)
            events.withLock { $0.append(posted) }
        }
        var all: [Posted] { events.withLock { $0 } }
    }

    @Test func playPauseIsSentAsASystemMediaEventDownThenUp() async throws {
        let sink = Sink()
        let driver = CGEventInputDriver(canPost: { true }, modifierState: { [] }, sink: { sink.post($0) })
        try await driver.execute(.press(try KeyCombo(key: "media-play-pause")))

        let events = sink.all
        #expect(events.count == 2)
        for (event, state) in zip(events, [0xA, 0xB]) {
            #expect(event.type == 14, "NX_SYSDEFINED")
            #expect(event.userData == CGInputMapping.defaultAgentEventTag)
            #expect(event.subtype == 8)
            let data1 = try #require(event.data1)
            #expect(data1 >> 16 == 16, "NX_KEYTYPE_PLAY")
            #expect((data1 >> 8) & 0xFF == state)
        }
    }

    @Test func aMediaKeyWithModifiersIsRefusedAndSendsNothing() async throws {
        let sink = Sink()
        let driver = CGEventInputDriver(canPost: { true }, modifierState: { [] }, sink: { sink.post($0) })
        var combo = try KeyCombo(key: "media-play-pause")
        combo.modifiers = [.command]
        await #expect(throws: VersaillesError.self) { try await driver.execute(.press(combo)) }
        #expect(sink.all.isEmpty)
    }

    @Test func theMediaKeyHasNoVirtualKeyCode() {
        #expect(CGInputMapping.keyCode(forKey: "media-play-pause") == nil)
        #expect(CGInputMapping.mediaKeyType(for: .mediaPlayPause) == 16)
        // `NX_KEYTYPE_NEXT`, `_PREVIOUS`, `_SOUND_UP`, `_SOUND_DOWN`, `_MUTE` (IOKit `ev_keymap.h`).
        let others: [(KeyName, Int32)] = [(.mediaNext, 17), (.mediaPrevious, 18), (.volumeUp, 0), (.volumeDown, 1),
                                          (.volumeMute, 7)]
        for (name, type) in others {
            #expect(CGInputMapping.mediaKeyType(for: name) == type)
            #expect(CGInputMapping.keyCode(forKey: name.rawValue) == nil)
        }
        #expect(KeyName.allCases.filter { CGInputMapping.mediaKeyType(for: $0) != nil } == KeyName.allCases.filter(\.isSystemKey))
        #expect(CGInputMapping.mediaKeyType(for: .space) == nil)
    }
}
