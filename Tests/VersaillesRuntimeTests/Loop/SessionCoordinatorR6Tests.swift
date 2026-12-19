import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport

// MARK: - R6 doubles

/// Observer that records every teardown call and parks the teardown on a latch
/// (ignoring cancellation) until the test releases it, so a delayed
/// `endActiveObservation` is observable by order, never by the clock.
private actor SlowTeardownObserver: Observer {
    private let update: ObservationUpdate
    let teardownLatch = LoopLatch()
    private(set) var endCount = 0

    init(update: ObservationUpdate) { self.update = update }

    func currentObservation() async throws -> ObservationUpdate { update }
    func reobserve(after action: Action) async throws -> ObservationUpdate { update }

    func endActiveObservation() async {
        endCount += 1
        await teardownLatch.enterAndWait()
    }
}

/// Voice that records every utterance at entry and (optionally) parks speech on
/// a latch, so a late `speak` after the turn was abandoned is observable by order.
private actor RecordingSlowVoice: VoiceIO {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    private let speakLatch: LoopLatch?
    private(set) var spokenTexts: [String] = []

    init(speakLatch: LoopLatch? = nil) { self.speakLatch = speakLatch }

    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}

    func speak(_ text: String, voice: String?, locale: String) async throws {
        spokenTexts.append(text)
        if let speakLatch { await speakLatch.enterAndWait() }
    }

    func stopSpeaking() async {}
}

private func makeR6Coordinator(
    router: FakeTurnRouter,
    executor: FakeStepExecutor = FakeStepExecutor(),
    observer: any Observer = FakeObserver(),
    voice: any VoiceIO = FakeVoiceIO(),
    gate: any StepGate = FakeStepGate(),
    configuration: SessionCoordinatorConfiguration = SessionCoordinatorConfiguration(
        turnTimeLimit: .milliseconds(120),
        interruptedDisplayDuration: .milliseconds(60)
    )
) -> (coordinator: SessionCoordinator, journal: ActionJournal, eventBus: EventBus) {
    let journal = ActionJournal()
    let bus = EventBus()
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
        configuration: configuration
    ), journal, bus)
}

/// Detail-bearing observation factory for the frame-mixing probes: every field
/// encodes the generation, so a context mixing two frames is directly visible.
private func frameObservation(generation: UInt64) -> ObservationUpdate {
    let metadata = ObservationMetadata(
        focusedApp: AppRef(bundleID: "com.example.g\(generation)", name: "App\(generation)", pid: Int32(generation)),
        secureElementIDs: [ElementID(rawValue: "e2")]
    )
    return ObservationUpdate(
        snapshot: LoopTestFixtures.snapshot(),
        image: ImagePayload(data: Data([UInt8(generation)]), mimeType: "image/png", pixelWidth: 10, pixelHeight: 10),
        generation: generation,
        metadata: metadata,
        imageFrameInPoints: Rect(origin: Point(x: Double(generation) * 100, y: 0), size: Size(width: 100, height: 100))
    )
}

@Suite("SessionCoordinator R6 (Sévigné re-review 3)", .serialized)
struct SessionCoordinatorR6Tests {
    // MARK: L-R5-1 -- speculation context comes from a single captured observation

    @Test("Speculation context carries snapshotGeneration, metadata and frame of one observation")
    func speculationUsesSingleObservationCapture() async {
        let observer = FakeObserver()
        await observer.setObservation(frameObservation(generation: 7))
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .ignore },
            speculateHandler: { _, _ in nil }
        )
        // Speculation reads the coordinator's stored observation, which only a turn
        // seeds; run a warm-up turn first, then send the partial on the SAME coordinator.
        let harness = makeR6Coordinator(router: router, observer: observer)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("aquece"))
        await harness.coordinator.handleTranscript(
            LoopTestFixtures.transcript("clica no botão", isFinal: false)
        )

        let context = await router.speculatedContexts.first
        #expect(context?.observationMetadata?.focusedApp?.bundleID == "com.example.g7")
        #expect(context?.observationMetadata?.secureElementIDs == [ElementID(rawValue: "e2")])
        #expect(context?.snapshotGeneration == 7)
        #expect(context?.screenImage?.data == Data([7]))
        #expect(context?.screenImageFrameInPoints?.origin.x == 700)
        await harness.coordinator.stop()
    }

    // MARK: L-R5-3 -- detached terminal cleanup never resurrects into a newer turn

    @Test("Watchdog terminal notice speaks even when observer teardown is slow (concurrent cleanup, not sequential)")
    func watchdogNoticeNotDelayedBySlowTeardown() async {
        let gateLatch = LoopLatch()
        let observer = SlowTeardownObserver(
            update: ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 1)
        )
        let voice = RecordingSlowVoice()
        let step = LoopTestFixtures.step(.wait(milliseconds: 1))
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let gate = FakeStepGate { _, _ in
            await gateLatch.enterAndWait()
            return .allow
        }
        let harness = makeR6Coordinator(router: router, observer: observer, voice: voice, gate: gate)

        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("devagar")) }
        #expect(await gateLatch.waitUntilEntered())
        await turn.value

        // Order proof: the teardown latch is entered and still held when the notice
        // already arrived -- concurrent cleanup, never sequential (mutation kills).
        #expect(await observer.teardownLatch.waitUntilEntered())
        let spoke = await waitUntil(timeout: .seconds(5)) {
            await voice.spokenTexts.contains("Atingi o limite de tempo deste turno.")
        }
        #expect(spoke, "terminal notice was delayed by the slow observer teardown (sequential cleanup?)")
        #expect(await harness.coordinator.state == .idle)
        await gateLatch.open()
        await observer.teardownLatch.open()
        await harness.coordinator.stop()
    }

    @Test("Delayed watchdog cleanup never speaks into the next turn")
    func delayedWatchdogCleanupDoesNotSpeakIntoNextTurn() async {
        let gateLatch = LoopLatch()
        let observer = SlowTeardownObserver(
            update: ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 1)
        )
        let voice = RecordingSlowVoice(speakLatch: nil)
        let step = LoopTestFixtures.step(.wait(milliseconds: 1))
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let gate = FakeStepGate { _, _ in
            await gateLatch.enterAndWait()
            return .allow
        }
        let harness = makeR6Coordinator(router: router, observer: observer, voice: voice, gate: gate)

        // Turn 1 expires by the watchdog (120 ms); its detached cleanup parks the
        // teardown on the latch (non-cooperative) under the 100 ms budget.
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("devagar")) }
        #expect(await gateLatch.waitUntilEntered())
        await turn.value
        #expect(await harness.coordinator.state == .idle)
        // Deterministic barrier: wait until the detached cleanup has ENTERED the
        // parked teardown, so `beginListening` provably runs after the cleanup
        // started (no 3-way race around speaksAtExpiry).
        #expect(await observer.teardownLatch.waitUntilEntered())
        let speaksAtBarrier = await voice.spokenTexts.count

        // Open a NEW turn immediately: the token bump + task cancellation fence off the
        // pending cleanup, so its late notice can never fire into turn 2.
        _ = await harness.coordinator.beginListening()
        // Release the parked teardown: even now nothing may speak into turn 2.
        await observer.teardownLatch.open()
        await gateLatch.open()
        #expect(await voice.spokenTexts.count == speaksAtBarrier)
        await harness.coordinator.stop()
    }

    @Test("Batch terminal paths conclude without awaiting a slow observer teardown (100 ms budget)")
    func batchTerminalDoesNotAwaitSlowTeardown() async {
        let observer = SlowTeardownObserver(
            update: ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 1)
        )
        let step = LoopTestFixtures.step(.wait(milliseconds: 1))
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let harness = makeR6Coordinator(
            router: router,
            observer: observer,
            configuration: SessionCoordinatorConfiguration(
                turnTimeLimit: .seconds(90),
                interruptedDisplayDuration: .milliseconds(60)
            )
        )

        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("espera")) }
        // Order proof: runTurn returns while the teardown latch is held unreleased.
        // The detached teardown may be abandoned by its 100 ms budget before it
        // even enters on a loaded runner, so entry is not asserted here.
        await turn.value
        #expect(await harness.coordinator.state == .idle)
        await observer.teardownLatch.open()
        await harness.coordinator.stop()
    }

    // MARK: L-R5-4 -- drag: most restrictive endpoint wins for resolvedElement/elementOwner

    @Test("Drag onto own Versailles UI resolves to the restrictive endpoint (resolvedElement/elementOwner)")
    func dragToOwnUIPrefersRestrictiveEndpoint() async {
        let otherApp = AppRef(bundleID: "com.other.app", name: "Other", pid: 7)
        let observer = DragHitObserver(hits: [
            Point(x: 1, y: 2): ObservedHit(
                id: ElementID(rawValue: "e1"), owner: LoopTestFixtures.sampleApp,
                isOwnVersaillesUI: false, isSecure: false, role: .button, rawRole: "AXButton", generation: 1
            ),
            Point(x: 3, y: 4): ObservedHit(
                id: ElementID(rawValue: "e2"), owner: otherApp,
                isOwnVersaillesUI: true, isSecure: false, role: .button, rawRole: "AXButton", generation: 1
            ),
        ])
        let step = LoopTestFixtures.step(.drag(from: Point(x: 1, y: 2), to: Point(x: 3, y: 4)))
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let gate = FakeStepGate()
        let harness = makeR6Coordinator(router: router, observer: observer, gate: gate)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("arrasta"))

        let evaluated = await waitUntil(timeout: .seconds(2)) { await gate.evaluatedContexts.count == 1 }
        #expect(evaluated)
        let context = await gate.evaluatedContexts.first
        #expect(context?.pointHitIsOwnVersaillesUI == true)
        #expect(context?.resolvedElement?.id == ElementID(rawValue: "e2"))
        #expect(context?.elementOwner == otherApp)
        await harness.coordinator.stop()
    }

    @Test("Drag onto a secure field resolves to the secure endpoint even when it is second")
    func dragToSecurePrefersSecureEndpoint() async {
        let observer = DragHitObserver(hits: [
            Point(x: 1, y: 2): ObservedHit(
                id: ElementID(rawValue: "e1"), owner: LoopTestFixtures.sampleApp,
                isOwnVersaillesUI: false, isSecure: false, role: .button, rawRole: "AXButton", generation: 1
            ),
            Point(x: 3, y: 4): ObservedHit(
                id: ElementID(rawValue: "e2"), owner: LoopTestFixtures.sampleApp,
                isOwnVersaillesUI: false, isSecure: true, role: .textField, rawRole: "AXSecureTextField", generation: 1
            ),
        ])
        let step = LoopTestFixtures.step(.drag(from: Point(x: 1, y: 2), to: Point(x: 3, y: 4)))
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let gate = FakeStepGate()
        let harness = makeR6Coordinator(router: router, observer: observer, gate: gate)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("arrasta"))

        let evaluated = await waitUntil(timeout: .seconds(2)) { await gate.evaluatedContexts.count == 1 }
        #expect(evaluated)
        let context = await gate.evaluatedContexts.first
        #expect(context?.pointHitIsSecure == true)
        #expect(context?.resolvedElement?.id == ElementID(rawValue: "e2"))
        await harness.coordinator.stop()
    }

    // MARK: L-R5-6 -- scroll(.point) hit facts + observationMetadata in continuePlanner

    @Test("Scroll by point carries raw-tree hit facts into StepGateContext")
    func scrollPointHitFactsReachGateContext() async {
        let observer = DragHitObserver(hits: [
            Point(x: 10, y: 20): ObservedHit(
                id: ElementID(rawValue: "e2"), owner: LoopTestFixtures.sampleApp,
                isOwnVersaillesUI: false, isSecure: true, role: .textField, rawRole: "AXSecureTextField", generation: 1
            ),
        ])
        let step = LoopTestFixtures.step(.scroll(target: .point(Point(x: 10, y: 20)), dx: 0, dy: 1))
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let gate = FakeStepGate()
        let executor = FakeStepExecutor()
        let harness = makeR6Coordinator(router: router, executor: executor, observer: observer, gate: gate)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("rola"))

        let context = await gate.evaluatedContexts.first
        #expect(context?.pointHitIsSecure == true)
        #expect(context?.resolvedElement?.id == ElementID(rawValue: "e2"))
        #expect(await executor.executedSteps.count == 1)
        await harness.coordinator.stop()
    }

    @Test("Continue-planner context carries observationMetadata of the latest observation")
    func continuePlannerContextCarriesObservationMetadata() async {
        let metadata = ObservationMetadata(
            focusedApp: LoopTestFixtures.sampleApp,
            secureElementIDs: [ElementID(rawValue: "e2")]
        )
        var update = ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 1, metadata: metadata)
        update.elementsInvalidated = true
        let observer = FakeObserver()
        await observer.setObservation(update)
        let step = LoopTestFixtures.step(.wait(milliseconds: 1))
        let done = AsyncThrowingStream<PlannedStep, Error> { continuation in
            continuation.yield(.control(.done))
            continuation.finish()
        }
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(step)])) },
            continueHandler: { _, _ in done }
        )
        let harness = makeR6Coordinator(router: router, observer: observer)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre notas"))

        let context = await router.continuationContexts.first
        #expect(context?.observationMetadata?.secureElementIDs == [ElementID(rawValue: "e2")])
        #expect(context?.snapshotGeneration == 1)
        await harness.coordinator.stop()
    }
}

/// Observer double exposing `DetailedObserver.hitTest` with per-point hits (L-R5-4).
private actor DragHitObserver: DetailedObserver {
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
