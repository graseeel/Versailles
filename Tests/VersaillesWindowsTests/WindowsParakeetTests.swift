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

    static func chunk(_ values: [Int16], format: AudioFormat = format) -> AudioChunk {
        AudioChunk(format: format, data: values.withUnsafeBufferPointer { Data(buffer: $0) }, hostTimeNanos: 0)
    }

    static func heard(locale: String = "pt-BR", by hear: @escaping @Sendable ([AudioChunk]) async throws -> String) async throws -> [Transcript] {
        let provider = WindowsParakeetProvider(hear: hear, reserve: Reserve())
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
        #expect(try await Self.heard { _ in "" }.isEmpty)
    }

    @Test func channelsBecomeOne() {
        let stereo = AudioFormat(sampleRate: 48_000, channelCount: 2, encoding: .pcmInt16)
        let samples = WindowsParakeet.mono([Self.chunk([16_384, 0, -16_384, -16_384], format: stereo)], channels: 2)
        #expect(samples == [0.25, -0.5])
    }

    @Test func withoutAnotherRecognizerItStillHears() async throws {
        let alone = WindowsParakeetProvider(hear: { _ in "abre o YouTube" }, reserve: nil)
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
