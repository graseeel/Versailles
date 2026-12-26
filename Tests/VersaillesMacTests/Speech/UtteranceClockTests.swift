import Foundation
import Testing
import VersaillesCore
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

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

#if canImport(AVFoundation)
    /// The ranges are the ones the transcriber gave for voices whose pauses were known: `said` is where the voice began.
    @Test("a word of Apple starts where it was said, not where the pause before it did", arguments: [
        (" confirmar", 1.32, 3.60, 2.85), (" confirmar", 1.92, 3.48, 2.68), (" presença", 1.74, 3.36, 2.65), (" no", 3.36, 4.68, 4.29),
        ("Versilles", 1.14, 1.92, 1.00), ("Confirmar", 1.20, 1.74, 1.00), ("Confirm.", 0.96, 2.04, 1.00), ("Pode", 1.02, 1.32, 1.00),
    ])
    func whereAWordOfAppleStarts(word: String, start: Double, end: Double, said: Double) throws {
        let found = try #require(AppleTranscriptAccumulator.word(word, from: start, to: end))
        #expect(abs(found.lowerBound - said) <= 0.21 && found.lowerBound >= start && found.upperBound == end)
    }

    @Test("a pause before \"não\" does not seem to come after it, which would leave \"confirmar\" an answer of its own")
    func thePauseStaysWhereItWas() throws {
        let não = try #require(AppleTranscriptAccumulator.word(" não", from: 0.5, to: 2.3))
        let confirmar = try #require(AppleTranscriptAccumulator.word(" confirmar", from: 2.3, to: 3.1))
        #expect(não.lowerBound > 1.8 && confirmar.lowerBound - não.lowerBound < 1)
    }

    @Test("with a mark, or several words in one range, only the start is known; a mark alone is no word")
    func aRangeThatIsNotOneWord() {
        #expect(AppleTranscriptAccumulator.word(" mandar.", from: 1.38, to: 4.79) == 1.38..<4.79)
        #expect(AppleTranscriptAccumulator.word("Versailles, abre as notas", from: 1, to: 9) == 1..<9)
        #expect(AppleTranscriptAccumulator.word("7", from: 1, to: 1.2) == 1..<1.2)
        #expect(AppleTranscriptAccumulator.word(".", from: 5.58, to: 5.82) == nil)
        #expect(AppleTranscriptAccumulator.word(" ", from: 1, to: 2) == nil)
        #expect(AppleTranscriptAccumulator.word("abre", from: .nan, to: 1) == nil)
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
#endif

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
