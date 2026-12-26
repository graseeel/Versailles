import Foundation
import Testing
import VersaillesCore
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

// Third independent review (21/12/2026): a word said low at the end, and the final that reuses the pause's text.
private actor CountingTranscriber: ParakeetTranscribing {
    private(set) var calls: [Int] = []
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        calls.append(samples.count)
        return ("\(samples.count)", 0.9)
    }
}

@Suite("Pause review: a word said low at the end", .timeLimit(.minutes(5)))
struct LowLastWordTests {
    private static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmFloat32)

    private static func rms(_ samples: ArraySlice<Float>) -> Float {
        samples.isEmpty ? 0 : (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
    }

    /// The loudest 100 ms.
    private static func loudness(_ samples: [Float]) -> Float {
        stride(from: 0, to: max(1, samples.count - 1_600), by: 400).map { rms(samples[$0..<min(samples.count, $0 + 1_600)]) }.max() ?? 0
    }

    private static func scaled(_ samples: [Float], to level: Float) -> [Float] {
        let gain = level / max(loudness(samples), 0.000_001)
        return samples.map { $0 * gain }
    }

    private static func noise(_ count: Int, _ level: Float) -> [Float] {
        var state: UInt64 = 88_172_645_463_325_252
        return (0..<count).map { _ in
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return (Float(state % 2_001) / 1_000 - 1) * level * Float(3).squareRoot()
        }
    }

    private static func tone(_ milliseconds: Int, _ level: Float) -> [Float] {
        (0..<milliseconds * 16).map { level * Float(2).squareRoot() * sin(Float($0) * 2 * .pi * 220 / 16_000) }
    }

    /// Plays the request, `gap` ms of the room, the low word and 200 ms of the room; then the key comes up. Returns whether
    /// the audio the final was read from holds the whole low word.
    private static func finalHoldsTheWord(request: [Float], word: [Float], gap: Int, room: Float) async throws -> Bool {
        var audio = [Float](repeating: 0, count: 4_800) + request
        audio += [Float](repeating: 0, count: gap * 16)
        let end = audio.count + word.count
        audio += word + [Float](repeating: 0, count: 3_200)
        for (index, value) in noise(audio.count, room).enumerated() { audio[index] += value }
        let transcriber = CountingTranscriber()
        let session = ParakeetSpeechSession(locale: "pt-BR", format: format, providerID: "parakeet-local",
                                            inference: transcriber, partials: .standard)
        for start in stride(from: 0, to: audio.count, by: 1_600) {
            let chunk = audio[start..<min(audio.count, start + 1_600)]
            try await session.append(AudioChunk(format: format, data: Array(chunk).withUnsafeBytes { Data($0) }, hostTimeNanos: 0))
            // The fake reads at once: let the partial land before the next 100 ms, as in life.
            try await Task.sleep(for: .microseconds(100))
        }
        try await session.finishInput()
        await session.cancel()
        var final: Transcript?
        for try await item in session.transcripts where item.isFinal { final = item }
        return Int(final?.text ?? "0")! >= end
    }

    /// `voice`: the level of the request. `below`: how many decibels lower the last word is (a whisper is about 20 to 30 lower). The room is
    /// always at least 6 dB lower still, so the word can be heard.
    @Test(arguments: [100, 300, 1_000], [(0.1, 20), (0.1, 28), (0.05, 28), (0.03, 18), (0.03, 24), (0.03, 28)] as [(Float, Int)])
    func aLowNoAtTheEndIsInTheAudioOfTheFinal(gap: Int, sound: (voice: Float, below: Int)) async throws {
        let (voice, below) = sound
        let word = voice * pow(10, -Float(below) / 20)
        let holds = try await Self.finalHoldsTheWord(request: Self.tone(1_200, voice), word: Self.tone(300, word), gap: gap, room: word / 2.5)
        #expect(holds, "voice \(voice), gap \(gap) ms, \(below) dB lower: the final is the text of the pause, without the last word")
    }

    /// The same with recorded voices: `LOW_WORD_AUDIO` is a folder of 16 kHz float WAV files.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["LOW_WORD_AUDIO"] != nil), arguments: [Float(0.1), 0.05, 0.03])
    func recordedVoices(voice: Float) async throws {
        let folder = URL(filePath: ProcessInfo.processInfo.environment["LOW_WORD_AUDIO"]!)
        func wav(_ name: String) throws -> [Float] {
            let data = try Data(contentsOf: folder.appending(path: name + ".wav"))
            let mark = data.range(of: Data("data".utf8))!.upperBound + 4
            var samples = [Float](repeating: 0, count: (data.count - mark) / 4)
            _ = samples.withUnsafeMutableBytes { data[mark...].copyBytes(to: $0) }
            // No silence of the synthesizer's own around the words.
            let first = samples.firstIndex { abs($0) > 0.005 } ?? 0, last = samples.lastIndex { abs($0) > 0.005 } ?? samples.count - 1
            return Array(samples[first...last])
        }
        let words = ["nao", "naoespera", "deixa", "no", "no_whisper", "nowait_whisper"]
        do {
            for below in [18, 24, 30] {
                for above in [10, 20] {
                    var lost = 0, total = 0, names: [String: Int] = [:], gaps: [Int: Int] = [:]
                    let level = voice * pow(10, -Float(below) / 20), room = level * pow(10, -Float(above) / 20)
                    for request in ["pedido1", "pedido2", "pedido3"] {
                        for word in words {
                            for gap in [50, 500] {
                                total += 1
                                if try await !Self.finalHoldsTheWord(request: Self.scaled(wav(request), to: voice),
                                                                     word: Self.scaled(wav(word), to: level), gap: gap, room: room) {
                                    lost += 1; names[word, default: 0] += 1; gaps[gap, default: 0] += 1
                                }
                            }
                        }
                    }
                    print("LOW voice=\(voice) below=\(below)dB aboveRoom=\(above)dB room=\(room) lost=\(lost)/\(total) \(names) gaps=\(gaps)")
                }
            }
        }
    }
}
