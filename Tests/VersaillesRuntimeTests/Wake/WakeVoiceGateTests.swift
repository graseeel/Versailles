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
        #expect(feed(&gate, level: 0.001, for: .milliseconds(200), from: &now).isEmpty)
        #expect(feed(&gate, level: 0.1, for: .milliseconds(200), from: &now).isEmpty)
        #expect(feed(&gate, level: 0.001, for: .milliseconds(600), from: &now) == [.voiceEnded])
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
