import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesTestSupport

// MARK: - Helpers

private let testFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

private func pcmChunk(amplitude: Int16, hostTimeNanos: UInt64, samples: Int = 160) -> AudioChunk {
    var data = Data(capacity: samples * 2)
    for _ in 0..<samples {
        var value = amplitude.littleEndian
        data.append(Data(bytes: &value, count: 2))
    }
    return AudioChunk(format: testFormat, data: data, hostTimeNanos: hostTimeNanos)
}

private func loudChunk(at nanos: UInt64) -> AudioChunk { pcmChunk(amplitude: 12_000, hostTimeNanos: nanos) }
private func silentChunk(at nanos: UInt64) -> AudioChunk { pcmChunk(amplitude: 0, hostTimeNanos: nanos) }

/// `durationNanos` of speech-level audio as 10 ms chunks starting at host time 0,
/// long enough to count as speech under the default minimum speech time.
private func speechRun(durationNanos: UInt64 = 300_000_000) -> [AudioChunk] {
    stride(from: UInt64(0), to: durationNanos, by: 10_000_000).map { loudChunk(at: $0 + 10_000_000) }
}

private func makeTranscript(text: String, isFinal: Bool) -> Transcript {
    Transcript(
        id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR",
        confidence: nil, startedAt: Date(), updatedAt: Date(), providerID: "fake-stt"
    )
}

/// A TTS fake that yields one chunk and stays open until terminated, so
/// playback is genuinely in flight during cancellation and barge-in tests.
private final class SlowTextToSpeech: TextToSpeechProvider, @unchecked Sendable {
    let id = ProviderID(rawValue: "slow-tts")
    let kind = ProviderKind.textToSpeech
    let displayName = "Slow TTS"
    let capabilities: Set<Capability> = [.textToSpeech]

    func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(loudChunk(at: 0))
            continuation.onTermination = { _ in }
        }
    }
}

/// A controllable audio input fake that lets tests push chunks explicitly at
/// exact moments (e.g. only after playback has started), avoiding scheduler races.
private final class ControlledAudioInput: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var chunkContinuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private var levelContinuation: AsyncStream<Float>.Continuation?
    private var stopped = false
    private let levelStream: AsyncStream<Float>

    init() {
        var captured: AsyncStream<Float>.Continuation?
        self.levelStream = AsyncStream<Float>(bufferingPolicy: .bufferingNewest(64)) { cont in
            captured = cont
        }
        self.levelContinuation = captured
    }

    var level: AsyncStream<Float> { levelStream }

    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        AsyncThrowingStream { continuation in
            lock.lock()
            self.chunkContinuation = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.chunkContinuation = nil
                self.lock.unlock()
            }
        }
    }

    func emit(_ chunk: AudioChunk, includeLevel: Bool = true) {
        lock.lock()
        let chunkCont = chunkContinuation
        let levelCont = levelContinuation
        let isStopped = stopped
        lock.unlock()
        guard !isStopped else { return }
        if includeLevel {
            levelCont?.yield(ChunkRMSLevel.level(of: chunk))
        }
        chunkCont?.yield(chunk)
    }

    func finish() {
        lock.lock()
        let chunkCont = chunkContinuation
        let levelCont = levelContinuation
        chunkContinuation = nil
        levelContinuation = nil
        lock.unlock()
        chunkCont?.finish()
        levelCont?.finish()
    }

    func stop() async {
        let (chunkCont, levelCont) = takeContinuationsAndMarkStopped()
        chunkCont?.finish()
        levelCont?.finish()
    }

    private func takeContinuationsAndMarkStopped() -> (
        AsyncThrowingStream<AudioChunk, Error>.Continuation?,
        AsyncStream<Float>.Continuation?
    ) {
        lock.lock()
        defer { lock.unlock() }
        stopped = true
        let chunkCont = chunkContinuation
        let levelCont = levelContinuation
        chunkContinuation = nil
        levelContinuation = nil
        return (chunkCont, levelCont)
    }
}

/// Collects `VoiceEvent`s until `predicate` matches, the stream ends, or
/// `timeout` expires. Fails with `Issue.record` on timeout so no test hangs.
private func collectEvents(
    from stream: AsyncStream<VoiceEvent>,
    timeout: Duration = .seconds(5),
    description: String = "expected voice event",
    sourceLocation: SourceLocation = #_sourceLocation,
    until predicate: @escaping @Sendable (VoiceEvent) -> Bool
) async -> [VoiceEvent] {
    await withTaskGroup(of: (events: [VoiceEvent], timedOut: Bool).self) { group in
        group.addTask {
            var collected: [VoiceEvent] = []
            for await event in stream {
                collected.append(event)
                if predicate(event) { break }
            }
            return (collected, false)
        }
        group.addTask {
            do {
                try await Task.sleep(for: timeout)
                return ([], true)
            } catch {
                return ([], false)
            }
        }
        let first = await group.next() ?? ([], true)
        group.cancelAll()
        if first.timedOut {
            Issue.record("Timed out after \(timeout) waiting for \(description)", sourceLocation: sourceLocation)
        }
        return first.events
    }
}

/// Collects `VoiceEvent`s until `count` events match `target`, the stream ends,
/// or `timeout` expires. Fails with `Issue.record` on timeout so no test hangs.
private func collectEvents(
    from stream: AsyncStream<VoiceEvent>,
    untilCount count: Int,
    of target: VoiceEvent,
    timeout: Duration = .seconds(5),
    description: String = "expected voice events",
    sourceLocation: SourceLocation = #_sourceLocation
) async -> [VoiceEvent] {
    await withTaskGroup(of: (events: [VoiceEvent], timedOut: Bool).self) { group in
        group.addTask {
            var collected: [VoiceEvent] = []
            var seen = 0
            for await event in stream {
                collected.append(event)
                if event == target {
                    seen += 1
                    if seen >= count { break }
                }
            }
            return (collected, false)
        }
        group.addTask {
            do {
                try await Task.sleep(for: timeout)
                return ([], true)
            } catch {
                return ([], false)
            }
        }
        let first = await group.next() ?? ([], true)
        group.cancelAll()
        if first.timedOut {
            Issue.record("Timed out after \(timeout) waiting for \(description)", sourceLocation: sourceLocation)
        }
        return first.events
    }
}

/// STT session wrapper that records the appended chunk count at each
/// `finishInput()` call so noise-rejection tests can verify, by event order
/// rather than a wall-clock sleep, that no endpoint fired during the noise.
private actor RecordingFinishSession: SpeechToTextSession {
    private var appended: [AudioChunk] = []
    private var finishCounts: [Int] = []
    nonisolated let transcripts: AsyncThrowingStream<Transcript, Error>
    private let continuation: AsyncThrowingStream<Transcript, Error>.Continuation

    init() {
        var cont: AsyncThrowingStream<Transcript, Error>.Continuation?
        self.transcripts = AsyncThrowingStream { cont = $0 }
        self.continuation = cont!
    }

    func append(_ chunk: AudioChunk) async throws {
        appended.append(chunk)
    }

    func finishInput() async throws {
        finishCounts.append(appended.count)
    }

    func cancel() async {
        continuation.finish()
    }

    func appendedChunkCount() -> Int { appended.count }
    func chunkCountsAtFinish() -> [Int] { finishCounts }
}

private actor RecordingFinishSTT: SpeechToTextProvider {
    nonisolated let id = ProviderID(rawValue: "recording-finish-stt")
    nonisolated let kind = ProviderKind.speechToText
    nonisolated let displayName = "Recording Finish STT"
    nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
    private(set) var sessions: [RecordingFinishSession] = []

    func supportedLocales() async -> [String] { ["pt-BR"] }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        let session = RecordingFinishSession()
        sessions.append(session)
        return session
    }
}

private func pollingUntil(timeoutNanoseconds: UInt64 = 2_000_000_000, _ condition: () async -> Bool) async -> Bool {
    var waited: UInt64 = 0
    while waited < timeoutNanoseconds {
        if await condition() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
        waited += 10_000_000
    }
    return await condition()
}

// Detector unit tests live in `VoiceEndpointingTests.swift`.

// MARK: - Pipeline tests

@Suite("VoicePipeline")
struct VoicePipelineTests {
    @Test(.timeLimit(.minutes(1)))
    func userSpeechStartIsPublishedOnceBeforeTheEndpointAndNeverAsAssistantSpeech() async throws {
        let chunks = speechRun() + [silentChunk(at: 400_000_000), silentChunk(at: 1_200_000_000)]
        let input = FakeAudioInput(chunks: chunks)
        let stt = FakeSpeechToText(script: [makeTranscript(text: "abre o Safari", isFinal: true)])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                description: ".endpointReached",
                until: { $0 == .endpointReached }
            )
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let events = await eventsTask.value

        #expect(events.filter { $0 == .userSpeechStarted }.count == 1)
        let started = events.firstIndex(of: .userSpeechStarted)
        let endpoint = events.firstIndex(of: .endpointReached)
        #expect(started != nil && endpoint != nil && started! < endpoint!)
        // `.speechStarted(String)` stays the assistant's own speech (TTS).
        #expect(!events.contains { if case .speechStarted = $0 { true } else { false } })
        await pipeline.stop()
    }

    /// A 40 ms click followed by 1.5 s of quiet.
    private static func clickThenQuiet() -> [AudioChunk] {
        (1...4).map { loudChunk(at: UInt64($0) * 10_000_000) }
            + stride(from: UInt64(100_000_000), through: 1_500_000_000, by: 100_000_000).map { silentChunk(at: $0) }
    }

    /// Short drain timeout so an endpoint, if one fires, is published within the observation window.
    private static let quickDrain = Duration.milliseconds(50)

    @Test(.timeLimit(.minutes(1)))
    func aNoiseBurstRaisesNeitherSpeechStartNorEndpoint() async throws {
        // Append a real-speech sentinel turn after the click + quiet window so
        // the test waits for a deterministic event (.endpointReached) instead
        // of a fixed wall-clock window. Because `events` and `finishInput()`
        // are strictly ordered, the sentinel's endpoint proves the click phase
        // was fully ingested without raising .userSpeechStarted or .endpointReached.
        let noiseChunks = Self.clickThenQuiet()
        let sentinelTurn = speechRun().map {
            AudioChunk(format: $0.format, data: $0.data, hostTimeNanos: $0.hostTimeNanos + 2_000_000_000)
        }
        let sentinelChunks = sentinelTurn + [
            silentChunk(at: 2_400_000_000),
            silentChunk(at: 3_200_000_000),
        ]
        let chunks = noiseChunks + sentinelChunks
        let input = FakeAudioInput(chunks: chunks)
        let stt = RecordingFinishSTT()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt),
            configuration: VoiceEndpointingConfiguration(finalDrainTimeout: Self.quickDrain)
        )

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                description: "sentinel .endpointReached",
                until: { $0 == .endpointReached }
            )
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let events = await eventsTask.value

        let sessions = await stt.sessions
        #expect(sessions.count == 1)
        #expect(await sessions.first?.appendedChunkCount() == chunks.count)
        // Only the sentinel turn ended — never the click burst.
        #expect(await sessions.first?.chunkCountsAtFinish() == [chunks.count])
        #expect(events.filter { $0 == .userSpeechStarted }.count == 1)
        #expect(events.filter { $0 == .endpointReached }.count == 1)
        await pipeline.stop()
    }

    /// The same audio with the check disabled: proves the test above can see events at all.
    @Test(.timeLimit(.minutes(1)))
    func withTheMinimumDisabledTheSameClickStartsAndEndsATurn() async throws {
        let chunks = Self.clickThenQuiet()
        let input = FakeAudioInput(chunks: chunks)
        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt),
            configuration: VoiceEndpointingConfiguration(
                finalDrainTimeout: Self.quickDrain,
                minimumSpeechDuration: .zero
            )
        )

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                description: ".endpointReached",
                until: { $0 == .endpointReached }
            )
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let events = await eventsTask.value
        #expect(events.contains(.userSpeechStarted))
        #expect(events.contains(.endpointReached))
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func eachTurnPublishesItsOwnUserSpeechStart() async throws {
        let secondTurn = speechRun().map {
            AudioChunk(format: $0.format, data: $0.data, hostTimeNanos: $0.hostTimeNanos + 2_000_000_000)
        }
        let chunks = speechRun()
            + [silentChunk(at: 400_000_000), silentChunk(at: 1_200_000_000)]
            + secondTurn
            + [silentChunk(at: 2_400_000_000), silentChunk(at: 3_200_000_000)]
        let input = FakeAudioInput(chunks: chunks)
        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt),
            configuration: VoiceEndpointingConfiguration(finalDrainTimeout: Self.quickDrain)
        )

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                untilCount: 2,
                of: .endpointReached,
                description: "two .endpointReached events"
            )
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let events = await eventsTask.value
        #expect(events.filter { $0 == .userSpeechStarted }.count == 2)
        #expect(events.filter { $0 == .endpointReached }.count == 2)
        // Each turn's speech start comes before that turn's endpoint.
        #expect(events.filter { $0 == .userSpeechStarted || $0 == .endpointReached } == [
            .userSpeechStarted, .endpointReached, .userSpeechStarted, .endpointReached,
        ])
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func endpointingBySilenceFinishesInputAndEmitsEvent() async throws {
        // 300 ms of speech, then 800 ms of silence (host timestamps drive the detector).
        let chunks = speechRun() + [
            silentChunk(at: 400_000_000),
            silentChunk(at: 800_000_000),
            silentChunk(at: 1_200_000_000),
        ]
        let input = FakeAudioInput(chunks: chunks)
        let stt = FakeSpeechToText(script: [makeTranscript(text: "olá", isFinal: true)])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                description: ".endpointReached",
                until: { $0 == .endpointReached }
            )
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let events = await eventsTask.value

        #expect(events.contains(.endpointReached))
        let sessions = await stt.createdSessions()
        #expect(sessions.count == 1)
        #expect(sessions.first?.didFinishInput() == true)
        #expect(sessions.first?.appendedChunks().count == chunks.count)
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func transcriptsAreForwardedInOrderBeforeEndpoint() async throws {
        let chunks = speechRun() + [
            silentChunk(at: 400_000_000),
            silentChunk(at: 1_200_000_000),
        ]
        let input = FakeAudioInput(chunks: chunks)
        let partial = makeTranscript(text: "olá", isFinal: false)
        let final = makeTranscript(text: "olá Versailles", isFinal: true)
        let stt = FakeSpeechToText(script: [partial, final])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                description: ".endpointReached",
                until: { $0 == .endpointReached }
            )
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let events = await eventsTask.value

        let transcriptTexts = events.compactMap { event -> String? in
            guard case let .transcript(t) = event else { return nil }
            return t.text
        }
        #expect(transcriptTexts == ["olá", "olá Versailles"])
        // Endpoint is the last event.
        #expect(events.last == .endpointReached)
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func startStopAndCancelAreIdempotentAndCloseMicrophone() async throws {
        let input = FakeAudioInput(chunks: [loudChunk(at: 0)])
        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        try await pipeline.start(locale: "pt-BR", format: testFormat) // no-op
        #expect(await pipeline.isListeningNow)
        #expect(input.recordedConfigurations().count == 1)

        await pipeline.stop()
        await pipeline.stop() // no-op
        await pipeline.cancel() // no-op after stop
        #expect(!(await pipeline.isListeningNow))
        #expect(input.stopCount() == 1)
        let sessions = await stt.createdSessions()
        #expect(sessions.first?.wasCancelled() == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func noChunksAreForwardedAfterStop() async throws {
        let input = FakeAudioInput(chunks: [
            loudChunk(at: 0), loudChunk(at: 100_000_000), loudChunk(at: 200_000_000),
        ])
        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let forwarded = await pollingUntil {
            let sessions = await stt.createdSessions()
            return !(sessions.first?.appendedChunks().isEmpty ?? true)
        }
        #expect(forwarded)
        await pipeline.stop()
        let countAtStop = await stt.createdSessions().first?.appendedChunks().count ?? -1
        try? await Task.sleep(nanoseconds: 100_000_000)
        let countLater = await stt.createdSessions().first?.appendedChunks().count ?? -2
        #expect(countAtStop == countLater)
    }

    @Test(.timeLimit(.minutes(1)))
    func speakPlaysChunksAndEmitsSpeechEventsInOrder() async throws {
        let input = FakeAudioInput(chunks: [])
        let stt = FakeSpeechToText(script: [])
        let ttsChunks = [loudChunk(at: 0), loudChunk(at: 100_000_000)]
        let tts = FakeTextToSpeech(chunks: ttsChunks)
        let output = FakeAudioOutput()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: tts, audioOutput: output)
        )

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                description: ".speechFinished",
                until: { $0 == .speechFinished }
            )
        }
        try await pipeline.speak("Tudo certo", locale: "pt-BR")
        let events = await eventsTask.value

        #expect(events.first == .speechStarted("Tudo certo"))
        #expect(events.last == .speechFinished)
        #expect(output.playedChunks().count == ttsChunks.count)
        #expect(tts.recordedRequests().first?.text == "Tudo certo")
    }

    @Test(.timeLimit(.minutes(1)))
    func mutedSpeakProducesNoOutput() async throws {
        let input = FakeAudioInput(chunks: [])
        let stt = FakeSpeechToText(script: [])
        let tts = FakeTextToSpeech(chunks: [loudChunk(at: 0)])
        let output = FakeAudioOutput()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: tts, audioOutput: output)
        )

        await pipeline.setMuted(true)
        try await pipeline.speak("segredo", locale: "pt-BR")
        #expect(output.playCount() == 0)
        #expect(tts.recordedRequests().isEmpty)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancelDuringSpeechStopsPlayback() async throws {
        let input = FakeAudioInput(chunks: [])
        let stt = FakeSpeechToText(script: [])
        let output = FakeAudioOutput()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: SlowTextToSpeech(), audioOutput: output)
        )

        let speakTask = Task { try? await pipeline.speak("frase longa", locale: "pt-BR") }
        let playing = await pollingUntil { await output.isPlaying }
        #expect(playing)
        await pipeline.cancel()
        _ = await speakTask.value
        #expect(output.stopCount() >= 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func cancellingCallerTaskOfSpeakStopsPlayback() async throws {
        let input = FakeAudioInput(chunks: [])
        let stt = FakeSpeechToText(script: [])
        let output = FakeAudioOutput()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: SlowTextToSpeech(), audioOutput: output)
        )

        let speakTask = Task { try? await pipeline.speak("frase longa", locale: "pt-BR") }
        let playing = await pollingUntil { await output.isPlaying }
        #expect(playing)
        speakTask.cancel()
        _ = await speakTask.value
        let stopped = await pollingUntil {
            let speaking = await pipeline.isSpeakingNow
            return output.stopCount() >= 1 && !speaking
        }
        #expect(stopped)
    }

    @Test(.timeLimit(.minutes(1)))
    func bargeInDuringTTSSStopsPlaybackAndEmitsEvent() async throws {
        // Controlled microphone + open TTS stream guarantee that the loud
        // barge-in chunk arrives while playback is genuinely in flight,
        // eliminating the race where FakeAudioInput/FakeTextToSpeech both
        // finished before noteLevel() could observe isSpeaking == true.
        let input = ControlledAudioInput()
        let stt = FakeSpeechToText(script: [])
        let output = FakeAudioOutput()
        let config = VoiceEndpointingConfiguration(echoSuppressionWindow: .zero)
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: SlowTextToSpeech(), audioOutput: output),
            configuration: config
        )

        let eventsStream = await pipeline.events
        let eventsTask = Task {
            await collectEvents(
                from: eventsStream,
                timeout: .seconds(5),
                description: ".speechFinished after .bargeInDetected",
                until: { $0 == .speechFinished }
            )
        }

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        input.emit(silentChunk(at: 0))

        let speakTask = Task { try? await pipeline.speak("estou falando", locale: "pt-BR") }
        let playing = await pollingUntil { await output.isPlaying }
        #expect(playing)

        // Emit loud speech via both chunk and level streams while speaking to
        // also exercise the reentrancy guard (barge-in must fire once).
        input.emit(loudChunk(at: 500_000_000))

        let events = await eventsTask.value
        let stopCountAfterBargeIn = output.stopCount()
        // If barge-in failed (e.g. under a mutation), cancel speakTask and
        // tear down the pipeline before awaiting so the test fails promptly
        // instead of hanging on SlowTextToSpeech.
        await pipeline.cancel()
        speakTask.cancel()
        _ = await speakTask.value

        #expect(events.filter { $0 == .bargeInDetected }.count == 1)
        #expect(events.filter { $0 == .speechFinished }.count == 1)
        if let bargeIdx = events.firstIndex(of: .bargeInDetected),
           let finishIdx = events.firstIndex(of: .speechFinished) {
            #expect(bargeIdx < finishIdx)
        }
        #expect(stopCountAfterBargeIn == 1)
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func echoDuringSuppressionWindowDoesNotBargeIn() async throws {
        // Non-vacuous echo suppression test: controlled mic + open TTS stream
        // ensure the loud chunk arrives WHILE output.isPlaying is true inside
        // the suppression window (Dangeau B7).
        let input = ControlledAudioInput()
        let stt = FakeSpeechToText(script: [])
        let output = FakeAudioOutput()
        let config = VoiceEndpointingConfiguration(
            echoSuppressionWindow: .seconds(60)
        )
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: SlowTextToSpeech(), audioOutput: output),
            configuration: config
        )

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let speakTask = Task { try? await pipeline.speak("eco eco", locale: "pt-BR") }
        let playing = await pollingUntil { await output.isPlaying }
        #expect(playing)

        input.emit(loudChunk(at: 0))
        input.emit(loudChunk(at: 50_000_000))
        try? await Task.sleep(nanoseconds: 100_000_000)
        #expect(output.stopCount() == 0)
        #expect(await pipeline.isSpeakingNow)

        await pipeline.stop()
        await pipeline.stopSpeaking()
        speakTask.cancel()
        _ = await speakTask.value
        #expect(output.stopCount() == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func concurrentStartOpensOneSessionAndStopDuringStartAborts() async throws {
        actor SlowSTT: SpeechToTextProvider {
            nonisolated let id = ProviderID(rawValue: "slow-stt")
            nonisolated let kind = ProviderKind.speechToText
            nonisolated let displayName = "Slow STT"
            nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
            private(set) var makeSessionCalls = 0
            private(set) var sessions: [FakeSpeechToTextSession] = []
            private var gates: [CheckedContinuation<Void, Never>] = []
            private var released = false

            func supportedLocales() async -> [String] { ["pt-BR"] }
            func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
                makeSessionCalls += 1
                if !released {
                    await withCheckedContinuation { gates.append($0) }
                }
                let session = FakeSpeechToTextSession(script: [])
                sessions.append(session)
                return session
            }
            func release() {
                released = true
                let pending = gates
                gates.removeAll()
                for gate in pending {
                    gate.resume()
                }
            }
        }

        // Case 1: two concurrent start() calls open only one session (Dangeau B2).
        let stt1 = SlowSTT()
        let input1 = FakeAudioInput(chunks: [])
        let pipeline1 = VoicePipeline(dependencies: .init(audioInput: input1, speechToText: stt1))
        let s1 = Task { try? await pipeline1.start(locale: "pt-BR", format: testFormat) }
        let s2 = Task { try? await pipeline1.start(locale: "pt-BR", format: testFormat) }
        let entered = await pollingUntil { await stt1.makeSessionCalls >= 1 }
        #expect(entered)
        await stt1.release()
        _ = await s1.value
        _ = await s2.value
        #expect(await stt1.makeSessionCalls == 1)
        #expect(input1.recordedConfigurations().count == 1)
        await pipeline1.stop()

        // Case 2: stop() during start() aborts without publishing listening state.
        let stt2 = SlowSTT()
        let input2 = FakeAudioInput(chunks: [])
        let pipeline2 = VoicePipeline(dependencies: .init(audioInput: input2, speechToText: stt2))
        let s3 = Task { try? await pipeline2.start(locale: "pt-BR", format: testFormat) }
        let entered2 = await pollingUntil { await stt2.makeSessionCalls >= 1 }
        #expect(entered2)
        await pipeline2.stop()
        await stt2.release()
        _ = await s3.value
        #expect(!(await pipeline2.isListeningNow))
        #expect(input2.recordedConfigurations().isEmpty)
        let sessions2 = await stt2.sessions
        #expect(sessions2.first?.wasCancelled() == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func delayedFinalTranscriptArrivesBeforeEndpoint() async throws {
        // Reproduces Dangeau PROBE A (B3): provider delivers final 300 ms
        // after finishInput(); pipeline must wake and emit it BEFORE
        // .endpointReached.
        final class DelayedFinalSession: SpeechToTextSession, @unchecked Sendable {
            let transcripts: AsyncThrowingStream<Transcript, Error>
            private let continuation: AsyncThrowingStream<Transcript, Error>.Continuation
            init() {
                var cont: AsyncThrowingStream<Transcript, Error>.Continuation?
                self.transcripts = AsyncThrowingStream { cont = $0 }
                self.continuation = cont!
            }
            func append(_ chunk: AudioChunk) async throws {}
            func finishInput() async throws {
                let cont = continuation
                Task {
                    try? await Task.sleep(for: .milliseconds(300))
                    cont.yield(makeTranscript(text: "final atrasado", isFinal: true))
                }
            }
            func cancel() async {
                continuation.finish()
            }
        }
        actor DelayedFinalSTT: SpeechToTextProvider {
            nonisolated let id = ProviderID(rawValue: "delayed-stt")
            nonisolated let kind = ProviderKind.speechToText
            nonisolated let displayName = "Delayed STT"
            nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
            func supportedLocales() async -> [String] { ["pt-BR"] }
            func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
                DelayedFinalSession()
            }
        }

        let input = FakeAudioInput(chunks: speechRun() + [
            silentChunk(at: 400_000_000),
            silentChunk(at: 1_200_000_000),
        ])
        let config = VoiceEndpointingConfiguration(finalDrainTimeout: .seconds(2))
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: DelayedFinalSTT()),
            configuration: config
        )

        let eventsTask = Task {
            await collectEvents(
                from: pipeline.events,
                timeout: .seconds(5),
                description: ".endpointReached",
                until: { $0 == .endpointReached }
            )
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let events = await eventsTask.value

        let finals = events.compactMap { event -> String? in
            guard case let .transcript(t) = event, t.isFinal else { return nil }
            return t.text
        }
        #expect(finals == ["final atrasado"])
        #expect(events.last == .endpointReached)
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func stopDuringSpeechStopsPlaybackAndEmitsSpeechFinishedOnce() async throws {
        let input = ControlledAudioInput()
        let stt = FakeSpeechToText(script: [])
        let output = FakeAudioOutput()
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: input, speechToText: stt, textToSpeech: SlowTextToSpeech(), audioOutput: output)
        )

        let eventsStream = await pipeline.events
        let eventsTask = Task {
            await collectEvents(
                from: eventsStream,
                timeout: .seconds(5),
                description: ".speechFinished after stop()",
                until: { $0 == .speechFinished }
            )
        }

        let speakTask = Task { try? await pipeline.speak("falando longo", locale: "pt-BR") }
        let playing = await pollingUntil { await output.isPlaying }
        #expect(playing)

        await pipeline.stop()
        let stopCountAfterStop = output.stopCount()
        // Guarantee termination under mutation (e.g. if stop() fails to stop
        // speech) so the test records a failure instead of hanging.
        await pipeline.stopSpeaking()
        speakTask.cancel()
        _ = await speakTask.value
        let events = await eventsTask.value

        #expect(stopCountAfterStop == 1)
        #expect(events.filter { $0 == .speechFinished }.count == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    func startFailureInAudioInputCancelsCreatedSession() async throws {
        final class FailingAudioInput: AudioInput, @unchecked Sendable {
            var level: AsyncStream<Float> { AsyncStream { $0.finish() } }
            func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
                throw VersaillesError.providerUnavailable("no mic")
            }
            func stop() async {}
        }

        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(
            dependencies: .init(audioInput: FailingAudioInput(), speechToText: stt)
        )

        do {
            try await pipeline.start(locale: "pt-BR", format: testFormat)
            Issue.record("Expected start() to throw")
        } catch let error as VersaillesError {
            guard case .providerUnavailable = error else {
                Issue.record("Expected .providerUnavailable, got \(error)")
                return
            }
        }
        let sessions = await stt.createdSessions()
        #expect(sessions.count == 1)
        #expect(sessions.first?.wasCancelled() == true)
        #expect(!(await pipeline.isListeningNow))
    }

    @Test(.timeLimit(.minutes(1)))
    func transcriptStreamErrorDoesNotEmitFakeEmptyTranscript() async throws {
        final class FailingTranscriptSession: SpeechToTextSession, @unchecked Sendable {
            let transcripts: AsyncThrowingStream<Transcript, Error>
            init() {
                self.transcripts = AsyncThrowingStream { cont in
                    cont.finish(throwing: VersaillesError.network("dropped"))
                }
            }
            func append(_ chunk: AudioChunk) async throws {}
            func finishInput() async throws {}
            func cancel() async {}
        }
        actor FailingSTT: SpeechToTextProvider {
            nonisolated let id = ProviderID(rawValue: "failing-stt")
            nonisolated let kind = ProviderKind.speechToText
            nonisolated let displayName = "Failing STT"
            nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
            func supportedLocales() async -> [String] { ["pt-BR"] }
            func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
                FailingTranscriptSession()
            }
        }

        let input = FakeAudioInput(chunks: [
            loudChunk(at: 0),
            silentChunk(at: 100_000_000),
            silentChunk(at: 900_000_000),
        ])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: FailingSTT()))
        let errorsStream = await pipeline.errors
        let errorTask = Task {
            await withTaskGroup(of: (error: VersaillesError?, timedOut: Bool).self) { group in
                group.addTask {
                    for await err in errorsStream {
                        return (err, false)
                    }
                    return (nil, false)
                }
                group.addTask {
                    do {
                        try await Task.sleep(for: .seconds(5))
                        return (nil, true)
                    } catch {
                        return (nil, false)
                    }
                }
                let first = await group.next() ?? (nil, true)
                group.cancelAll()
                if first.timedOut {
                    Issue.record("Timed out waiting for transcript stream error on pipeline.errors")
                }
                return first.error
            }
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let emittedError = await errorTask.value
        #expect(emittedError == .network("dropped"))
        #expect(!(await pipeline.isListeningNow))
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func terminalTranscriptFailurePublishesExactlyOnce() async throws {
        final class TerminalFailureSession: SpeechToTextSession, @unchecked Sendable {
            let transcripts: AsyncThrowingStream<Transcript, Error>
            private let continuation: AsyncThrowingStream<Transcript, Error>.Continuation

            init() {
                var continuation: AsyncThrowingStream<Transcript, Error>.Continuation?
                self.transcripts = AsyncThrowingStream { continuation = $0 }
                self.continuation = continuation!
            }

            func append(_ chunk: AudioChunk) async throws {
                continuation.finish(throwing: VersaillesError.network("terminal"))
                try? await Task.sleep(for: .milliseconds(100))
                throw VersaillesError.network("terminal")
            }

            func finishInput() async throws {}

            func cancel() async {}
        }
        actor TerminalFailureSTT: SpeechToTextProvider {
            nonisolated let id = ProviderID(rawValue: "terminal-failure-stt")
            nonisolated let kind = ProviderKind.speechToText
            nonisolated let displayName = "Terminal Failure STT"
            nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
            let session = TerminalFailureSession()
            func supportedLocales() async -> [String] { ["pt-BR"] }
            func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession { session }
        }

        let input = ControlledAudioInput()
        let stt = TerminalFailureSTT()
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))
        let errorsStream = await pipeline.errors
        let errorsTask = Task {
            var errors: [VersaillesError] = []
            for await error in errorsStream {
                errors.append(error)
                if errors.count == 2 { break }
            }
            return errors
        }

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        input.emit(loudChunk(at: 0))
        try? await Task.sleep(for: .milliseconds(100))
        input.emit(loudChunk(at: 100_000_000))
        try? await Task.sleep(for: .milliseconds(100))
        await pipeline.stop()
        errorsTask.cancel()
        let errors = await errorsTask.value

        #expect(errors == [.network("terminal")])
    }

    @Test(.timeLimit(.minutes(1)))
    func finishInputFailureEmitsErrorAndStopsListening() async throws {
        // Reproduces Dangeau R3b: when finishInput() throws (e.g. drain
        // timeout), the pipeline must NOT swallow the error with try? — it
        // must stop listening cleanly (isListeningNow == false, mic stopped,
        // session cancelled), emit the error on pipeline.errors, avoid
        // emitting .endpointReached, and allow a fresh start() afterward.
        final class FailingFinishSession: SpeechToTextSession, @unchecked Sendable {
            let transcripts: AsyncThrowingStream<Transcript, Error>
            private let continuation: AsyncThrowingStream<Transcript, Error>.Continuation
            private let lock = NSLock()
            private var cancelled = false
            private var appended = 0
            private let errorToThrow: VersaillesError?

            init(errorToThrow: VersaillesError?) {
                self.errorToThrow = errorToThrow
                var cont: AsyncThrowingStream<Transcript, Error>.Continuation?
                self.transcripts = AsyncThrowingStream { cont = $0 }
                self.continuation = cont!
            }

            func append(_ chunk: AudioChunk) async throws {
                recordAppend()
            }

            func finishInput() async throws {
                if let errorToThrow {
                    throw errorToThrow
                }
            }

            func cancel() async {
                markCancelled()
                continuation.finish()
            }

            private func recordAppend() {
                lock.lock()
                appended += 1
                lock.unlock()
            }

            private func markCancelled() {
                lock.lock()
                cancelled = true
                lock.unlock()
            }

            func wasCancelled() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                return cancelled
            }

            func appendedCount() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return appended
            }
        }

        actor FailFirstFinishSTT: SpeechToTextProvider {
            nonisolated let id = ProviderID(rawValue: "fail-first-finish-stt")
            nonisolated let kind = ProviderKind.speechToText
            nonisolated let displayName = "Fail First Finish STT"
            nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
            private(set) var sessions: [FailingFinishSession] = []

            func supportedLocales() async -> [String] { ["pt-BR"] }
            func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
                let err: VersaillesError? = sessions.isEmpty
                    ? .providerUnavailable("SpeechAnalyzer results drain timed out")
                    : nil
                let session = FailingFinishSession(errorToThrow: err)
                sessions.append(session)
                return session
            }
        }

        let input = ControlledAudioInput()
        let stt = FailFirstFinishSTT()
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let eventsStream = await pipeline.events
        let errorsStream = await pipeline.errors
        let errorTask = Task {
            await withTaskGroup(of: (error: VersaillesError?, timedOut: Bool).self) { group in
                group.addTask {
                    for await err in errorsStream {
                        return (err, false)
                    }
                    return (nil, false)
                }
                group.addTask {
                    do {
                        try await Task.sleep(for: .seconds(5))
                        return (nil, true)
                    } catch {
                        return (nil, false)
                    }
                }
                let first = await group.next() ?? (nil, true)
                group.cancelAll()
                if first.timedOut {
                    Issue.record("Timed out waiting for finishInput() error on pipeline.errors")
                }
                return first.error
            }
        }
        let endpointProbe = Task {
            var sawEndpoint = false
            await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for await event in eventsStream {
                        if event == .endpointReached { return true }
                    }
                    return false
                }
                group.addTask {
                    try? await Task.sleep(for: .milliseconds(300))
                    return false
                }
                sawEndpoint = await group.next() ?? false
                group.cancelAll()
            }
            return sawEndpoint
        }

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        for chunk in speechRun() { input.emit(chunk) }
        input.emit(silentChunk(at: 400_000_000))
        input.emit(silentChunk(at: 1_200_000_000))

        let emittedError = await errorTask.value
        let isListeningAfterError = await pipeline.isListeningNow
        let sessionsAfterError = await stt.sessions
        let sawEndpoint = await endpointProbe.value

        #expect(emittedError == .providerUnavailable("SpeechAnalyzer results drain timed out"))
        #expect(!isListeningAfterError)
        #expect(sessionsAfterError.count == 1)
        #expect(sessionsAfterError.first?.wasCancelled() == true)
        #expect(!sawEndpoint)

        // Emit another chunk after the error: it must not reach the dead session.
        let countBefore = sessionsAfterError.first?.appendedCount() ?? -1
        input.emit(loudChunk(at: 1_200_000_000))
        try? await Task.sleep(for: .milliseconds(50))
        #expect(sessionsAfterError.first?.appendedCount() == countBefore)

        // Recovery: a fresh start() succeeds cleanly.
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        #expect(await pipeline.isListeningNow)
        #expect(await stt.sessions.count == 2)
        await pipeline.stop()
        #expect(!(await pipeline.isListeningNow))
    }

    @Test(.timeLimit(.minutes(1)))
    func restartAfterStopWhileStartInFlightSucceeds() async throws {
        // Reproduces Dangeau R1: stop() during a parked makeSession must free
        // the start slot so an immediate second start() succeeds without
        // waiting for the aborted starter, and the aborted starter must not
        // tear down or occupy the new listening session when it completes.
        actor GateFirstSTT: SpeechToTextProvider {
            nonisolated let id = ProviderID(rawValue: "gate-first-stt")
            nonisolated let kind = ProviderKind.speechToText
            nonisolated let displayName = "Gate First STT"
            nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
            private(set) var makeSessionCalls = 0
            private(set) var firstSession: FakeSpeechToTextSession?
            private(set) var secondSession: FakeSpeechToTextSession?
            private var firstGate: CheckedContinuation<Void, Never>?
            private var firstReleased = false

            func supportedLocales() async -> [String] { ["pt-BR"] }
            func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
                makeSessionCalls += 1
                let call = makeSessionCalls
                if call == 1 && !firstReleased {
                    await withCheckedContinuation { firstGate = $0 }
                }
                let session = FakeSpeechToTextSession(script: [])
                if call == 1 {
                    firstSession = session
                } else {
                    secondSession = session
                }
                return session
            }
            func releaseFirst() {
                firstReleased = true
                let gate = firstGate
                firstGate = nil
                gate?.resume()
            }
        }

        let stt = GateFirstSTT()
        let input = FakeAudioInput(chunks: [])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let firstStart = Task { try? await pipeline.start(locale: "pt-BR", format: testFormat) }
        let enteredFirst = await pollingUntil { await stt.makeSessionCalls == 1 }
        #expect(enteredFirst)

        await pipeline.stop()
        // Second start() runs while the first makeSession is still parked.
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        #expect(await pipeline.isListeningNow)
        #expect(await stt.makeSessionCalls == 2)
        #expect(input.recordedConfigurations().count == 1)
        #expect(input.stopCount() == 0)

        // Releasing the stale first start() must cancel only its own session
        // and leave the new active session and microphone untouched.
        await stt.releaseFirst()
        _ = await firstStart.value
        #expect(await pipeline.isListeningNow)
        #expect(input.stopCount() == 0)
        #expect(await stt.firstSession?.wasCancelled() == true)
        #expect(await stt.secondSession?.wasCancelled() == false)

        await pipeline.stop()
        #expect(!(await pipeline.isListeningNow))
        #expect(input.stopCount() == 1)
        #expect(await stt.secondSession?.wasCancelled() == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func restartAfterStopWhileAudioInputStartInFlightDoesNotStopNewMic() async throws {
        // Companion to R1 for the second await window (audioInput.start):
        // when the aborted first start() returns from audioInput.start after
        // a second start() has already claimed or published listening, it must
        // cancel only its own STT session and must not call audioInput.stop().
        final class GateFirstAudioInput: AudioInput, @unchecked Sendable {
            private let lock = NSLock()
            private var startCalls = 0
            private var stopCalls = 0
            private var firstGate: CheckedContinuation<Void, Never>?
            private var firstReleased = false
            var level: AsyncStream<Float> { AsyncStream { $0.finish() } }

            func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
                let call = nextStartCall()
                if call == 1 {
                    await withCheckedContinuation { continuation in
                        lock.lock()
                        if firstReleased {
                            lock.unlock()
                            continuation.resume()
                        } else {
                            firstGate = continuation
                            lock.unlock()
                        }
                    }
                }
                return AsyncThrowingStream { $0.finish() }
            }

            func stop() async {
                incrementStopCalls()
            }

            private func incrementStopCalls() {
                lock.lock()
                stopCalls += 1
                lock.unlock()
            }

            func startCount() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return startCalls
            }

            func stopCount() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return stopCalls
            }

            func releaseFirst() {
                lock.lock()
                firstReleased = true
                let gate = firstGate
                firstGate = nil
                lock.unlock()
                gate?.resume()
            }

            private func nextStartCall() -> Int {
                lock.lock()
                defer { lock.unlock() }
                startCalls += 1
                return startCalls
            }
        }

        let input = GateFirstAudioInput()
        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let firstStart = Task { try? await pipeline.start(locale: "pt-BR", format: testFormat) }
        let enteredMic = await pollingUntil { input.startCount() == 1 }
        #expect(enteredMic)

        await pipeline.stop()
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        #expect(await pipeline.isListeningNow)
        #expect(input.startCount() == 2)
        #expect(input.stopCount() == 0)

        input.releaseFirst()
        _ = await firstStart.value
        #expect(await pipeline.isListeningNow)
        #expect(input.stopCount() == 0)
        let sessions = await stt.createdSessions()
        #expect(sessions.count == 2)
        #expect(sessions[0].wasCancelled() == true)
        #expect(sessions[1].wasCancelled() == false)

        await pipeline.stop()
        #expect(input.stopCount() == 1)
        #expect(sessions[1].wasCancelled() == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func restartAfterStopWhileSecondStartParkedInAudioInputDoesNotStopNewMic() async throws {
        // Promotes Dangeau's Probe B (R5): releases the aborted first start()
        // while the second start() is STILL parked in audioInput.start (so
        // isListening == false and startingListenToken != nil). This exercises
        // the `startingListenToken == nil` guard directly and kills mutation M2.
        final class GateBothStartsAudioInput: AudioInput, @unchecked Sendable {
            private let lock = NSLock()
            private var startCalls = 0
            private var stopCalls = 0
            private var gates: [Int: CheckedContinuation<Void, Never>] = [:]
            private var released: Set<Int> = []
            var level: AsyncStream<Float> { AsyncStream { $0.finish() } }

            func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
                let call = nextStartCall()
                await withCheckedContinuation { continuation in
                    lock.lock()
                    if released.contains(call) {
                        lock.unlock()
                        continuation.resume()
                    } else {
                        gates[call] = continuation
                        lock.unlock()
                    }
                }
                return AsyncThrowingStream { $0.finish() }
            }

            func stop() async {
                recordStop()
            }

            private func recordStop() {
                lock.lock()
                stopCalls += 1
                lock.unlock()
            }

            func startCount() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return startCalls
            }

            func stopCount() -> Int {
                lock.lock()
                defer { lock.unlock() }
                return stopCalls
            }

            func release(_ call: Int) {
                lock.lock()
                released.insert(call)
                let gate = gates.removeValue(forKey: call)
                lock.unlock()
                gate?.resume()
            }

            private func nextStartCall() -> Int {
                lock.lock()
                defer { lock.unlock() }
                startCalls += 1
                return startCalls
            }
        }

        let input = GateBothStartsAudioInput()
        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let firstStart = Task { try? await pipeline.start(locale: "pt-BR", format: testFormat) }
        let enteredFirst = await pollingUntil { input.startCount() == 1 }
        #expect(enteredFirst)

        await pipeline.stop()
        let secondStart = Task { try? await pipeline.start(locale: "pt-BR", format: testFormat) }
        let enteredSecond = await pollingUntil { input.startCount() == 2 }
        #expect(enteredSecond)
        // Second start is still parked: isListening == false, startingListenToken != nil.
        #expect(!(await pipeline.isListeningNow))

        // Release the aborted first start while the second is STILL parked.
        input.release(1)
        _ = await firstStart.value
        // Mutation M2 (dropping `startingListenToken == nil`) fails right here.
        #expect(input.stopCount() == 0)
        let sessionsMid = await stt.createdSessions()
        #expect(sessionsMid.count == 2)
        #expect(sessionsMid[0].wasCancelled() == true)
        #expect(sessionsMid[1].wasCancelled() == false)

        // Now let the second start publish listening normally.
        input.release(2)
        _ = await secondStart.value
        #expect(await pipeline.isListeningNow)
        #expect(input.stopCount() == 0)
        #expect(sessionsMid[1].wasCancelled() == false)

        await pipeline.stop()
        #expect(!(await pipeline.isListeningNow))
        #expect(input.stopCount() == 1)
        #expect(sessionsMid[1].wasCancelled() == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func stopReturnsPromptlyWhenFinishInputIsStuck() async throws {
        // Reproduces Dangeau R4: an uncooperative finishInput() inside
        // listenTask must not hold stop() past the 500 ms teardown budget.
        final class StuckFinishSession: SpeechToTextSession, @unchecked Sendable {
            let transcripts: AsyncThrowingStream<Transcript, Error>
            private let continuation: AsyncThrowingStream<Transcript, Error>.Continuation
            private let lock = NSLock()
            private var finishEntered = false
            init() {
                var cont: AsyncThrowingStream<Transcript, Error>.Continuation?
                self.transcripts = AsyncThrowingStream { cont = $0 }
                self.continuation = cont!
            }
            func append(_ chunk: AudioChunk) async throws {}
            func finishInput() async throws {
                markFinishEntered()
                // Ignore task cancellation for 3 seconds.
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    DispatchQueue.global().asyncAfter(deadline: .now() + 3.0) {
                        cont.resume()
                    }
                }
            }
            private func markFinishEntered() {
                lock.lock()
                finishEntered = true
                lock.unlock()
            }
            func cancel() async {
                continuation.finish()
            }
            func didEnterFinish() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                return finishEntered
            }
        }
        actor StuckFinishSTT: SpeechToTextProvider {
            nonisolated let id = ProviderID(rawValue: "stuck-finish-stt")
            nonisolated let kind = ProviderKind.speechToText
            nonisolated let displayName = "Stuck Finish STT"
            nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
            let session = StuckFinishSession()
            func supportedLocales() async -> [String] { ["pt-BR"] }
            func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
                session
            }
        }

        let stt = StuckFinishSTT()
        let input = FakeAudioInput(chunks: speechRun() + [
            silentChunk(at: 400_000_000),
            silentChunk(at: 1_200_000_000),
        ])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let entered = await pollingUntil { stt.session.didEnterFinish() }
        #expect(entered)

        let clock = ContinuousClock()
        let start = clock.now
        await pipeline.stop()
        let elapsed = start.duration(to: clock.now)

        #expect(elapsed < .seconds(1.5))
        #expect(!(await pipeline.isListeningNow))
    }

    @Test(.timeLimit(.minutes(1)))
    func levelStreamPublishesInputLevels() async throws {
        let input = FakeAudioInput(chunks: [loudChunk(at: 0), silentChunk(at: 100_000_000)])
        let stt = FakeSpeechToText(script: [])
        let pipeline = VoicePipeline(dependencies: .init(audioInput: input, speechToText: stt))

        let levelStream = await pipeline.level
        // Wait until both loud and silent levels are observed because both
        // `audioInput.level` and chunk RMS feed `pipeline.level`.
        let collect = Task {
            await withTaskGroup(of: (levels: [Float], timedOut: Bool).self) { group in
                group.addTask {
                    var levels: [Float] = []
                    for await value in levelStream {
                        levels.append(value)
                        if levels.contains(where: { $0 > 0.1 }) && levels.contains(where: { $0 == 0 }) {
                            break
                        }
                    }
                    return (levels, false)
                }
                group.addTask {
                    do {
                        try await Task.sleep(for: .seconds(5))
                        return ([], true)
                    } catch {
                        return ([], false)
                    }
                }
                let first = await group.next() ?? ([], true)
                group.cancelAll()
                if first.timedOut {
                    Issue.record("Timed out waiting for both loud and silent level samples")
                }
                return first.levels
            }
        }
        try await pipeline.start(locale: "pt-BR", format: testFormat)
        let levels = await collect.value
        #expect(levels.count >= 2)
        #expect(levels.contains { $0 > 0.1 })
        #expect(levels.contains { $0 == 0 })
        await pipeline.stop()
    }
}
