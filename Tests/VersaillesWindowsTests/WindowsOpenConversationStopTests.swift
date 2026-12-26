import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

private final class SteppedStopClock: @unchecked Sendable {
    private let lock = NSLock()
    private let origin = ContinuousClock.now
    private var elapsed = Duration.zero
    private var waiters: [(id: UUID, wake: Duration, continuation: CheckedContinuation<Void, any Error>)] = []

    var source: TextModelWaitClock {
        TextModelWaitClock(
            now: { [self] in lock.withLock { origin.advanced(by: elapsed) } },
            sleep: { [self] deadline in try await sleep(until: deadline) }
        )
    }

    var pendingCount: Int { lock.withLock { waiters.count } }

    func advance(by duration: Duration) {
        let due = lock.withLock { () -> [CheckedContinuation<Void, any Error>] in
            elapsed += duration
            let ready = waiters.filter { $0.wake <= elapsed }
            waiters.removeAll { $0.wake <= elapsed }
            return ready.map(\.continuation)
        }
        for waiter in due { waiter.resume() }
    }

    private func sleep(until deadline: ContinuousClock.Instant) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let wake = lock.withLock { origin.duration(to: deadline) }
                let resumeNow = lock.withLock { () -> Bool in
                    if wake <= elapsed { return true }
                    waiters.append((id, wake, continuation))
                    return false
                }
                if resumeNow { continuation.resume() }
            }
        } onCancel: {
            let cancelled = lock.withLock { () -> CheckedContinuation<Void, any Error>? in
                guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return waiters.remove(at: index).continuation
            }
            cancelled?.resume(throwing: CancellationError())
        }
    }
}

private final class CountingAudioInput: AudioInput, @unchecked Sendable {
    private let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    private var levels: [AsyncStream<Float>.Continuation] = []
    private var hostNanos: UInt64 = 1_000_000_000
    private var stops = 0

    var stopCount: Int { lock.withLock { stops } }
    var latency: Duration { .zero }

    var level: AsyncStream<Float> {
        let (stream, cont) = AsyncStream<Float>.makeStream()
        lock.withLock { levels.append(cont) }
        return stream
    }

    func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let (stream, cont) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        lock.withLock { continuation = cont }
        return stream
    }

    func stop() async {
        let cont = lock.withLock { () -> AsyncThrowingStream<AudioChunk, Error>.Continuation? in
            stops += 1
            defer { continuation = nil }
            return continuation
        }
        cont?.finish()
    }

    func emitTone(milliseconds: Int = 300, amplitude: Int16 = 8_000) {
        let samples = (0..<320).map { Int16(Double(amplitude) * sin(Double($0) * 2 * .pi * 440 / 16_000)) }
        let data = samples.withUnsafeBytes { Data($0) }
        emit(data: data, level: Float(abs(Int(amplitude))) / 32_768.0, chunks: max(1, milliseconds / 20))
    }

    func emitSilence(milliseconds: Int = 900) {
        emit(data: Data(count: 640), level: 0, chunks: max(1, milliseconds / 20))
    }

    private func emit(data: Data, level: Float, chunks: Int) {
        for _ in 0..<chunks {
            let (cont, stamp, levelTargets) = lock.withLock { () -> (AsyncThrowingStream<AudioChunk, Error>.Continuation?, UInt64, [AsyncStream<Float>.Continuation]) in
                hostNanos += 20_000_000
                return (continuation, hostNanos, levels)
            }
            cont?.yield(AudioChunk(format: format, data: data, hostTimeNanos: stamp))
            for target in levelTargets { target.yield(level) }
        }
    }
}

private final class ScriptedParakeet: ParakeetTranscribing, @unchecked Sendable {
    private let queue = Locked<[String]>([])
    func enqueue(_ text: String) { queue.update { $0.append(text) } }
    func transcribe(_ samples: [Float]) async throws -> (text: String, confidence: Double?) {
        let next = queue.update { items in
            items.isEmpty ? "" : items.removeFirst()
        }
        return (next, nil)
    }
}

private final class DirectSTT: SpeechToTextProvider, OnDeviceSpeechRecognizing, @unchecked Sendable {
    let id = ProviderID(rawValue: "direct-stt")
    let kind = ProviderKind.speechToText
    let displayName = "Direct"
    let capabilities: Set<Capability> = [.speechToText]
    private let lock = NSLock()
    private var active: Session?
    private var sessions = 0
    private var cancels = 0
    private var receivedChunks = 0
    var sessionCount: Int { lock.withLock { sessions } }
    var cancelCount: Int { lock.withLock { cancels } }
    var appendedChunks: Int { lock.withLock { receivedChunks } }

    func supportedLocales() async -> [String] { ["pt-BR"] }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        let session = Session(owner: self)
        lock.withLock {
            sessions += 1
            active = session
        }
        return session
    }

    func emit(text: String, isFinal: Bool = true) {
        lock.withLock { active }?.emit(text: text, isFinal: isFinal)
    }

    private func recordCancel() { lock.withLock { cancels += 1 } }
    private func recordChunk() { lock.withLock { receivedChunks += 1 } }

    final class Session: SpeechToTextSession, @unchecked Sendable {
        private let owner: DirectSTT
        private let pair = AsyncThrowingStream<Transcript, Error>.makeStream()
        var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }
        init(owner: DirectSTT) { self.owner = owner }
        func emit(text: String, isFinal: Bool) {
            let now = Date()
            pair.continuation.yield(Transcript(id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR",
                                               startedAt: now, updatedAt: now, providerID: "direct-stt"))
        }
        func append(_ chunk: AudioChunk) async throws { owner.recordChunk() }
        func finishInput() async throws {}
        func cancel() async {
            owner.recordCancel()
            pair.continuation.finish()
        }
    }
}

private final class RecordingRouter: TurnRouter, @unchecked Sendable {
    let asked = Locked<[String]>([])
    private let reply: String?
    init(reply: String? = nil) { self.reply = reply }
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        asked.update { $0.append(transcript.text) }
        if let reply { return .local(steps: [], spokenReply: reply) }
        let step = ActionStep(id: UUID(), action: .wait(milliseconds: 60_000), origin: .fastPath)
        return .local(steps: [step])
    }
}

private final class HoldingExecutor: StepExecutor, @unchecked Sendable {
    let executed = Locked(0)
    private let gate = AsyncStream<Void>.makeStream()
    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        executed.update { $0 += 1 }
        for await _ in gate.stream {}
        return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: false)
    }
    func resetInterruptState() async {}
    func stopMonitoring() {}
}

private final class HeldTTS: TextToSpeechProvider, @unchecked Sendable {
    let id = ProviderID(rawValue: "held-tts")
    let kind = ProviderKind.textToSpeech
    let displayName = "HeldTTS"
    let capabilities: Set<Capability> = []
    private let lock = NSLock()
    private var cont: AsyncThrowingStream<AudioChunk, Error>.Continuation?
    func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> {
        AsyncThrowingStream { continuation in self.lock.withLock { self.cont = continuation } }
    }
    func begin() {
        let loud = [Int16](repeating: 8_000, count: 1_600)
        lock.withLock { cont }?.yield(AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
                                                 data: loud.withUnsafeBytes { Data($0) }, hostTimeNanos: 0))
    }
    func finish() { lock.withLock { cont }?.finish() }
}

@MainActor private func alwaysPresent() -> SessionPresence {
    SessionPresence(observe: { _ in {} }, read: { .init(locked: false, onScreen: true) }, settle: .milliseconds(10))
}

private func awaitWhileDraining(_ audio: CountingAudioInput, _ condition: () async -> Bool) async {
    while await condition(), !Task.isCancelled {
        audio.emitSilence(milliseconds: 20)
        try? await Task.sleep(for: .milliseconds(5))
    }
}

@Suite("Stopping inside an open conversation on Windows", .timeLimit(.minutes(1)))
struct WindowsOpenConversationStopTests {
    @Test func paraDuringActingKeepsMicrophoneOpenThroughAssemblyAndHearsNextPhrase() async throws {
        let folder = folderWithNoVoices()
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = CountingAudioInput()
        let parakeet = ScriptedParakeet()
        let router = RecordingRouter()
        let assembly = WindowsSessionAssembly(
            overlay: FakeOverlay(),
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
            microphone: audio,
            voicesFolder: folder,
            presence: alwaysPresent
        )
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = WindowsParakeetProvider(inference: parakeet, reserve: nil, livePartials: false)
        hooks.router = router
        hooks.observer = NotepadInFront()
        hooks.executor = HoldingExecutor()
        hooks.playback = SoundPlaying(false)
        hooks.silent = true
        assembly.use(hooks)
        await assembly.start()
        assembly.fastPath = FastPathEngine()
        let session = try #require(assembly.currentSession())
        let called = try #require(assembly.stateLock.withLock { assembly.voiceState.called })

        await assembly.startListening()
        await pollWhile { await session.state != .listening }

        parakeet.enqueue("faz uma tarefa longa")
        audio.emitTone()
        audio.emitSilence()
        await pollWhile { await session.state != .acting }

        parakeet.enqueue("para")
        audio.emitTone()
        audio.emitSilence()
        await pollWhile { await session.state != .interrupted }

        parakeet.enqueue("abre a calculadora")
        audio.emitTone()
        audio.emitSilence()
        await pollWhile { audio.stopCount == 0 && router.asked.value.count < 2 }

        #expect(audio.stopCount == 0, "the microphone closed on 'para' in an open conversation")
        #expect(called.isOpen)
        #expect(router.asked.value == ["faz uma tarefa longa", "abre a calculadora"])
        await assembly.stop()
    }

    @Test func compoundStopKeepsMicrophoneOpenAndIgnoresDuplicateStopAndAcceptsNextPhrase() async throws {
        let folder = folderWithNoVoices()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = SteppedStopClock()
        let audio = CountingAudioInput()
        let stt = DirectSTT()
        let router = RecordingRouter()
        let executor = HoldingExecutor()
        let assembly = WindowsSessionAssembly(
            overlay: FakeOverlay(),
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
            microphone: audio,
            voicesFolder: folder,
            presence: alwaysPresent
        )
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = stt
        assembly.use(hooks)
        let called = CalledVoiceIO(VoicePipeline(dependencies: .init(
            audioInput: assembly.listening.requests,
            speechToText: OnlyTheRequestLeaves(asked: stt, waiting: stt),
            textToSpeech: FakeTextToSpeech(),
            audioOutput: FakeAudioOutput(),
            hostTime: { WindowsAudioInput.hostTimeNanos() }
        )), soundPlaying: { false }, isRequest: { _, _ in true })
        assembly.stateLock.withLock {
            assembly.fastPath = FastPathEngine()
            assembly.voiceState.called = called
            assembly.voiceState.hearsHere = true
            assembly.voiceState.canListen = true
            assembly.voiceState.speechToText = stt
        }
        let session = SessionCoordinator(
            dependencies: .init(
                router: router,
                gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: executor,
                observer: NotepadInFront(),
                voice: called,
                overlay: assembly.overlayWhileSpeaking(),
                journal: ActionJournal(),
                eventBus: assembly.eventBus,
                mediaPlayback: SoundPlaying(true),
                recentRequest: assembly.recentRequest,
                keepsMicrophoneOnVoiceStop: { [weak assembly, weak called] in
                    called?.isConversing == true && assembly?.hearsHere == true
                }
            ),
            configuration: .init(interruptedDisplayDuration: .milliseconds(1_500), silentMode: true),
            system: .windows,
            timeSource: clock.source
        )
        await assembly.follow(session)
        assembly.hear(session)
        await session.start(monitorVoice: false)
        await assembly.requests.begins(opensMicrophone: true)
        await called.press(conversation: true) { await session.beginListening(locale: "pt-BR") }
        await pollWhile { await session.state != .listening }

        stt.emit(text: "faz uma tarefa longa")
        await awaitWhileDraining(audio) { await session.state != .acting }
        await awaitWhileDraining(audio) { stt.sessionCount < 2 }
        let cancelsBefore = stt.cancelCount

        stt.emit(text: "cancela isso")
        await awaitWhileDraining(audio) { await session.state != .interrupted }
        await pollWhile { clock.pendingCount == 0 }

        #expect(audio.stopCount == 0)
        #expect(stt.cancelCount == cancelsBefore)
        #expect(called.isOpen)

        // Duplicate "para" queued immediately ahead of the next request is consumed in FIFO order and ignored.
        stt.emit(text: "para")
        stt.emit(text: "abre a calculadora")
        // The step runs after the router answered: both are waited for.
        await awaitWhileDraining(audio) { router.asked.value.count < 2 || executor.executed.value < 2 }

        #expect(router.asked.value == ["faz uma tarefa longa", "abre a calculadora"])
        #expect(executor.executed.value == 2)
        #expect(audio.stopCount == 0)
        await session.stop()
        await assembly.stop()
    }

    @Test func endListeningClosesMicrophoneDuringInterrupted() async throws {
        let folder = folderWithNoVoices()
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = CountingAudioInput()
        let parakeet = ScriptedParakeet()
        let assembly = WindowsSessionAssembly(
            overlay: FakeOverlay(),
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
            microphone: audio,
            voicesFolder: folder,
            presence: alwaysPresent
        )
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = WindowsParakeetProvider(inference: parakeet, reserve: nil, livePartials: false)
        hooks.router = RecordingRouter()
        hooks.observer = NotepadInFront()
        hooks.executor = HoldingExecutor()
        hooks.playback = SoundPlaying(false)
        hooks.silent = true
        assembly.use(hooks)
        await assembly.start()
        assembly.fastPath = FastPathEngine()
        let session = try #require(assembly.currentSession())
        let called = try #require(assembly.stateLock.withLock { assembly.voiceState.called })

        await assembly.startListening()
        await pollWhile { await session.state != .listening }
        parakeet.enqueue("faz uma tarefa longa")
        audio.emitTone()
        audio.emitSilence()
        await pollWhile { await session.state != .acting }

        parakeet.enqueue("para")
        audio.emitTone()
        audio.emitSilence()
        await pollWhile { await session.state != .interrupted }

        await assembly.endListening()
        #expect(!called.isOpen)
        #expect(audio.stopCount == 1)
        await assembly.stop()
    }

    @Test func noLocalRecognizerClosesMicrophoneOnPara() async throws {
        let folder = folderWithNoVoices()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = SteppedStopClock()
        let audio = CountingAudioInput()
        let stt = DirectSTT()
        let assembly = WindowsSessionAssembly(
            overlay: FakeOverlay(),
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
            microphone: audio,
            voicesFolder: folder,
            presence: alwaysPresent
        )
        let called = CalledVoiceIO(VoicePipeline(dependencies: .init(
            audioInput: assembly.listening.requests,
            speechToText: OnlyTheRequestLeaves(asked: stt, waiting: stt),
            textToSpeech: FakeTextToSpeech(),
            audioOutput: FakeAudioOutput(),
            hostTime: { WindowsAudioInput.hostTimeNanos() }
        )), soundPlaying: { false }, isRequest: { _, _ in true })
        assembly.stateLock.withLock {
            assembly.fastPath = FastPathEngine()
            assembly.voiceState.called = called
            assembly.voiceState.hearsHere = false
            assembly.voiceState.canListen = true
            assembly.voiceState.speechToText = stt
        }
        let session = SessionCoordinator(
            dependencies: .init(
                router: RecordingRouter(),
                gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: HoldingExecutor(),
                observer: NotepadInFront(),
                voice: called,
                overlay: assembly.overlayWhileSpeaking(),
                journal: ActionJournal(),
                eventBus: assembly.eventBus,
                mediaPlayback: SoundPlaying(false),
                recentRequest: assembly.recentRequest,
                keepsMicrophoneOnVoiceStop: { [weak assembly, weak called] in
                    called?.isConversing == true && assembly?.hearsHere == true
                }
            ),
            configuration: .init(interruptedDisplayDuration: .milliseconds(1_500), silentMode: true),
            system: .windows,
            timeSource: clock.source
        )
        await assembly.follow(session)
        assembly.hear(session)
        await session.start(monitorVoice: false)
        await assembly.requests.begins(opensMicrophone: true)
        await called.press(conversation: true) { await session.beginListening(locale: "pt-BR") }
        await pollWhile { await session.state != .listening }

        stt.emit(text: "faz uma tarefa longa")
        await awaitWhileDraining(audio) { await session.state != .acting }
        await awaitWhileDraining(audio) { stt.sessionCount < 2 }

        stt.emit(text: "para")
        await awaitWhileDraining(audio) { await session.state != .interrupted }
        await pollWhile { audio.stopCount == 0 }
        #expect(audio.stopCount == 1)
        #expect(!called.isOpen)
        await session.stop()
        await assembly.stop()
    }

    @Test func heldReplyAudioIsDroppedOnKeptMicrophoneInterrupt() async throws {
        let folder = folderWithNoVoices()
        defer { try? FileManager.default.removeItem(at: folder) }
        let clock = SteppedStopClock()
        let audio = CountingAudioInput()
        let stt = DirectSTT()
        let tts = HeldTTS()
        let assembly = WindowsSessionAssembly(
            overlay: FakeOverlay(),
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
            microphone: audio,
            voicesFolder: folder,
            presence: alwaysPresent
        )
        var hooks = WindowsSessionAssembly.TestHooks()
        hooks.recognizer = stt
        assembly.use(hooks)
        let pipeline = VoicePipeline(dependencies: .init(
            audioInput: assembly.listening.requests,
            speechToText: OnlyTheRequestLeaves(asked: stt, waiting: stt),
            textToSpeech: tts,
            audioOutput: AssistantSpeakers(FakeAudioOutput(), tail: assembly.tail),
            hostTime: { WindowsAudioInput.hostTimeNanos() }
        ))
        let seenLevels = Locked(0)
        let levels = await pipeline.level
        let levelWatcher = Task {
            for await _ in levels { seenLevels.update { $0 += 1 } }
        }
        defer { levelWatcher.cancel() }
        let called = CalledVoiceIO(pipeline, soundPlaying: { false }, isRequest: { _, _ in true })
        assembly.stateLock.withLock {
            assembly.fastPath = FastPathEngine()
            assembly.voiceState.called = called
            assembly.voiceState.hearsHere = true
            assembly.voiceState.canListen = true
            assembly.voiceState.speechToText = stt
        }
        let session = SessionCoordinator(
            dependencies: .init(
                router: RecordingRouter(reply: "Hoje faz sol."),
                gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: HoldingExecutor(),
                observer: NotepadInFront(),
                voice: called,
                overlay: assembly.overlayWhileSpeaking(),
                journal: ActionJournal(),
                eventBus: assembly.eventBus,
                mediaPlayback: SoundPlaying(false),
                recentRequest: assembly.recentRequest,
                keepsMicrophoneOnVoiceStop: { [weak assembly, weak called] in
                    called?.isConversing == true && assembly?.hearsHere == true
                }
            ),
            configuration: .init(interruptedDisplayDuration: .milliseconds(1_500), silentMode: false),
            system: .windows,
            timeSource: clock.source
        )
        await assembly.follow(session)
        assembly.hear(session)
        await session.start(monitorVoice: false)
        await assembly.requests.begins(opensMicrophone: true)
        await called.press(conversation: true) { await session.beginListening(locale: "pt-BR") }
        await pollWhile { await session.state != .listening }

        stt.emit(text: "que tempo faz")
        await awaitWhileDraining(audio) { await !session.isReadingAloud }
        tts.begin()
        let levelsBefore = seenLevels.value
        audio.emitTone(milliseconds: 60, amplitude: 200)
        await pollWhile { seenLevels.value < levelsBefore + 3 }
        let chunksBefore = stt.appendedChunks

        await session.interrupt(source: .voice, keepsMicrophone: true)
        #expect(audio.stopCount == 0)
        #expect(called.isOpen)
        #expect(await !session.isReadingAloud)

        audio.emitSilence(milliseconds: 20)
        await pollWhile { stt.appendedChunks == chunksBefore }
        #expect(stt.appendedChunks == chunksBefore + 1, "reply audio held during playback leaked into STT")
        tts.finish()
        await session.stop()
        await assembly.stop()
    }

    @Test func openConversationReenterDoesNotDropMidSentenceUtterance() async throws {
        let folder = folderWithNoVoices()
        defer { try? FileManager.default.removeItem(at: folder) }
        let audio = CountingAudioInput()
        let stt = DirectSTT()
        let assembly = WindowsSessionAssembly(
            overlay: FakeOverlay(),
            secrets: InMemorySecretStore(),
            configurationStore: ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json")),
            microphone: audio,
            voicesFolder: folder,
            presence: alwaysPresent
        )
        let called = CalledVoiceIO(VoicePipeline(dependencies: .init(
            audioInput: audio,
            speechToText: stt,
            hostTime: { WindowsAudioInput.hostTimeNanos() }
        )), soundPlaying: { false }, isRequest: { _, _ in true })
        let session = SessionCoordinator(
            dependencies: .init(
                router: RecordingRouter(),
                gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: HoldingExecutor(),
                observer: NotepadInFront(),
                voice: called,
                overlay: FakeOverlay(),
                journal: ActionJournal(),
                eventBus: assembly.eventBus
            ),
            configuration: .init(silentMode: true),
            system: .windows
        )
        let live = await MainActor.run {
            WindowsLiveSpeech(
                over: called,
                session: session,
                pill: FakeOverlay(),
                grammar: { (FastPathEngine(), nil, nil) },
                isRequest: { _, _ in true },
                frontmostApplication: { nil },
                tell: { _ in }
            )
        }
        called.live = live
        called.press(conversation: true)
        try await called.startListening(locale: "pt-BR", format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
        let seenFinal = Locked(false)
        let seenPartial = Locked(false)
        let events = called.events
        let watcher = Task {
            for await event in events {
                if case let .transcript(heard) = event {
                    if heard.isFinal { seenFinal.value = true } else { seenPartial.value = true }
                }
            }
        }
        defer { watcher.cancel() }
        stt.emit(text: "para", isFinal: true)
        await awaitWhileDraining(audio) { !seenFinal.value }

        // The recognizer's words leave with the next piece of audio. Half a second of silence at most is fed: a little
        // more ends the sentence, and under load the wait for the watcher fed that much.
        stt.emit(text: "abre o bloco de notas", isFinal: false)
        for _ in 0..<25 where !seenPartial.value {
            audio.emitSilence(milliseconds: 20)
            try? await Task.sleep(for: .milliseconds(20))
        }
        await pollWhile { !seenPartial.value }
        #expect(await live.isMidSentence)

        called.goOn()
        try await called.startListening(locale: "pt-BR", format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16))
        #expect(await live.isMidSentence, "re-entering OpenConversation wiped out the in-progress utterance")
        await called.stopListening()
    }
}
