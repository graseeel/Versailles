import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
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

/// Voice that parks speech BEFORE recording anything, and aborts the recording
/// if its task was cancelled while parked (L-R7-4 barrier voice): entry into
/// `speak` is observable via the latch, but nothing is recorded until release,
/// and a cancelled release records nothing — so the terminal-cleanup fence is
/// what decides whether a late speak lands.
private actor ParkBeforeRecordVoice: VoiceIO {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    private let parkLatch: LoopLatch
    private(set) var spokenTexts: [String] = []

    init(parkLatch: LoopLatch) { self.parkLatch = parkLatch }

    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}

    func speak(_ text: String, voice: String?, locale: String) async throws {
        await parkLatch.enterAndWait()
        guard !Task.isCancelled else { return }
        spokenTexts.append(text)
    }

    func stopSpeaking() async {}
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
        configuration: configuration,
        timeSource: time.source
    ), journal, bus, time)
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

@Suite("SessionCoordinator R6 (re-review 3)", .serialized)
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
        await harness.time.expireWatchdog()
        await turn.value

        // Order proof: the teardown latch is entered and still held when the notice
        // already arrived -- concurrent cleanup, never sequential (mutation kills).
        #expect(await observer.teardownLatch.waitUntilEntered())
        let spoke = await waitUntil(timeout: .seconds(5).ceilingOnCI) {
            await voice.spokenTexts.contains(appText("Atingi o limite de tempo deste turno.", "I reached the time limit for this request."))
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
        // The speak attempt parks BEFORE recording (L-R7-4): entry on the latch
        // is the barrier, the recording happens only after release — and the
        // voice is COOPERATIVE about cancellation, so a fenced-off cleanup
        // never records. Before the latch the cleanup spoke before the barrier
        // in 20/20 trials and mutation M6 (no
        // `invalidateTerminalCleanups()` in `beginListening`) survived.
        let speakParkLatch = LoopLatch()
        let voice = ParkBeforeRecordVoice(parkLatch: speakParkLatch)
        let step = LoopTestFixtures.step(.wait(milliseconds: 1))
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let gate = FakeStepGate { _, _ in
            await gateLatch.enterAndWait()
            return .allow
        }
        let harness = makeR6Coordinator(router: router, observer: observer, voice: voice, gate: gate)

        // Turn 1 expires by the watchdog (120 ms); its teardown and its notice start
        // concurrently: the teardown parks on its latch and the speak parks on
        // OURS — both entered, neither recorded/effective yet.
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("devagar")) }
        #expect(await gateLatch.waitUntilEntered())
        await harness.time.expireWatchdog()
        #expect(await observer.teardownLatch.waitUntilEntered())
        #expect(await speakParkLatch.waitUntilEntered())
        let speaksAtBarrier = await voice.spokenTexts.count
        #expect(speaksAtBarrier == 0, "cleanup spoke before the barrier (the L-R7-4 race is back)")

        // Open a NEW turn strictly after both entries (the barrier): the token
        // bump + task cancellation must fence the parked cleanup so it can
        // never record a speak into turn 2, even after every port is released.
        _ = await harness.coordinator.beginListening()
        // The turn that was saying it is over, though its voice never answered the cut.
        await turn.value
        #expect(await harness.coordinator.state == .listening)

        await observer.teardownLatch.open()
        await gateLatch.open()
        await speakParkLatch.open()

        // Bounded window for a buggy late flight (mutation M6 shape: delete the
        // fence) to land; a correct fence keeps the count frozen forever.
        _ = await waitUntil(timeout: .milliseconds(300)) {
            await voice.spokenTexts.count > speaksAtBarrier
        }
        #expect(await voice.spokenTexts.count == speaksAtBarrier)
        #expect(await harness.coordinator.state == .listening)
        await harness.coordinator.stop()
    }

    @Test("Batch terminal paths conclude without awaiting a slow observer teardown (100 ms budget)")
    func batchTerminalDoesNotAwaitSlowTeardown() async {
        let observer = SlowTeardownObserver(
            update: ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 1)
        )
        let step = LoopTestFixtures.step(.wait(milliseconds: 1))
        let executor = FakeStepExecutor()
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let harness = makeR6Coordinator(
            router: router,
            executor: executor,
            observer: observer,
            configuration: SessionCoordinatorConfiguration(
                turnTimeLimit: .seconds(90),
                interruptedDisplayDuration: .milliseconds(60)
            )
        )

        // L-R7-4: the transcript must NOT be a stop phrase. The old `"espera"`
        // IS one (`StopPhrases`, `VersaillesCore`), so `processIncomingTranscript`
        // returned before routing and mutations M4 (drop the teardown launch)
        // and M8 (synchronous blocking teardown) both survived vacuously.
        // `"executa lote"` actually routes, executes the wait step, and reaches
        // the detached terminal teardown — asserted below by order, not clock:
        // (a) the step really executed (the turn body ran end-to-end), and
        // (b) the teardown latch is entered while still closed when `runTurn`
        // has already returned, proving the terminal path launched the
        // detached teardown instead of awaiting it.
        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("executa lote")) }
        // Generous deadline with an explicit failure: with the
        // synchronous-teardown mutation M8 this await would hang forever on the
        // parked latch and only die by the external 15 s watchdog. The latch
        // above still proves the ordering; the deadline only reports it clearly.
        // `Task.value` cannot be raced, so observe completion through a
        // lock-protected flag set by a detached task: if the turn ever blocks
        // on the (parked) teardown, the flag stays false and the expect below
        // reports the invariant instead of the test hanging until the
        // external watchdog kills it.
        final class TurnFinishedFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var finishedFlag = false
            func markFinished() { lock.lock(); finishedFlag = true; lock.unlock() }
            var isFinished: Bool { lock.lock(); defer { lock.unlock() }; return finishedFlag }
        }
        let flag = TurnFinishedFlag()
        let turnObserver = Task { await turn.value; flag.markFinished() }
        _ = turnObserver
        let finished = await waitUntil(timeout: .seconds(5).ceilingOnCI) { flag.isFinished }
        #expect(finished, "runTurn hung waiting for the observer teardown (synchronous teardown? mutation M8)")
        await turn.value
        #expect(await executor.executedSteps.count == 1, "turn body never executed its step (vacuous again?)")
        #expect(await harness.coordinator.state == .idle)
        let teardownEntered = await waitUntil(timeout: .seconds(2).ceilingOnCI) {
            await observer.teardownLatch.hasEntered
        }
        #expect(teardownEntered, "terminal teardown was never launched (mutation M4 shape)")
        #expect(await observer.endCount == 1)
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

        let evaluated = await waitUntil(timeout: .seconds(2).ceilingOnCI) { await gate.evaluatedContexts.count == 1 }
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

        let evaluated = await waitUntil(timeout: .seconds(2).ceilingOnCI) { await gate.evaluatedContexts.count == 1 }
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
