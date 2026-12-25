import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

// MARK: - Correction-test doubles

/// Parks inside `highlight` until the turn is cancelled, and tells the test when it got there.
///
/// Neither side of the interleaving depends on wall-clock time: the test awaits the entry event
/// (no deadline: a starved CI runner just takes longer), and the highlight stays open until the
/// interrupt cancels it, so no stall between entry and interrupt can let it return on its own
/// and reach the executor. The 300 s sleep is only a ceiling, well above the test's 1-minute time limit, so a regression
/// that stops cancelling the highlight fails as a hang rather than racing the limit.
private actor SlowHighlightOverlay: Overlay {
    private(set) var highlightCount = 0
    private var entryWaiters: [CheckedContinuation<Void, Never>] = []

    func waitUntilHighlightStarted() async {
        if highlightCount >= 1 { return }
        await withCheckedContinuation { entryWaiters.append($0) }
    }

    func show(state: AgentState, detail: String?) async {}
    func highlight(_ rect: Rect, style: HighlightStyle) async {
        highlightCount += 1
        let waiters = entryWaiters
        entryWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
        try? await Task.sleep(for: .seconds(300))
    }
    func showPointerIntent(at point: Point) async {}
    func requestConfirmation(_ request: ConfirmationRequest) async -> Bool { false }
    func hide() async {}
}

private actor NonCooperativeConfirmationOverlay: Overlay {
    private(set) var confirmationCalls = 0
    private(set) var hideCount = 0
    let latch = LoopLatch()

    func show(state: AgentState, detail: String?) async {}
    func highlight(_ rect: Rect, style: HighlightStyle) async {}
    func showPointerIntent(at point: Point) async {}
    func requestConfirmation(_ request: ConfirmationRequest) async -> Bool {
        confirmationCalls += 1
        // Deliberately parks on a latch ignoring cancellation until released.
        await latch.enterAndWait()
        return true
    }
    func hide() async {
        hideCount += 1
    }
}

private actor FailingReobserveObserver: Observer {
    private let update: ObservationUpdate

    init(update: ObservationUpdate = ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 1)) {
        self.update = update
    }

    func currentObservation() async throws -> ObservationUpdate { update }

    func reobserve(after action: Action) async throws -> ObservationUpdate {
        _ = action
        throw VersaillesError.providerUnavailable("reobserve failed")
    }
}

private final class PlannerContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncThrowingStream<PlannedStep, Error>.Continuation?

    func set(_ continuation: AsyncThrowingStream<PlannedStep, Error>.Continuation) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func finish() {
        lock.lock()
        let continuation = self.continuation
        lock.unlock()
        continuation?.finish()
    }
}

private func correctionSuccess(_ step: ActionStep) -> ActionExecutionResult {
    ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
}

private func correctionMilliseconds(_ duration: Duration) -> Int {
    Int(duration.components.seconds) * 1000 + Int(duration.components.attoseconds / 1_000_000_000_000_000)
}

private func makeCorrectionCoordinator(
    router: FakeTurnRouter,
    gate: any StepGate = FakeStepGate(),
    executor: any StepExecutor,
    observer: any Observer = FakeObserver(),
    voice: FakeVoiceIO = FakeVoiceIO(),
    overlay: any Overlay,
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

private func correctionMetadata(
    focusedApp: AppRef = LoopTestFixtures.sampleApp,
    focusedElement: ObservedFocusedElement? = nil,
    elementOwners: [ElementID: AppRef] = [:],
    secureElementIDs: Set<ElementID> = [],
    containsScreenReadText: Bool = true
) -> ObservationMetadata {
    ObservationMetadata(
        focusedApp: focusedApp,
        focusedElement: focusedElement,
        elementOwners: elementOwners,
        secureElementIDs: secureElementIDs,
        focusedElementIsSecure: focusedElement?.isSecure ?? false,
        containsScreenReadText: containsScreenReadText,
        screenTextSource: nil
    )
}

@Suite("SessionCoordinator corrections", .serialized, .timeLimit(.minutes(5)))
struct SessionCoordinatorCorrectionTests {
    // MARK: F2/L1 — cancellation after the gate and before the executor

    @Test("Interrupt during highlight window never reaches the executor", .timeLimit(.minutes(5)))
    func interruptDuringHighlightNeverCallsExecutor() async {
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let executor = FakeStepExecutor()
        let overlay = SlowHighlightOverlay()
        let harness = makeCorrectionCoordinator(router: router, executor: executor, overlay: overlay)
        let coordinator = harness.coordinator

        let turn = Task { await coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica")) }
        await overlay.waitUntilHighlightStarted()
        await coordinator.interrupt(source: .ui)
        await turn.value

        #expect(await executor.executedSteps.isEmpty)
        #expect(await harness.journal.entries().isEmpty)
    }

    @Test("Typing does not wait for the highlight, and an interruption ends the drawing too")
    func typingDoesNotWaitForTheHighlight() async {
        let step = LoopTestFixtures.step(.typeText(text: "bolo", into: .element(ElementID(rawValue: "e1"))))
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let latch = LoopLatch()
        let executor = FakeStepExecutor { step in
            await latch.enterAndWait()
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero)
        }
        let overlay = SlowHighlightOverlay()
        let harness = makeCorrectionCoordinator(router: router, executor: executor, overlay: overlay)

        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("digita bolo")) }
        await overlay.waitUntilHighlightStarted()
        // The highlight is still open: before, nothing got past it.
        #expect(await waitUntil { await !executor.executedSteps.isEmpty })
        await harness.coordinator.interrupt(source: .ui)
        await latch.open()
        await turn.value
        #expect(await harness.coordinator.state != .acting)
    }

    // MARK: F3/L2 — coordinator-owned confirmation expiry

    @Test("Non-cooperative overlay cannot delay confirmation expiration")
    func nonCooperativeOverlayDoesNotBlockExpiry() async {
        let step = LoopTestFixtures.step(
            .click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1),
            risk: .medium
        )
        let gate = FakeStepGate { step, _ in
            .confirm(request: ConfirmationRequest(
                id: UUID(),
                summary: "Confirmar ação?",
                risk: .medium,
                step: step,
                expiresAt: Date().addingTimeInterval(0.12)
            ))
        }
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let executor = FakeStepExecutor()
        let overlay = NonCooperativeConfirmationOverlay()
        let harness = makeCorrectionCoordinator(
            router: router,
            gate: gate,
            executor: executor,
            overlay: overlay,
            configuration: SessionCoordinatorConfiguration(
                interruptedDisplayDuration: .milliseconds(80),
                confirmationTimeout: .milliseconds(120)
            )
        )

        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("apaga")) }
        #expect(await overlay.latch.waitUntilEntered())
        // The watchdog and the confirmation timeout are both asleep; then the 120 ms timeout passes.
        await harness.time.waitForSleepers(2)
        harness.time.advance(by: .milliseconds(120))
        await turn.value
        // Order proof: the turn expired and concluded while the overlay latch was held.
        #expect(await executor.executedSteps.isEmpty)
        #expect(await harness.journal.entries().last?.outcome == .skipped(reason: "confirmation expired"))
        #expect(await harness.voice.spokenTexts.contains(appText("A confirmação expirou, cancelei a ação.", "The confirmation timed out, so I canceled the action.")))
        let hidOverlay = await waitUntil { await overlay.hideCount >= 1 }
        #expect(hidOverlay)
        await overlay.latch.open()
        #expect(await harness.coordinator.state == .idle)
    }

    // MARK: F4/L3 — wall-clock watchdog while a planner stream is stalled

    @Test("Planner stream stall is cancelled by the turn time watchdog")
    func plannerStreamStallHitsWatchdog() async {
        let box = PlannerContinuationBox()
        let router = FakeTurnRouter { _, _ in
            .planner(stream: AsyncThrowingStream<PlannedStep, Error> { continuation in
                box.set(continuation)
            })
        }
        let executor = FakeStepExecutor()
        let voice = FakeVoiceIO()
        let harness = makeCorrectionCoordinator(
            router: router,
            executor: executor,
            voice: voice,
            overlay: LoopFakeOverlay(),
            configuration: SessionCoordinatorConfiguration(
                turnTimeLimit: .milliseconds(120),
                interruptedDisplayDuration: .milliseconds(80)
            )
        )
        let timing = await TimingCollector(coordinator: harness.coordinator)

        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("planeja")) }
        // The proof is the event ORDER -- limit notice + idle state while the stream is stalled. The limit
        // passes on the test's time, once the router has handed over the stalled stream.
        _ = await waitUntil { await router.routedTranscripts.count == 1 }
        await harness.time.expireWatchdog()
        let finished = await waitUntil(timeout: .seconds(5).ceilingOnCI) {
            let spokeLimit = await voice.spokenTexts.contains(appText("Atingi o limite de tempo deste turno.", "I reached the time limit for this request."))
            let state = await harness.coordinator.state
            return spokeLimit && state == .idle
        }
        if !finished {
            box.finish()
            await harness.coordinator.interrupt(source: .ui)
        }
        await turn.value
        box.finish()
        await timing.stop()

        #expect(finished)
        #expect(await executor.executedSteps.isEmpty)
        let drained = await waitUntil(timeout: .seconds(5).ceilingOnCI) {
            await timing.events.contains { $0.stage == .turnFinished }
        }
        #expect(drained)
        let finishEvents = await timing.events.filter { $0.stage == .turnFinished }
        #expect(finishEvents.count == 1)
        #expect(finishEvents.first?.detail == "limit")
    }

    // MARK: F9/L9 — concurrent final transcripts stay strictly serial

    @Test("Concurrent runTurn calls never execute steps concurrently")
    func concurrentRunTurnsStaySerial() async {
        let executor = FakeStepExecutor(stepDelay: .milliseconds(30))
        let router = FakeTurnRouter { transcript, _ in
            try? await Task.sleep(for: .milliseconds(40))
            if Task.isCancelled { throw CancellationError() }
            let id = transcript.text.contains("um") ? "e1" : "e3"
            return .local(steps: [LoopTestFixtures.step(.click(
                target: .element(ElementID(rawValue: id)),
                button: .left,
                count: 1
            ))])
        }
        let harness = makeCorrectionCoordinator(router: router, executor: executor, overlay: LoopFakeOverlay())

        async let first: Void = harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("turno um"))
        async let second: Void = harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("turno dois"))
        _ = await (first, second)

        #expect(await executor.maxConcurrentExecutions <= 1)
        #expect(await executor.executedSteps.count <= 2)
        #expect(await harness.coordinator.state == .idle)
    }

    // MARK: F6/L4-L5 — idle and repeated interruption

    @Test("Interrupt in idle is silent")
    func interruptWhileIdleIsSilent() async {
        let router = FakeTurnRouter { _, _ in .ignore }
        let harness = makeCorrectionCoordinator(router: router, executor: FakeStepExecutor(), overlay: LoopFakeOverlay())
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.interrupt(source: .ui)
        try? await Task.sleep(for: .milliseconds(30))

        #expect(await harness.coordinator.state == .idle)
        #expect(await collector.interrupts().isEmpty)
        #expect(await collector.stateChanges().isEmpty)
        await collector.stop()
    }

    @Test("Concurrent double interrupt emits one interruption")
    func concurrentDoubleInterruptIsIdempotent() async {
        let router = FakeTurnRouter { _, _ in
            .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 20))])
        }
        let executor = FakeStepExecutor(stepDelay: .seconds(60))
        let harness = makeCorrectionCoordinator(router: router, executor: executor, overlay: LoopFakeOverlay())
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("devagar"))
        let acting = await waitUntil { await harness.coordinator.state == .acting }
        #expect(acting)
        async let first: Void = harness.coordinator.interrupt(source: .ui)
        async let second: Void = harness.coordinator.interrupt(source: .ui)
        _ = await (first, second)

        let sawInterrupt = await waitUntil { await collector.interrupts().count == 1 }
        #expect(sawInterrupt)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await collector.interrupts() == [.ui])
        await collector.stop()
        await harness.coordinator.stop()
    }

    // MARK: F5/L6 — exact confirmation phrases

    @Test("Confirmation matcher accepts only exact short yes/no phrases")
    func confirmationMatcherExactPhrases() {
        #expect(ConfirmationMatcher.classify("sim", evaluation: nil, voiceAllowed: true, expectedTerms: []) == .approve)
        #expect(ConfirmationMatcher.classify("Sim!", evaluation: nil, voiceAllowed: true, expectedTerms: []) == .approve)
        #expect(ConfirmationMatcher.classify("não", evaluation: nil, voiceAllowed: true, expectedTerms: []) == .reject)

        for phrase in [
            "pode apagar tudo",
            "confirma e apaga tudo",
            "sim, mas apaga tudo primeiro",
            "ok pode apagar",
            "não vou confirmar isso",
            "confirmar para apagar",
        ] {
            #expect(ConfirmationMatcher.classify(phrase, evaluation: nil, voiceAllowed: true, expectedTerms: []) == .bargeIn)
        }

        let highRisk = SafetyEvaluation(
            verdict: .confirm,
            risk: .high,
            reasons: [],
            summary: "Confirma apagar tudo?",
            requiresPhysicalConfirmation: false,
            voiceConfirmationAllowed: true,
            sessionRememberAllowed: false
        )
        #expect(ConfirmationMatcher.classify(
            "sim apagar tudo",
            evaluation: highRisk,
            voiceAllowed: true,
            expectedTerms: ["apagar", "tudo"]
        ) == .approve)
        #expect(ConfirmationMatcher.classify(
            "sim",
            evaluation: highRisk,
            voiceAllowed: true,
            expectedTerms: ["apagar", "tudo"]
        ) == .nonAuthorizingAffirmative)
    }

    @Test("Compound confirmation sentence declines pending action and becomes a new turn")
    func compoundConfirmationBecomesNewTurn() async {
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1))
        let router = FakeTurnRouter { transcript, _ in
            if transcript.text == "apaga" {
                return .local(steps: [step])
            }
            return .ignore
        }
        let gate = FakeStepGate { step, _ in
            .confirm(request: ConfirmationRequest(
                id: UUID(),
                summary: "Confirmar?",
                risk: .medium,
                step: step,
                expiresAt: Date().addingTimeInterval(600)
            ))
        }
        let executor = FakeStepExecutor()
        let overlay = LoopFakeOverlay(confirmationBehavior: .hang)
        let harness = makeCorrectionCoordinator(router: router, gate: gate, executor: executor, overlay: overlay)

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("apaga"))
        let pending = await waitUntil { await harness.coordinator.hasPendingConfirmation }
        #expect(pending)

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("sim, mas antes apaga tudo"))
        let routedCompound = await waitUntil {
            await router.routedTranscripts.contains(where: { $0.text == "sim, mas antes apaga tudo" })
        }
        #expect(routedCompound)
        #expect(await executor.executedSteps.isEmpty)
        let idle = await waitUntil { await harness.coordinator.state == .idle }
        #expect(idle)
    }

    // MARK: F7/L7 — validation/execution failures stop the batch; planner replans once

    @Test("Executor failure stops remaining batch steps")
    func executorFailureStopsBatch() async {
        let first = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))
        let second = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1))
        let executor = FakeStepExecutor(customHandler: { step in
            if step.id == first.id {
                return ActionExecutionResult(step: step, outcome: .failed(reason: "boom"), duration: .zero, effectApplied: false)
            }
            return correctionSuccess(step)
        })
        let router = FakeTurnRouter { _, _ in .local(steps: [first, second]) }
        let harness = makeCorrectionCoordinator(router: router, executor: executor, overlay: LoopFakeOverlay())

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("dois cliques"))

        #expect(await executor.executedSteps.map(\.id) == [first.id])
        #expect(await harness.voice.spokenTexts.contains(appText("Não consegui concluir essa ação.", "I couldn't complete that action.")))
        #expect(await harness.coordinator.state == .idle)
    }

    @Test("A failed app open says which app was not found")
    func failedOpenApplicationNamesTheApp() async {
        let step = LoopTestFixtures.step(.openApplication(name: "Ardia"))
        let executor = FakeStepExecutor(customHandler: { step in
            ActionExecutionResult(
                step: step,
                outcome: .failed(reason: ApplicationOpenFailure.notFoundReason("com.ardia.browser")),
                duration: .zero,
                effectApplied: false
            )
        })
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let harness = makeCorrectionCoordinator(router: router, executor: executor, overlay: LoopFakeOverlay())

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre o Ardia"))

        #expect(await harness.voice.spokenTexts.contains(appText("Não achei o app Ardia.", "I couldn't find the app Ardia.")))
        #expect(await harness.coordinator.state == .idle)
    }

    @Test("Validation failure stops remaining batch steps")
    func validationFailureStopsBatch() async {
        let bad = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e999")), button: .left, count: 1))
        let good = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))
        let executor = FakeStepExecutor()
        let router = FakeTurnRouter { _, _ in .local(steps: [bad, good]) }
        let harness = makeCorrectionCoordinator(router: router, executor: executor, overlay: LoopFakeOverlay())

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("ruim depois bom"))

        #expect(await executor.executedSteps.isEmpty)
        #expect(await harness.voice.spokenTexts.contains(appText("Não encontrei esse elemento na tela.", "I couldn't find that item on the screen.")))
    }

    @Test("Planner execution failure replans once with the error described")
    func plannerFailureReplansOnce() async {
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))
        let executor = FakeStepExecutor(customHandler: { step in
            ActionExecutionResult(step: step, outcome: .failed(reason: "boom"), duration: .zero, effectApplied: false)
        })
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(step)])) },
            continueHandler: { _, _ in makePlannedStream([.control(.done)]) }
        )
        let harness = makeCorrectionCoordinator(router: router, executor: executor, overlay: LoopFakeOverlay())

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("tenta"))

        let contexts = await router.continuationContexts
        #expect(contexts.count == 1)
        #expect(contexts.first?.replanReason?.contains("boom") == true)
        #expect(await executor.executedSteps.count == 1)
        #expect(await harness.coordinator.state == .idle)
    }

    @Test("Planner failure after the single replan speaks and ends")
    func plannerSecondFailureEndsTurn() async {
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))
        let executor = FakeStepExecutor(customHandler: { step in
            ActionExecutionResult(step: step, outcome: .failed(reason: "boom"), duration: .zero, effectApplied: false)
        })
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(step)])) },
            continueHandler: { _, _ in makePlannedStream([.action(step), .control(.done)]) }
        )
        let harness = makeCorrectionCoordinator(router: router, executor: executor, overlay: LoopFakeOverlay())

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("tenta"))

        #expect(await router.continuationContexts.count == 1)
        #expect(await executor.executedSteps.count == 2)
        #expect(await harness.voice.spokenTexts.contains(appText("Não consegui concluir essa ação.", "I couldn't complete that action.")))
        #expect(await harness.coordinator.state == .idle)
    }

    @Test("Reobserve failure aborts the batch and feeds planner replanning")
    func reobserveFailureAbortsAndReplans() async {
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))
        let observer = FailingReobserveObserver()
        let executor = FakeStepExecutor()
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(step)])) },
            continueHandler: { _, _ in makePlannedStream([.control(.done)]) }
        )
        let harness = makeCorrectionCoordinator(
            router: router,
            executor: executor,
            observer: observer,
            overlay: LoopFakeOverlay()
        )

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("tenta"))

        #expect(await executor.executedSteps.count == 1)
        #expect(await router.continuationContexts.count == 1)
        #expect(await router.continuationContexts.first?.replanReason?.contains("Reobservation failed") == true)
    }

    // MARK: the observation layer metadata + generation validation

    @Test("Gate receives raw observation metadata without concrete observer dependency")
    func gateReceivesObservationMetadata() async {
        let owner = AppRef(bundleID: "com.example.owner", name: "Owner", pid: 1_234)
        let focused = ObservedFocusedElement(
            id: ElementID(rawValue: "e2"),
            owner: owner,
            rawRole: "AXTextField",
            isSecure: false
        )
        let metadata = correctionMetadata(
            focusedApp: owner,
            focusedElement: focused,
            elementOwners: [ElementID(rawValue: "e1"): owner],
            secureElementIDs: [ElementID(rawValue: "e2")],
            containsScreenReadText: true
        )
        let observer = FakeObserver()
        await observer.setObservation(ObservationUpdate(
            snapshot: LoopTestFixtures.snapshot(),
            generation: 7,
            metadata: metadata
        ))
        let step = LoopTestFixtures.step(
            .click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1),
            provenance: StepProvenance(
                referencedElementIDs: [ElementID(rawValue: "e1")], textFromScreen: false, snapshotGeneration: 7)
        )
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let gate = FakeStepGate()
        let harness = makeCorrectionCoordinator(
            router: router,
            gate: gate,
            executor: FakeStepExecutor(),
            observer: observer,
            overlay: LoopFakeOverlay()
        )

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica"))

        let context = await gate.evaluatedContexts.first
        #expect(context?.focusedApp == owner)
        #expect(context?.elementOwner == owner)
        #expect(context?.focusedElement == focused)
        #expect(context?.elementOwners[ElementID(rawValue: "e1")] == owner)
        #expect(context?.secureElementIDs.contains(ElementID(rawValue: "e2")) == true)
        #expect(context?.containsScreenReadText == true)
        // Batch (local) routes never carry screen text into the prompt by design.
        #expect(context?.screenTextInPrompt == false)
        #expect(context?.stepProvenance?.snapshotGeneration == 7)
    }

    @Test("Planner step with old snapshot generation is rejected and replanned")
    func staleElementGenerationIsRejected() async {
        let first = LoopTestFixtures.step(
            .click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1),
            provenance: StepProvenance(
                referencedElementIDs: [ElementID(rawValue: "e1")], textFromScreen: false, snapshotGeneration: 1)
        )
        let second = LoopTestFixtures.step(
            .click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1),
            provenance: StepProvenance(
                referencedElementIDs: [ElementID(rawValue: "e3")], textFromScreen: false, snapshotGeneration: 1)
        )
        let observer = FakeObserver(reobserveHandler: { _, _ in
            ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 2)
        })
        await observer.setObservation(ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 1))
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(first), .action(second), .control(.done)])) },
            continueHandler: { _, _ in makePlannedStream([.control(.done)]) }
        )
        let executor = FakeStepExecutor()
        let harness = makeCorrectionCoordinator(
            router: router,
            executor: executor,
            observer: observer,
            overlay: LoopFakeOverlay()
        )

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("dois passos"))

        #expect(await executor.executedSteps.map(\.id) == [first.id])
        #expect(await router.continuationContexts.count == 1)
        #expect(await router.continuationContexts.first?.replanReason?.contains("stale") == true)
    }

    // MARK: R1 — implicit focused target resolution

    @Test("Type without target in a focused secure field is blocked even with approving overlay")
    func implicitTypeIntoSecureFocusedFieldBlocks() async {
        let secureID = ElementID(rawValue: "secure-focus")
        let owner = AppRef(bundleID: "com.example.login", name: "Login", pid: 4_242)
        let metadata = correctionMetadata(
            focusedApp: owner,
            focusedElement: ObservedFocusedElement(
                id: secureID,
                owner: owner,
                rawRole: "AXSecureTextField",
                isSecure: true
            ),
            secureElementIDs: [secureID],
            containsScreenReadText: true
        )
        let observer = FakeObserver()
        await observer.setObservation(ObservationUpdate(
            snapshot: LoopTestFixtures.snapshot(),
            generation: 1,
            metadata: metadata
        ))
        let step = LoopTestFixtures.step(.typeText(text: "x", into: nil), origin: .planner)
        let router = FakeTurnRouter { _, _ in
            .planner(stream: makePlannedStream([.action(step), .control(.done)]))
        }
        let executor = FakeStepExecutor()
        let overlay = LoopFakeOverlay(confirmationBehavior: .approve())
        let harness = makeCorrectionCoordinator(
            router: router,
            gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()),
            executor: executor,
            observer: observer,
            overlay: overlay,
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(60))
        )

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("digita"))

        #expect(await executor.executedSteps.isEmpty)
        #expect(await overlay.confirmationRequests.isEmpty)
        #expect(await harness.journal.entries().last?.outcome != nil)
        let idle = await harness.time.advanceUntil { await harness.coordinator.state == .idle }
        #expect(idle)
    }

    // MARK: R2 — prompt provenance feeds the taint tracker

    @Test("Planner evaluation carries screenTextInPrompt")
    func plannerEvaluationCarriesScreenTextInPrompt() async {
        let observer = FakeObserver()
        await observer.setObservation(ObservationUpdate(
            snapshot: LoopTestFixtures.snapshot(),
            generation: 1,
            metadata: correctionMetadata(containsScreenReadText: true)
        ))
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))
        let router = FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.action(step), .control(.done)])) }
        let gate = FakeStepGate()
        let harness = makeCorrectionCoordinator(
            router: router,
            gate: gate,
            executor: FakeStepExecutor(),
            observer: observer,
            overlay: LoopFakeOverlay()
        )

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("planeja"))

        #expect(await gate.evaluatedContexts.first?.screenTextInPrompt == true)
    }

    @Test("Safety adapter records screen prompt provenance in TaintTracker before evaluation")
    func adapterRecordsScreenPromptTaint() async {
        let tracker = TaintTracker()
        let adapter = SafetyStepGate(taintTracker: tracker, preferencesStore: InMemoryConfirmationPreferencesStore())
        let step = LoopTestFixtures.step(.wait(milliseconds: 1))
        let decision = await adapter.evaluate(
            step: step,
            context: StepGateContext(screenTextInPrompt: true, now: Date())
        )

        #expect(decision == .allow)
        guard case let .contaminated(_, reasons) = await tracker.state() else {
            Issue.record("screenTextInPrompt deve contaminar o tracker antes da avaliação")
            return
        }
        #expect(reasons.contains(.externalInstructions))
    }

    // MARK: AB-03 — own confirmation UI is absolutely blocked

    @Test("Clicking Versailles own confirmation UI is blocked from raw owner identity")
    func ownConfirmationUIBlocksMaterialClick() async {
        let owner = AppRef(
            bundleID: "dev.versailles.test",
            name: "Versailles",
            pid: ProcessInfo.processInfo.processIdentifier
        )
        let element = ScreenElement(
            id: ElementID(rawValue: "own-confirm"),
            role: .button,
            rawRole: "AXButton",
            title: "Confirmar",
            label: "Confirmar",
            frame: Rect(origin: Point(x: 10, y: 10), size: Size(width: 80, height: 30)),
            isEnabled: true,
            actions: ["AXPress"],
            app: owner
        )
        let step = LoopTestFixtures.step(.click(target: .element(element.id), button: .left, count: 1), origin: .user)
        let decision = await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
            step: step,
            context: StepGateContext(
                snapshot: LoopTestFixtures.snapshot(elements: [element], focused: nil),
                elementOwner: owner,
                now: Date(),
                resolvedElement: element
            )
        )

        guard case .block = decision else {
            Issue.record("clique na UI de confirmação do próprio Versailles deve ser block, foi \(decision)")
            return
        }
    }

    // MARK: RT3/RT4 — prepared route transport and sessionOpen

    @Test("Prepared route is reused only on identical final transcript")
    func preparedRouteReusedForIdenticalFinal() async {
        let prepared = PreparedRoute(
            route: .local, partialTranscript: "abre o termi", payload: .local([.wait(milliseconds: 1)]))
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .ignore },
            speculateHandler: { _, _ in prepared }
        )
        let harness = makeCorrectionCoordinator(router: router, executor: FakeStepExecutor(), overlay: LoopFakeOverlay())

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("abre o terminal", isFinal: false))
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("abre o terminal"))
        let routed = await waitUntil { await !router.routedTranscripts.isEmpty }

        #expect(routed)
        #expect(await router.preparedRoutesReceived.first ?? nil == prepared)
    }

    @Test("Prepared route is discarded when final transcript diverges")
    func preparedRouteDiscardedForDivergentFinal() async {
        let prepared = PreparedRoute(
            route: .local, partialTranscript: "abre o termi", payload: .local([.wait(milliseconds: 1)]))
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .ignore },
            speculateHandler: { _, _ in prepared }
        )
        let harness = makeCorrectionCoordinator(router: router, executor: FakeStepExecutor(), overlay: LoopFakeOverlay())

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("abre o terminal", isFinal: false))
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("fecha tudo"))
        let routed = await waitUntil { await !router.routedTranscripts.isEmpty }

        #expect(routed)
        #expect(await router.preparedRoutesReceived.first ?? nil == nil)
    }

    @Test("Routing context carries sessionOpen and snapshot generation")
    func routingContextCarriesSessionOpenAndGeneration() async {
        let observer = FakeObserver()
        await observer.setObservation(ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 9))
        let router = FakeTurnRouter { _, _ in .ignore }
        let harness = makeCorrectionCoordinator(
            router: router,
            executor: FakeStepExecutor(),
            observer: observer,
            overlay: LoopFakeOverlay()
        )

        await harness.coordinator.start()
        await harness.coordinator.beginListening()
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("nada"))
        let routed = await waitUntil { await !router.routedContexts.isEmpty }

        #expect(routed)
        #expect(await router.routedContexts.first?.sessionOpen == true)
        #expect(await router.routedContexts.first?.snapshotGeneration == 9)
        await harness.coordinator.stop()
    }

    // MARK: F8 — timing telemetry

    @Test("Timing endpoint without an active clock is dropped and speechEnded is deduplicated")
    func timingEndpointDroppedAndSpeechEndedDeduplicated() async {
        let router = FakeTurnRouter { _, _ in .ignore }
        let harness = makeCorrectionCoordinator(router: router, executor: FakeStepExecutor(), overlay: LoopFakeOverlay())
        let timing = await TimingCollector(coordinator: harness.coordinator)

        await harness.coordinator.handleVoiceEvent(.endpointReached)
        try? await Task.sleep(for: .milliseconds(20))
        #expect(await timing.events.isEmpty)

        await harness.coordinator.start()
        await harness.coordinator.beginListening()
        await harness.coordinator.handleVoiceEvent(.endpointReached)
        await harness.coordinator.handleVoiceEvent(.endpointReached)
        // The collector appends on its own; the pause after the first one gives a duplicate time to show.
        #expect(await waitUntil { await timing.events.contains { $0.stage == .speechEnded } })
        try? await Task.sleep(for: .milliseconds(20))

        #expect(await timing.events.filter { $0.stage == .speechEnded }.count == 1)
        await timing.stop()
        await harness.coordinator.stop()
    }

    @Test("Cancellation emits exactly one turnFinished with real elapsed time")
    func cancellationTurnFinishedIsSingleAndReal() async {
        let router = FakeTurnRouter { _, _ in .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 10))]) }
        let executor = FakeStepExecutor(stepDelay: .seconds(60))
        let harness = makeCorrectionCoordinator(router: router, executor: executor, overlay: LoopFakeOverlay())
        let timing = await TimingCollector(coordinator: harness.coordinator)

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("devagar"))
        let acting = await waitUntil { await harness.coordinator.state == .acting }
        #expect(acting)
        await harness.coordinator.interrupt(source: .ui)

        // The collector may lag the interrupt return; poll instead of racing it.
        let drained = await waitUntil(timeout: .seconds(5).ceilingOnCI) {
            await timing.events.contains { $0.stage == .turnFinished }
        }
        #expect(drained)
        let finishEvents = await timing.events.filter { $0.stage == .turnFinished }
        #expect(finishEvents.count == 1)
        #expect(finishEvents.first?.elapsedSinceTurnStart ?? .zero > .zero)
        await timing.stop()
        await harness.coordinator.stop()
    }
}
