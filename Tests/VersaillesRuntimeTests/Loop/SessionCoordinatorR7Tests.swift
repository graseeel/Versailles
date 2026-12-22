import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

// MARK: - R7 doubles

/// Router whose first call parks on a latch and then throws `CancellationError`
/// (the watchdog-abandoned body), while later calls answer immediately: the
/// deterministic shape of the L-R6-1 probe.
private actor AbandonedRouteRouter: TurnRouter {
    let routeLatch = LoopLatch()
    private(set) var routeCallCount = 0

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        routeCallCount += 1
        if routeCallCount == 1 {
            await routeLatch.enterAndWait()
            throw CancellationError()
        }
        return .ignore
    }
}

private func makeR7Coordinator(
    router: any TurnRouter,
    observer: any Observer = FakeObserver(),
    overlay: LoopFakeOverlay = LoopFakeOverlay(),
    voice: FakeVoiceIO = FakeVoiceIO()
) -> (coordinator: SessionCoordinator, journal: ActionJournal, eventBus: EventBus, voice: FakeVoiceIO, time: ManualTimeSource) {
    let journal = ActionJournal()
    let bus = EventBus()
    let time = ManualTimeSource()
    let coordinator = SessionCoordinator(
        dependencies: .init(
            router: router,
            gate: FakeStepGate(),
            executor: FakeStepExecutor(),
            observer: observer,
            voice: voice,
            overlay: overlay,
            journal: journal,
            eventBus: bus
        ),
        configuration: .init(
            turnTimeLimit: .milliseconds(120),
            interruptedDisplayDuration: .milliseconds(60)
        ),
        timeSource: time.source
    )
    return (coordinator, journal, bus, voice, time)
}

@Suite("SessionCoordinator R7 (CI closure)", .serialized)
struct SessionCoordinatorR7Tests {
    // MARK: L-R6-1 -- abandoned turn must never teardown inside the next turn

    @Test("Watchdog-abandoned turn does not call endActiveObservation during turn 2")
    func abandonedTurnDoesNotTeardownInsideNextTurn() async {
        let observer = FakeObserver()
        let router = AbandonedRouteRouter()
        let harness = makeR7Coordinator(router: router, observer: observer)
        let time = harness.time

        // Turn 1 parks inside the router; the watchdog (on manual time, so it fires only when the test
        // says) expires it and its own bounded cleanup runs exactly once.
        let turn1 = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("devagar")) }
        #expect(await router.routeLatch.waitUntilEntered())
        let expired = await time.advanceUntil {
            await harness.coordinator.state == .idle
        }
        #expect(expired)
        let watchdogTeardown = await waitUntil(timeout: .seconds(5).ceilingOnCI) {
            await observer.endCount == 1
        }
        #expect(watchdogTeardown)

        // Turn 2 opens: now the coordinator is `.listening` under a newer generation.
        await harness.coordinator.beginListening()
        #expect(await harness.coordinator.state == .listening)
        let endCountAtTurn2 = await observer.endCount

        // Release the abandoned body: its route throws CancellationError, landing
        // in the performTurn catch. The generation/expiry guard must fence it off.
        await router.routeLatch.open()
        await turn1.value

        // A buggy launch would reach the observer within moments; give it a
        // bounded window and require the count to stay exactly where turn 2 saw it.
        let leaked = await waitUntil(timeout: .seconds(2)) {
            await observer.endCount > endCountAtTurn2
        }
        #expect(!leaked, "abandoned turn 1 tore down the observer inside turn 2")
        #expect(await observer.endCount == endCountAtTurn2)
        #expect(await harness.coordinator.state == .listening)
        await harness.coordinator.stop()
    }

    // MARK: Voice failure mid-listening -- VoiceIO.errors wire

    @Test("Voice failure during listening publishes .failure and leaves .listening")
    func voiceFailureDuringListeningPublishesError() async {
        let router = FakeTurnRouter { _, _ in .ignore }
        let overlay = LoopFakeOverlay()
        let harness = makeR7Coordinator(router: router, overlay: overlay)
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.start()
        await harness.coordinator.beginListening()
        #expect(await harness.coordinator.state == .listening)

        await harness.voice.emitError(.network("microphone died"))

        let failed = await waitUntil(timeout: .seconds(5).ceilingOnCI) {
            await harness.coordinator.state == .error
        }
        #expect(failed, "coordinator stayed stuck in .listening after a voice failure")
        let sawFailure = await collector.waitFor(timeout: .seconds(5).ceilingOnCI) { events in
            events.contains { if case .failure = $0 { return true }; return false }
        }
        #expect(sawFailure)
        let displayed = await waitUntil(timeout: .seconds(2).ceilingOnCI) {
            await overlay.states.contains { $0.0 == .error && $0.1 == appText("Confira sua conexão com a internet.", "Check your internet connection.") }
        }
        #expect(displayed)
        await collector.stop()
        await harness.coordinator.stop()
    }
}
