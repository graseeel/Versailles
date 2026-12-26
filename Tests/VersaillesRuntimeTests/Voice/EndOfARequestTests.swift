import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// The request ends when the person stops, with somebody typing or a television on in a quiet room.
@Suite("The end of a request over the sounds of a quiet room")
struct EndOfARequestTests {
    typealias Sound = (level: Float, from: Int, to: Int)
    private static let rate = 4_000
    /// The last word ends here.
    private static let lastWord = 2_500

    private static func voice(_ level: Float) -> [Sound] { [(level, 1_000, 1_400), (level, 1_480, 1_900), (level, 1_980, lastWord)] }
    private static func keys(_ perSecond: Int, _ level: Float = 0.015) -> [Sound] {
        let every = 1_000 / perSecond
        return (0..<(7_000 / every)).map { (level, 500 + $0 * every, 540 + $0 * every) }
    }
    /// Syllables of 180 ms with gaps of 70 ms, and a pause every 3 s.
    private static func television(_ level: Float = 0.012) -> [Sound] {
        (0..<26).filter { $0 % 12 != 11 }.map { (level, 500 + $0 * 250, 680 + $0 * 250) }
    }

    private static let length = 7_000
    /// The noise of every run, from -1 to 1: always the same, so it is made once for the hundreds of runs.
    private static let hiss: [Float] = {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        return (0..<length * rate / 1_000).map { _ in
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Float(state >> 40) / Float(1 << 24) * 2 - 1
        }
    }()

    /// Uniform noise at each level, in chunks of `step` ms.
    private static func chunks(noise: Float, _ sounds: [Sound], step: Int) -> some Sequence<(at: Int, chunk: AudioChunk)> {
        // The level of each ms, looked for once and not at every sample. Where two sounds meet, the last one is heard.
        var levels = [Float](repeating: noise, count: length)
        for sound in sounds {
            for ms in max(sound.from, 0)..<max(min(sound.to, length), sound.from, 0) { levels[ms] = max(sound.level, noise) }
        }
        let loudness = Float(3).squareRoot(), perMs = rate / 1_000
        return (0..<length / step).lazy.map { index in
            let data = (index * step * perMs..<(index + 1) * step * perMs).map { sample -> Int16 in
                Int16(hiss[sample] * levels[sample / perMs] * loudness * 32_767)
            }.withUnsafeBytes { Data($0) }
            let at = (index + 1) * step
            return (at, AudioChunk(format: AudioFormat(sampleRate: Double(rate), channelCount: 1, encoding: .pcmInt16), data: data,
                                   hostTimeNanos: UInt64(at) * 1_000_000))
        }
    }

    /// Ms from the last word to the end; nil when there was none in the 4.5 s after it. `words`: as `VoicePipeline` joins both,
    /// with the request written 100 ms after it was said, or what is `written` and when; whether the recognizer marks pauses.
    private func end(noise: Float, _ sounds: [Sound], step: Int = 100, words marksPauses: Bool? = nil,
                     written: [Int: String] = [lastWord + 100: "Abre o Safari."]) -> Int? {
        var detector = VoiceEndpointingDetector()
        var words = WordsEndpoint(marksPauses: marksPauses ?? false)
        for (at, chunk) in Self.chunks(noise: noise, sounds, step: step) {
            if marksPauses != nil, let text = written[at] {
                words.hear(Transcript(id: UUID(), text: text, isFinal: false, locale: "pt-BR", startedAt: Date(),
                                      updatedAt: Date(), providerID: "test"))
            }
            if case .endpointReached = detector.ingest(chunk) { return at - Self.lastWord }
            if words.ends(after: .milliseconds(step), in: detector.background) { return at - Self.lastWord }
        }
        return nil
    }

    private static let rooms: [Float] = [0.0005, 0.003]
    private static let behind: [(name: String, sounds: [Sound])] = [
        ("nothing", []), ("2 keys", keys(2)), ("3 keys", keys(3)), ("5 keys", keys(5)), ("television", television()),
    ]

    @Test("a voice of every day ends as in silence", arguments: rooms, [20, 100])
    func anOrdinaryVoice(noise: Float, step: Int) throws {
        for (name, sounds) in Self.behind {
            let end = try #require(end(noise: noise, sounds + Self.voice(0.05), step: step), "\(name): never")
            #expect((600...900).contains(end), "\(name): \(end) ms")
        }
    }

    @Test("a low voice ends in silence, and only there", arguments: rooms, [20, 100])
    func aLowVoice(noise: Float, step: Int) throws {
        let end = try #require(end(noise: noise, Self.voice(0.0126), step: step))
        #expect((600...900).contains(end))
        // Half a second between two words.
        let paused: [Sound] = [(0.0126, 700, 1_200), (0.0126, 1_700, 1_900), (0.0126, 2_380, Self.lastWord)]
        let afterPauses = try #require(self.end(noise: noise, paused, step: step))
        #expect((600...900).contains(afterPauses), "the pause between two words is not the end")
    }

    @Test("keys behind a low voice do not start its silence over", arguments: rooms, [2, 3, 5])
    func aLowVoiceAndKeys(noise: Float, perSecond: Int) throws {
        let end = try #require(end(noise: noise, Self.keys(perSecond) + Self.voice(0.0126)))
        #expect((600...1_000).contains(end), "\(end) ms")
    }

    @Test("a low voice under other sounds ends by its words", arguments: rooms, [false, true])
    func aLowVoiceUnderOtherSounds(noise: Float, marksPauses: Bool) throws {
        for (name, sounds) in Self.behind {
            let end = try #require(end(noise: noise, sounds + Self.voice(0.0126), words: marksPauses), "\(name): never")
            #expect((600...2_000).contains(end), "\(name): \(end) ms")
        }
    }

    /// "Send an e-mail to Ana… er… saying I'll be late": the recognizer writes nothing for the "er", and the next words 1 s
    /// after they began.
    @Test("who hums and pauses is still speaking", arguments: [false, true], [20, 100])
    func anErAndAPause(marksPauses: Bool, step: Int) {
        for (name, sounds) in Self.behind {
            var cut: [String] = []
            for hum in stride(from: 0, through: 1_200, by: 200) {
                for pause in stride(from: 200, through: 600, by: 100) {
                    let back = Self.lastWord + hum + pause, text = "Manda um e-mail pra Ana."
                    let speech = Self.voice(0.05) + [(0.04, Self.lastWord, Self.lastWord + hum), (0.05, back, back + 1_500)]
                    let end = end(noise: 0.0005, sounds + speech, step: step, words: marksPauses,
                                  written: [Self.lastWord + 300: text, back + 1_000: text + " dizendo que vou me atrasar."])
                    if let end, end < back + 1_500 - Self.lastWord { cut.append("\(hum)+\(pause)") }
                }
            }
            #expect(cut.isEmpty, "\(name): \(cut)")
        }
    }

    /// Louder than what counts as silence, and still no person who goes on.
    @Test("hard keys and a loud television do not pass for the person", arguments: rooms, [false, true])
    func loudSoundsBehind(noise: Float, marksPauses: Bool) throws {
        // Something falls and rolls, and typing goes on once it is quiet.
        let late = [(0.03, Self.lastWord, Self.lastWord + 900)] + Self.keys(3, 0.05).filter { $0.from > Self.lastWord + 1_150 }
        for (name, sounds) in [("keys", Self.keys(3, 0.03)), ("keys as loud as the voice", Self.keys(3, 0.05)), ("later keys", late),
                               ("television", Self.television(0.025))] {
            let end = try #require(end(noise: noise, sounds + Self.voice(0.05), words: marksPauses), "\(name): never")
            #expect((600...2_000).contains(end), "\(name): \(end) ms")
        }
    }

    private func starts(called: Float?, noise: Float, _ sounds: [Sound]) -> Bool {
        var detector = VoiceEndpointingDetector()
        detector.expectVoice(like: called)
        // As the pipeline does for each turn.
        detector.reset()
        return Self.chunks(noise: noise, sounds, step: 100).contains { if case .userSpeechStarted = detector.ingest($0.chunk) { true } else { false } }
    }

    @Test("after a call, what is much lower than it is no request", arguments: rooms)
    func theVoiceOfTheCall(noise: Float) {
        #expect(!starts(called: 0.05, noise: noise, Self.television()))
        #expect(starts(called: 0.05, noise: noise, Self.voice(0.05)))
        #expect(starts(called: 0.0126, noise: noise, Self.voice(0.0126)))
        #expect(starts(called: 0.5, noise: noise, Self.voice(0.03)), "never more than the ordinary floor")
    }
}
