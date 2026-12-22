import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// Bug 1549 (modo texto): the pill said "Interrompido — Bloquear clicar em Versailles" and the session looked
/// like it ran twice. The refusal is about the app in front being Versailles itself; say so in plain Portuguese,
/// and end the turn right there (one thinking, one interruption, nothing executed).
@Suite("OwnWindowRefusal")
struct OwnWindowRefusalTests {
    private static let own = AppRef(bundleID: "dev.versailles.app", name: "Versailles",
                                    pid: ProcessInfo.processInfo.processIdentifier)

    private static func click() -> ActionStep {
        LoopTestFixtures.step(.click(target: .point(Point(x: 100, y: 100)), button: .left, count: 1))
    }

    @Test func gateExplainsAClickOnTheOwnWindow() async {
        let decision = await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
            step: Self.click(),
            context: StepGateContext(snapshot: LoopTestFixtures.snapshot(), focusedApp: Self.own, now: Date()))
        guard case let .block(reason) = decision else {
            Issue.record("expected block, got \(decision)")
            return
        }
        #expect(reason == appText("Não posso clicar na janela do próprio Versailles.", "I can't click in Versailles's own window."))
        #expect(!reason.contains(appText("Bloquear", "Block")))
    }

    @Test(arguments: ["type", "press"])
    func gateNamesTheActionOnTheOwnWindow(_ kind: String) async throws {
        let action: Action = kind == "type" ? .typeText(text: "oi", into: nil) : .press(try KeyCombo(key: "return"))
        let expected = kind == "type"
            ? appText("Não posso digitar na janela do próprio Versailles.", "I can't type in Versailles's own window.")
            : appText("Não posso usar o teclado na janela do próprio Versailles.", "I can't use the keyboard in Versailles's own window.")
        let decision = await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
            step: LoopTestFixtures.step(action),
            context: StepGateContext(snapshot: LoopTestFixtures.snapshot(), focusedApp: Self.own, now: Date()))
        guard case let .block(reason) = decision else {
            Issue.record("expected block, got \(decision)")
            return
        }
        #expect(reason == expected)
    }

    @Test func clickOnTheAppInFrontIsNotRefused() async {
        // The same click, with the app that was in front before the panel (Mail) still in front.
        let decision = await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
            step: Self.click(),
            context: StepGateContext(snapshot: LoopTestFixtures.snapshot(), focusedApp: LoopTestFixtures.sampleApp, now: Date()))
        if case .block = decision { Issue.record("a click in another app must not be blocked") }
    }

    @Test func refusedTurnShowsOneThinkingThenOneInterruptionInPortuguese() async {
        let observer = FakeObserver()
        await observer.setObservation(ObservationUpdate(
            snapshot: LoopTestFixtures.snapshot(),
            generation: 1,
            metadata: ObservationMetadata(
                focusedApp: Self.own, focusedElement: nil, elementOwners: [:], secureElementIDs: [],
                focusedElementIsSecure: false, containsScreenReadText: true, screenTextSource: nil)))
        let step = Self.click()
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(step), .control(.done)])) },
            continueHandler: { _, _ in nil })
        let overlay = LoopFakeOverlay()
        let executor = FakeStepExecutor()
        let time = ManualTimeSource()
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor, observer: observer,
                voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus()),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(60)),
            timeSource: time.source)

        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre o Elyra pra mim"))
        // The interruption shows for 60 ms of the test's time, then the pill goes idle; nothing else
        // may reach the overlay after that, so a further 150 ms are let pass before looking.
        _ = await time.advanceUntil { await coordinator.state == .idle }
        time.advance(by: .milliseconds(150))

        let states = await overlay.states
        #expect(states.filter { $0.0 == .thinking }.count == 1)
        #expect(states.filter { $0.0 == .interrupted }.count == 1)
        #expect(states.first { $0.0 == .interrupted }?.1 == appText("Não posso clicar na janela do próprio Versailles.", "I can't click in Versailles's own window."))
        #expect(await executor.executedSteps.isEmpty)
        #expect(await router.routedTranscripts.count == 1)
        #expect(await router.continuationContexts.isEmpty)
    }
}
