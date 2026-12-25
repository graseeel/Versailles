import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

@Suite("SessionCoordinator", .serialized, .timeLimit(.minutes(5)))
struct SessionCoordinatorTests {
    // MARK: - Routes: Local, Decision, Ignore, Partial Speculation

    @Test("Local route validates, gates, executes, journals, re-observes, speaks and emits stateChanged order")
    func localTurnFlow() async {
        let clickStep = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1), origin: .fastPath)
        let router = FakeTurnRouter { _, _ in
            .local(steps: [clickStep], spokenReply: "Enviado.")
        }
        let harness = LoopTestHarness(router: router)
        let collector = await EventCollector(bus: harness.eventBus)
        let timing = await TimingCollector(coordinator: harness.coordinator)

        await harness.coordinator.beginListening()
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("enviar"))
        _ = await waitUntil(timeout: .seconds(10).ceilingOnCI) {
            let states = await collector.stateChanges()
            let stages = await timing.stages()
            return states == [.listening, .thinking, .acting, .idle] && stages.contains(.turnFinished)
        }

        #expect(await harness.coordinator.state == .idle)
        #expect(await harness.executor.executedSteps.count == 1)
        #expect(await harness.gate.evaluatedSteps.count == 1)
        #expect(await harness.journal.count() == 1)
        #expect(await harness.observer.reobserveActions.count == 1)
        #expect(await harness.voice.spokenTexts == ["Enviado."])
        #expect(await harness.overlay.highlights.count == 1)
        #expect(await collector.stateChanges() == [.listening, .thinking, .acting, .idle])

        let stages = await timing.stages()
        #expect(stages.contains(.trigger))
        #expect(stages.contains(.speechEnded))
        #expect(stages.contains(.routeDecided))
        #expect(stages.contains(.gateEvaluated))
        #expect(stages.contains(.actionStarted))
        #expect(stages.contains(.actionFinished))
        #expect(stages.contains(.snapshotUpdated))
        #expect(stages.contains(.turnFinished))

        await collector.stop()
        await timing.stop()
        await harness.coordinator.stop()
    }

    @Test("Decision route executes resolved batch steps in order")
    func decisionTurnFlow() async {
        let step1 = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e2")), button: .left, count: 1), origin: .planner)
        let step2 = LoopTestFixtures.step(.typeText(text: "Relatório Q4", into: .focused), origin: .planner)
        let router = FakeTurnRouter { _, _ in
            .decision(steps: [step1, step2], spokenReply: "Pronto.")
        }
        let harness = LoopTestHarness(router: router)
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("escreve Relatório Q4 no assunto"))
        // The collector reads the bus a tick after the turn: wait for the sequence itself, not for a pause.
        _ = await waitUntil(timeout: .seconds(10).ceilingOnCI) { await collector.stateChanges() == [.thinking, .acting, .idle] }

        let executed = await harness.executor.executedSteps
        let stateChanges = await collector.stateChanges()
        #expect(executed.map(\.id) == [step1.id, step2.id])
        #expect(await harness.journal.count() == 2)
        #expect(await harness.observer.reobserveActions.count == 2)
        #expect(await harness.voice.spokenTexts == ["Pronto."])
        #expect(stateChanges == [.thinking, .acting, .idle])

        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test("Partial transcripts speculate without executing actions")
    func partialTranscriptOnlySpeculates() async {
        let step = LoopTestFixtures.step(.wait(milliseconds: 10), origin: .fastPath)
        let router = FakeTurnRouter { _, _ in
            .local(steps: [step])
        }
        let harness = LoopTestHarness(router: router)

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("abre o", isFinal: false))
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("abre o Safari", isFinal: false))
        _ = await waitUntil(timeout: .seconds(10).ceilingOnCI) { await router.speculatedTexts == ["abre o", "abre o Safari"] }

        #expect(await router.speculatedTexts == ["abre o", "abre o Safari"])
        #expect(await router.routedTranscripts.isEmpty)
        #expect(await harness.executor.executedSteps.isEmpty)
        await harness.coordinator.stop()
    }

    @Test("Invalid @eN reference is rejected before gate and executor")
    func invalidElementReferenceBlockedBeforeGate() async {
        let badStep = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e999")), button: .left, count: 1))
        let router = FakeTurnRouter { _, _ in
            .local(steps: [badStep])
        }
        let harness = LoopTestHarness(router: router)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica no botão invisível"))

        #expect(await harness.gate.evaluatedSteps.isEmpty)
        #expect(await harness.executor.executedSteps.isEmpty)
        #expect(await harness.journal.count() == 1)
        let entry = await harness.journal.last()
        if case .failed = entry?.outcome {
            // expected
        } else {
            Issue.record("Expected failed journal entry for unknown element reference")
        }
        #expect(await harness.coordinator.state == .idle)
        await harness.coordinator.stop()
    }

    // MARK: - Planner Observe -> Act Loop

    @Test("Planner multi-iteration observe->act loop finishes on done")
    func plannerMultiIterationDone() async {
        let step1 = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e2")), button: .left, count: 1))
        let step2 = LoopTestFixtures.step(.typeText(text: "Oi", into: .element(ElementID(rawValue: "e2"))))
        let step3 = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))

        let observer = FakeObserver(
            snapshot: LoopTestFixtures.snapshot(),
            reobserveHandler: { _, index in
                // Signal invalidated elements after step 1 and step 2 to trigger replanning.
                ObservationUpdate(
                    snapshot: LoopTestFixtures.snapshot(),
                    elementsInvalidated: index < 2,
                    // Generation 1 matches the fixture provenance (gen 1); unknown generations
                    // are now rejected fail-closed (L-R4-1, rodada 5).
                    generation: 1
                )
            }
        )
        let router = FakeTurnRouter(
            routeHandler: { _, _ in
                .planner(stream: makePlannedStream([.action(step1)]))
            },
            continueHandler: { _, context in
                switch context.iteration {
                case 1:
                    return makePlannedStream([.action(step2)])
                case 2:
                    return makePlannedStream([.action(step3), .control(.done)])
                default:
                    return nil
                }
            }
        )
        let harness = LoopTestHarness(observer: observer, router: router)
        let timing = await TimingCollector(coordinator: harness.coordinator)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("manda um oi"))
        _ = await waitUntil(timeout: .seconds(10).ceilingOnCI) { await timing.stages().contains(.firstPlannerLine) }

        let executed = await harness.executor.executedSteps
        let continuations = await router.continuationContexts
        let finalState = await harness.coordinator.state
        #expect(executed.map(\.id) == [step1.id, step2.id, step3.id])
        #expect(continuations.map(\.iteration) == [1, 2])
        #expect(continuations[0].history.count == 1)
        #expect(continuations[1].history.count == 2)
        #expect(finalState == .idle)
        #expect(await timing.stages().contains(.firstPlannerLine))

        await timing.stop()
        await harness.coordinator.stop()
    }

    @Test("Planner ask control speaks the question and reopens listening")
    func plannerAskSpeaksAndListens() async {
        let router = FakeTurnRouter { _, _ in
            .planner(stream: makePlannedStream([
                .lineError(PlannerLineError(lineNumber: 1, reason: "noise", linePreview: "<unrecognized> (5 bytes)")),
                .control(.ask("Para qual data devo pesquisar?")),
            ]))
        }
        let harness = LoopTestHarness(router: router)
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("reserva um voo"))
        _ = await waitUntil(timeout: .seconds(10).ceilingOnCI) { await collector.stateChanges() == [.thinking, .listening] }

        #expect(await harness.voice.spokenTexts == ["Para qual data devo pesquisar?"])
        #expect(await harness.voice.startListeningCount == 1)
        #expect(await harness.coordinator.state == .listening)
        #expect(await collector.stateChanges() == [.thinking, .listening])

        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test("Planner enforces maxStepsPerTurn limit, speaks, and stops")
    func plannerStepLimit() async {
        let router = FakeTurnRouter { _, _ in
            let steps: [PlannedStep] = (0..<10).map { index in
                .action(LoopTestFixtures.step(.wait(milliseconds: index + 1)))
            }
            return .planner(stream: makePlannedStream(steps))
        }
        let config = SessionCoordinatorConfiguration(
            maxStepsPerTurn: 3,
            turnTimeLimit: .seconds(10),
            interruptedDisplayDuration: .milliseconds(100)
        )
        let harness = LoopTestHarness(router: router, configuration: config)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("faz várias coisas"))

        #expect(await harness.executor.executedSteps.count == 3)
        #expect(await harness.voice.spokenTexts.contains { $0.contains(appText("limite de passos", "step limit")) })
        #expect(await harness.coordinator.state == .idle)
        await harness.coordinator.stop()
    }

    @Test("Planner enforces turnTimeLimit, speaks, and stops")
    func plannerTimeLimit() async throws {
        let router = FakeTurnRouter { _, _ in
            let steps: [PlannedStep] = (0..<10).map { _ in
                .action(LoopTestFixtures.step(.wait(milliseconds: 5)))
            }
            return .planner(stream: makePlannedStream(steps))
        }
        // Steps and the 90 ms limit run on time the test moves: step 1 (60 ms) ends before the limit, step 2
        // would end after it, so the limit always cuts the turn between the two.
        let time = ManualTimeSource()
        let executor = FakeStepExecutor(stepDelay: .milliseconds(60), time: time)
        let config = SessionCoordinatorConfiguration(
            maxStepsPerTurn: 12,
            turnTimeLimit: .milliseconds(90),
            interruptedDisplayDuration: .milliseconds(100)
        )
        let harness = LoopTestHarness(time: time, router: router, executor: executor, configuration: config)

        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("tarefa demorada")) }
        await time.waitForSleepers(2)
        // Required: after a give-up nobody moves the time, and the turn would never end.
        try #require(await time.advanceUntil { await harness.coordinator.state == .idle })
        await turn.value

        let executed = await executor.executedSteps.count
        #expect(executed >= 1 && executed < 10)
        // The terminal notice now speaks from a bounded detached cleanup (L-R4-2, rodada 5):
        // wait for it instead of requiring it to have landed before `runTurn` returned.
        let spokeLimit = await waitUntil(timeout: .seconds(2).ceilingOnCI) {
            await harness.voice.spokenTexts.contains { $0.contains(appText("limite de tempo", "time limit")) }
        }
        #expect(spokeLimit)
        #expect(await harness.coordinator.state == .idle)
        await harness.coordinator.stop()
    }

    /// Where a turn looks at the time by itself.
    enum OwnLook: CaseIterable { case beforeTheAnswer, beforeAStep, afterAnAnswer }

    /// A busy computer, or one just woken: the turn sees its time is up before the alarm set for it has run, and the
    /// alarm then rings while the person is being told. The limit has one ending.
    @Test("a limit the turn saw before its alarm is told once", arguments: OwnLook.allCases)
    func limitSeenBeforeTheAlarm(_ look: OwnLook) async {
        let time = ManualTimeSource()
        let pass: @Sendable () async -> Void = {
            await time.waitForSleepers()
            time.jump(by: SessionCoordinatorConfiguration().turnTimeLimit + .seconds(1))
        }
        let step = LoopTestFixtures.step(.wait(milliseconds: 1))
        let router = FakeTurnRouter { _, _ in
            if look != .afterAnAnswer { await pass() }
            if look == .beforeAStep { return .local(steps: [step]) }
            return .planner(stream: makePlannedStream([.action(step)]))
        }
        let gate = FakeStepGate { _, _ in
            if look == .afterAnAnswer { await pass() }
            return .allow
        }
        // The notice lasts, so that the alarm can ring in the middle of it.
        let voice = FakeVoiceIO(speakDelay: .seconds(5), waitClock: time.source)
        let overlay = LoopFakeOverlay()
        let harness = LoopTestHarness(time: time, router: router, gate: gate, voice: voice, overlay: overlay)
        let notice = appText("Atingi o limite de tempo deste turno.", "I reached the time limit for this request.")

        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("tarefa demorada")) }
        #expect(await waitUntil { await !voice.spokenTexts.isEmpty })
        time.advance(by: .zero)
        await turn.value
        #expect(await waitUntil { await harness.observer.endCount >= 1 })
        for _ in 0..<200 { await Task.yield() }

        #expect(await voice.spokenTexts == [notice])
        #expect(await overlay.states.filter { $0.0 == .error }.map(\.1) == [notice])
        #expect(await harness.observer.endCount == 1)
        #expect(await harness.coordinator.state == .idle)
        time.advance(by: .seconds(10))
        await harness.coordinator.stop()
    }

    // MARK: - Confirmation & Block

    @Test("Confirmation accepted via overlay proceeds to acting and executes step")
    func confirmationAcceptedViaOverlay() async {
        let risky = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1), risk: .high)
        let gate = FakeStepGate { step, _ in
            .confirm(
                request: ConfirmationRequest(
                    id: UUID(),
                    summary: "Confirmar apagar mensagem?",
                    risk: .high,
                    step: step,
                    expiresAt: Date().addingTimeInterval(600)
                )
            )
        }
        let router = FakeTurnRouter { _, _ in .local(steps: [risky]) }
        let overlay = LoopFakeOverlay(confirmationBehavior: .approve(delay: .milliseconds(30)))
        let harness = LoopTestHarness(router: router, gate: gate, overlay: overlay)
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("apaga esse email"))
        _ = await waitUntil(timeout: .seconds(10).ceilingOnCI) {
            await collector.stateChanges() == [.thinking, .awaitingConfirmation, .acting, .idle]
        }

        #expect(await harness.executor.executedSteps.count == 1)
        #expect(await overlay.confirmationRequests.count == 1)
        #expect(await collector.stateChanges() == [.thinking, .awaitingConfirmation, .acting, .idle])

        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test("Confirmation accepted via voice 'sim' approves without cancelling turn")
    func confirmationAcceptedViaVoice() async {
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1), risk: .medium)
        let gate = FakeStepGate { step, _ in
            .confirm(
                request: ConfirmationRequest(
                    id: UUID(),
                    summary: "Confirmar ação?",
                    risk: .medium,
                    step: step,
                    expiresAt: Date().addingTimeInterval(600)
                ),
                voiceConfirmationAllowed: true
            )
        }
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let overlay = LoopFakeOverlay(confirmationBehavior: .hang)
        let harness = LoopTestHarness(router: router, gate: gate, overlay: overlay)
        let collector = await EventCollector(bus: harness.eventBus)

        let turnTask = Task {
            await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("apaga"))
        }

        let awaiting = await waitUntil { await harness.coordinator.hasPendingConfirmation }
        #expect(awaiting)

        var yes = LoopTestFixtures.transcript("sim")
        yes.origin = .shortcut
        await harness.coordinator.handleTranscript(yes)
        await turnTask.value
        _ = await waitUntil(timeout: .seconds(10).ceilingOnCI) {
            await collector.stateChanges() == [.thinking, .awaitingConfirmation, .acting, .idle]
        }

        #expect(await harness.executor.executedSteps.count == 1)
        #expect(await collector.interrupts().isEmpty)
        #expect(await collector.stateChanges() == [.thinking, .awaitingConfirmation, .acting, .idle])

        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test("Confirmation declined via voice 'não' skips execution without barge-in")
    func confirmationDeclinedViaVoice() async {
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1), risk: .medium)
        let gate = FakeStepGate { step, _ in
            .confirm(
                request: ConfirmationRequest(
                    id: UUID(),
                    summary: "Confirmar ação?",
                    risk: .medium,
                    step: step,
                    expiresAt: Date().addingTimeInterval(600)
                )
            )
        }
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let overlay = LoopFakeOverlay(confirmationBehavior: .hang)
        let harness = LoopTestHarness(router: router, gate: gate, overlay: overlay)
        let collector = await EventCollector(bus: harness.eventBus)

        let turnTask = Task {
            await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("apaga"))
        }

        let awaiting = await waitUntil { await harness.coordinator.hasPendingConfirmation }
        #expect(awaiting)

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("não"))
        await turnTask.value
        _ = await waitUntil(timeout: .seconds(10).ceilingOnCI) {
            await collector.stateChanges() == [.thinking, .awaitingConfirmation, .idle]
        }

        #expect(await harness.executor.executedSteps.isEmpty)
        #expect(await collector.interrupts().isEmpty)
        let entry = await harness.journal.last()
        #expect(entry?.outcome == .skipped(reason: "confirmation declined"))
        #expect(await collector.stateChanges() == [.thinking, .awaitingConfirmation, .idle])

        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test("Confirmation expiration equals 'não' and skips execution")
    func confirmationExpired() async {
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1), risk: .medium)
        let gate = FakeStepGate { step, _ in
            .confirm(
                request: ConfirmationRequest(
                    id: UUID(),
                    summary: "Confirmar?",
                    risk: .medium,
                    step: step,
                    expiresAt: Date().addingTimeInterval(0.08)
                )
            )
        }
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let overlay = LoopFakeOverlay(confirmationBehavior: .hang)
        let config = SessionCoordinatorConfiguration(
            interruptedDisplayDuration: .milliseconds(100),
            confirmationTimeout: .milliseconds(100)
        )
        let harness = LoopTestHarness(router: router, gate: gate, overlay: overlay, configuration: config)

        let turn = Task { await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("apaga")) }
        // The watchdog and the confirmation timeout are both asleep; then the timeout passes.
        await harness.time.waitForSleepers(2)
        harness.time.advance(by: .milliseconds(100))
        await turn.value

        #expect(await harness.executor.executedSteps.isEmpty)
        let entry = await harness.journal.last()
        #expect(entry?.outcome == .skipped(reason: "confirmation expired"))
        #expect(await harness.coordinator.state == .idle)
        await harness.coordinator.stop()
    }

    @Test("High-risk or physical-only confirmation ignores 'sim' without triggering barge-in")
    func nonAuthorizingYesDoesNotBargeIn() async {
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1), risk: .high)
        let gate = FakeStepGate { step, _ in
            .confirm(
                request: ConfirmationRequest(
                    id: UUID(),
                    summary: "Confirmar pagamento?",
                    risk: .high,
                    step: step,
                    expiresAt: Date().addingTimeInterval(600)
                ),
                voiceConfirmationAllowed: false
            )
        }
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let overlay = LoopFakeOverlay(confirmationBehavior: .hang)
        let harness = LoopTestHarness(router: router, gate: gate, overlay: overlay)
        let collector = await EventCollector(bus: harness.eventBus)

        let turnTask = Task {
            await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("pagar"))
        }

        let awaiting = await waitUntil { await harness.coordinator.hasPendingConfirmation }
        #expect(awaiting)

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("sim"))
        try? await Task.sleep(for: .milliseconds(40))

        // Still awaiting physical confirmation; no barge-in and no execution.
        #expect(await harness.coordinator.hasPendingConfirmation)
        #expect(await harness.executor.executedSteps.isEmpty)
        #expect(await collector.interrupts().isEmpty)

        // Now decline via voice "não".
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("não"))
        await turnTask.value
        #expect(await harness.executor.executedSteps.isEmpty)

        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test("SafetyGate block speaks reason, records skipped, interrupts with .safety, then resets to idle")
    func gateBlockFlow() async {
        let blockedStep = LoopTestFixtures.step(.openURL(URL(string: "javascript:alert(1)")!), origin: .planner)
        let safetyAdapter = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
        let router = FakeTurnRouter { _, _ in .local(steps: [blockedStep]) }
        let eventBus = EventBus()
        let journal = ActionJournal()
        let executor = FakeStepExecutor()
        let voice = FakeVoiceIO()
        let overlay = LoopFakeOverlay()
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router,
                gate: safetyAdapter,
                executor: executor,
                observer: FakeObserver(),
                voice: voice,
                overlay: overlay,
                journal: journal,
                eventBus: eventBus
            ),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80))
        )
        let collector = await EventCollector(bus: eventBus)

        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre esse link"))
        #expect(await coordinator.state == .interrupted)
        #expect(await executor.executedSteps.isEmpty)
        #expect(await voice.spokenTexts.count == 1)
        // The collector may lag the synchronous state by a tick; poll for the event
        // exactly like the state (same cause stabilized for Esc in R6/L-R5-6).
        let sawSafetyInterrupt = await waitUntil(timeout: .seconds(2).ceilingOnCI) {
            await collector.interrupts() == [.safety]
        }
        #expect(sawSafetyInterrupt)

        let becameIdle = await waitUntil { await coordinator.state == .idle }
        #expect(becameIdle)
        // The .idle reset happens on a timer; the collector may lag a tick behind the state.
        let collected = await waitUntil(timeout: .seconds(2).ceilingOnCI) {
            await collector.stateChanges() == [.thinking, .interrupted, .idle]
        }
        #expect(collected)
        #expect(await collector.stateChanges() == [.thinking, .interrupted, .idle])

        await collector.stop()
        await coordinator.stop()
    }

    // MARK: - Interruption in Every State & Real Child Cancellation

    @Test("Esc×2 during listening interrupts and resets to idle")
    func interruptEscDuringListening() async {
        let router = FakeTurnRouter { _, _ in .ignore }
        let harness = LoopTestHarness(router: router)
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.start()
        await harness.coordinator.beginListening()
        #expect(await harness.coordinator.state == .listening)

        let now = Date()
        harness.activityContinuation.yield(.escapePressed(now))
        harness.activityContinuation.yield(.escapePressed(now.addingTimeInterval(0.2)))

        let interrupted = await waitUntil { await harness.coordinator.state == .interrupted }
        #expect(interrupted)
        // The collector may lag the state transition by a tick after the timer reset;
        // poll for the interrupt event exactly like the state (same cause as `gateBlockFlow`).
        let sawInterrupt = await waitUntil(timeout: .seconds(2).ceilingOnCI) {
            await collector.interrupts() == [.escapeKey]
        }
        #expect(sawInterrupt)

        let idle = await harness.time.advanceUntil { await harness.coordinator.state == .idle }
        #expect(idle)
        let collected = await waitUntil(timeout: .seconds(2).ceilingOnCI) {
            await collector.stateChanges() == [.listening, .interrupted, .idle]
        }
        #expect(collected)

        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test("Mouse and keyboard during listening do not interrupt")
    func mouseAndKeyboardDoNotInterruptListening() async {
        let router = FakeTurnRouter { _, _ in .ignore }
        let harness = LoopTestHarness(router: router)
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.start()
        await harness.coordinator.beginListening()
        #expect(await harness.coordinator.state == .listening)

        harness.activityContinuation.yield(.mouseMoved)
        harness.activityContinuation.yield(.mouseClicked)
        harness.activityContinuation.yield(.keyPressed)
        try? await Task.sleep(for: .milliseconds(30))

        #expect(await harness.coordinator.state == .listening)
        #expect(await collector.interrupts().isEmpty)

        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test("Mouse move during thinking does not cancel observation or routing")
    func mouseDoesNotInterruptThinking() async {
        let observer = FakeObserver(currentWaitGate: {
            try? await Task.sleep(for: .seconds(5))
        })
        let router = FakeTurnRouter { _, _ in
            .local(steps: [LoopTestFixtures.step(.wait(milliseconds: 5))])
        }
        let harness = LoopTestHarness(observer: observer, router: router)
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.start()
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("abre notas"))
        let thinking = await waitUntil { await harness.coordinator.state == .thinking }
        #expect(thinking)

        harness.activityContinuation.yield(.mouseMoved)
        try? await Task.sleep(for: .milliseconds(30))

        #expect(await harness.coordinator.state == .thinking)
        #expect(await collector.interrupts().isEmpty)
        #expect(await harness.executor.executedSteps.isEmpty)

        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test("Mouse click during acting interrupts immediately")
    func mouseClickInterruptsActing() async {
        let step = LoopTestFixtures.step(.wait(milliseconds: 5_000))
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let executor = FakeStepExecutor(stepDelay: .seconds(60))
        let harness = LoopTestHarness(router: router, executor: executor)
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.start()
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("executa ação"))
        let acting = await waitUntil { await harness.coordinator.state == .acting }
        #expect(acting)

        harness.activityContinuation.yield(.mouseClicked)

        let interrupted = await waitUntil { await harness.coordinator.state == .interrupted }
        #expect(interrupted)
        let sawInterrupt = await waitUntil { await collector.interrupts() == [.userMouse] }
        #expect(sawInterrupt)

        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test("Voice interrupt during awaitingConfirmation cancels confirmation cleanly")
    func interruptVoiceDuringAwaitingConfirmation() async {
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1), risk: .high)
        let gate = FakeStepGate { step, _ in
            .confirm(
                request: ConfirmationRequest(
                    id: UUID(),
                    summary: "Confirmar?",
                    risk: .high,
                    step: step,
                    // What is left of this is read on the real clock: ten seconds could be gone before the question was up. The
                    // session's own limit, on the test's time, still holds.
                    expiresAt: .distantFuture
                )
            )
        }
        let router = FakeTurnRouter { _, _ in .local(steps: [step]) }
        let harness = LoopTestHarness(router: router, gate: gate, overlay: LoopFakeOverlay(confirmationBehavior: .hang))
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.start()
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("apaga tudo"))
        let awaiting = await waitUntil { await harness.coordinator.hasPendingConfirmation }
        #expect(awaiting)

        await harness.voice.emit(.transcript(LoopTestFixtures.transcript("para")))

        let interrupted = await waitUntil { await harness.coordinator.state == .interrupted }
        #expect(interrupted)
        _ = await collector.waitFor { $0.contains(.interrupted(.voice)) }
        #expect(await waitUntil { await collector.interrupts() == [.voice] })
        #expect(await harness.executor.executedSteps.isEmpty)
        // The question is cleared by the turn that was cancelled, which may come after the event.
        #expect(await waitUntil { await !harness.coordinator.hasPendingConfirmation })

        let idle = await harness.time.advanceUntil { await harness.coordinator.state == .idle }
        #expect(idle)

        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test("Interrupt during acting cancels generator stream so step 2 never emits or executes")
    func interruptCancelsGeneratorAndSkipsNextStep() async {
        let step1 = LoopTestFixtures.step(.wait(milliseconds: 200))
        let step2 = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))
        let counter = GeneratorEmissionCounter()
        // The generator's pause and the step's delay run on time the test moves, so "step 2 never emits" is
        // decided by cancellation and not by how long a loaded machine took to get there.
        let time = ManualTimeSource()

        let router = FakeTurnRouter { _, _ in
            let stream = AsyncThrowingStream<PlannedStep, Error> { continuation in
                let producer = Task {
                    await counter.recordEmission()
                    continuation.yield(.action(step1))
                    do {
                        let source = time.source
                        try await source.sleep(source.now().advanced(by: .milliseconds(300)))
                    } catch {
                        continuation.finish(throwing: error)
                        return
                    }
                    guard !Task.isCancelled else {
                        continuation.finish()
                        return
                    }
                    await counter.recordEmission()
                    continuation.yield(.action(step2))
                    continuation.finish()
                }
                continuation.onTermination = { _ in
                    producer.cancel()
                    Task { await counter.markTerminated() }
                }
            }
            return .planner(stream: stream)
        }
        let executor = FakeStepExecutor(stepDelay: .milliseconds(500), time: time)
        let harness = LoopTestHarness(time: time, router: router, executor: executor)
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.start()
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("executa plano"))

        let acting = await waitUntil { await harness.coordinator.state == .acting }
        #expect(acting)
        // The state turns to acting before the step reaches the executor.
        #expect(await waitUntil { await executor.executedSteps.count == 1 })

        await harness.coordinator.interrupt(source: .ui)

        #expect(await harness.coordinator.state == .interrupted)
        // The interrupted event is published on the bus before the state flips,
        // but the test-side collector appends asynchronously — under parallel
        // load it can lag the assertion by a scheduling slice (the 1/10 flake
        // of the R8 parallel proof). Wait for the event by order, still an
        // exact-equality check, never a clock deadline of correctness.
        let sawInterrupt = await collector.waitFor { $0.contains(.interrupted(.ui)) }
        #expect(sawInterrupt)
        #expect(await waitUntil { await collector.interrupts() == [.ui] })

        // Past the generator's pause, by the test's time: it was cancelled, so it never emits step 2.
        let terminated = await waitUntil { await counter.wasTerminated }
        #expect(terminated)
        let idle = await time.advanceUntil { await harness.coordinator.state == .idle }
        #expect(idle)
        time.advance(by: .seconds(1))
        #expect(await counter.wasTerminated)
        #expect(await counter.emittedCount == 1)
        #expect(await executor.executedSteps.map(\.id) == [step1.id])
        #expect(await harness.coordinator.state == .idle)

        await collector.stop()
        await harness.coordinator.stop()
    }

    // MARK: - Barge-in & Serial Execution

    @Test("Barge-in utterance cancels active turn and starts new turn without concurrent execution")
    func bargeInReplacesTurnSerially() async {
        let slowStep = LoopTestFixtures.step(.wait(milliseconds: 500))
        let fastStep = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1))

        let router = FakeTurnRouter { transcript, _ in
            if transcript.text.contains("lento") {
                return .local(steps: [slowStep])
            }
            return .local(steps: [fastStep])
        }
        // The slow step ends only when it is cancelled, so the barge-in always finds it running.
        let executor = FakeStepExecutor(customHandler: { step in
            if step.id == slowStep.id { try? await Task.sleep(for: .seconds(60)) }
            return ActionExecutionResult(step: step, outcome: Task.isCancelled ? .cancelled : .success,
                                         duration: .zero, effectApplied: !Task.isCancelled)
        })
        let harness = LoopTestHarness(router: router, executor: executor)
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("turno lento"))
        let acting = await waitUntil { await harness.coordinator.state == .acting }
        #expect(acting)
        #expect(await waitUntil { await executor.executedSteps.count == 1 })

        // New unrelated utterance barges in.
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica rápido"))

        #expect(await executor.maxConcurrentExecutions == 1)
        #expect(await executor.executedSteps.map(\.id) == [slowStep.id, fastStep.id])
        #expect(await waitUntil { await collector.interrupts().contains(.voice) })
        #expect(await harness.coordinator.state == .idle)

        await collector.stop()
        await harness.coordinator.stop()
    }

    @Test("A request made while the last failure is read aloud takes its words off the pill")
    func requestOverASpokenFailure() async {
        // The clock never moves: the failure is read until something stops it.
        let voice = FakeVoiceIO(speakDelay: .seconds(60), waitClock: ManualTimeSource().source)
        // Nothing was done, so the session never left its thinking.
        let harness = LoopTestHarness(router: FakeTurnRouter { _, _ in
            .planner(stream: makePlannedStream([.control(.cannot("Não encontrei esse botão."))]))
        }, voice: voice)

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("clica no botão"))
        #expect(await waitUntil { await harness.coordinator.isReadingAloud })
        #expect(await harness.coordinator.state == .thinking)
        let before = await harness.overlay.states
        #expect(before.last?.0 == .error)

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("clica no outro"))
        #expect(await waitUntil { await harness.overlay.states.dropFirst(before.count).contains { $0.0 == .thinking && $0.1 == nil } })
        await harness.coordinator.stop()
        // The voice lets go a moment after it is told to.
        #expect(await waitUntil { await !harness.coordinator.isReadingAloud })
    }

    @Test("Barge-in with unrelated utterance cancels pending confirmation and runs new turn")
    func bargeInDuringPendingConfirmation() async {
        let risky = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1), risk: .high)
        let safe = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1), origin: .fastPath)
        let gate = FakeStepGate { step, _ in
            if step.id == risky.id {
                return .confirm(
                    request: ConfirmationRequest(
                        id: UUID(),
                        summary: "Confirmar?",
                        risk: .high,
                        step: step,
                        expiresAt: Date().addingTimeInterval(600)
                    )
                )
            }
            return .allow
        }
        let router = FakeTurnRouter { transcript, _ in
            if transcript.text.contains("apaga") {
                return .local(steps: [risky])
            }
            return .local(steps: [safe])
        }
        let harness = LoopTestHarness(router: router, gate: gate, overlay: LoopFakeOverlay(confirmationBehavior: .hang))
        let collector = await EventCollector(bus: harness.eventBus)

        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("apaga"))
        let awaiting = await waitUntil { await harness.coordinator.hasPendingConfirmation }
        #expect(awaiting)

        // Unrelated utterance barges in, cancels confirmation, and executes safe step.
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("enviar em vez disso"))

        #expect(await harness.executor.executedSteps.map(\.id) == [safe.id])
        #expect(await waitUntil { await collector.interrupts().contains(.voice) })
        // Nothing can approve it since the barge-in; the turn that asked still has to end to take it away.
        #expect(await waitUntil { await !harness.coordinator.hasPendingConfirmation })
        #expect(await harness.executor.executedSteps.map(\.id) == [safe.id])
        #expect(await harness.coordinator.state == .idle)

        await collector.stop()
        await harness.coordinator.stop()
    }

    // MARK: - Direct Conformance Checks

    @Test("ActionExecutor and VoicePipeline conform directly to loop ports")
    func directPortConformances() {
        let executor = ActionExecutor(
            input: FakeInputDriver(),
            applications: FakeApplicationController(),
            accessibility: FakeAccessibilityReader()
        )
        let _: any StepExecutor = executor

        let pipeline = VoicePipeline(
            dependencies: VoicePipeline.Dependencies(
                audioInput: FakeAudioInput(),
                speechToText: FakeSpeechToText()
            )
        )
        let _: any VoiceIO = pipeline
    }
}
