import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime

// Hold to talk (20/12/2026): while the shortcut is held, a pause does not end the speech; releasing it does,
// and the recognizer gets the whole speech, pause included.

private let holdFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)

private func holdChunk(amplitude: Int16, at nanos: UInt64) -> AudioChunk {
    var data = Data(capacity: 320)
    for _ in 0..<160 {
        var value = amplitude.littleEndian
        data.append(Data(bytes: &value, count: 2))
    }
    return AudioChunk(format: holdFormat, data: data, hostTimeNanos: nanos)
}

/// 10 ms chunks of speech (loud) or silence, from `start` for `duration` nanoseconds.
private func run(loud: Bool, from start: UInt64, for duration: UInt64) -> [AudioChunk] {
    stride(from: start, to: start + duration, by: 10_000_000).map { holdChunk(amplitude: loud ? 12_000 : 0, at: $0) }
}

/// A microphone whose stream stays open until `stop()`, like the real one.
private final class HeldMicrophone: AudioInput, @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private(set) var stops = 0
    private(set) var starts = 0
    let level = AsyncStream<Float> { _ in }
    let latency: Duration

    init(latency: Duration = .zero) { self.latency = latency }

    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let (stream, continuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        lock.withLock {
            self.continuation = continuation
            starts += 1
        }
        return stream
    }

    func emit(_ chunks: [AudioChunk]) {
        let continuation = lock.withLock { self.continuation }
        chunks.forEach { continuation?.yield($0) }
    }

    func stop() async {
        let continuation = lock.withLock { () -> AsyncThrowingStream<AudioChunk, Error>.Continuation? in
            stops += 1
            defer { self.continuation = nil }
            return self.continuation
        }
        continuation?.finish()
    }
}

/// Final transcript on `finishInput()`, saying how many chunks it got.
private actor CountingSession: SpeechToTextSession {
    nonisolated let transcripts: AsyncThrowingStream<Transcript, Error>
    private let continuation: AsyncThrowingStream<Transcript, Error>.Continuation
    private(set) var appended = 0
    private(set) var finishes: [Int] = []

    init() {
        (transcripts, continuation) = AsyncThrowingStream<Transcript, Error>.makeStream()
    }

    func append(_ chunk: AudioChunk) async throws { appended += 1 }

    func finishInput() async throws {
        finishes.append(appended)
        let now = Date()
        continuation.yield(Transcript(id: UUID(), text: "chunks=\(appended)", isFinal: true, locale: "pt-BR",
                                      startedAt: now, updatedAt: now, providerID: "counting"))
    }

    func cancel() async { continuation.finish() }
}

/// Makes its session only when the test lets it, and does not stop early when its caller is cancelled. (It used to
/// take 80 ms of real time, and the test cancelled after 10 ms: on a stalled machine both timers ended together
/// and the order was luck.)
private actor SlowSTT: SpeechToTextProvider {
    nonisolated let gate = LoopLatch()
    nonisolated let id = ProviderID(rawValue: "slow-stt")
    nonisolated let kind = ProviderKind.speechToText
    nonisolated let displayName = "Slow STT"
    nonisolated let capabilities: Set<Capability> = [.speechToText]

    func supportedLocales() async -> [String] { ["pt-BR"] }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        await gate.enterAndWait()
        return CountingSession()
    }
}

private actor CountingSTT: SpeechToTextProvider {
    nonisolated let id = ProviderID(rawValue: "counting-stt")
    nonisolated let kind = ProviderKind.speechToText
    nonisolated let displayName = "Counting STT"
    nonisolated let capabilities: Set<Capability> = [.speechToText]
    private(set) var sessions: [CountingSession] = []

    func supportedLocales() async -> [String] { ["pt-BR"] }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        let session = CountingSession()
        sessions.append(session)
        return session
    }
}

@Suite("VoicePipeline · hold to talk")
struct VoicePipelineHoldTests {
    /// 20/12/2026 (app-1727.log): a tap on the shortcut cancelled the opening, but the engine still started a
    /// moment later and the microphone indicator blinked. A cancelled start must never reach the microphone.
    @Test(.timeLimit(.minutes(1)))
    func aStartCancelledWhileTheSessionIsMadeNeverOpensTheMicrophone() async throws {
        let microphone = HeldMicrophone()
        let stt = SlowSTT()
        let pipeline = VoicePipeline(dependencies: .init(audioInput: microphone, speechToText: stt))
        let opening = Task { try await pipeline.start(locale: "pt-BR", format: holdFormat) }
        // The session is being made: cancel now, then let it finish (it ignores the cancellation).
        #expect(await stt.gate.waitUntilEntered())
        opening.cancel()
        await stt.gate.open()
        await #expect(throws: CancellationError.self) { try await opening.value }
        #expect(microphone.starts == 0)
        #expect(!(await pipeline.isListeningNow))
        // A later start still opens it.
        try await pipeline.start(locale: "pt-BR", format: holdFormat)
        #expect(microphone.starts == 1)
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func aPauseWhileHeldDoesNotEndTheSpeechAndTheReleaseSendsAllOfIt() async throws {
        let microphone = HeldMicrophone()
        let stt = CountingSTT()
        let pipeline = VoicePipeline(dependencies: .init(audioInput: microphone, speechToText: stt))
        await pipeline.setManualEndpointing(true)
        let events = await pipeline.events
        let collected = Task { () -> [VoiceEvent] in
            var seen: [VoiceEvent] = []
            for await event in events {
                seen.append(event)
                if event == .endpointReached { break }
            }
            return seen
        }
        try await pipeline.start(locale: "pt-BR", format: holdFormat)

        // 300 ms of speech, a 1.2 s pause (well past the silence that ends a turn), 300 ms more.
        let speech = run(loud: true, from: 10_000_000, for: 300_000_000)
            + run(loud: false, from: 310_000_000, for: 1_200_000_000)
            + run(loud: true, from: 1_510_000_000, for: 300_000_000)
        microphone.emit(speech)
        let session = try #require(await waitForSession(stt))
        #expect(await waitUntil { await session.appended == speech.count })
        #expect(await session.finishes.isEmpty, "the pause must not end the speech while the key is held")
        #expect(await pipeline.isListeningNow)

        await pipeline.finishUtterance()
        let seen = await collected.value

        #expect(await session.finishes == [speech.count], "one finish, with every chunk of the speech")
        let finals = seen.compactMap { event -> String? in
            if case let .transcript(transcript) = event, transcript.isFinal { return transcript.text }
            return nil
        }
        #expect(finals == ["chunks=\(speech.count)"])
        #expect(seen.last == .endpointReached)
        #expect(seen.filter { $0 == .endpointReached }.count == 1)
        #expect(!(await pipeline.isListeningNow))
        #expect(microphone.stops == 1)
        await pipeline.stop()
        #expect(microphone.stops == 1, "the microphone was already closed by the release")
    }

    // MARK: Let go with the last syllable

    /// Time that does not go on: only what is heard ends the release.
    private struct StillClock: VoicePipelineClock {
        var now: ContinuousClock.Instant { .now }
        func sleep(for duration: Duration) async throws { try await Task.sleep(for: .seconds(600)) }
    }

    private func held(_ microphone: HeldMicrophone, _ stt: CountingSTT, clock: (any VoicePipelineClock)? = StillClock(),
                      now: UInt64? = nil, releasedAt: UInt64? = nil, hears speech: [AudioChunk]) async throws -> (VoicePipeline, CountingSession) {
        var dependencies = VoicePipeline.Dependencies(audioInput: microphone, speechToText: stt, releasedAt: { releasedAt })
        if let now { dependencies.hostTime = { now } }
        let pipeline = clock.map { VoicePipeline(dependencies: dependencies, configuration: .default, clock: $0) }
            ?? VoicePipeline(dependencies: dependencies)
        await pipeline.setManualEndpointing(true)
        try await pipeline.start(locale: "pt-BR", format: holdFormat)
        microphone.emit(speech)
        let session = try #require(await waitForSession(stt))
        #expect(await waitUntil { await session.appended == speech.count })
        return (pipeline, session)
    }

    @Test(.timeLimit(.minutes(1)))
    func whoLetsGoWithTheLastSyllableIsHeardUntilTheFirstPause() async throws {
        let microphone = HeldMicrophone(), stt = CountingSTT()
        let (pipeline, session) = try await held(microphone, stt, hears: run(loud: true, from: 10_000_000, for: 300_000_000))
        await pipeline.finishUtterance()
        #expect(microphone.stops == 0, "still talking")
        // 60 ms before the "t" of "YouTube", 60 ms more of it, and then nothing.
        microphone.emit(run(loud: false, from: 310_000_000, for: 60_000_000) + run(loud: true, from: 370_000_000, for: 60_000_000)
            + run(loud: false, from: 430_000_000, for: 100_000_000))
        #expect(await waitUntil { await session.finishes == [52] }, "all of it, and one finish")
        #expect(microphone.stops == 1)
        await pipeline.stop()
    }

    @Test("who had stopped talking waits for nothing", .timeLimit(.minutes(1)), arguments: [100, 400, 900])
    func inSilenceTheMicrophoneClosesAtOnce(quiet: UInt64) async throws {
        let microphone = HeldMicrophone(), stt = CountingSTT()
        let (pipeline, _) = try await held(microphone, stt, hears: run(loud: true, from: 10_000_000, for: 300_000_000)
            + run(loud: false, from: 310_000_000, for: quiet * 1_000_000))
        await pipeline.finishUtterance()
        #expect(microphone.stops == 1)
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func nothingSaidAfterTheLimitIsHeard() async throws {
        let microphone = HeldMicrophone(), stt = CountingSTT()
        let (pipeline, session) = try await held(microphone, stt, clock: nil, hears: run(loud: true, from: 10_000_000, for: 300_000_000))
        await pipeline.finishUtterance()
        // Somebody talks on, or music plays.
        microphone.emit(run(loud: true, from: 310_000_000, for: 1_000_000_000))
        #expect(await waitUntil { await session.finishes == [30 + 25] }, "0.25 s of it")
        #expect(microphone.stops == 1)
        await pipeline.stop()
    }

    /// The recognizer got ready 40 ms after the release: nothing was heard yet, which is not silence.
    @Test(.timeLimit(.minutes(1)))
    func whoLetsGoBeforeTheRecognizerIsReadyIsHeardUntilTheFirstPause() async throws {
        let microphone = HeldMicrophone(), stt = CountingSTT()
        let (pipeline, session) = try await held(microphone, stt, now: 940_000_000, releasedAt: 900_000_000, hears: [])
        await pipeline.finishUtterance()
        #expect(microphone.stops == 0, "nothing was heard yet")
        // All of it comes at once, with a pause between two words, which ends nothing: the shortcut was still down.
        microphone.emit(run(loud: true, from: 10_000_000, for: 400_000_000) + run(loud: false, from: 410_000_000, for: 200_000_000)
            + run(loud: true, from: 610_000_000, for: 350_000_000))
        #expect(await waitUntil { await session.appended == 95 })
        #expect(microphone.stops == 0, "still talking")
        microphone.emit(run(loud: false, from: 960_000_000, for: 100_000_000))
        #expect(await waitUntil { await session.finishes == [105] })
        #expect(microphone.stops == 1)
        await pipeline.stop()
    }

    @Test("a recognizer ready after the limit closes at once: the microphone kept it all", .timeLimit(.minutes(1)))
    func pastTheLimitNothingIsWaitedFor() async throws {
        let microphone = HeldMicrophone(), stt = CountingSTT()
        let (pipeline, _) = try await held(microphone, stt, now: 1_200_000_000, releasedAt: 900_000_000, hears: [])
        await pipeline.finishUtterance()
        #expect(microphone.stops == 1)
        await pipeline.stop()
    }

    /// A Bluetooth headset: when the shortcut comes up only the pause before the last word came out of it.
    @Test(.timeLimit(.minutes(1)))
    func aLateMicrophoneIsHeardUntilWhatWasSaidAtTheRelease() async throws {
        let microphone = HeldMicrophone(latency: .milliseconds(200)), stt = CountingSTT()
        let (pipeline, session) = try await held(microphone, stt, hears: run(loud: true, from: 10_000_000, for: 300_000_000)
            + run(loud: false, from: 310_000_000, for: 150_000_000))
        await pipeline.finishUtterance()
        #expect(microphone.stops == 0, "the last word is on the way")
        microphone.emit(run(loud: false, from: 460_000_000, for: 50_000_000) + run(loud: true, from: 510_000_000, for: 150_000_000)
            + run(loud: false, from: 660_000_000, for: 100_000_000))
        #expect(await waitUntil { await session.finishes == [75] }, "the word, and one finish")
        #expect(microphone.stops == 1)
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func theLimitOfALateMicrophoneCountsFromWhatWasSaid() async throws {
        let microphone = HeldMicrophone(latency: .milliseconds(200)), stt = CountingSTT()
        let (pipeline, session) = try await held(microphone, stt, clock: nil, hears: run(loud: true, from: 10_000_000, for: 300_000_000))
        await pipeline.finishUtterance()
        microphone.emit(run(loud: true, from: 310_000_000, for: 1_000_000_000))
        #expect(await waitUntil { await session.finishes == [30 + 20 + 25] }, "0.2 s on the way and 0.25 s more")
        await pipeline.stop()
    }

    @Test("the microphone of the Mac is not late: in silence nothing is waited for", .timeLimit(.minutes(1)))
    func theMicrophoneOfTheMacClosesAtOnceInSilence() async throws {
        let microphone = HeldMicrophone(latency: .milliseconds(32)), stt = CountingSTT()
        let (pipeline, _) = try await held(microphone, stt, hears: run(loud: true, from: 10_000_000, for: 300_000_000)
            + run(loud: false, from: 310_000_000, for: 100_000_000))
        await pipeline.finishUtterance()
        #expect(microphone.stops == 1)
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func givingUpClosesTheMicrophoneAtOnce() async throws {
        let microphone = HeldMicrophone(), stt = CountingSTT()
        let (pipeline, session) = try await held(microphone, stt, hears: run(loud: true, from: 10_000_000, for: 300_000_000))
        await pipeline.finishUtterance()
        await pipeline.stop()
        #expect(microphone.stops == 1)
        #expect(await session.finishes.isEmpty, "no request comes of it")
        // And the next one starts clean.
        try await pipeline.start(locale: "pt-BR", format: holdFormat)
        #expect(await pipeline.isListeningNow)
        #expect(microphone.starts == 2)
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func withoutHoldThePauseStillEndsTheTurn() async throws {
        let microphone = HeldMicrophone()
        let stt = CountingSTT()
        let pipeline = VoicePipeline(dependencies: .init(audioInput: microphone, speechToText: stt))
        let events = await pipeline.events
        let ended = Task { () -> Bool in
            for await event in events where event == .endpointReached { return true }
            return false
        }
        try await pipeline.start(locale: "pt-BR", format: holdFormat)
        microphone.emit(run(loud: true, from: 10_000_000, for: 300_000_000)
            + run(loud: false, from: 310_000_000, for: 1_200_000_000))
        #expect(await ended.value)
        await pipeline.stop()
    }

    @Test(.timeLimit(.minutes(1)))
    func finishingWhenNotListeningDoesNothing() async {
        let microphone = HeldMicrophone()
        let pipeline = VoicePipeline(dependencies: .init(audioInput: microphone, speechToText: CountingSTT()))
        await pipeline.finishUtterance()
        #expect(microphone.stops == 0)
    }

    private func waitForSession(_ stt: CountingSTT) async -> CountingSession? {
        var found: CountingSession?
        _ = await SignalWait.poll(every: .milliseconds(2)) {
            found = await stt.sessions.first
            return found != nil
        }
        return found
    }

    private func waitUntil(_ condition: () async -> Bool) async -> Bool {
        await SignalWait.poll(every: .milliseconds(2), condition)
    }
}
