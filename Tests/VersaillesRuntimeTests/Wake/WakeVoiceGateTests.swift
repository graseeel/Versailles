import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

private let format16k = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

/// 20 ms of 16 kHz mono PCM16: 640 bytes.
private func chunk(_ marker: UInt8 = 0) -> AudioChunk {
    AudioChunk(format: format16k, data: Data(repeating: marker, count: 640), hostTimeNanos: 0)
}

@Suite("WakeVoiceGate")
struct WakeVoiceGateTests {
    /// Feeds `level` for `duration` in 20 ms buffers; returns the changes seen.
    private func feed(_ gate: inout WakeVoiceGate, level: Float, for duration: Duration, from start: inout ContinuousClock.Instant) -> [WakeGateEvent] {
        var events: [WakeGateEvent] = []
        var elapsed: Duration = .zero
        while elapsed < duration {
            if let event = gate.process(level: level, at: start) { events.append(event) }
            start += .milliseconds(20)
            elapsed += .milliseconds(20)
        }
        return events
    }

    @Test func silenceNeverOpensTheGate() {
        var gate = WakeVoiceGate()
        var now = ContinuousClock.now
        #expect(feed(&gate, level: 0.002, for: .seconds(60), from: &now).isEmpty)
        #expect(!gate.isVoiceActive)
    }

    @Test func voiceOpensAndClosesTheGate() {
        var gate = WakeVoiceGate()
        var now = ContinuousClock.now
        _ = feed(&gate, level: 0.003, for: .seconds(1), from: &now)
        #expect(feed(&gate, level: 0.1, for: .milliseconds(400), from: &now) == [.voiceStarted])
        // A short dip inside a word does not end it.
        #expect(feed(&gate, level: 0.001, for: .milliseconds(140), from: &now).isEmpty)
        #expect(feed(&gate, level: 0.1, for: .milliseconds(200), from: &now).isEmpty)
        #expect(feed(&gate, level: 0.001, for: .milliseconds(600), from: &now) == [.voicePaused, .voiceEnded])
    }

    // MARK: A pause

    @Test("a pause is told once the room is all there is, whatever the size of the buffers", arguments: [10, 20, 80, 85, 93])
    func aPause(step: Int) throws {
        // The voice ends in the middle of a buffer.
        for left in stride(from: 0, to: step, by: 10) {
            var gate = WakeVoiceGate(), told: Int?, ended: Int?, endedBefore: Int?
            var before = WakeVoiceGate(configuration: WakeVoiceGateConfiguration(settle: .seconds(1)))
            let start = ContinuousClock.now
            for index in 1...(4_000 / step) {
                let end = index * step, voiced = max(0, min(step, 2_000 + left - (end - step)))
                let level: Float = end - step < 1_000 ? 0.003 : (0.1 * Float(voiced) / Float(step)) + 0.003
                if before.process(level: level, at: start + .milliseconds(end)) == .voiceEnded { endedBefore = end - 2_000 - left }
                switch gate.process(level: level, at: start + .milliseconds(end)) {
                case .voicePaused: told = end - 2_000 - left
                case .voiceEnded: ended = end - 2_000 - left
                default: break
                }
            }
            #expect((160...290).contains(try #require(told)), "\(told ?? 0) ms after the voice")
            #expect(ended != nil && ended == endedBefore, "the end is where it was")
        }
    }

    @Test("a voice too low to count is no pause", arguments: [Float(0.006), 0.009, 0.05])
    func aLowWord(level: Float) {
        var gate = WakeVoiceGate()
        var now = ContinuousClock.now
        _ = feed(&gate, level: 0.003, for: .seconds(1), from: &now)
        _ = feed(&gate, level: 0.1, for: .milliseconds(600), from: &now)
        #expect(feed(&gate, level: 0.003, for: .milliseconds(80), from: &now).isEmpty)
        #expect(!feed(&gate, level: level, for: .milliseconds(100), from: &now).contains(.voicePaused))
        #expect(feed(&gate, level: 0.003, for: .milliseconds(200), from: &now).contains(.voicePaused))
        #expect(feed(&gate, level: level, for: .milliseconds(40), from: &now) == [.voiceWentOn])
    }

    @Test("after a request that ran at the pause, one short word is a voice; later it is a click", arguments: [(200, true), (520, false)])
    func aShortWord(after silence: Int, isHeard: Bool) {
        var gate = WakeVoiceGate()
        var now = ContinuousClock.now
        _ = feed(&gate, level: 0.003, for: .seconds(1), from: &now)
        gate.goesOnUntil = now + .milliseconds(500)
        gate.reset()
        #expect(feed(&gate, level: 0.003, for: .milliseconds(silence), from: &now).isEmpty)
        #expect(feed(&gate, level: 0.1, for: .milliseconds(80), from: &now) == (isHeard ? [.voiceStarted] : []))
    }

    @Test func theRiseAfterAPauseEndsIt() {
        var gate = WakeVoiceGate()
        var now = ContinuousClock.now
        _ = feed(&gate, level: 0.003, for: .seconds(1), from: &now)
        _ = feed(&gate, level: 0.1, for: .milliseconds(600), from: &now)
        #expect(feed(&gate, level: 0.003, for: .milliseconds(300), from: &now) == [.voicePaused])
        let events = feed(&gate, level: 0.1, for: .milliseconds(400), from: &now)
        #expect(events.first == .voiceWentOn)
        #expect(events.count == 2, "and then the start of new speech, as before")
        #expect(feed(&gate, level: 0.003, for: .milliseconds(300), from: &now) == [.voicePaused], "each pause is told")
    }

    @Test("with a television on there is no pause to act on")
    func aTelevision() {
        var gate = WakeVoiceGate()
        var now = ContinuousClock.now
        // Syllables of 180 ms with gaps of 80, under the person's voice.
        for _ in 0..<20 {
            _ = feed(&gate, level: 0.012, for: .milliseconds(180), from: &now)
            _ = feed(&gate, level: 0.003, for: .milliseconds(80), from: &now)
        }
        _ = feed(&gate, level: 0.1, for: .milliseconds(600), from: &now)
        for _ in 0..<20 {
            #expect(!feed(&gate, level: 0.012, for: .milliseconds(180), from: &now).contains(.voicePaused))
            #expect(!feed(&gate, level: 0.003, for: .milliseconds(80), from: &now).contains(.voicePaused))
        }
    }

    @Test func aClickIsNotVoice() {
        var gate = WakeVoiceGate()
        var now = ContinuousClock.now
        _ = feed(&gate, level: 0.003, for: .seconds(1), from: &now)
        #expect(feed(&gate, level: 0.5, for: .milliseconds(60), from: &now).isEmpty)
        #expect(feed(&gate, level: 0.003, for: .milliseconds(500), from: &now).isEmpty)
    }

    @Test func theFloorFollowsAQuietRoomButHasACeiling() {
        var gate = WakeVoiceGate()
        var now = ContinuousClock.now
        // A steady fan just under the onset level raises the floor slowly but never past the cap.
        _ = feed(&gate, level: 0.011, for: .seconds(120), from: &now)
        #expect(gate.noiseFloor > 0.004)
        #expect(gate.noiseFloor <= gate.configuration.maximumNoiseFloor)
        // Speech louder than the room still opens it.
        #expect(feed(&gate, level: 0.2, for: .milliseconds(300), from: &now) == [.voiceStarted])
    }

    @Test("the end of speech is heard over a fan, soon after the last word", arguments: [Float(0.0126), 0.02, 0.03])
    func theEndOfSpeechOverAFan(fan: Float) {
        var gate = WakeVoiceGate()
        var now = ContinuousClock.now
        _ = feed(&gate, level: fan, for: .seconds(4), from: &now)
        #expect(!gate.isVoiceActive)
        for _ in 0..<12 {
            _ = feed(&gate, level: fan * 6, for: .milliseconds(180), from: &now)
            #expect(gate.isVoiceActive)
            #expect(!feed(&gate, level: fan * 1.2, for: .milliseconds(80), from: &now).contains(.voiceEnded))
        }
        #expect(feed(&gate, level: fan, for: .milliseconds(700), from: &now) == [.voicePaused, .voiceEnded])
    }

    @Test func aLongSentenceWithNoGapIsNotTakenForNoise() {
        var gate = WakeVoiceGate()
        var now = ContinuousClock.now
        _ = feed(&gate, level: 0.003, for: .seconds(2), from: &now)
        #expect(feed(&gate, level: 0.1, for: .seconds(20), from: &now) == [.voiceStarted])
    }

    @Test func somebodyLouderThanASoundThatGoesOnIsANewStart() {
        var gate = WakeVoiceGate()
        var now = ContinuousClock.now
        // A sound that swings too much to be taken for the room.
        for _ in 0..<60 {
            _ = feed(&gate, level: 0.05, for: .milliseconds(160), from: &now)
            _ = feed(&gate, level: 0.02, for: .milliseconds(160), from: &now)
        }
        #expect(gate.isVoiceActive)
        let began = now
        // The low part of the sound may count as a pause, which ends first.
        let rises = feed(&gate, level: 0.15, for: .milliseconds(400), from: &now).filter { $0 != .voiceWentOn }
        guard case .voiceRose(let rise)? = rises.first else {
            Issue.record("the start was not heard")
            return
        }
        #expect(rise.kind == .loudest)
        #expect(rise.since >= began - .milliseconds(40) && rise.since <= began + .milliseconds(20))
    }

    @Test func nonsenseLevelsAreIgnored() {
        var gate = WakeVoiceGate()
        var now = ContinuousClock.now
        #expect(feed(&gate, level: .nan, for: .seconds(1), from: &now).isEmpty)
        #expect(feed(&gate, level: -1, for: .seconds(1), from: &now).isEmpty)
    }

    // MARK: Pre-roll

    @Test func preRollKeepsAboutTheLastSecond() {
        var buffer = WakePreRollBuffer(capacity: .milliseconds(1_000))
        for index in 0..<200 { buffer.append(chunk(UInt8(index % 256))) }
        #expect(buffer.duration >= .milliseconds(1_000))
        #expect(buffer.duration <= .milliseconds(1_020))
        #expect(buffer.byteCount <= 640 * 51)
        let drained = buffer.drain()
        #expect(drained.last?.data.first == 199)
        #expect(buffer.isEmpty)
    }

    @Test func preRollIgnoresEmptyChunks() {
        var buffer = WakePreRollBuffer()
        buffer.append(AudioChunk(format: format16k, data: Data(), hostTimeNanos: 0))
        #expect(buffer.isEmpty)
    }

    // MARK: Cost at rest

    /// What the portable side spends per hour of dormant listening: one gate step and one
    /// pre-roll append per 20 ms buffer. Prints the figure for the report; fails only if it
    /// is wildly off (a debug build on a slow CI machine stays far below the bound).
    @Test func restCostPerHourIsNegligible() {
        var gate = WakeVoiceGate()
        var buffer = WakePreRollBuffer()
        let frame = chunk()
        var now = ContinuousClock.now
        let buffersPerHour = 3_600 * 50
        let clock = ContinuousClock()
        let elapsed = clock.measure {
            for index in 0..<buffersPerHour {
                buffer.append(frame)
                _ = gate.process(level: index % 97 == 0 ? 0.006 : 0.003, at: now)
                now += .milliseconds(20)
            }
        }
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        let cpuShare = seconds / 3_600 * 100
        print("wake rest cost: \(buffersPerHour) buffers in \(elapsed) → \(String(format: "%.5f", cpuShare))% of one core; pre-roll \(buffer.byteCount) bytes")
        #expect(seconds < 30)
        #expect(!gate.isVoiceActive)
        #expect(buffer.byteCount <= 640 * 51)
    }
}
