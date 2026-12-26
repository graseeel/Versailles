import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("VoiceEndpointingDetector: a word said very low")
struct LowVoiceEndpointingTests {
    private static let rate = 16_000

    /// What the detector says of `noise` with each `sound` (level, from, to, in ms) over it, in chunks of 100 ms.
    private func events(noise: Float, _ sounds: [(level: Float, from: Int, to: Int)], millis: Int = 3_000,
                        configuration: VoiceEndpointingConfiguration = .default) -> [VoiceActivityEvent] {
        // Looked for once per ms and not at every sample. Where two sounds meet, the last one is heard.
        let levels = (0..<millis).map { ms in sounds.last { ms >= $0.from && ms < $0.to }.map { max($0.level, noise) } ?? noise }
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        let samples = (0..<Self.rate * millis / 1_000).map { index -> Float in
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            // Uniform noise: its level is its peak over the square root of three.
            return (Float(state >> 40) / Float(1 << 24) * 2 - 1) * levels[index * 1_000 / Self.rate] * Float(3).squareRoot()
        }
        var detector = VoiceEndpointingDetector(configuration: configuration)
        return stride(from: 0, to: samples.count, by: Self.rate / 10).compactMap { start in
            let data = samples[start..<start + Self.rate / 10].map { Int16($0 * 32_767) }.withUnsafeBytes { Data($0) }
            return detector.ingest(AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
                                              data: data, hostTimeNanos: UInt64(start) * 62_500 + 100_000_000))
        }
    }
    private func started(_ events: [VoiceActivityEvent]) -> Bool {
        events.contains { if case .userSpeechStarted = $0 { true } else { false } }
    }
    private func ended(_ events: [VoiceActivityEvent]) -> Bool {
        events.contains { if case .endpointReached = $0 { true } else { false } }
    }

    @Test("one low word starts and ends the turn", arguments: [(Float(0.0251), Float(0.003)), (0.0126, 0.003), (0.0126, 0.0005)])
    func oneLowWord(level: Float, noise: Float) {
        let heard = events(noise: noise, [(level, 1_000, 1_300)])
        #expect(started(heard) && ended(heard))
        #expect(!started(events(noise: noise, [])))
    }

    @Test("soft keys in a quiet room start nothing", arguments: [Float(0.006), 0.01, 0.018])
    func typing(key: Float) {
        // Eight a second, 40 ms each.
        let keys = (0..<60).map { (level: key, from: 1_000 + $0 * 125, to: 1_040 + $0 * 125) }
        #expect(!started(events(noise: 0.0005, keys, millis: 9_000)))
    }

    @Test func whoeverSpeaksAsTheMicrophoneOpensIsHeardAfterTheFirstGap() {
        let heard = events(noise: 0.0015, [(0.05, 0, 400), (0.05, 480, 900)])
        #expect(started(heard) && ended(heard))
    }

    @Test func aFanThatStartsMeanwhileDoesNotHoldTheTurnOpen() {
        let heard = events(noise: 0.001, [(0.012, 900, 9_000), (0.1, 1_000, 1_500)], millis: 6_000)
        #expect(started(heard) && ended(heard))
    }

    @Test func aNoisyRoomIsJudgedAsBefore() {
        let fixed = VoiceEndpointingConfiguration(quietRoomFactor: .infinity)
        for level in [Float(0.015), 0.03] {
            let sound: [(level: Float, from: Int, to: Int)] = [(level, 1_000, 1_400)]
            #expect(events(noise: 0.0065, sound) == events(noise: 0.0065, sound, configuration: fixed))
        }
    }
}
