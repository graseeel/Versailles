import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

// MARK: - R5 doubles (promoted from review RR2 probes)

/// Observer whose teardown parks on a latch (ignoring cancellation) until the
/// test releases it: proves the watchdog by event order, never by the clock.
private actor NonCooperativeObserver: Observer {
    private let update: ObservationUpdate
    let teardownLatch = LoopLatch()
    init(update: ObservationUpdate) { self.update = update }
    func currentObservation() async throws -> ObservationUpdate { update }
    func reobserve(after action: Action) async throws -> ObservationUpdate { update }
    func endActiveObservation() async {
        await teardownLatch.enterAndWait()
    }
}

/// Voice whose speech parks on a latch (ignoring cancellation) until released.
private actor NonCooperativeVoice: VoiceIO {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    private let speakLatch: LoopLatch?
    init(speakLatch: LoopLatch? = nil) { self.speakLatch = speakLatch }
    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
    func speak(_ text: String, voice: String?, locale: String) async throws {
        if let speakLatch { await speakLatch.enterAndWait() }
    }
    func stopSpeaking() async {}
}

private func makeR5Coordinator(
    router: FakeTurnRouter,
    executor: FakeStepExecutor,
    observer: any Observer = FakeObserver(),
    voice: any VoiceIO = FakeVoiceIO(),
    gate: any StepGate = FakeStepGate()
) -> (coordinator: SessionCoordinator, journal: ActionJournal, eventBus: EventBus, time: ManualTimeSource) {
    let journal = ActionJournal()
    let bus = EventBus()
    let time = ManualTimeSource()
    return (SessionCoordinator(
        dependencies: .init(
            router: router,
            gate: gate,
            executor: executor,
            observer: observer,
            voice: voice,
            overlay: LoopFakeOverlay(),
            journal: journal,
            eventBus: bus
        ),
        configuration: .init(
            turnTimeLimit: .milliseconds(120),
            interruptedDisplayDuration: .milliseconds(60)
        ),
        timeSource: time.source
    ), journal, bus, time)
}

@Suite("SessionCoordinator R5", .serialized)
struct SessionCoordinatorR5Tests {
    // MARK: L-R4-1 -- unknown generation fails closed (matrix 2x5 promoted from RR2 probe)

    @Test("Unknown generation (nil/0) rejects every element-referencing action")
    func unknownGenerationFailsClosedAcrossElementActions() async {
        let id = ElementID(rawValue: "e1")
        let actions: [Action] = [
            .click(target: .element(id), button: .left, count: 1),
            .scroll(target: .element(id), dx: 0, dy: 1),
            .typeText(text: "x", into: .element(id)),
            .performElementAction(id, name: "AXPress"),
            .setValue(id, value: "x"),
        ]
        let generations: [UInt64?] = [nil, 0]
        for generation in generations {
            for action in actions {
                let observer = FakeObserver()
                await observer.setObservation(ObservationUpdate(
                    snapshot: LoopTestFixtures.snapshot(),
                    generation: generation
                ))
                let step = ActionStep(
                    id: UUID(),
                    action: action,
                    origin: .planner,
                    provenance: StepProvenance(
                        referencedElementIDs: [id],
                        textFromScreen: false,
                        snapshotGeneration: generation ?? 0
                    )
                )
                let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
                let executor = FakeStepExecutor()
                let harness = makeR5Coordinator(router: router, executor: executor, observer: observer)
                await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica"))
                #expect(await executor.executedSteps.isEmpty, "unknown generation \(String(describing: generation)) executed \(action)")
                await harness.coordinator.stop()
            }
        }
    }

    @Test("Positive mismatched generations still reject element actions")
    func mismatchedGenerationsReject() async {
        let id = ElementID(rawValue: "e1")
        let observer = FakeObserver()
        await observer.setObservation(ObservationUpdate(
            snapshot: LoopTestFixtures.snapshot(),
            generation: 2
        ))
        let step = ActionStep(
            id: UUID(),
            action: .click(target: .element(id), button: .left, count: 1),
            origin: .planner,
            provenance: StepProvenance(referencedElementIDs: [id], textFromScreen: false, snapshotGeneration: 1)
        )
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let executor = FakeStepExecutor()
        let harness = makeR5Coordinator(router: router, executor: executor, observer: observer)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica"))
        #expect(await executor.executedSteps.isEmpty)
        await harness.coordinator.stop()
    }

    // MARK: L-R4-2 -- watchdog concludes on time despite non-cooperative cleanup (RR2 probes)

    @Test("Watchdog returns while the non-cooperative voice latch is still held")
    func nonCooperativeVoiceCannotDelayWatchdogCleanup() async {
        let speakLatch = LoopLatch()
        let gateLatch = LoopLatch()
        let router = FakeTurnRouter { _, _ in
            .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 1))])
        }
        let executor = FakeStepExecutor()
        let gate = FakeStepGate { _, _ in
            await gateLatch.enterAndWait()
            return .allow
        }
        let harness = makeR5Coordinator(
            router: router,
            executor: executor,
            voice: NonCooperativeVoice(speakLatch: speakLatch),
            gate: gate
        )
        let collector = await EventCollector(bus: harness.eventBus)
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("devagar")) }
        // Deterministic order: the gate parks, the watchdog fires, the notice enters the voice, its own time
        // passes and runTurn returns with the voice latch still unreleased (proof by order, not the clock).
        #expect(await gateLatch.waitUntilEntered())
        await harness.time.expireWatchdog()
        #expect(await speakLatch.waitUntilEntered(), "terminal notice should have entered the parked voice")
        harness.time.advance(by: SessionCoordinator.noticeLimit)
        await turn.value
        #expect(await executor.executedSteps.isEmpty)
        #expect(await collector.waitFor { events in
            events.contains { if case .assistantSpeech = $0 { return true }; return false }
        })
        #expect(await harness.coordinator.state == .idle)
        await gateLatch.open()
        await speakLatch.open()
        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test("Watchdog returns while the non-cooperative observer latch is still held")
    func nonCooperativeObserverCannotDelayWatchdogCleanup() async {
        let gateLatch = LoopLatch()
        let update = ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 1)
        let observer = NonCooperativeObserver(update: update)
        let router = FakeTurnRouter { _, _ in
            .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 1))])
        }
        let executor = FakeStepExecutor()
        let gate = FakeStepGate { _, _ in
            await gateLatch.enterAndWait()
            return .allow
        }
        let harness = makeR5Coordinator(router: router, executor: executor, observer: observer, gate: gate)
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("devagar")) }
        #expect(await gateLatch.waitUntilEntered())
        await harness.time.expireWatchdog()
        await turn.value
        // Order proof: runTurn already returned while the observer teardown latch
        // is held (entered but unreleased) -- the watchdog never awaited it.
        #expect(await observer.teardownLatch.waitUntilEntered())
        #expect(await harness.coordinator.state == .idle)
        #expect(await executor.executedSteps.isEmpty)
        await gateLatch.open()
        await observer.teardownLatch.open()
        await harness.coordinator.stop()
    }

    // MARK: Item A -- point hit-test seam feeds the gate context before evaluation

    @Test("Point click carries raw-tree hit facts into StepGateContext")
    func pointClickHitFactsReachGateContext() async {
        let observer = HitTestObserver(
            hits: [Point(x: 10, y: 20): ObservedHit(
                id: ElementID(rawValue: "e2"),
                owner: LoopTestFixtures.sampleApp,
                isOwnVersaillesUI: false,
                isSecure: true,
                role: .textField,
                rawRole: "AXSecureTextField",
                generation: 1
            )]
        )
        let step = LoopTestFixtures.step(.click(target: .point(Point(x: 10, y: 20)), button: .left, count: 1))
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let gate = FakeStepGate()
        let executor = FakeStepExecutor()
        let harness = makeR5Coordinator(router: router, executor: executor, observer: observer, gate: gate)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica"))

        let context = await gate.evaluatedContexts.first
        #expect(context?.pointHitIsSecure == true)
        #expect(context?.resolvedElement?.id == ElementID(rawValue: "e2"))
        #expect(context?.elementOwner == LoopTestFixtures.sampleApp)
        await harness.coordinator.stop()
    }

    @Test("Drag hit-tests both endpoints before the gate")
    func dragHitTestsBothEndpoints() async {
        let observer = HitTestObserver(hits: [
            Point(x: 1, y: 2): ObservedHit(
                id: ElementID(rawValue: "own1"),
                owner: LoopTestFixtures.sampleApp,
                isOwnVersaillesUI: true,
                isSecure: false,
                role: .button,
                rawRole: "AXButton",
                generation: 1
            ),
        ])
        let step = LoopTestFixtures.step(.drag(from: Point(x: 1, y: 2), to: Point(x: 3, y: 4)))
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let gate = FakeStepGate()
        let executor = FakeStepExecutor()
        let harness = makeR5Coordinator(router: router, executor: executor, observer: observer, gate: gate)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("arrasta"))

        let context = await gate.evaluatedContexts.first
        #expect(context?.pointHitIsOwnVersaillesUI == true)
        #expect(await observer.hitPoints.count == 2)
        await harness.coordinator.stop()
    }

    @Test("Without a hit surface, point actions keep current behaviour (gate still sees the step)")
    func pointActionWithoutHitSurfaceUnchanged() async {
        let step = LoopTestFixtures.step(.click(target: .point(Point(x: 5, y: 5)), button: .left, count: 1))
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let gate = FakeStepGate()
        let executor = FakeStepExecutor()
        let harness = makeR5Coordinator(router: router, executor: executor, gate: gate)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica"))

        let context = await gate.evaluatedContexts.first
        #expect(context != nil)
        #expect(context?.pointHitIsSecure == false)
        #expect(context?.pointHitIsOwnVersaillesUI == false)
        #expect(await executor.executedSteps.count == 1)
        await harness.coordinator.stop()
    }

    // MARK: Item C -- RoutingContext carries observation metadata from the same observation

    @Test("Initial route context carries observationMetadata of the routed observation")
    func routingContextCarriesObservationMetadata() async {
        let metadata = ObservationMetadata(
            focusedApp: LoopTestFixtures.sampleApp,
            secureElementIDs: [ElementID(rawValue: "e2")]
        )
        let observer = FakeObserver()
        await observer.setObservation(ObservationUpdate(
            snapshot: LoopTestFixtures.snapshot(),
            generation: 1,
            metadata: metadata
        ))
        let router = FakeTurnRouter { _, _ in .ignore }
        let harness = makeR5Coordinator(router: router, executor: FakeStepExecutor(), observer: observer)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica no botão"))

        let context = await router.routedContexts.first
        #expect(context?.observationMetadata?.secureElementIDs == [ElementID(rawValue: "e2")])
        await harness.coordinator.stop()
    }
}

/// Observer double exposing the real `DetailedObserver.hitTest` surface (item A, the observation layer).
private actor HitTestObserver: DetailedObserver {
    private let update: ObservationUpdate
    private let hits: [Point: ObservedHit]
    private(set) var hitPoints: [Point] = []

    init(hits: [Point: ObservedHit]) {
        self.hits = hits
        self.update = ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 1)
    }

    func currentObservation() async throws -> ObservationUpdate { update }
    func reobserve(after action: Action) async throws -> ObservationUpdate { update }

    func currentGeneration() async -> UInt64 { 1 }

    func validateElementReferences(in action: Action, generation referenceGeneration: UInt64) async throws {}

    func hitTest(_ point: Point) async -> ObservedHit? {
        hitPoints.append(point)
        return hits[point]
    }

    func currentDetailedObservation() async throws -> ScreenObservation {
        ScreenObservation(
            update: update,
            generation: 1,
            metadata: ObservationMetadata(),
            measurement: ObservationMeasurement(
                kind: .current,
                generation: 1,
                operationStartedAt: ContinuousClock().now,
                operationFinishedAt: ContinuousClock().now,
                snapshotStartedAt: ContinuousClock().now,
                snapshotFinishedAt: ContinuousClock().now,
                snapshotDuration: .zero,
                emittedElementCount: 0,
                snapshotTruncated: false,
                imageIncluded: false
            )
        )
    }

    func reobserveDetailed(after action: Action) async throws -> ScreenObservation {
        try await currentDetailedObservation()
    }

    nonisolated func measurementEvents() async -> AsyncStream<ObservationMeasurement> {
        AsyncStream { _ in }
    }
}
