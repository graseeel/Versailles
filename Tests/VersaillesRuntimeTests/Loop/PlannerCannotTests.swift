import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// When something cannot be done the pill says why, never a bare "não consegui".
@Suite("PlannerCannot", .serialized)
struct PlannerCannotTests {
    @Test("A cannot control ends the turn and shows its reason on the pill")
    func cannotShowsTheReason() async {
        let open = LoopTestFixtures.step(.openApplication(name: "Ardia"), origin: .fastPath)
        let reason = "Abri o Ardia. Para fazer o resto, conecte um modelo de texto."
        let router = FakeTurnRouter { _, _ in
            .planner(stream: makePlannedStream([.action(open), .control(.cannot(reason))]))
        }
        let harness = LoopTestHarness(router: router)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre o Ardia e coloca uma música"))
        _ = await waitUntil { await harness.coordinator.state == .idle }

        #expect(await harness.executor.executedSteps.map(\.id) == [open.id])
        let shown = await harness.overlay.states
        #expect(shown.contains { $0.0 == .error && $0.1 == reason })
        #expect(await harness.voice.spokenTexts == [reason])
        await harness.coordinator.stop()
    }

    @Test("A compound request continues from the new screen after its local first step")
    func compoundRequestContinuesAfterTheOpening() async {
        let open = LoopTestFixtures.step(.openApplication(name: "Ardia"), origin: .fastPath)
        let press = LoopTestFixtures.step(.press(try! KeyCombo(key: "l", modifiers: [.command])))
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(open)])) },
            continueHandler: { _, context in
                context.iteration == 1 ? makePlannedStream([.action(press), .control(.done)]) : nil
            }
        )
        let harness = LoopTestHarness(router: router)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre o Ardia e entra no YouTube"))
        _ = await waitUntil { await harness.coordinator.state == .idle }

        #expect(await harness.executor.executedSteps.map(\.id) == [open.id, press.id])
        let continuations = await router.continuationContexts
        #expect(continuations.map(\.iteration) == [1])
        #expect(continuations.first?.history.count == 1)
        await harness.coordinator.stop()
    }

    @Test("Without a new plan after a failed step, the pill says what failed")
    func failedStepWithoutReplanSaysWhatFailed() async {
        let missing = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e999")), button: .left, count: 1))
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(missing)])) },
            continueHandler: { _, _ in nil }
        )
        let harness = LoopTestHarness(router: router)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("clica no botão"))
        _ = await waitUntil { await harness.coordinator.state == .idle }

        let messages = await harness.overlay.states.filter { $0.0 == .error }.compactMap(\.1)
        #expect(messages == [appText("Não encontrei esse elemento na tela.", "I couldn't find that item on the screen.")])
        await harness.coordinator.stop()
    }

    @Test("A model that only answers prose gets a clear reason on the pill, not a spoken-only shrug")
    func proseOnlyAnswersAreExplainedOnThePill() async {
        // What a small model did at 17:27: a line or two of refusal, no action, twice.
        let prose: @Sendable () -> AsyncThrowingStream<PlannedStep, Error> = {
            makePlannedStream([.lineError(PlannerLineError(
                lineNumber: 1, reason: "not an action", linePreview: "<unrecognized> (52 bytes)"
            ))])
        }
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: prose()) },
            continueHandler: { _, _ in prose() }
        )
        let harness = LoopTestHarness(router: router)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre o Ardia e coloca uma música"))
        _ = await waitUntil { await harness.coordinator.state == .idle }

        #expect(await harness.executor.executedSteps.isEmpty)
        let shown = await harness.overlay.states.filter { $0.0 == .error }.compactMap(\.1)
        #expect(shown == [SpokenMessages.plannerGaveNoAction()])
        #expect(!shown.contains("Não fiz nada dessa vez."))
        await harness.coordinator.stop()
    }

    @Test("The reason is shown on one bounded line")
    func reasonIsFlattenedAndBounded() {
        #expect(SessionCoordinator.visiblePlannerReason("O app\nnão\u{0007} existe.") == "O app não existe.")
        let long = String(repeating: "a", count: 500)
        let visible = SessionCoordinator.visiblePlannerReason(long)
        #expect(visible.count == 240)
        #expect(visible.hasSuffix("…"))
    }
}
