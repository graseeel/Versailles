import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A recognizer session whose words, and death, the test decides.
private final class MortalSession: SpeechToTextSession, @unchecked Sendable {
    let transcripts: AsyncThrowingStream<Transcript, Error>
    private let continuation: AsyncThrowingStream<Transcript, Error>.Continuation

    init() { (transcripts, continuation) = AsyncThrowingStream.makeStream(of: Transcript.self) }

    func say(_ text: String) {
        let now = Date()
        continuation.yield(Transcript(id: UUID(), text: text, isFinal: false, locale: "pt-BR", confidence: 0.9,
                                      startedAt: now, updatedAt: now, providerID: "on-device"))
    }
    func die() { continuation.finish(throwing: VersaillesError.providerUnavailable("recognizer")) }
    func append(_ chunk: AudioChunk) async throws {}
    func finishInput() async throws {}
    func cancel() async { continuation.finish() }
}

private actor MortalRecognizer: OnDeviceSpeechRecognizing {
    nonisolated let id = ProviderID(rawValue: "on-device")
    nonisolated let kind = ProviderKind.speechToText
    nonisolated let displayName = "On device"
    nonisolated let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText]
    private(set) var sessions: [MortalSession] = []
    private let limit: Int

    init(limit: Int = .max) { self.limit = limit }

    func supportedLocales() async -> [String] { ["pt-BR"] }
    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        if sessions.count >= limit { throw VersaillesError.providerUnavailable("recognizer") }
        let session = MortalSession()
        sessions.append(session)
        return session
    }
}

/// "Pare" ends what is running, said during a continuous scroll (the real stop-only listener) or with the shortcut
/// during any task.
@Suite("Spoken stop", .timeLimit(.minutes(5)))
struct SpokenStopTests {
    // MARK: - Continuous scroll, with the real listener

    private struct Scroll {
        let coordinator: SessionCoordinator
        let time: ManualTimeSource
        let executor: FakeStepExecutor
        let overlay: LoopFakeOverlay
        let turn: Task<Void, Never>

        func count() async -> Int { await ContinuousScrollRequestTests.scrolls(executor).count }
    }

    /// "continua rolando pra baixo até eu falar pare", two scrolls in.
    private func startScroll(_ listener: any StopOnlyListening) async -> Scroll {
        let time = ManualTimeSource()
        let executor = FakeStepExecutor()
        let overlay = LoopFakeOverlay()
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: ContinuousScrollRequestTests.realRouter(), gate: FakeStepGate(), executor: executor,
                observer: ContinuousScrollRequestTests.movingPage(), voice: FakeVoiceIO(), overlay: overlay,
                journal: ActionJournal(), eventBus: EventBus(), userActivity: activity, stopListener: listener),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120)),
            timeSource: time.source)
        let turn = Task {
            await coordinator.runTurn(
                transcript: LoopTestFixtures.transcript("continua rolando pra baixo até eu falar pare"))
        }
        let scroll = Scroll(coordinator: coordinator, time: time, executor: executor, overlay: overlay, turn: turn)
        #expect(await ContinuousTestTime.pump(time) { await scroll.count() >= 2 })
        return scroll
    }

    /// The limits for opening again and for the first audio run on a time nobody moves: a loaded machine never gives up.
    private func listener(_ recognizer: MortalRecognizer) -> StopOnlyListener {
        StopOnlyListener(audioInput: FakeAudioInput.openMicrophone(), recognizer: recognizer, clock: ManualTimeSource().source)
    }

    @Test("the recognizer dies in the middle of the scroll and comes back: 'para de descer' still stops it")
    func recognizerDiesAndComesBack() async throws {
        let recognizer = MortalRecognizer()
        let scroll = await startScroll(listener(recognizer))
        try #require(await recognizer.sessions.first).die()
        #expect(await waitUntil { await recognizer.sessions.count == 2 })
        #expect(await scroll.coordinator.continuousRun?.listeningForStop == true)

        try #require(await recognizer.sessions.last).say("para de descer")
        // The word ends the loop with time standing still: moved while it was on its way, the loop's 60 s would end it
        // and the test would pass without the word ever being heard.
        #expect(await waitUntil { await scroll.coordinator.continuousRun == nil })
        #expect(scroll.time.elapsed < .seconds(60))
        // Required: after a give-up nobody moves the time, and the turn would never end.
        try #require(await ContinuousTestTime.pump(scroll.time) { await scroll.coordinator.state == .idle })
        await scroll.turn.value
        #expect(await !scroll.overlay.states.contains { $0.0 == .error })
    }

    @Test("the recognizer dies and does not come back: the scroll ends and the pill says why")
    func recognizerDiesForGood() async throws {
        let recognizer = MortalRecognizer(limit: 1)
        let scroll = await startScroll(listener(recognizer))
        let before = await scroll.count()
        try #require(await recognizer.sessions.first).die()
        // Required: after a give-up nobody moves the time, and the turn would never end.
        try #require(await ContinuousTestTime.pump(scroll.time) { await scroll.coordinator.state == .idle })
        await scroll.turn.value
        #expect(await scroll.count() < before + 10)
        #expect(await scroll.overlay.states.contains {
            $0.0 == .error && $0.1 == SpokenMessages.continuousListeningLost()
        })
    }

    @Test("the microphone cannot open: the pill says how to stop with the keyboard, and one Esc does it")
    func microphoneNotAllowed() async throws {
        let listener = StopOnlyListener(audioInput: FakeAudioInput.openMicrophone(), recognizer: MortalRecognizer(),
                                        mayOpenMicrophone: { false })
        let scroll = await startScroll(listener)
        #expect(await !listener.isListening)
        let run = await scroll.coordinator.continuousRun
        #expect(run?.listeningForStop == false)
        #expect(run?.detail == SpokenMessages.continuousScrollingUnheard())
        #expect(await scroll.overlay.states.contains { $0.1 == SpokenMessages.continuousScrollingUnheard() })
        #expect(await !scroll.overlay.states.contains { $0.1 == SpokenMessages.continuousScrolling() })

        await scroll.coordinator.handleUserInputEvent(.escapePressed(Date()))
        try #require(await ContinuousTestTime.pump(scroll.time) { await scroll.coordinator.continuousRun == nil })
        await scroll.turn.value
    }

    // MARK: - "pari" with the shortcut

    @Test("with nothing running, 'pari' is noise: it never reaches the router", arguments: ["pari", "Parem.", "paro"])
    func misheardStopWithNothingRunning(_ text: String) async throws {
        let router = FakeTurnRouter { _, _ in .ignore }
        let harness = LoopTestHarness(router: router)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(text, isFinal: true))
        #expect(await router.routedTranscripts.map(\.text) == [])
        #expect(await harness.coordinator.state == .idle)
    }

    @Test("with a task running, 'pari' stops it and is no new request", arguments: ["pari", "Parem.", "paro"])
    func misheardStopDuringATask(_ text: String) async throws {
        let router = FakeTurnRouter { _, _ in .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 20))]) }
        let harness = LoopTestHarness(router: router, executor: FakeStepExecutor(stepDelay: .seconds(600)))
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("organiza os arquivos"))
        #expect(await waitUntil { await harness.coordinator.state == .acting })
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript(text))
        #expect(await harness.coordinator.state == .interrupted)
        #expect(await router.routedTranscripts.map(\.text) == ["organiza os arquivos"])
        await harness.coordinator.stop()
    }
}
