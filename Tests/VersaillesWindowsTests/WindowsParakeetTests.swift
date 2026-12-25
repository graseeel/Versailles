import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
#if os(Windows)
@testable import VersaillesWindows
#else
@testable import VersaillesLinux
#endif

@Suite struct WindowsParakeetTests {
    static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

    /// `ParakeetOpening` has no words in it, so what is read is what was heard.
    static let withoutAnOpening = "es-ES"

    static func chunk(_ values: [Int16], format: AudioFormat = format) -> AudioChunk {
        AudioChunk(format: format, data: values.withUnsafeBufferPointer { Data(buffer: $0) }, hostTimeNanos: 0)
    }

    static func heard(locale: String = "pt-BR", by hear: @escaping @Sendable ([Float]) async throws -> String) async throws -> [Transcript] {
        let provider = WindowsParakeetProvider(hear: { ParakeetReading(text: try await hear($0)) }, reserve: Reserve())
        let session = try await provider.makeSession(locale: locale, format: format)
        try await session.append(chunk([0, 9_000, -9_000]))
        try await session.finishInput()
        await session.cancel()
        return try await session.transcripts.reduce(into: []) { $0.append($1) }
    }

    @Test func parakeetAnswersFirst() async throws {
        let heard = try await Self.heard { _ in "minimiza tudo" }
        #expect(heard.map(\.text) == ["minimiza tudo"])
        #expect(heard.first?.isFinal == true)
        #expect(heard.first?.providerID == "windows-parakeet")
    }

    @Test func theOtherRecognizerTakesTheSameAudioWhenItFails() async throws {
        let heard = try await Self.heard { _ in throw VersaillesError.providerUnavailable("loading") }
        #expect(heard.map(\.text) == ["reserva 6"])
    }

    @Test func aLanguageItDoesNotKnowGoesToTheOther() async throws {
        #expect(try await Self.heard(locale: "ja-JP") { _ in "?" }.map(\.text) == ["reserva 6"])
    }

    @Test func noWordsIsNotAFailure() async throws {
        #expect(try await Self.heard { _ in "" }.map(\.text) == [""])
    }

    @Test func channelsBecomeOne() {
        let stereo = AudioFormat(sampleRate: 48_000, channelCount: 2, encoding: .pcmInt16)
        let samples = WindowsParakeet.mono([Self.chunk([16_384, 0, -16_384, -16_384], format: stereo)], channels: 2)
        #expect(samples == [0.25, -0.5])
    }

    @Test func withoutAnotherRecognizerItStillHears() async throws {
        let alone = WindowsParakeetProvider(hear: { _ in ParakeetReading(text: "abre o YouTube") }, reserve: nil)
        let session = try await alone.makeSession(locale: "pt-BR", format: Self.format)
        try await session.append(Self.chunk([9_000]))
        try await session.finishInput()
        await session.cancel()
        #expect(try await session.transcripts.reduce(into: []) { $0.append($1.text) } == ["abre o YouTube"])
        await #expect(throws: VersaillesError.self) { try await alone.makeSession(locale: "ja-JP", format: Self.format) }
    }

    @Test func withoutAnotherRecognizerAFailureIsTold() async throws {
        let alone = WindowsParakeetProvider(hear: { _ in throw VersaillesError.providerUnavailable("broken") }, reserve: nil)
        let session = try await alone.makeSession(locale: "pt-BR", format: Self.format)
        try await session.append(Self.chunk([9_000]))
        await #expect(throws: VersaillesError.self) { try await session.finishInput() }
    }

    @Test func aWordInAnotherAlphabetIsWrittenInOurs() async throws {
        #expect(try await Self.heard { _ in "Версай." }.map(\.text) == ["Versai."])
        #expect(WindowsParakeet.inLetters(of: "pt-BR", "Olá, João – ação") == "Olá, João – ação")
        #expect(WindowsParakeet.inLetters(of: "ru-RU", "Версай") == "Версай")
    }

    @Test func aShortSoundIsReadAfterWordsOfItsLanguageWhichAreLeftOut() async throws {
        let opening = [Float](repeating: 0.1, count: 16_000), short = [Float](repeating: 0.2, count: 8_000)
        let read = try await ParakeetOpening.read(short, after: opening) { sound in
            #expect(sound.count == 27_200 && sound.first == 0.1 && sound.last == 0.2)
            return ParakeetReading(text: "Tudo bem. Para tudo.", wordMarks: [1_000, 9_000, 19_900, 23_200, 27_200])
        }
        #expect(read.text == "Para tudo." && read.wordMarks == [700, 4_000, 8_000])
        #expect(try await ParakeetOpening.read(short, after: opening) { _ in ParakeetReading(text: "Tudo bem.", wordMarks: [0, 9_000, 16_000]) }.text == "")
        // Long enough by itself, or with nothing that tells the two apart: it is read alone.
        let long = [Float](repeating: 0.2, count: ParakeetOpening.longest)
        for sound in [long, short] {
            let alone = try await ParakeetOpening.read(sound, after: opening) { ParakeetReading(text: $0.count == sound.count ? "alone" : "with it") }
            #expect(alone.text == "alone")
        }
    }

    /// In an open conversation: ten seconds of what is left of a film, and then somebody.
    @Test func whatComesLongBeforeTheVoiceIsNotRead() async throws {
        let room = [Float](repeating: 0.002, count: 160_000), voice = [Float](repeating: 0.2, count: 16_000)
        let read = try await ParakeetOpening.read(room + voice, after: []) { sound in
            #expect(sound.count == 24_000)
            return ParakeetReading(text: "Abre a janela.", wordMarks: [8_000, 12_000, 14_000, 24_000])
        }
        #expect(read.wordMarks == [160_000, 164_000, 166_000, 176_000])
        // Somebody who speaks low at first is heard from the start.
        #expect(ParakeetOpening.beforeTheVoice(in: voice.map { $0 / 10 } + voice) == 0)
        #expect(ParakeetOpening.beforeTheVoice(in: []) == 0)
    }

    @Test func eachWordHasTheMomentItWasSaid() {
        let reading = WindowsParakeet.reading(" abre o YouTube\n0.08 0.4 1.2 ", of: 24_000)
        #expect(reading.text == "abre o YouTube")
        #expect(reading.wordMarks == [2_560, 7_680, 20_480, 24_000])
        #expect(WindowsParakeet.reading("\n", of: 100).wordMarks.isEmpty)
    }

    // MARK: A microphone open for minutes

    /// 100 ms of a voice, or of a quiet room.
    private static func sound(_ isVoice: Bool) -> AudioChunk { chunk([Int16](repeating: isVoice ? 6_000 : 10, count: 1_600)) }

    /// Waits for what a reading under way will write, without a clock.
    private static func settled(_ readings: Readings, _ count: Int) async {
        while await readings.count < count { await Task.yield() }
        for _ in 0..<200 { await Task.yield() }
    }

    @Test func aSentenceEndsByItselfAndTheNextStartsFromNothing() async throws {
        let readings = Readings(["para", "para", "role para cima", "role para cima"])
        let session = try await ParakeetSentences(hear: { await readings.read($0) }).makeSession(locale: Self.withoutAnOpening, format: Self.format)
        for expected in [1, 3] {
            for _ in 0..<5 { try await session.append(Self.sound(true)) }
            for _ in 0..<3 { try await session.append(Self.sound(false)) }
            await Self.settled(readings, expected)
            for _ in 0..<5 { try await session.append(Self.sound(false)) }
            await Self.settled(readings, expected + 1)
        }
        await session.cancel()
        let heard = try await session.transcripts.reduce(into: [Transcript]()) { $0.append($1) }
        #expect(heard.map(\.text) == ["para", "para", "role para cima", "role para cima"])
        #expect(heard.map(\.isFinal) == [false, true, false, true])
        // The second one has only its own sound.
        #expect(await readings.lengths.allSatisfy { $0 <= 13 * 1_600 })
    }

    @Test func silenceIsForgottenWithoutBeingRead() async throws {
        let readings = Readings(["para"])
        let session = try await ParakeetSentences(hear: { await readings.read($0) }).makeSession(locale: Self.withoutAnOpening, format: Self.format)
        for _ in 0..<350 { try await session.append(Self.sound(false)) }
        #expect(await readings.count == 0)
        for _ in 0..<5 { try await session.append(Self.sound(true)) }
        try await session.finishInput()
        await session.cancel()
        // Of the 35 s there are at most the last ten.
        #expect(await readings.lengths.allSatisfy { $0 <= 168_000 })
        #expect(try await session.transcripts.reduce(into: []) { $0.append($1.text) }.last == "para")
    }
}

/// Answers with the next text of a list, and notes how much sound came.
private actor Readings {
    private var texts: [String]
    private(set) var lengths: [Int] = []
    var count: Int { lengths.count }
    init(_ texts: [String]) { self.texts = texts }
    func read(_ samples: [Float]) -> ParakeetReading {
        lengths.append(samples.count)
        return ParakeetReading(text: texts.count > 1 ? texts.removeFirst() : texts.first ?? "")
    }
}

/// Answers with how many bytes it was given.
private struct Reserve: SpeechToTextProvider {
    let id = ProviderID(rawValue: "reserve")
    let kind = ProviderKind.speechToText
    let displayName = "Reserve"
    let capabilities: Set<Capability> = [.speechToText]
    func supportedLocales() async -> [String] { ["pt-BR", "ja-JP"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession { Session() }

    private actor Session: SpeechToTextSession {
        private var bytes = 0
        private let pair = AsyncThrowingStream<Transcript, Error>.makeStream()
        nonisolated var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }
        func append(_ chunk: AudioChunk) { bytes += chunk.data.count }
        func finishInput() {
            pair.continuation.yield(Transcript(id: UUID(), text: "reserva \(bytes)", isFinal: true, locale: "pt-BR", confidence: nil,
                                               startedAt: Date(), updatedAt: Date(), providerID: "reserve"))
        }
        func cancel() { pair.continuation.finish() }
    }
}
