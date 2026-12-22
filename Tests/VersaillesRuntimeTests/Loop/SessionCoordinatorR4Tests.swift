import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

// MARK: - R4 doubles

private actor ReplanCountingObserver: Observer {
    private var update: ObservationUpdate

    init(_ update: ObservationUpdate) { self.update = update }

    func currentObservation() async throws -> ObservationUpdate { update }

    func reobserve(after action: Action) async throws -> ObservationUpdate {
        var next = update
        next.elementsInvalidated = true
        return next
    }
}

private actor NonCooperativeGate: StepGate {
    let latch = LoopLatch()
    func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
        _ = step
        _ = context
        // Deliberately parks on a latch ignoring cancellation until released.
        await latch.enterAndWait()
        return .allow
    }
}

private func makeR4Coordinator(
    router: FakeTurnRouter,
    gate: any StepGate = FakeStepGate(),
    executor: any StepExecutor,
    observer: any Observer = FakeObserver(),
    voice: FakeVoiceIO = FakeVoiceIO(),
    overlay: any Overlay = LoopFakeOverlay(),
    configuration: SessionCoordinatorConfiguration = SessionCoordinatorConfiguration(
        interruptedDisplayDuration: .milliseconds(80)
    )
) -> (coordinator: SessionCoordinator, journal: ActionJournal, eventBus: EventBus, voice: FakeVoiceIO, time: ManualTimeSource) {
    let journal = ActionJournal()
    let eventBus = EventBus()
    let time = ManualTimeSource()
    let coordinator = SessionCoordinator(
        dependencies: SessionCoordinator.Dependencies(
            router: router,
            gate: gate,
            executor: executor,
            observer: observer,
            voice: voice,
            overlay: overlay,
            journal: journal,
            eventBus: eventBus
        ),
        configuration: configuration,
        timeSource: time.source
    )
    return (coordinator, journal, eventBus, voice, time)
}

@Suite("SessionCoordinator R4", .serialized)
struct SessionCoordinatorR4Tests {
    // MARK: Item 1 — bounded replanning (probe S5 as a test)

    @Test("Empty continuation streams are bounded: no-progress ends the turn promptly")
    func emptyContinuationStreamsTerminatePromptly() async {
        let empty = AsyncThrowingStream<PlannedStep, Error> { continuation in
            continuation.finish()
        }
        let step = LoopTestFixtures.step(.wait(milliseconds: 1))
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(step)])) },
            continueHandler: { _, _ in empty }
        )
        let observer = ReplanCountingObserver(
            ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 1)
        )
        let harness = makeR4Coordinator(
            router: router,
            executor: FakeStepExecutor(),
            observer: observer,
            configuration: SessionCoordinatorConfiguration(
                turnTimeLimit: .milliseconds(700),
                interruptedDisplayDuration: .milliseconds(80)
            )
        )

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("planeja"))

        let calls = await router.continuationContexts.count
        #expect(calls <= 3, "replan loop unbounded: \(calls) iterations")
        #expect(await harness.coordinator.state == .idle)
        await harness.coordinator.stop()
    }

    @Test("continuePlanner ceiling is maxSteps + 1 productive iterations")
    func continuePlannerCeilingIsBounded() async {
        let step = LoopTestFixtures.step(.wait(milliseconds: 1))
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(step)])) },
            continueHandler: { _, _ in makePlannedStream([.action(step)]) }
        )
        let observer = ReplanCountingObserver(
            ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 1)
        )
        let harness = makeR4Coordinator(
            router: router,
            executor: FakeStepExecutor(),
            observer: observer,
            configuration: SessionCoordinatorConfiguration(
                maxStepsPerTurn: 3,
                turnTimeLimit: .seconds(5),
                interruptedDisplayDuration: .milliseconds(80)
            )
        )

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("planeja"))

        let contexts = await router.continuationContexts
        #expect(contexts.count <= 4, "expected at most maxSteps+1 continuations, got \(contexts.count)")
        #expect(await harness.coordinator.state == .idle)
        await harness.coordinator.stop()
    }

    @Test("Planner answering twice without executable actions ends the turn nothing-done")
    func twoEmptyPlannerResponsesEndNothingDone() async {
        let empty = AsyncThrowingStream<PlannedStep, Error> { continuation in
            continuation.finish()
        }
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: empty) },
            continueHandler: { _, _ in empty }
        )
        let harness = makeR4Coordinator(
            router: router,
            executor: FakeStepExecutor(),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80))
        )

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("planeja"))

        #expect(await router.continuationContexts.count <= 3)
        #expect(await harness.voice.spokenTexts.contains(SpokenMessages.plannerGaveNoAction()))
        #expect(await harness.coordinator.state == .idle)
        await harness.coordinator.stop()
    }

    // MARK: Item 2 — F6 residual (concurrent double interrupt publishes once)

    @Test("Concurrent double interrupt publishes exactly one interruption")
    func concurrentDoubleInterruptPublishesOnce() async {
        let router = FakeTurnRouter { _, _ in
            .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 20))])
        }
        let harness = makeR4Coordinator(
            router: router,
            executor: FakeStepExecutor(stepDelay: .seconds(60))
        )
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("devagar"))
        let acting = await waitUntil { await harness.coordinator.state == .acting }
        #expect(acting)

        async let first: Void = harness.coordinator.interrupt(source: .ui)
        async let second: Void = harness.coordinator.interrupt(source: .ui)
        _ = await (first, second)
        #expect(await waitUntil { await !collector.interrupts().isEmpty })
        try? await Task.sleep(for: .milliseconds(100))

        #expect(await collector.interrupts() == [.ui])
        await collector.stop()
        await harness.coordinator.stop()
    }

    // MARK: Item 3a — decision route carries screenTextInPrompt

    @Test("Decision route marks screenTextInPrompt when observation carries screen text")
    func decisionRouteCarriesScreenTextInPrompt() async {
        let metadata = ObservationMetadata(
            focusedApp: LoopTestFixtures.sampleApp,
            containsScreenReadText: true
        )
        let observer = FakeObserver()
        await observer.setObservation(ObservationUpdate(
            snapshot: LoopTestFixtures.snapshot(),
            generation: 1,
            metadata: metadata
        ))
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))
        let router = FakeTurnRouter { _, _ in .decision(steps: [step]) }
        let gate = FakeStepGate()
        let harness = makeR4Coordinator(router: router, gate: gate, executor: FakeStepExecutor(), observer: observer)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica no enviar"))

        #expect(await gate.evaluatedContexts.first?.screenTextInPrompt == true)
        await harness.coordinator.stop()
    }

    // MARK: Item 3b — nil provenance is fail-closed

    @Test("Element step with nil provenance is rejected, never executed")
    func nilProvenanceStepIsRejected() async {
        let observer = FakeObserver()
        await observer.setObservation(ObservationUpdate(
            snapshot: LoopTestFixtures.snapshot(),
            generation: 9
        ))
        let step = ActionStep(
            id: UUID(),
            action: .click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1),
            origin: .user,
            provenance: nil
        )
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let executor = FakeStepExecutor()
        let harness = makeR4Coordinator(router: router, executor: executor, observer: observer)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica"))

        #expect(await executor.executedSteps.isEmpty)
        #expect(await harness.journal.entries().first?.outcome != nil)
        await harness.coordinator.stop()
    }

    @Test("Element step with matching provenance executes")
    func matchingProvenanceStepExecutes() async {
        let observer = FakeObserver()
        await observer.setObservation(ObservationUpdate(
            snapshot: LoopTestFixtures.snapshot(),
            generation: 1
        ))
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let executor = FakeStepExecutor()
        let harness = makeR4Coordinator(router: router, executor: executor, observer: observer)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica"))

        #expect(await executor.executedSteps.count == 1)
        await harness.coordinator.stop()
    }

    // MARK: Item 3c — PreparedRoute reuse requires identical final transcript

    @Test("Prepared route from a shorter partial is not reused for a longer final")
    func preparedRouteNotReusedForLongerFinal() async {
        let prepared = PreparedRoute(route: .local, partialTranscript: "apaga", payload: .local([.wait(milliseconds: 1)]))
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .ignore },
            speculateHandler: { _, _ in prepared }
        )
        let harness = makeR4Coordinator(router: router, executor: FakeStepExecutor())

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("apaga", isFinal: false))
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("apaga tudo"))

        #expect(await router.preparedRoutesReceived.first ?? nil == nil)
        await harness.coordinator.stop()
    }

    // MARK: Item 3d — declined record survives barge-in

    @Test("Compound phrase declines with a journal record and starts a new turn")
    func declinedRecordSurvivesBargeIn() async {
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1), risk: .medium)
        let gate = FakeStepGate { step, _ in
            if case .wait = step.action { return .allow }
            return .confirm(request: ConfirmationRequest(
                id: UUID(),
                summary: "Confirma apagar?",
                risk: .medium,
                step: step,
                expiresAt: Date().addingTimeInterval(60)
            ))
        }
        let router = FakeTurnRouter { transcript, _ in
            if transcript.text.contains("apaga tudo primeiro") {
                return .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 1))])
            }
            return .local(steps: [step])
        }
        let executor = FakeStepExecutor()
        let harness = makeR4Coordinator(
            router: router,
            gate: gate,
            executor: executor,
            overlay: LoopFakeOverlay(confirmationBehavior: .hang),
            configuration: SessionCoordinatorConfiguration(
                interruptedDisplayDuration: .milliseconds(80),
                confirmationTimeout: .seconds(30)
            )
        )
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("apaga")) }
        let pending = await waitUntil { await harness.coordinator.state == .awaitingConfirmation }
        #expect(pending)

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("sim, mas apaga tudo primeiro"))
        await turn.value
        // Awaited, not guessed at with a sleep: the declined record is written a tick after the turn ends.
        _ = await waitUntil {
            let declined = await harness.journal.entries().map(\.outcome).contains(.skipped(reason: "confirmation declined"))
            let executed = await executor.executedSteps
            return declined && !executed.isEmpty
        }

        let outcomes = await harness.journal.entries().map(\.outcome)
        #expect(outcomes.contains(.skipped(reason: "confirmation declined")))
        #expect(await executor.executedSteps.map(\.action) == [.wait(milliseconds: 1)])
        await harness.coordinator.stop()
    }

    // MARK: Item 3e — non-cooperative watchdog

    @Test("Non-cooperative gate cannot delay turn cleanup past the deadline")
    func watchdogForcesFinalStatePastNonCooperativeGate() async {
        let gate = NonCooperativeGate()
        let step = LoopTestFixtures.step(.wait(milliseconds: 1))
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let executor = FakeStepExecutor()
        let harness = makeR4Coordinator(
            router: router,
            gate: gate,
            executor: executor,
            configuration: SessionCoordinatorConfiguration(
                turnTimeLimit: .milliseconds(120),
                interruptedDisplayDuration: .milliseconds(80)
            )
        )

        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("devagar")) }
        #expect(await gate.latch.waitUntilEntered())
        await harness.time.expireWatchdog()
        await turn.value
        // Order proof: the turn concluded while the gate latch was still held.
        #expect(await executor.executedSteps.isEmpty)
        // The terminal notice is spoken by the detached bounded cleanup, so it may land a
        // tick after `runTurn` returns; poll instead of racing it (L-R5-6).
        let spokeLimit = await waitUntil(timeout: .seconds(5).ceilingOnCI) {
            await harness.voice.spokenTexts.contains(appText("Atingi o limite de tempo deste turno.", "I reached the time limit for this request."))
        }
        #expect(spokeLimit)
        #expect(await harness.coordinator.state == .idle)
        await gate.latch.open()
        await harness.coordinator.stop()
    }
}
