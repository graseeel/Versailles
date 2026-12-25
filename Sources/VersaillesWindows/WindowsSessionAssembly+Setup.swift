import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

enum MicrophoneTestStartResult: Equatable, Sendable {
    case started
    case busy
    case failed
}

actor MicrophoneTestCapture {
    private let input: any AudioInput
    private let limit: Duration
    private var levelTask: Task<Void, Never>?
    private var streamTask: Task<Void, Never>?
    private var onLevel: (@Sendable (Int) -> Void)?
    private var onEnded: (@Sendable (Bool) async -> Void)?
    private var opening: Task<AsyncThrowingStream<AudioChunk, Error>, Error>?
    private var closing: Task<Void, Never>?
    private(set) var stopped = false

    init(input: any AudioInput, limit: Duration = .seconds(60)) {
        self.input = input
        self.limit = limit
    }

    static func percent(for rms: Float) -> Int {
        let normalized = rms.isFinite ? Double(min(1, max(0, rms))) : 0
        let shown = min(1, sqrt(normalized * 6))
        return Int((shown * 100).rounded())
    }

    func start(
        onLevel: @escaping @Sendable (Int) -> Void,
        onEnded: @escaping @Sendable (Bool) async -> Void
    ) async throws {
        guard !stopped else { return }
        self.onLevel = onLevel
        self.onEnded = onEnded
        let levels = input.level
        let opening = Task { [input] in try await input.start(AudioInputConfiguration(voiceProcessing: false)) }
        self.opening = opening
        let chunks = try await opening.value
        guard !stopped else { return }
        levelTask = Task {
            for await rms in levels {
                guard !Task.isCancelled else { break }
                onLevel(Self.percent(for: rms))
            }
        }
        let limit = self.limit
        streamTask = Task { [weak self] in
            let timeout = Task {
                do { try await Task.sleep(for: limit) } catch { return }
                guard !Task.isCancelled else { return }
                await self?.finishFromInside(failed: false)
            }
            defer { timeout.cancel() }
            var failed = false
            do {
                for try await _ in chunks { try Task.checkCancellation() }
            } catch is CancellationError {
                return
            } catch {
                failed = true
            }
            await self?.finishFromInside(failed: failed)
        }
    }

    /// One still on its way opens first, and only this closes it: a request takes the same microphone next, and closed any later it
    /// would be the request's.
    private func close() async {
        if closing == nil, let opening {
            closing = Task { [input] in
                guard (try? await opening.value) != nil else { return }
                await input.stop()
            }
        }
        await closing?.value
    }

    private func finishFromInside(failed: Bool) async {
        guard !stopped else { return }
        stopped = true
        levelTask?.cancel()
        levelTask = nil
        streamTask?.cancel()
        streamTask = nil
        let levelCallback = onLevel
        let endedCallback = onEnded
        onLevel = nil
        onEnded = nil
        await close()
        levelCallback?(0)
        await endedCallback?(failed)
    }

    func stop(notifyEnded: Bool = false) async {
        let wasStopped = stopped
        stopped = true
        levelTask?.cancel()
        levelTask = nil
        streamTask?.cancel()
        streamTask = nil
        let levelCallback = onLevel
        let endedCallback = onEnded
        onLevel = nil
        onEnded = nil
        await close()
        if notifyEnded, !wasStopped {
            levelCallback?(0)
            await endedCallback?(false)
        }
    }
}

actor SpokenTestCapture {
    private let pipeline: VoicePipeline
    private let onPreempted: @Sendable () -> Void
    private var readerTask: Task<Void, Never>?
    private var starting: Task<Void, Error>?
    private(set) var isCancelled = false
    private var lastTranscript: Transcript?
    private var lastError: VersaillesError?

    init(pipeline: VoicePipeline, onPreempted: @escaping @Sendable () -> Void = {}) {
        self.pipeline = pipeline
        self.onPreempted = onPreempted
    }

    func start(locale: String, onWords: @escaping @Sendable (String) -> Void) async throws {
        await pipeline.setManualEndpointing(true)
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let events = await pipeline.events
        let errors = await pipeline.errors
        guard !isCancelled else { return }
        readerTask = Task { [weak self, events, errors] in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { [weak self] in
                    for await event in events {
                        if case let .transcript(transcript) = event {
                            await self?.recordTranscript(transcript)
                            onWords(transcript.text)
                            if transcript.isFinal { break }
                        }
                    }
                }
                group.addTask { [weak self] in
                    for await error in errors {
                        await self?.recordError(error)
                        break
                    }
                }
                await group.next()
                group.cancelAll()
            }
        }
        let starting = Task { [pipeline] in try await pipeline.startListening(locale: locale, format: format) }
        self.starting = starting
        do {
            try await starting.value
        } catch {
            readerTask?.cancel()
            readerTask = nil
            guard !isCancelled else { return }
            throw error
        }
    }

    private func recordTranscript(_ transcript: Transcript) {
        lastTranscript = transcript
    }

    private func recordError(_ error: VersaillesError) {
        lastError = error
    }

    func finish() async -> (Transcript?, VersaillesError?) {
        await pipeline.finishUtterance()
        if let readerTask {
            let waiter = Task {
                try? await Task.sleep(for: .seconds(12))
                readerTask.cancel()
            }
            await readerTask.value
            waiter.cancel()
        }
        await pipeline.stopListening()
        readerTask = nil
        let result = (lastTranscript, lastError)
        lastTranscript = nil
        lastError = nil
        return result
    }

    func cancel(notifyPreempted: Bool = false) async {
        isCancelled = true
        readerTask?.cancel()
        readerTask = nil
        await pipeline.stopListening()
        // One still on its way closes the microphone it opens, and only then is it free for a request.
        starting?.cancel()
        _ = try? await starting?.value
        lastTranscript = nil
        lastError = nil
        if notifyPreempted { onPreempted() }
    }
}

/// What Settings and the setup ask of the session, and what it tells them.
extension WindowsSessionAssembly {
    /// The request of the setup's test, the whole way: the router, the gate and Calculator open.
    func openCalculator() async -> CalculatorDemoResult {
        await ensureSession()
        // A request under way is the person's: this one does not stop it.
        guard let session = currentSession(), [.idle, .interrupted, .error].contains(await session.state) else { return .actionDidNotRun }
        return await CalculatorDemoResult.running(OnboardingStrings.demoCommand(locale: .system()), using: session, journal: journal)
    }

    /// Checks the chosen recognizer before step 6's spoken test takes the shortcut. This never opens a session,
    /// a capture or the microphone: those belong to the press and to `beginSpokenTestListening`.
    func prepareSpokenTest() async -> String? {
        if let trouble = await whyItCannotHear() { return trouble.why }
        guard let engine = stateLock.withLock({ voiceState.parakeet }) else { return nil }
        let silence = AudioChunk(format: AgentTestRoom.format, data: Data(count: 2 * AgentTestRoom.blockFrames), hostTimeNanos: 0)
        guard (try? await engine.words(in: [silence])) != nil else {
            return VoiceProblem.parakeetNotReady.message()
        }
        return nil
    }

    private func isBusyForVoiceTest() async -> Bool {
        if await requests.isRunning || isConversing || isWaitingForWords { return true }
        guard let session = currentSession() else { return false }
        return !(await session.state.isResting)
    }

    func beginMicrophoneTest(
        limit: Duration = .seconds(60),
        onLevel: @escaping @Sendable (Int) -> Void,
        onEnded: @escaping @Sendable (Bool) -> Void
    ) async -> MicrophoneTestStartResult {
        // A stop that comes from here on, while anything below is still waited for, keeps the microphone closed.
        let entry = stateLock.withLock { voiceState.microphoneTestGeneration }
        if await isBusyForVoiceTest() { return .busy }
        let claimed = stateLock.withLock { () -> (earlier: MicrophoneTestCapture?, generation: UInt64)? in
            guard voiceState.microphoneTestGeneration == entry else { return nil }
            voiceState.microphoneTestGeneration &+= 1
            return (voiceState.microphoneTestCapture, voiceState.microphoneTestGeneration)
        }
        guard let (earlier, generation) = claimed else { return .failed }
        if let earlier {
            await close(earlier)
            await voiceTestListens(false)
        }
        if await isBusyForVoiceTest() { return .busy }
        let capture = MicrophoneTestCapture(input: listening.requests, limit: limit)
        let registered = stateLock.withLock { () -> Bool in
            guard voiceState.microphoneTestGeneration == generation else { return false }
            voiceState.microphoneTestCapture = capture
            return true
        }
        guard registered else { return .failed }
        await voiceTestListens(true)
        let stillBeforeStart = stateLock.withLock {
            voiceState.microphoneTestGeneration == generation && voiceState.microphoneTestCapture === capture
        }
        guard stillBeforeStart else {
            await voiceTestListens(false)
            return await requests.isRunning ? .busy : .failed
        }
        do {
            try await capture.start(onLevel: onLevel) { [weak self] failed in
                guard let self else { return }
                let cleared = self.stateLock.withLock { () -> Bool in
                    guard self.voiceState.microphoneTestCapture === capture else { return false }
                    self.voiceState.microphoneTestCapture = nil
                    return true
                }
                if cleared {
                    await self.voiceTestListens(false)
                }
                onEnded(failed)
            }
            let stillCurrent = stateLock.withLock {
                voiceState.microphoneTestGeneration == generation && voiceState.microphoneTestCapture === capture
            }
            guard stillCurrent else {
                await capture.stop()
                await voiceTestListens(false)
                onLevel(0)
                return await requests.isRunning ? .busy : .failed
            }
            return .started
        } catch {
            let stillOurs = stateLock.withLock { () -> Bool in
                guard voiceState.microphoneTestCapture === capture else { return false }
                voiceState.microphoneTestCapture = nil
                return true
            }
            if stillOurs {
                await voiceTestListens(false)
            }
            return .failed
        }
    }

    /// It keeps its place until it is closed: a request that begins meanwhile waits for the microphone too.
    private func close(_ capture: MicrophoneTestCapture, notifyEnded: Bool = false) async {
        await capture.stop(notifyEnded: notifyEnded)
        stateLock.withLock {
            if voiceState.microphoneTestCapture === capture { voiceState.microphoneTestCapture = nil }
        }
    }

    private func close(_ capture: SpokenTestCapture, notifyPreempted: Bool = false) async {
        await capture.cancel(notifyPreempted: notifyPreempted)
        stateLock.withLock {
            if voiceState.spokenTestCapture === capture { voiceState.spokenTestCapture = nil }
        }
    }

    func stopMicrophoneTest(forRequest: Bool = false) async {
        guard let capture = stateLock.withLock({ () -> MicrophoneTestCapture? in
            voiceState.microphoneTestGeneration &+= 1
            return voiceState.microphoneTestCapture
        }) else { return }
        // One that is closing already is only waited for by a request.
        if !forRequest, await capture.stopped { return }
        await close(capture, notifyEnded: forRequest)
        if !forRequest {
            await voiceTestListens(false)
        }
    }

    func beginSpokenTestListening(
        onWords: @escaping @Sendable (String) -> Void,
        onCancelled: @escaping @Sendable () -> Void = {}
    ) async -> String? {
        // Leaving from here on, while anything below is still waited for, keeps the microphone closed.
        let entry = stateLock.withLock { voiceState.spokenTestGeneration }
        if await isBusyForVoiceTest() {
            return appText("O Versailles já está ouvindo.", "Versailles is already listening.")
        }
        await stopMicrophoneTest()
        let claimed = stateLock.withLock { () -> (earlier: SpokenTestCapture?, generation: UInt64)? in
            guard voiceState.spokenTestGeneration == entry else { return nil }
            voiceState.spokenTestGeneration &+= 1
            return (voiceState.spokenTestCapture, voiceState.spokenTestGeneration)
        }
        guard let (earlier, generation) = claimed else { return nil }
        if let earlier {
            await close(earlier)
            await voiceTestListens(false)
        }
        if await isBusyForVoiceTest() {
            return appText("O Versailles já está ouvindo.", "Versailles is already listening.")
        }
        await ensureSession()
        guard stateLock.withLock({ voiceState.spokenTestGeneration == generation }) else { return nil }
        if await isBusyForVoiceTest() {
            return appText("O Versailles já está ouvindo.", "Versailles is already listening.")
        }
        if let trouble = await whyItCannotHear() { return trouble.why }
        guard stateLock.withLock({ voiceState.spokenTestGeneration == generation }) else { return nil }
        guard let speechToText = stateLock.withLock({ voiceState.speechToText }) else {
            return VoiceProblem.noVoiceChosen.message()
        }
        let pipeline = VoicePipeline(dependencies: .init(
            audioInput: listening.requests,
            speechToText: speechToText,
            hostTime: { WindowsAudioInput.hostTimeNanos() },
            releasedAt: { [tail] in tail.releasedAt }
        ))
        let capture = SpokenTestCapture(pipeline: pipeline, onPreempted: onCancelled)
        let registered = stateLock.withLock { () -> Bool in
            guard voiceState.spokenTestGeneration == generation else { return false }
            voiceState.spokenTestCapture = capture
            return true
        }
        guard registered else { return nil }
        await voiceTestListens(true)
        let stillBeforeStart = stateLock.withLock {
            voiceState.spokenTestGeneration == generation && voiceState.spokenTestCapture === capture
        }
        guard stillBeforeStart else {
            await voiceTestListens(false)
            return nil
        }
        do {
            try await capture.start(locale: Self.speechLocale(), onWords: onWords)
            let stillCurrent = stateLock.withLock { voiceState.spokenTestGeneration == generation && voiceState.spokenTestCapture === capture }
            guard stillCurrent else {
                await capture.cancel()
                await voiceTestListens(false)
                return nil
            }
            return nil
        } catch {
            let stillOurs = stateLock.withLock { () -> Bool in
                guard voiceState.spokenTestCapture === capture else { return false }
                voiceState.spokenTestCapture = nil
                return true
            }
            if stillOurs {
                await voiceTestListens(false)
            }
            return VoiceProblem.describing(error).message()
        }
    }

    func finishSpokenTestListening() async -> SpokenTestCaptureResult {
        guard let capture = stateLock.withLock({ () -> SpokenTestCapture? in
            voiceState.spokenTestGeneration &+= 1
            defer { voiceState.spokenTestCapture = nil }
            return voiceState.spokenTestCapture
        }) else {
            return .cancelled
        }
        let (transcript, error) = await capture.finish()
        await voiceTestListens(false)
        let text = transcript?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let transcript, !text.isEmpty {
            let grammar = stateLock.withLock { fastPath } ?? makeFastPath(over: catalog)
            if CalculatorDemoResult.opensCalculator(transcript, fastPath: grammar, applications: catalog, on: .windows) {
                return .calculator(await openCalculator())
            }
            return .heardOther(text)
        }
        if let error {
            return .problem(VoiceProblem.describing(error).message())
        }
        return .heardNothing(microphone: nil)
    }

    func cancelSpokenTestListening(forRequest: Bool = false) async {
        guard let capture = stateLock.withLock({ () -> SpokenTestCapture? in
            voiceState.spokenTestGeneration &+= 1
            return voiceState.spokenTestCapture
        }) else { return }
        if !forRequest, await capture.isCancelled { return }
        await close(capture, notifyPreempted: forRequest)
        if !forRequest {
            await voiceTestListens(false)
        }
    }

    /// Before the microphone: with nothing to understand it, or nothing to open, it would only end in "listening was interrupted".
    func whyItCannotHear() async -> VoiceTrouble? {
        let hasVoice = hearsSpeech
        // What only matters without a voice is not read at every press of the shortcut.
        let online = hasVoice ? nil : (try? configurationStore.load()).flatMap(WindowsProviderForm.speech)
        var hasItsKey = false
        if let ref = online?.secretRef { hasItsKey = (try? await secrets.secret(for: ref)) != nil }
        // A recording in its place is always there, and needs no permission.
        var microphone = PermissionStatus.granted
        if let device = self.microphone as? WindowsAudioInput {
            microphone = await WindowsPermissionsProvider(hasMicrophone: { device.isThere }).status(.microphone)
        }
        return VoiceTrouble.known(hasVoice: hasVoice, online: online, hasItsKey: hasItsKey, microphone: microphone)
    }

    /// On the pill for as long as it takes to read, and kept for Settings.
    func say(_ trouble: VoiceTrouble) {
        let number = lastVoiceTrouble.keep(trouble)
        guard let uiHost else { return }
        uiHost.overlayShow(stateCode: WindowsOverlay.stateCode(for: .error), detail: trouble.why)
        Task {
            try? await Task.sleep(for: .seconds(6))
            // What came since on the pill is not this.
            guard lastVoiceTrouble.isStill(number), await currentSession()?.state == .idle else { return }
            uiHost.overlayHide()
        }
    }
}
