import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

// MARK: - R8 doubles

/// Router whose first call parks on a latch (the watchdog-abandoned turn 1);
/// later calls answer immediately.
private actor ParkedRouteThenLocalRouter: TurnRouter {
    let routeLatch = LoopLatch()
    let steps: [ActionStep]
    private(set) var routeCallCount = 0

    init(steps: [ActionStep] = []) { self.steps = steps }

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        routeCallCount += 1
        if routeCallCount == 1 {
            await routeLatch.enterAndWait()
            throw CancellationError()
        }
        return .local(steps: steps, spokenReply: "feito")
    }
}

/// Voice that parks every `speak` on a latch (ignoring cancellation) after
/// recording entry, so a turn abandoned inside `speakReply` is observable by
/// order. Carries its own `errors` stream (single-consumer, like the real one).
private actor ParkableVoice: VoiceIO {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    nonisolated let errors: AsyncStream<VersaillesError>
    private let errorsContinuation: AsyncStream<VersaillesError>.Continuation
    let speakLatch = LoopLatch()
    private(set) var spokenTexts: [String] = []
    private(set) var speakEnteredCount = 0

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: VersaillesError.self)
        self.errors = stream
        self.errorsContinuation = continuation
    }

    func emitError(_ error: VersaillesError) {
        errorsContinuation.yield(error)
    }

    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}

    func speak(_ text: String, voice: String?, locale: String) async throws {
        speakEnteredCount += 1
        spokenTexts.append(text)
        await speakLatch.enterAndWait()
    }

    func stopSpeaking() async {}
}

private func makeR8Coordinator(
    router: any TurnRouter,
    observer: any Observer = FakeObserver(),
    voice: any VoiceIO = FakeVoiceIO(),
    configuration: SessionCoordinatorConfiguration = SessionCoordinatorConfiguration(
        turnTimeLimit: .milliseconds(120),
        interruptedDisplayDuration: .milliseconds(60)
    ),
    confirmPresent: (@Sendable () async -> Bool)? = nil
) -> (coordinator: SessionCoordinator, journal: ActionJournal, eventBus: EventBus, time: ManualTimeSource) {
    let journal = ActionJournal()
    let bus = EventBus()
    let time = ManualTimeSource()
    return (SessionCoordinator(
        dependencies: .init(
            router: router,
            gate: FakeStepGate(),
            executor: FakeStepExecutor(),
            observer: observer,
            voice: voice,
            overlay: LoopFakeOverlay(),
            journal: journal,
            eventBus: bus,
            confirmPresent: confirmPresent
        ),
        configuration: configuration,
        timeSource: time.source
    ), journal, bus, time)
}

/// Router that answers a batch route immediately (turn 1), so the turn parks
/// inside the voice's `speakReply` latch instead of inside the router.
private actor ImmediateLocalRouter: TurnRouter {
    let steps: [ActionStep]
    let spokenReply: String?

    init(steps: [ActionStep], spokenReply: String?) {
        self.steps = steps
        self.spokenReply = spokenReply
    }

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        .local(steps: steps, spokenReply: spokenReply)
    }
}

@Suite("SessionCoordinator R8 (re-review 7)", .serialized)
struct SessionCoordinatorR8Tests {
    // MARK: L-R7-1 (PROBE 5 promoted) -- voice failure after watchdog expiry

    @Test("Voice failure during listening after a watchdog-expired turn publishes .failure", .timeLimit(.minutes(5)))
    func voiceFailureAfterWatchdogExpiryIsNotDropped() async {
        let observer = FakeObserver()
        let router = ParkedRouteThenLocalRouter()
        let voice = ParkableVoice()
        let harness = makeR8Coordinator(router: router, observer: observer, voice: voice)
        let time = harness.time
        let collector = await EventCollector(bus: harness.eventBus)

        // Turn 1 parks inside the router; the watchdog (manual time) expires it once the test lets it.
        let turn1 = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("devagar")) }
        #expect(await router.routeLatch.waitUntilEntered())
        let expired = await time.advanceUntil {
            await harness.coordinator.state == .idle
        }
        #expect(expired)

        // New listening window — it must own a fresh generation (L-R7-1) so the
        // voice-failure fence accepts this window's errors.
        await harness.coordinator.start()
        await harness.coordinator.beginListening()
        #expect(await harness.coordinator.state == .listening)

        await voice.emitError(.network("microphone died"))
        let failed = await waitUntil {
            await harness.coordinator.state == .error
        }
        #expect(failed, "coordinator stayed stuck in .listening after a voice failure post-watchdog (L-R7-1)")
        let sawFailure = await collector.waitFor { events in
            events.contains { if case .failure = $0 { return true }; return false }
        }
        #expect(sawFailure)

        // The abandoned body is still parked; releasing it must not resurrect anything.
        await router.routeLatch.open()
        await turn1.value
        await collector.stop()
        await harness.coordinator.stop()
    }

    // MARK: L-R7-2 (PROBE 2 promoted) -- batch end after speakReply must not leak into turn 2

    @Test("Abandoned batch turn parked in speakReply does not teardown or drop turn 2")
    func abandonedBatchSpeakReplyDoesNotLeakIntoNextTurn() async {
        let observer = FakeObserver()
        let voice = ParkableVoice()
        let step = LoopTestFixtures.step(.wait(milliseconds: 1))
        let router = ImmediateLocalRouter(steps: [step], spokenReply: "feito")
        let harness = makeR8Coordinator(router: router, observer: observer, voice: voice)
        let time = harness.time

        // Turn 1 executes its step, then parks inside `speakReply` until the
        // watchdog (manual time) expires it. Its bounded cleanup runs exactly once.
        let turn1 = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("executa lote")) }
        #expect(await voice.speakLatch.waitUntilEntered())
        let expired = await time.advanceUntil {
            await harness.coordinator.state == .idle
        }
        #expect(expired)
        let watchdogTeardown = await waitUntil(timeout: .seconds(5).ceilingOnCI) {
            await observer.endCount == 1
        }
        #expect(watchdogTeardown)

        // Turn 2 opens: the coordinator is `.listening` under a newer generation.
        await harness.coordinator.beginListening()
        #expect(await harness.coordinator.state == .listening)
        let endCountAtTurn2 = await observer.endCount

        // Release the abandoned body: it resumes after `speakReply`. The
        // generation/expiry guard must fence off BOTH the teardown launch and
        // the `.idle` transition (L-R7-2).
        await voice.speakLatch.open()
        await turn1.value

        let leaked = await waitUntil(timeout: .seconds(2)) {
            await observer.endCount > endCountAtTurn2
        }
        #expect(!leaked, "abandoned turn 1 tore down the observer inside turn 2 after speakReply")
        #expect(await observer.endCount == endCountAtTurn2)
        #expect(await harness.coordinator.state == .listening, "abandoned turn 1 dropped turn 2 from .listening to .idle")
        await harness.coordinator.stop()
    }

    // MARK: L-R7-3 -- single-use coordinator: start() after stop() refuses, typed, no trap

    @Test("Start after stop records .alreadyStopped and never resurrects the voice monitors")
    func startAfterStopRecordsTypedErrorAndDoesNotRestart() async {
        let voice = FakeVoiceIO()
        let harness = makeR8Coordinator(
            router: FakeTurnRouter { _, _ in .ignore },
            voice: voice
        )
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.start()
        #expect(await harness.coordinator.startError == nil)
        await harness.coordinator.beginListening()
        #expect(await harness.coordinator.state == .listening)
        await harness.coordinator.stop()
        #expect(await harness.coordinator.startError == nil)

        // Refused, typed — never a trap, never a silent restart (L-R7-3).
        await harness.coordinator.start()
        #expect(await harness.coordinator.startError == .alreadyStopped)
        #expect(await harness.coordinator.state == .idle)

        // Even if a second start() is attempted again, no new monitors are
        // created: a voice failure produces no `.failure`.
        await harness.coordinator.start()
        #expect(await harness.coordinator.startError == .alreadyStopped)
        await voice.emitError(.network("after stop"))
        let silentWindow = await waitUntil(timeout: .milliseconds(300)) {
            await collector.events.contains { if case .failure = $0 { return true }; return false }
        }
        #expect(!silentWindow, "restarted monitor published a failure after stop()")
        await collector.stop()
    }

    // MARK: A stopped session opens no microphone

    @Test("a listening on its way when the session stops opens no microphone")
    func aListeningOnItsWayStopsWithTheSession() async {
        let voice = FakeVoiceIO(), asked = LoopLatch()
        let harness = makeR8Coordinator(router: FakeTurnRouter { _, _ in .ignore }, voice: voice, confirmPresent: {
            await asked.enterAndWait()
            return true
        })
        let listening = Task { await harness.coordinator.beginListening() }
        #expect(await asked.waitUntilEntered())
        await harness.coordinator.stop()
        await asked.open()
        await listening.value
        #expect(await voice.startListeningCount == 0)
        #expect(await harness.coordinator.state == .idle)
    }

    @Test("a microphone that opens while the session stops is closed")
    func aMicrophoneThatOpensDuringTheStopIsClosed() async {
        let voice = OpensLate()
        let harness = makeR8Coordinator(router: FakeTurnRouter { _, _ in .ignore }, voice: voice)
        let listening = Task { await harness.coordinator.beginListening() }
        #expect(await voice.opening.waitUntilEntered())
        await harness.coordinator.stop()
        await voice.opening.open()
        await listening.value
        #expect(await !voice.isOpen)
    }
}

/// A voice told to close before its microphone is open has nothing to close, and opens it after.
private actor OpensLate: VoiceIO {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    let opening = LoopLatch()
    private(set) var isOpen = false
    func startListening(locale: String, format: AudioFormat) async throws {
        await opening.enterAndWait()
        isOpen = true
    }
    func stopListening() async { isOpen = false }
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
}
