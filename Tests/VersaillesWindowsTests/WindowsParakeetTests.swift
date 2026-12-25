import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesWindows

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

    @Test func threadCountIsClampedBetweenTwoAndFour() {
        #expect(WindowsParakeet.threadCount(cores: 1) == 2)
        #expect(WindowsParakeet.threadCount(cores: 2) == 2)
        #expect(WindowsParakeet.threadCount(cores: 4) == 2)
        #expect(WindowsParakeet.threadCount(cores: 6) == 3)
        #expect(WindowsParakeet.threadCount(cores: 8) == 4)
        #expect(WindowsParakeet.threadCount(cores: 16) == 4)
    }

    @Test func onDeviceProviderNeverCallsReserveAndEmitsLivePartialsAndWordTimes() async throws {
        let engine = FakeTranscriber(reading: ParakeetReading(text: "abre as notas", confidence: 0.92, wordMarks: [1_600, 4_800, 9_600]))
        let onDevice = WindowsOnDeviceParakeetProvider(inference: engine)
        #expect((onDevice as any SpeechToTextProvider) is any OnDeviceSpeechRecognizing)
        let withReserve = WindowsParakeetProvider(inference: engine, reserve: Reserve())
        #expect(!((withReserve as any SpeechToTextProvider) is any OnDeviceSpeechRecognizing))

        let session = try await onDevice.makeSession(locale: "pt-BR", format: Self.format)
        #expect(session.marksPauses)
        var iterator = session.transcripts.makeAsyncIterator()
        try await session.append(Self.loudChunk(frames: 8_000, endNanos: 1_000_000_000))
        try await session.append(Self.loudChunk(frames: 8_000, endNanos: 1_500_000_000))
        let partial = try #require(try await iterator.next())
        #expect(!partial.isFinal && partial.text == "abre as notas")
        try await session.finishInput()
        let final = try #require(try await iterator.next())
        #expect(final.isFinal && final.wordTimes == [600_000_000, 800_000_000, 1_100_000_000])
        await session.cancel()

        // Failure on the local-only form surfaces directly and never goes anywhere else.
        let failing = WindowsOnDeviceParakeetProvider(inference: FakeTranscriber(shouldFail: true))
        let failSession = try await failing.makeSession(locale: "pt-BR", format: Self.format)
        try await failSession.append(Self.loudChunk(frames: 1_600, endNanos: 100_000_000))
        await #expect(throws: VersaillesError.self) { try await failSession.finishInput() }
        await failSession.cancel()
        await #expect(throws: VersaillesError.self) { try await failing.makeSession(locale: "ja-JP", format: Self.format) }
    }

    @Test func requestProviderEmitsPartialsAndWordTimesAndCallsReserveOnlyOnFailure() async throws {
        // Silence (empty final) is a valid reading and must NOT leak audio to the reserve.
        let quietReserve = CountingReserve()
        let silent = WindowsParakeetProvider(inference: FakeTranscriber(reading: ParakeetReading(text: "")), reserve: quietReserve)
        let silentSession = try await silent.makeSession(locale: "pt-BR", format: Self.format)
        try await silentSession.append(Self.loudChunk(frames: 1_600, endNanos: 100_000_000))
        try await silentSession.finishInput()
        await silentSession.cancel()
        #expect(try await silentSession.transcripts.reduce(into: []) { $0.append($1) }.isEmpty)
        #expect(await quietReserve.sessions == 0)

        // Normal speech gets partials and word times without calling the reserve.
        let unusedReserve = CountingReserve()
        let live = WindowsParakeetProvider(
            inference: FakeTranscriber(reading: ParakeetReading(text: "abre o notas", confidence: 0.88, wordMarks: [0, 8_000, 16_000])),
            reserve: unusedReserve
        )
        let liveSession = try await live.makeSession(locale: "pt-BR", format: Self.format)
        #expect(liveSession.marksPauses)
        var it = liveSession.transcripts.makeAsyncIterator()
        try await liveSession.append(Self.loudChunk(frames: 16_000, endNanos: 2_000_000_000))
        let partial = try #require(try await it.next())
        #expect(!partial.isFinal && partial.text == "abre o notas")
        try await liveSession.finishInput()
        let final = try #require(try await it.next())
        #expect(final.isFinal && final.wordTimes == [1_000_000_000, 1_500_000_000, 2_000_000_000])
        await liveSession.cancel()
        #expect(await unusedReserve.sessions == 0)

        // Real error falls back to the reserve with the utterance audio.
        let usedReserve = CountingReserve()
        let broken = WindowsParakeetProvider(inference: FakeTranscriber(shouldFail: true), reserve: usedReserve)
        let brokenSession = try await broken.makeSession(locale: "pt-BR", format: Self.format)
        try await brokenSession.append(Self.chunk([0, 9_000, -9_000]))
        try await brokenSession.finishInput()
        await brokenSession.cancel()
        #expect(try await brokenSession.transcripts.reduce(into: []) { $0.append($1.text) } == ["reserva 6"])
        #expect(await usedReserve.sessions == 1)
    }

    @Test func windowsConverterDownsamplesStereo48kHzInto16kHzMono() async throws {
        let stereo48k = AudioFormat(sampleRate: 48_000, channelCount: 2, encoding: .pcmInt16)
        let counter = SampleCountTranscriber()
        let session = ParakeetSpeechSession(locale: "pt-BR", format: stereo48k, providerID: "windows-parakeet", inference: counter)
        let frames = [Int16](repeating: 8_000, count: 4_800 * 2)
        try await session.append(Self.chunk(frames, format: stereo48k))
        try await session.finishInput()
        await session.cancel()
        #expect(await counter.counts == [1_600])
    }

    private static func loudChunk(frames: Int, endNanos: UInt64) -> AudioChunk {
        let samples = (0..<frames).map { Int16(9_000 * sin(Double($0) * 2 * .pi * 220 / 16_000)) }
        return AudioChunk(format: format, data: samples.withUnsafeBufferPointer { Data(buffer: $0) }, hostTimeNanos: endNanos)
    }
}

private struct FakeTranscriber: ParakeetTranscribing {
    var reading = ParakeetReading(text: "")
    var shouldFail = false
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        let result = try await read(samples)
        return (result.text, result.confidence)
    }
    func read(_ samples: [Float]) async throws -> ParakeetReading {
        if shouldFail { throw VersaillesError.providerUnavailable("boom") }
        return reading
    }
}

private actor SampleCountTranscriber: ParakeetTranscribing {
    private(set) var counts: [Int] = []
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        counts.append(samples.count)
        return ("ok", 1.0)
    }
}

private actor CountingReserve: SpeechToTextProvider {
    nonisolated let id = ProviderID(rawValue: "reserve")
    nonisolated let kind = ProviderKind.speechToText
    nonisolated let displayName = "Reserve"
    nonisolated let capabilities: Set<Capability> = [.speechToText]
    private(set) var sessions = 0
    func supportedLocales() async -> [String] { ["pt-BR", "ja-JP"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        sessions += 1
        return ReserveSession()
    }
}

private actor ReserveSession: SpeechToTextSession {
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
