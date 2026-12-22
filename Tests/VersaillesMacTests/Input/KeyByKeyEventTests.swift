import CoreGraphics
import Foundation
import os
import Testing
import VersaillesCore
@testable import VersaillesMac
import VersaillesPlatform

/// Outside a text field the executor sends one `.typeText` per character (Calculator reads only the first character
/// of an event). Each must reach the system as one press and one release that carry that character, whole.
/// The events are collected: nothing reaches the system.
@Suite("One key event per character")
struct KeyByKeyEventTests {
    private struct Key: Equatable, Sendable {
        var type: CGEventType.RawValue
        var text: String
    }

    private final class Recorder: Sendable {
        private let keys = OSAllocatedUnfairLock(initialState: [Key]())
        var recorded: [Key] { keys.withLock { $0 } }

        func post(_ event: CGEvent) {
            var length = 0
            var units = [UniChar](repeating: 0, count: 20)
            event.keyboardGetUnicodeString(maxStringLength: units.count, actualStringLength: &length, unicodeString: &units)
            let key = Key(type: event.type.rawValue, text: String(decoding: units.prefix(length), as: UTF16.self))
            keys.withLock { $0.append(key) }
        }
    }

    @Test func eachCharacterIsOnePressAndOneRelease() async throws {
        let recorder = Recorder()
        let driver = CGEventInputDriver(canPost: { true }, modifierState: { [] }, sink: { recorder.post($0) })
        let keys = ["4", "7", "*", "1", "2", "=", "ã", "👍🏽"]
        for key in keys { try await driver.execute(.typeText(key)) }
        #expect(recorder.recorded == keys.flatMap {
            [Key(type: CGEventType.keyDown.rawValue, text: $0), Key(type: CGEventType.keyUp.rawValue, text: $0)]
        })
    }
}
