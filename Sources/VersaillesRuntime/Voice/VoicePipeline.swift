import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// Events emitted by ``VoicePipeline`` for the session coordinator and overlay.
public enum VoiceEvent: Hashable, Sendable {
    /// A volatile (partial) or final transcript update.
    case transcript(Transcript)
    /// The user started to speak: speech-level audio lasted at least
    /// ``VoiceEndpointingConfiguration/minimumSpeechDuration``, which most clicks
    /// and bumps are too short for (fast typing and long thuds can still pass).
    /// Published once per turn, before that turn's ``endpointReached``. Not to be
    /// confused with ``speechStarted(_:)``, which is the *assistant's* own speech
    /// (TTS).
    ///
    /// It is raised from the microphone signal, wherever it comes from. While the
    /// assistant is speaking, echo that voice processing did not cancel (the
    /// "Reduzir ruído" option off, or an echo it does not cover) can raise it too,
    /// so a consumer that must react only to the person should ignore it while
    /// the assistant is speaking and use ``bargeInDetected`` for that case.
    case userSpeechStarted
    /// The user finished speaking; the final transcript (if any) was delivered.
    case endpointReached
    /// The user barged in while the assistant was speaking.
    case bargeInDetected
    /// The assistant started speaking `text`.
    case speechStarted(String)
    /// The assistant finished speaking (normally or via cancellation).
    case speechFinished
}

/// Portable voice pipeline: microphone → STT with endpointing, and
/// TTS → speaker with barge-in.
///
/// Everything goes through the frozen contracts (`AudioInput`,
/// `SpeechToTextProvider`, `TextToSpeechProvider`, `AudioOutput`), so the
/// pipeline is testable with the fakes in `VersaillesTestSupport` and runs
/// unchanged on any platform.
///
/// ## Listening and endpointing
///
/// `start(locale:format:)` opens the microphone and one STT session, then
/// forwards every chunk to the session while publishing transcripts and the
/// input level. Endpointing combines the provider's own final transcripts
/// with measured RMS silence: the detector in `VoiceEndpointing` fires after
/// `configuration.silenceDuration` (700 ms by default) of sub-threshold
/// audio following *qualified* speech (at least
/// `configuration.minimumSpeechDuration` of speech-level audio, which raises
/// ``VoiceEvent/userSpeechStarted`` once), at which point the pipeline calls
/// `finishInput()` on the session and emits ``VoiceEvent/endpointReached``.
/// Audio that never qualifies, such as a soft word below that duration, never
/// endpoints. A provider-final transcript alone does not endpoint while the
/// user is still making sound.
///
/// Note on latency: every millisecond of `silenceDuration` is added to the
/// turn latency between the end of speech and the first action. The 600–800
/// ms band trades a little responsiveness for fewer mid-sentence cuts.
///
/// ## Barge-in and echo suppression
///
/// While TTS audio plays, the microphone keeps running (full duplex must be
/// enabled by the concrete `AudioInput` implementation). If the input level
/// stays above `speechThreshold` after the echo-suppression window, the
/// pipeline stops playback immediately and emits
/// ``VoiceEvent/bargeInDetected``. Energy arriving during the first
/// `echoSuppressionWindow` after playback starts is treated as echo of the
/// assistant's own voice and never barges in. The window is time-based rather
/// than level-comparative because the platform contract exposes no output
/// level (see `docs/arquitetura/notas-2/lully.md`).
///
/// ## Microphone processing
///
/// Every `start` reads the person's choice ("Reduzir ruído") from
/// ``Dependencies/voiceInput``, which by default is the value saved in
/// `UserDefaults` (see ``VoiceInputSettings``), and opens the microphone with
/// the matching `voiceProcessing` flag. With it off, nothing cancels the echo of the
/// assistant's own voice, so barge-in depends only on the level threshold and
/// the echo-suppression window above; see `docs/arquitetura/notas-2/lalande.md`.
///
/// ## Lifecycle
///
/// `start`, `stop` and `cancel` are idempotent and safe to call concurrently
/// from several tasks: the pipeline is an `actor`, repeated calls are no-ops,
/// and after `stop()` the microphone is closed and no further chunks reach
/// the STT session.
public actor VoicePipeline {
    /// Inputs the pipeline needs, grouped for a single initializer.
    public struct Dependencies: Sendable {
        public var audioInput: any AudioInput
        public var speechToText: any SpeechToTextProvider
        public var textToSpeech: (any TextToSpeechProvider)?
        public var audioOutput: (any AudioOutput)?
        /// The person's microphone choice ("Reduzir ruído"). Called at every `start`, so a
        /// change in Ajustes applies to the next listening session without rebuilding the
        /// pipeline. The default reads what the person saved, see ``VoiceInputSettings/load(from:)``,
        /// so the app needs no wiring: Ajustes only has to write the key. Tests pass a closure.
        public var voiceInput: @Sendable () -> VoiceInputSettings

        public init(
            audioInput: any AudioInput,
            speechToText: any SpeechToTextProvider,
            textToSpeech: (any TextToSpeechProvider)? = nil,
            audioOutput: (any AudioOutput)? = nil,
            voiceInput: @escaping @Sendable () -> VoiceInputSettings = { VoiceInputSettings.load() }
        ) {
            self.audioInput = audioInput
            self.speechToText = speechToText
            self.textToSpeech = textToSpeech
            self.audioOutput = audioOutput
            self.voiceInput = voiceInput
        }
    }

    private let dependencies: Dependencies
    private let configuration: VoiceEndpointingConfiguration
    private let eventsContinuation: AsyncStream<VoiceEvent>.Continuation
    private let levelContinuation: AsyncStream<Float>.Continuation
    private let errorsContinuation: AsyncStream<VersaillesError>.Continuation

    /// Transcript/endpoint/barge-in events, in emission order.
    public let events: AsyncStream<VoiceEvent>
    /// Live microphone RMS level (0…1) for the overlay animation.
    public let level: AsyncStream<Float>
    /// Errors raised during listening (STT/audio stream failures or failed
    /// `append`/`finishInput`). Fatal listening errors are emitted only after
    /// listening has returned to `isListeningNow == false` with the microphone
    /// stopped and the session cancelled (Dangeau R3b).
    ///
    /// Kept as a separate stream rather than a new `VoiceEvent` case to avoid
    /// breaking exhaustive switches in `SessionCoordinator` (owned outside
    /// `Voice/`); see `docs/arquitetura/notas-2/lully.md` for wiring notes.
    public let errors: AsyncStream<VersaillesError>

    private var session: (any SpeechToTextSession)?
    private var listenTask: Task<Void, Never>?
    private var levelTask: Task<Void, Never>?
    private var speechTask: Task<Void, Never>?
    private var isListening = false
    private var startingListenToken: UInt64?
    private var listenGeneration: UInt64 = 0
    private var isSpeaking = false
    private var isMuted = false
    private var speechGeneration: UInt64 = 0
    private var detector = VoiceEndpointingDetector()
    private var speechStartedAt: ContinuousClock.Instant?
    private let clock = ContinuousClock()

    public init(
        dependencies: Dependencies,
        configuration: VoiceEndpointingConfiguration = .default
    ) {
        self.dependencies = dependencies
        self.configuration = configuration
        self.detector = VoiceEndpointingDetector(configuration: configuration)
        let (events, eventsContinuation) = AsyncStream<VoiceEvent>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let (level, levelContinuation) = AsyncStream<Float>.makeStream(bufferingPolicy: .bufferingNewest(64))
        let (errors, errorsContinuation) = AsyncStream<VersaillesError>.makeStream(bufferingPolicy: .bufferingNewest(64))
        self.events = events
        self.level = level
        self.errors = errors
        self.eventsContinuation = eventsContinuation
        self.levelContinuation = levelContinuation
        self.errorsContinuation = errorsContinuation
    }

    deinit {
        eventsContinuation.finish()
        levelContinuation.finish()
        errorsContinuation.finish()
    }

    // MARK: - Listening

    /// Test-only event injection for integration tests in this package.
    public func emitForInvocationTest(_ event: VoiceEvent) {
        eventsContinuation.yield(event)
    }

    /// Opens the microphone and an STT session and starts forwarding chunks.
    ///
    /// Idempotent: calling `start` while already listening or starting is a no-op.
    /// If `stop()` or `cancel()` arrives mid-start, the in-flight start aborts
    /// cleanly without leaking the session or microphone.
    public func start(locale: String, format: AudioFormat) async throws {
        guard !isListening, startingListenToken == nil else { return }
        listenGeneration &+= 1
        let generation = listenGeneration
        startingListenToken = generation
        defer {
            if startingListenToken == generation {
                startingListenToken = nil
            }
        }

        let session = try await dependencies.speechToText.makeSession(locale: locale, format: format)
        guard listenGeneration == generation else {
            await session.cancel()
            return
        }

        let stream: AsyncThrowingStream<AudioChunk, Error>
        do {
            stream = try await dependencies.audioInput.start(
                dependencies.voiceInput().inputConfiguration(format: format)
            )
        } catch {
            // Compensate on failure so the STT session never leaks (Dangeau B8).
            await session.cancel()
            throw error
        }

        guard listenGeneration == generation else {
            // Only stop the shared audio input if no newer start has claimed
            // or published listening state (R1).
            if !isListening, startingListenToken == nil {
                await dependencies.audioInput.stop()
            }
            await session.cancel()
            return
        }

        self.session = session
        isListening = true
        detector.reset()

        let transcripts = session.transcripts
        listenTask = Task { [weak self] in
            await self?.runListeningLoop(
                stream: stream,
                session: session,
                transcripts: transcripts,
                generation: generation
            )
        }
        levelTask = Task { [weak self] in
            guard let self else { return }
            for await value in dependencies.audioInput.level {
                if Task.isCancelled { break }
                levelContinuation.yield(value)
                _ = await self.noteLevel(value)
            }
        }
    }

    /// Stops listening, stops speaking, closes the microphone and cancels the
    /// STT session.
    ///
    /// Idempotent and safe to call concurrently; after it returns, no
    /// microphone is open, playback is stopped, and no chunk is forwarded to
    /// any session.
    public func stop() async {
        await stopSpeaking()
        await tearDownListening(cancelSession: true)
    }

    /// Cancels speech and listening; equivalent to `stop()`.
    public func cancel() async {
        await stopSpeaking()
        await tearDownListening(cancelSession: true)
    }

    /// Whether the microphone is currently open.
    public var isListeningNow: Bool { isListening }

    /// Whether TTS playback is currently running.
    public var isSpeakingNow: Bool { isSpeaking }

    // MARK: - Speaking

    /// Enables or disables silent mode. While muted, `speak` still runs but
    /// produces no audio output and emits no speech events.
    public func setMuted(_ muted: Bool) {
        isMuted = muted
        if muted, isSpeaking || speechTask != nil {
            let nextGeneration = speechGeneration &+ 1
            speechGeneration = nextGeneration
            // Muting stops any in-flight speech immediately and closes the
            // speechStarted/speechFinished pair exactly once.
            let task = speechTask
            speechTask = nil
            isSpeaking = false
            speechStartedAt = nil
            task?.cancel()
            eventsContinuation.yield(.speechFinished)
            if let output = dependencies.audioOutput {
                Task { [weak self] in
                    await self?.stopOutputIfGeneration(nextGeneration, output: output)
                }
            }
        }
    }

    /// Whether silent mode is on.
    public var isMutedNow: Bool { isMuted }

    /// Synthesizes and plays `text`. Cancellation of the calling task (or a
    /// barge-in) stops playback immediately.
    ///
    /// In silent mode this is a no-op that returns immediately.
    public func speak(_ text: String, voice: String? = nil, locale: String = "pt-BR") async throws {
        guard !isMuted else { return }
        guard let tts = dependencies.textToSpeech, let output = dependencies.audioOutput else {
            throw VersaillesError.unsupported("VoicePipeline was created without TTS/audio output")
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        await stopSpeaking()
        guard !isMuted, !Task.isCancelled else { return }
        speechGeneration &+= 1
        let generation = speechGeneration
        isSpeaking = true
        speechStartedAt = clock.now
        eventsContinuation.yield(.speechStarted(trimmed))

        let chunks = tts.synthesize(trimmed, voice: voice, locale: locale)
        let task = Task { [weak self] in
            do {
                try await output.play(chunks)
            } catch {
                // Playback errors (including cancellation from barge-in or
                // stop()) end speech without failing the pipeline.
                _ = error
            }
            await self?.finishSpeaking(generation: generation)
        }
        speechTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            Task { [weak self] in
                await self?.stopSpeaking(ifGeneration: generation)
            }
        }
    }

    /// Stops playback immediately. Idempotent.
    ///
    /// Emits `.speechFinished` exactly once when stopping an active utterance.
    public func stopSpeaking() async {
        guard isSpeaking || speechTask != nil else { return }
        await stopSpeakingInternal(emitBargeIn: false)
    }

    private func stopSpeakingInternal(emitBargeIn: Bool) async {
        guard isSpeaking || speechTask != nil else { return }
        speechGeneration &+= 1
        let task = speechTask
        speechTask = nil
        isSpeaking = false
        speechStartedAt = nil
        task?.cancel()
        if let output = dependencies.audioOutput {
            await output.stop()
        }
        if emitBargeIn {
            eventsContinuation.yield(.bargeInDetected)
        }
        eventsContinuation.yield(.speechFinished)
    }

    private func stopSpeaking(ifGeneration generation: UInt64) async {
        guard speechGeneration == generation else { return }
        await stopSpeaking()
    }

    private func stopOutputIfGeneration(_ generation: UInt64, output: any AudioOutput) async {
        guard speechGeneration == generation else { return }
        await output.stop()
    }

    // MARK: - Internals

    private func finishSpeaking(generation: UInt64) {
        guard isSpeaking, speechGeneration == generation else { return }
        isSpeaking = false
        speechStartedAt = nil
        speechTask = nil
        eventsContinuation.yield(.speechFinished)
    }

    /// Records a level sample for barge-in detection. Returns `true` when a
    /// barge-in fired (playback was stopped and the events emitted).
    private func noteLevel(_ value: Float) async -> Bool {
        guard isSpeaking, let startedAt = speechStartedAt else { return false }
        let elapsed = startedAt.duration(to: clock.now)
        guard elapsed >= configuration.echoSuppressionWindow else { return false }
        guard value > configuration.speechThreshold else { return false }
        await stopSpeakingInternal(emitBargeIn: true)
        return true
    }

    /// Box that lets the transcript forwarder hand transcripts to the audio
    /// pump without actor-isolation hops per chunk, and wake the pump
    /// immediately when a final transcript arrives (Dangeau B3).
    private final class PendingTranscripts: @unchecked Sendable {
        private let lock = NSLock()
        private var queue: [Transcript] = []
        private var finalSeen = false
        private var streamFinished = false
        private var finalWaiter: CheckedContinuation<Void, Never>?

        func push(_ transcript: Transcript) {
            let waiter: CheckedContinuation<Void, Never>?
            lock.lock()
            queue.append(transcript)
            if transcript.isFinal {
                finalSeen = true
                waiter = finalWaiter
                finalWaiter = nil
            } else {
                waiter = nil
            }
            lock.unlock()
            waiter?.resume()
        }

        func markStreamFinished() {
            let waiter: CheckedContinuation<Void, Never>?
            lock.lock()
            streamFinished = true
            waiter = finalWaiter
            finalWaiter = nil
            lock.unlock()
            waiter?.resume()
        }

        func drain() -> [Transcript] {
            lock.lock()
            defer { lock.unlock() }
            let drained = queue
            queue.removeAll()
            return drained
        }

        func drainAndResetFinal() -> [Transcript] {
            lock.lock()
            defer { lock.unlock() }
            let drained = queue
            queue.removeAll()
            finalSeen = false
            return drained
        }

        func waitForFinal(timeout: Duration) async {
            let shouldWait = isWaitingNeeded()
            guard shouldWait else { return }

            let timer = Task { [weak self] in
                do {
                    try await Task.sleep(for: timeout)
                    self?.resumeWaiter()
                } catch {
                    // Cancelled because final arrived or stream ended first.
                }
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let resumeNow = installWaiter(continuation)
                if resumeNow {
                    continuation.resume()
                }
            }
            timer.cancel()
        }

        private func isWaitingNeeded() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            return !finalSeen && !streamFinished
        }

        private func installWaiter(_ continuation: CheckedContinuation<Void, Never>) -> Bool {
            lock.lock()
            defer { lock.unlock() }
            if finalSeen || streamFinished {
                return true
            }
            finalWaiter = continuation
            return false
        }

        private func resumeWaiter() {
            let waiter: CheckedContinuation<Void, Never>?
            lock.lock()
            waiter = finalWaiter
            finalWaiter = nil
            lock.unlock()
            waiter?.resume()
        }
    }

    private func runListeningLoop(
        stream: AsyncThrowingStream<AudioChunk, Error>,
        session: any SpeechToTextSession,
        transcripts: AsyncThrowingStream<Transcript, Error>,
        generation: UInt64
    ) async {
        // Transcripts arrive on their own task (the session owns its stream),
        // but they are *emitted* from this pump so ordering against
        // endpointReached is deterministic: drain before every chunk, wait
        // (bounded by `finalDrainTimeout`, waking immediately on final) after
        // `finishInput()`, and drain again before leaving the loop.
        let pending = PendingTranscripts()
        let transcriptTask = Task { [weak self] in
            defer { pending.markStreamFinished() }
            do {
                for try await transcript in transcripts {
                    pending.push(transcript)
                }
            } catch {
                // Do not invent fake empty transcripts on stream errors or
                // cancellation (Dangeau B9). Route terminal failures through
                // the single generation-guarded teardown/publication path (R7).
                await self?.handleListeningFailure(error, session: session, generation: generation)
            }
        }
        defer {
            transcriptTask.cancel()
            for transcript in pending.drain() {
                eventsContinuation.yield(.transcript(transcript))
            }
        }

        do {
            for try await chunk in stream {
                if Task.isCancelled { break }
                for transcript in pending.drain() {
                    eventsContinuation.yield(.transcript(transcript))
                }
                let level = ChunkRMSLevel.level(of: chunk)
                levelContinuation.yield(level)
                _ = await noteLevel(level)
                let activity = detector.ingest(chunk)
                if case .userSpeechStarted? = activity {
                    eventsContinuation.yield(.userSpeechStarted)
                }
                do {
                    try await session.append(chunk)
                } catch {
                    await handleListeningFailure(error, session: session, generation: generation)
                    break
                }
                if case .endpointReached? = activity {
                    do {
                        try await session.finishInput()
                    } catch {
                        // Do not swallow finishInput() failures: tear down
                        // listening cleanly and publish the error instead of
                        // leaving a dead session with isListeningNow == true
                        // (Dangeau R3b).
                        await handleListeningFailure(error, session: session, generation: generation)
                        break
                    }
                    // Wake immediately once the provider delivers the final,
                    // or after `finalDrainTimeout` if none arrives (B3).
                    await pending.waitForFinal(timeout: configuration.finalDrainTimeout)
                    for transcript in pending.drainAndResetFinal() {
                        eventsContinuation.yield(.transcript(transcript))
                    }
                    detector.reset()
                    eventsContinuation.yield(.endpointReached)
                }
            }
        } catch {
            await handleListeningFailure(error, session: session, generation: generation)
        }
    }

    private static func wrapError(_ error: any Error) -> VersaillesError {
        if let versailles = error as? VersaillesError {
            return versailles
        }
        if error is CancellationError {
            return .cancelled
        }
        return .providerUnavailable(error.localizedDescription)
    }

    /// Transitions listening back to a coherent stopped state without awaiting
    /// `listenTask` (called from inside `listenTask` itself), closes the mic
    /// and cancels the failed session, then emits the wrapped error (R3b).
    private func handleListeningFailure(
        _ error: any Error,
        session failedSession: any SpeechToTextSession,
        generation: UInt64
    ) async {
        guard listenGeneration == generation, isListening else { return }
        listenGeneration &+= 1
        startingListenToken = nil
        isListening = false
        let oldLevelTask = levelTask
        listenTask = nil
        levelTask = nil
        session = nil
        oldLevelTask?.cancel()
        await dependencies.audioInput.stop()
        await failedSession.cancel()
        errorsContinuation.yield(Self.wrapError(error))
    }

    private func tearDownListening(cancelSession: Bool) async {
        listenGeneration &+= 1
        // Release the in-flight start slot so a new start() immediately after
        // stop() is not silently dropped while an aborted start() is still
        // suspended in makeSession/audioInput.start (Dangeau R1).
        startingListenToken = nil
        let wasListening = isListening
        isListening = false
        let oldListenTask = listenTask
        let oldLevelTask = levelTask
        listenTask = nil
        levelTask = nil
        let oldSession = self.session
        self.session = nil

        oldListenTask?.cancel()
        oldLevelTask?.cancel()
        if wasListening {
            await dependencies.audioInput.stop()
        }
        if cancelSession, let oldSession {
            await oldSession.cancel()
        }
        // Wait briefly for cancelled tasks to unwind so no old loop emits
        // chunks or events after stop() returns (Dangeau B8).
        await awaitTasksWithTimeout([oldListenTask, oldLevelTask].compactMap { $0 }, timeout: .milliseconds(500))
    }

    /// Resume-once box for unstructured teardown timeout races (Dangeau R4).
    private final class TimeoutGate: @unchecked Sendable {
        private let lock = NSLock()
        private var resumed = false
        private var continuation: CheckedContinuation<Void, Never>?
        private var pending = false
        private var waiterTask: Task<Void, Never>?
        private var timerTask: Task<Void, Never>?

        func attach(
            continuation: CheckedContinuation<Void, Never>,
            waiterTask: Task<Void, Never>,
            timerTask: Task<Void, Never>
        ) {
            let resumeNow: Bool
            lock.lock()
            if pending {
                pending = false
                resumed = true
                resumeNow = true
            } else {
                self.continuation = continuation
                self.waiterTask = waiterTask
                self.timerTask = timerTask
                resumeNow = false
            }
            lock.unlock()
            if resumeNow {
                waiterTask.cancel()
                timerTask.cancel()
                continuation.resume()
            }
        }

        func finish() {
            let target: CheckedContinuation<Void, Never>?
            let otherWaiter: Task<Void, Never>?
            let otherTimer: Task<Void, Never>?
            lock.lock()
            guard !resumed else {
                lock.unlock()
                return
            }
            if let continuation {
                resumed = true
                target = continuation
                self.continuation = nil
                otherWaiter = waiterTask
                otherTimer = timerTask
                waiterTask = nil
                timerTask = nil
            } else {
                pending = true
                target = nil
                otherWaiter = nil
                otherTimer = nil
            }
            lock.unlock()
            otherWaiter?.cancel()
            otherTimer?.cancel()
            target?.resume()
        }
    }

    private func awaitTasksWithTimeout(_ tasks: [Task<Void, Never>], timeout: Duration) async {
        guard !tasks.isEmpty else { return }
        // Unstructured race so a non-cooperative task (e.g. stuck inside a
        // provider's finishInput()) cannot hold stop() past `timeout` (R4).
        let gate = TimeoutGate()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                let waiterTask = Task {
                    for task in tasks {
                        await task.value
                    }
                    gate.finish()
                }
                let timerTask = Task {
                    do {
                        try await Task.sleep(for: timeout)
                        gate.finish()
                    } catch {
                        // Cancelled because tasks finished first.
                    }
                }
                gate.attach(continuation: continuation, waiterTask: waiterTask, timerTask: timerTask)
            }
        } onCancel: {
            gate.finish()
        }
    }
}
