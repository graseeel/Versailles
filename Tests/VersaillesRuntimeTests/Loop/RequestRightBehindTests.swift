import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private let browser = AppRef(bundleID: "com.example.browser", name: "Navegador", pid: 7)

private func page(_ title: String) -> AccessibilitySnapshot {
    AccessibilitySnapshot(app: browser, windowTitle: title, elements: [
        ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", label: title,
                      frame: Rect(x: 0, y: 0, width: 900, height: 700), app: browser),
        ScreenElement(id: ElementID(rawValue: "b"), role: .button, rawRole: "AXButton", label: "Excluir",
                      frame: Rect(x: 10, y: 40, width: 90, height: 30), app: browser),
    ], capturedAt: Date())
}

private actor Seen {
    private(set) var titles: [String?] = []
    func add(_ title: String?) { titles.append(title) }
}

/// A request ends as soon as its last step went out; the next one still starts from the screen that step left.
@Suite("The request right behind another", .timeLimit(.minutes(5)))
struct RequestRightBehindTests {
    /// The page changes `delay` ms after the last step of the first request, and the second comes at once.
    @Test(arguments: [60, 150, 300])
    func startsFromTheScreenTheFirstLeft(delay: Int) async throws {
        let reader = FakeAccessibilityReader(snapshots: [page("Contrato")], frontmost: browser)
        var configuration = ScreenObserverConfiguration(ownProcessID: -1, frontmostLookupTimeout: .seconds(60))
        configuration.notificationsEndWait = false // as the app sets it
        let time = SteppedObservationClock()
        let observer = ScreenObserver(accessibilityReader: reader, screenSource: FakeScreenSource(), configuration: configuration,
                                      observationClock: time)
        let close = LoopTestFixtures.step(.press(try KeyCombo(key: "w", modifiers: [.command])), origin: .fastPath)
        let seen = Seen()
        let router = FakeTurnRouter { transcript, context in
            guard transcript.text == "segundo" else { return .local(steps: [close], spokenReply: nil) }
            await seen.add(context.snapshot?.windowTitle)
            return .local(steps: [], spokenReply: nil)
        }
        let executor = FakeStepExecutor { step in
            time.after(.milliseconds(delay)) { reader.setSnapshots([page("Propaganda")], frontmost: browser) }
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        }
        let coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
            router: router, gate: FakeStepGate { _, _ in .allow }, executor: executor, observer: observer, voice: FakeVoiceIO(),
            overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()))
        await time.run {
            await coordinator.runTurn(transcript: LoopTestFixtures.transcript("primeiro"))
            await coordinator.runTurn(transcript: LoopTestFixtures.transcript("segundo"))
        }
        await coordinator.stop()
        await observer.stop()
        #expect(await seen.titles == ["Propaganda"])
    }

    private static func harness(_ observer: FakeObserver, stepsAfter: [ActionStep] = []) throws -> LoopTestHarness {
        let close = LoopTestFixtures.step(.press(try KeyCombo(key: "w", modifiers: [.command])), origin: .fastPath)
        return LoopTestHarness(
            observer: observer,
            router: FakeTurnRouter { transcript, _ in .local(steps: transcript.text == "primeiro" ? [close] : stepsAfter, spokenReply: nil) },
            executor: FakeStepExecutor { step in
                ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            })
    }

    /// The reading never ends here: only being let go frees the session.
    @Test func stoppingWhileItWaitsEndsItAtOnce() async throws {
        let observer = FakeObserver()
        let reading = LoopLatch()
        await observer.holdReobserve(on: reading)
        let harness = try Self.harness(observer)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("primeiro"))
        #expect(await reading.waitUntilEntered())
        await harness.coordinator.handleTranscript(LoopTestFixtures.transcript("segundo"))
        #expect(await waitUntil { await harness.coordinator.state == .thinking })
        let stopped = Task { await harness.coordinator.interrupt(source: .escapeKey) }
        #expect(await waitUntil { await harness.coordinator.state == .interrupted })
        await reading.open()
        await stopped.value
        #expect(await harness.router.routedContexts.count == 1)
        await harness.coordinator.stop()
    }

    @Test func aReadingLongDoneIsNotUsedAgain() async throws {
        let observer = FakeObserver()
        let harness = try Self.harness(observer)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("primeiro"))
        #expect(await waitUntil { await observer.reobserveActions.count == 1 })
        // Its reading is over and the person did something else meanwhile.
        try await Task.sleep(for: .milliseconds(50))
        let before = await observer.currentCount
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("segundo"))
        #expect(await observer.currentCount > before)
        await harness.coordinator.stop()
    }

    // MARK: Part of the request ran while it was being said

    private static let pause = Action.press(try! KeyCombo(key: "media-play-pause"))

    @Test(arguments: [true, false])
    func whatRanWhileItWasSaidIsNotDoneTwice(continues: Bool) async throws {
        let step = LoopTestFixtures.step(Self.pause, origin: .fastPath)
        let router = FakeTurnRouter { _, _ in .local(steps: [step], spokenReply: nil) }
        let harness = LoopTestHarness(observer: FakeObserver(), router: router, executor: FakeStepExecutor { step in
            ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        })
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("pausa a música"))
        var whole = LoopTestFixtures.transcript("pausa a música quando acabar")
        whole.continuesLastAction = continues
        await harness.coordinator.runTurn(transcript: whole)
        #expect(await harness.executor.executedSteps.count == (continues ? 1 : 2))
        // The planner is told it is done, and only then.
        #expect(await router.routedContexts.last?.history.count == (continues ? 1 : 0))
        await harness.coordinator.stop()
    }

    @Test("a turn tells whether its app opened", arguments: [ActionOutcome.success, .failed(reason: "não veio para a frente")])
    func whetherItOpened(outcome: ActionOutcome) async {
        let step = LoopTestFixtures.step(.openApplication(name: "Notas"), origin: .fastPath)
        let harness = LoopTestHarness(observer: FakeObserver(), router: FakeTurnRouter { _, _ in .local(steps: [step], spokenReply: nil) },
                                      executor: FakeStepExecutor { step in
            ActionExecutionResult(step: step, outcome: outcome, duration: .zero, effectApplied: outcome == .success)
        })
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre o Notas"))
        #expect(await harness.coordinator.lastTurnDid.hasOpened == (outcome == .success))
        await harness.coordinator.stop()
    }

    /// On the Mac each call by name has a session of its own.
    @Test(arguments: [true, false])
    func noSessionDoesAgainWhatTheOneBeforeDid(isTold: Bool) async throws {
        let step = LoopTestFixtures.step(Self.pause, origin: .fastPath), journal = ActionJournal()
        func session() -> LoopTestHarness {
            LoopTestHarness(observer: FakeObserver(), router: FakeTurnRouter { _, _ in .local(steps: [step], spokenReply: nil) }, executor: FakeStepExecutor { step in
                ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
            }, journal: journal)
        }
        let first = session(), second = session()
        await first.coordinator.runTurn(transcript: LoopTestFixtures.transcript("pausa a música"))
        let done = await first.coordinator.lastTurnDid
        await first.coordinator.stop()
        var whole = LoopTestFixtures.transcript("pausa a música quando acabar")
        whole.continuesLastAction = true
        if isTold { await second.coordinator.goesOn(with: done) }
        await second.coordinator.runTurn(transcript: whole)
        #expect(await second.executor.executedSteps.count == (isTold ? 0 : 1))
        await second.coordinator.stop()
    }
}
