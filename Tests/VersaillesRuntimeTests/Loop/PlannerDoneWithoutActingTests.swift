import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// the field log (build 22:05, 20/12/2026): the same request said again got `done` from the planner on its
/// first round, with nothing done, and the pill closed without a word. Two causes, two rules:
///
/// - Versailles never closes silently without having done the request (`done` with nothing done is said).
/// - The planner is told what THIS turn already did, never what earlier turns did: its prompt says that the
///   steps of the history are done and must not be repeated, so a repeated request looked done already.
@Suite("Planner done without acting", .serialized)
struct PlannerDoneWithoutActingTests {
    @Test("A planner that answers only done, with nothing done in the turn, is told to the person")
    func doneWithNothingDoneIsNeverSilent() async {
        let router = FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.control(.done)])) }
        let harness = LoopTestHarness(router: router)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre o Navegador, entra no Site e coloca uma música"))
        _ = await waitUntil { await harness.coordinator.state == .idle }

        #expect(await harness.executor.executedSteps.isEmpty)
        let shown = await harness.overlay.states.filter { $0.0 == .error }.compactMap(\.1)
        #expect(shown == [SpokenMessages.plannerDoneWithoutActing()])
        #expect(await harness.voice.spokenTexts.contains(SpokenMessages.plannerDoneWithoutActing()))
        await harness.coordinator.stop()
    }

    @Test("done after steps ran says nothing more: the request was served")
    func doneAfterStepsIsQuiet() async {
        let open = LoopTestFixtures.step(.openApplication(name: "Notas"), origin: .fastPath)
        let router = FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.action(open), .control(.done)])) }
        let harness = LoopTestHarness(router: router)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre o Notas"))
        _ = await waitUntil { await harness.coordinator.state == .idle }

        #expect(await harness.executor.executedSteps.map(\.id) == [open.id])
        #expect(await harness.overlay.states.filter { $0.0 == .error }.isEmpty)
        await harness.coordinator.stop()
    }

    @Test("The planner is told what this turn did, never what an earlier turn did")
    func historyIsScopedToTheTurn() async {
        let earlier = LoopTestFixtures.step(.openURL(URL(string: "https://www.example.com/results?q=jazz")!), origin: .fastPath)
        let first = LoopTestFixtures.step(.openApplication(name: "Notas"), origin: .fastPath)
        let second = LoopTestFixtures.step(.press(try! KeyCombo(key: "n", modifiers: [.command])), origin: .fastPath)
        let router = FakeTurnRouter(
            routeHandler: { transcript, _ in
                transcript.text == "primeiro pedido"
                    ? .local(steps: [earlier])
                    : .planner(stream: makePlannedStream([.action(first)]))
            },
            continueHandler: { _, context in
                context.iteration == 1 ? makePlannedStream([.action(second), .control(.done)]) : nil
            }
        )
        let harness = LoopTestHarness(router: router)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("primeiro pedido"))
        _ = await waitUntil { await harness.coordinator.state == .idle }
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("segundo pedido"))
        _ = await waitUntil { await harness.coordinator.state == .idle }

        #expect(await harness.executor.executedSteps.map(\.id) == [earlier.id, first.id, second.id])
        let routed = await router.routedContexts
        #expect(routed.count == 2)
        // The second request starts with nothing done: the first one's step is not in its history.
        #expect(routed.last?.history.isEmpty == true, "\(String(describing: routed.last?.history.map(\.stepID)))")
        let continued = await router.continuationContexts
        #expect(continued.last?.history.map(\.stepID) == [first.id])
        // The journal itself keeps everything: only what the planner is shown is scoped.
        #expect(await harness.journal.count() == 3)
        await harness.coordinator.stop()
    }
}
