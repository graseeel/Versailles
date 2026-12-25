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

    @Test("a sound shorter than a second is read with silence after it, as on the Mac", arguments: [16_000, 48_000])
    func aShortSoundIsFilledToOneSecond(rate: Int) async throws {
        let given = Locked<[[Float]]>([])
        var hooks = FakeNativeState().hooks
        hooks.read = { _, samples, _ in
            given.update { $0.append(samples) }
            return .init(text: "para", confidence: nil, wordMarks: [0, samples.count], wordMinLogProbs: nil)
        }
        let engine = WindowsParakeet(folder: URL(fileURLWithPath: "fake"), keepLoaded: { true }, personalWords: { PersonalWords() }, hooks: hooks)
        let format = AudioFormat(sampleRate: Double(rate), channelCount: 1, encoding: .pcmInt16)
        for frames in [rate / 2, rate * 2] {
            let said = [Int16](repeating: 8_192, count: frames)
            #expect(try await engine.words(in: [Self.chunk(said, format: format)]) == "para")
        }
        let half = try #require(given.value.first), long = try #require(given.value.last)
        #expect(half == [Float](repeating: 0.25, count: rate / 2) + [Float](repeating: 0, count: rate / 2))
        #expect(long == [Float](repeating: 0.25, count: rate * 2))
        #expect(try await engine.read([Float](repeating: 0.25, count: 8_000)).wordMarks == [0, 8_000])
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

    @Test func shortcutPrewarmingLoadsTheLocalModelThroughTheProvider() async {
        let state = FakeNativeState()
        let engine = WindowsParakeet(
            folder: URL(fileURLWithPath: "C:\\fake-v49-prewarm"),
            idleTimeout: .milliseconds(60), keepLoaded: { false }, hooks: state.hooks
        )
        let provider = WindowsParakeetProvider(inference: engine, reserve: nil)
        #expect((provider as any SpeechToTextProvider) is any SpeechPrewarming)
        await (provider as any SpeechPrewarming).prepareForListening(locale: "pt-BR")
        #expect(state.loads == 1 && engine.isLoaded)
        await (provider as any SpeechPrewarming).prepareForListening(locale: "pt-BR")
        #expect(state.loads == 1, "a model already in memory is not loaded again")
        await pollWhile(every: .milliseconds(10)) { state.unloads < 1 }
        #expect(!engine.isLoaded)
        await (provider as any SpeechPrewarming).prepareForListening(locale: "pt-BR")
        #expect(state.loads == 2 && state.unloads == 1 && engine.isLoaded)
    }

    @Test func idleUnloadReleasesModelAndReloadsOnNextUse() async throws {
        let state = FakeNativeState()
        let engine = WindowsParakeet(
            folder: URL(fileURLWithPath: "C:\\fake-v49"),
            idleTimeout: .milliseconds(60),
            keepLoaded: { false },
            hooks: state.hooks
        )
        #expect(await engine.waitUntilLoaded())
        #expect(state.loads == 1 && state.unloads == 0 && engine.isLoaded && engine.hasUnloadScheduled)
        await pollWhile(every: .milliseconds(10)) { state.unloads < 1 }
        #expect(state.unloads == 1 && !engine.isLoaded && !engine.hasUnloadScheduled)
        let text = try await engine.words(in: [Self.loudChunk(frames: 1_600, endNanos: 100_000_000)])
        #expect(text == "olá" && state.loads == 2 && engine.isLoaded && engine.hasUnloadScheduled)
    }

    @Test func keepLoadedPreventsIdleUnloadAndResidencyChangeAppliesImmediately() async throws {
        let state = FakeNativeState()
        state.keep = true
        let engine = WindowsParakeet(
            folder: URL(fileURLWithPath: "C:\\fake-v49-keep"),
            idleTimeout: .milliseconds(60),
            keepLoaded: { state.keep },
            hooks: state.hooks
        )
        #expect(await engine.waitUntilLoaded())
        #expect(!engine.hasUnloadScheduled)
        try await Task.sleep(for: .milliseconds(150))
        #expect(state.unloads == 0 && engine.isLoaded)

        // Turning it off arms the one-shot unload.
        state.keep = false
        engine.residencyChanged()
        #expect(engine.hasUnloadScheduled)
        await pollWhile(every: .milliseconds(10)) { state.unloads < 1 }
        #expect(state.unloads == 1 && !engine.isLoaded)

        // Reload, arm unload, then turn keepLoaded back on to cancel it.
        _ = try await engine.words(in: [Self.loudChunk(frames: 1_600, endNanos: 100_000_000)])
        #expect(engine.hasUnloadScheduled)
        state.keep = true
        engine.residencyChanged()
        #expect(!engine.hasUnloadScheduled)
        try await Task.sleep(for: .milliseconds(150))
        #expect(state.unloads == 1 && engine.isLoaded)
    }

    @Test func personalWordsSoundFixerReplacesMisheardUncertainNamesOnly() {
        let list = PersonalWords(["Discord", "GitHub", "Supabase"])
        // Uncertain mishearing -> fixed, preserving punctuation.
        #expect(PersonalWordsSoundFixer.fix("abre o discorde, por favor.", words: list, wordMinLogProbs: [-0.01, -0.02, -0.60, -0.01, -0.01])
                == "abre o Discord, por favor.")
        // Confident similar word ("discorda") -> untouched.
        #expect(PersonalWordsSoundFixer.fix("ela discorda disso", words: list, wordMinLogProbs: [-0.01, -0.01, -0.01])
                == "ela discorda disso")
        // Split proper name -> joined and fixed when uncertain.
        #expect(PersonalWordsSoundFixer.fix("vai pro git hub", words: list, wordMinLogProbs: [-0.01, -0.01, -0.4, -0.3])
                == "vai pro GitHub")
        // Short common word must not turn into a personal name.
        #expect(PersonalWordsSoundFixer.fix("aumenta o som", words: PersonalWords(["Zoom"])) == "aumenta o som")
        // Tie between two personal words -> untouched.
        let tied = PersonalWords(["Marla", "Marli"])
        #expect(PersonalWordsSoundFixer.fix("liga pra marle", words: tied, wordMinLogProbs: [-0.01, -0.01, -0.8]) == "liga pra marle")
    }

    @Test func heardLanguageUsesWindowsDetectorConservatively() {
        let brazilian = HeardLanguage.spoken(preferredLanguages: ["pt-BR"], locale: "pt-BR")
        // Unambiguously foreign phrases (none of Windows ELS candidates match pt/en).
        #expect(HeardLanguage.isForeign("Va bene così", spoken: brazilian))
        #expect(HeardLanguage.isForeign("Да, конечно", spoken: brazilian))
        #expect(HeardLanguage.isForeign("Ναι", spoken: brazilian))
        #expect(HeardLanguage.isForeign("Versailles, c'est pas vrai", spoken: brazilian))
        // Real Portuguese/English orders and foreign titles must never be discarded.
        #expect(!HeardLanguage.isForeign("Role a página para baixo.", spoken: brazilian))
        #expect(!HeardLanguage.isForeign("Toca La Vie en Rose", spoken: brazilian))
        #expect(!HeardLanguage.isForeign("Scroll the page down", spoken: brazilian))
        #expect(!HeardLanguage.isForeign("Abre o Spotify", spoken: brazilian))
        #expect(!HeardLanguage.isForeign("Escreve merci beaucoup pour tout", spoken: brazilian))
        // Language enabled by the person is accepted.
        let withItalian = HeardLanguage.spoken(preferredLanguages: ["pt-BR", "it-IT"], locale: "pt-BR")
        #expect(!HeardLanguage.isForeign("Va bene così", spoken: withItalian))
    }

    @Test func wordsEndpointSeesPausesFromWindowsParakeetProvider() async throws {
        // Complete utterance gets marked pause via ParakeetSpeechSession; WordsEndpoint uses marksPauses=true.
        let engine = FakeTranscriber(reading: ParakeetReading(text: "abre as notas", confidence: 0.9, wordMarks: [0, 3_200, 8_000]))
        let provider = WindowsParakeetProvider(inference: engine, reserve: nil)
        let session = try await provider.makeSession(locale: "pt-BR", format: Self.format)
        #expect(session.marksPauses)
        var it = session.transcripts.makeAsyncIterator()
        try await session.append(Self.chunk([Int16](repeating: 30, count: 1_600)))
        try await session.append(Self.loudChunk(frames: 8_000, endNanos: 500_000_000))
        try await session.append(Self.chunk([Int16](repeating: 30, count: 3_200)))
        let pausePartial = try #require(try await it.next())
        #expect(!pausePartial.isFinal && pausePartial.endsSegment)
        await session.cancel()
    }

    private static func loudChunk(frames: Int, endNanos: UInt64) -> AudioChunk {
        let samples = (0..<frames).map { Int16(9_000 * sin(Double($0) * 2 * .pi * 220 / 16_000)) }
        return AudioChunk(format: format, data: samples.withUnsafeBufferPointer { Data(buffer: $0) }, hostTimeNanos: endNanos)
    }
}

private final class FakeNativeState: @unchecked Sendable {
    private let lock = NSLock()
    private var _loads = 0
    private var _unloads = 0
    private var _keep = false
    private let token = UnsafeMutableRawPointer(bitPattern: 0x1234)!

    var loads: Int { lock.withLock { _loads } }
    var unloads: Int { lock.withLock { _unloads } }
    var keep: Bool {
        get { lock.withLock { _keep } }
        set { lock.withLock { _keep = newValue } }
    }

    var hooks: WindowsParakeet.Hooks {
        WindowsParakeet.Hooks(
            load: { [self] _, _ in
                lock.withLock { _loads += 1 }
                return token
            },
            lastFault: { 0 },
            unload: { [self] handle in
                if handle != nil { lock.withLock { _unloads += 1 } }
            },
            read: { _, samples, _ in
                WindowsParakeet.NativeResult(text: "olá", confidence: 0.9, wordMarks: [0, samples.count], wordMinLogProbs: [-0.01])
            }
        )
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
