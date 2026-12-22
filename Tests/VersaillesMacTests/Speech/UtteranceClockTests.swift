import Foundation
import Testing
import VersaillesCore
@testable import VersaillesMac

@Suite("When the words were heard")
struct UtteranceClockTests {
    @Test func aSampleIsCountedBackFromTheEndOfItsChunk() {
        var clock = UtteranceClock(rate: 16_000)
        clock.append(1_600, endingAt: 1_100_000_000)
        clock.append(1_600, endingAt: 1_500_000_000)  // held for 0.3 s on its way
        #expect(clock.times(ofSamples: [0, 1_599, 1_600, 2_400]) == [1_000_000_000, 1_099_937_500, 1_400_000_000, 1_450_000_000])
        #expect(clock.times(ofSamples: []) == nil)
        #expect(clock.times(ofSamples: [3_200]) == [1_500_000_000], "its end")
        #expect(clock.times(ofSamples: [100, 3_201]) == nil, "not of this utterance")
        clock.removeAll()
        #expect(clock.times(ofSamples: [0]) == nil)
    }

    private struct Timed: ParakeetTranscribing {
        func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) { ("sem hora", nil) }
        func read(_ samples: [Float]) async throws -> ParakeetReading {
            ParakeetReading(text: "abre as notas", confidence: 0.9, wordMarks: [1_280, samples.count - 320, samples.count])
        }
    }

    @Test("a final of Parakeet says when each word was heard, by the chunks of its own utterance")
    func parakeet() async throws {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let session = ParakeetSpeechSession(locale: "pt-BR", format: format, providerID: "parakeet-local", inference: Timed())
        let collected = Task { var all: [Transcript] = []; for try await item in session.transcripts { all.append(item) }; return all }
        for end in [2, 3, 7] as [UInt64] {
            try await session.append(AudioChunk(format: format, data: Data(count: 3_200 * 2), hostTimeNanos: end * 1_000_000_000))
            if end != 2 { try await session.finishInput() }
        }
        await session.cancel()
        let finals = try await collected.value
        #expect(finals.map(\.text) == ["abre as notas", "abre as notas"])
        #expect(finals.map(\.wordTimes) == [[1_880_000_000, 2_980_000_000, 3_000_000_000], [6_880_000_000, 6_980_000_000, 7_000_000_000]])
    }

    @Test func theTimesFollowTheWordsOfApple() {
        var words = AppleTranscriptAccumulator()
        _ = words.ingest("abre", isFinal: false, words: [0.2..<0.5])
        _ = words.ingest("abre as", isFinal: false, words: [0.2..<0.5, 0.5..<0.7])
        #expect(words.wordMarks == [0.2, 0.5, 0.7])
        _ = words.ingest("abre as notas", isFinal: true, words: [0.2..<0.5, 0.5..<0.7, 0.7..<1.2])
        _ = words.ingest(" agora", isFinal: false, words: [1.4..<1.8])
        #expect(words.wordMarks == [0.2, 0.5, 0.7, 1.4, 1.8])
        words.reset()
        #expect(words.wordMarks.isEmpty)
    }

    @Test func theTimesAreNeverWrittenDown() throws {
        var words = Transcript(id: UUID(), text: "abre", isFinal: true, locale: "pt-BR", startedAt: .distantPast, updatedAt: .distantPast,
                               providerID: "test", wordTimes: [1, 2])
        words.measured = .room
        let data = try JSONEncoder().encode(words), written = String(decoding: data, as: UTF8.self)
        #expect(!written.contains("wordTimes") && !written.contains("measured"))
        let read = try JSONDecoder().decode(Transcript.self, from: data)
        #expect(read.wordTimes == nil && read.measured == nil)
    }
}
