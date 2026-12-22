import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// A new round never does again, right away, what the round before it did once.
@Suite("Repeated step guard")
struct RepeatedStepGuardTests {
    private func press(_ key: String, _ modifiers: Set<Modifier> = [.command]) -> Action { .press(try! KeyCombo(key: key, modifiers: modifiers)) }
    private func click(_ id: String) -> Action { .click(target: .element(ElementID(rawValue: id)), button: .left, count: 1) }
    private func button(_ name: String, _ role: ElementRole = .button) -> StepScene { StepScene(targetRole: role, targetName: name) }

    private func refuses(
        _ action: Action, _ scene: StepScene = StepScene(), after last: Action, _ lastScene: StepScene = StepScene(),
        changed: Bool = true, lastRound: Int = 0, typing: Bool = false, request: String = "faz isso"
    ) -> Bool {
        RepeatedStepGuard.refuses(
            action, scene: scene, focusTakesText: typing,
            after: .init(action: last, scene: lastScene, changedScreen: changed, round: lastRound), round: 1, request: request)
    }

    @Test func makingOpeningAndClosingOnce() {
        #expect(refuses(press("n"), after: press("n")))
        #expect(refuses(press("w"), after: press("w")))
        #expect(refuses(.openApplication(name: "Mapas"), after: .openApplication(name: "Mapas")))
        #expect(refuses(click("e9"), button("Nova Pasta"), after: click("e4"), button("Nova Pasta")))
        #expect(refuses(click("e9"), button("Junho", .tab), after: click("e4"), button("Junho", .tab)))
        #expect(!refuses(press("n"), after: press("n"), changed: false), "a lost shortcut may be tried again")
        #expect(!refuses(press("n"), after: press("t")))
        #expect(!refuses(press("n"), after: press("n"), lastRound: 1), "one answer repeats on purpose")
    }

    @Test(arguments: ["Enviar", "Send", "Publicar", "Comprar", "Buy now", "Apagar", "Delete"])
    func sendingPayingAndDeletingOnceWhateverTheScreenShows(_ name: String) {
        #expect(refuses(click("e9"), button(name), after: click("e4"), button(name), changed: false))
    }

    @Test func theDeleteKeyOutsideAText() {
        #expect(refuses(press("delete", []), after: press("delete", [])))
        #expect(!refuses(press("delete", []), after: press("delete", []), typing: true))
    }

    @Test func whatIsRepeatedByNatureGoesOn() {
        #expect(!refuses(click("e9"), button("Próxima"), after: click("e4"), button("Próxima")))
        #expect(!refuses(press("tab", []), after: press("tab", [])))
        #expect(!refuses(press("return", []), after: press("return", [])))
        #expect(!refuses(click("e9"), StepScene(), after: click("e9"), StepScene()), "no name, no proof it is the same")
    }

    @Test(arguments: ["cria duas notas", "abre outra aba", "apaga os rascunhos", "cria 3 pastas", "faz de novo", "delete the old drafts",
                      "open two tabs", "do it again", "mais uma", "apaga esse e-mail e o próximo", "apaga esse e depois o seguinte",
                      "fecha a primeira aba e a segunda", "delete this one and the next", "abre uma aba e depois abre uma aba",
                      "manda oi pra Ana e manda oi pro Caio", "responde a Ana e apaga os rascunhos", "cria mais uma nota", "manda oi pra Ana e pro Caio",
                      "apaga todos os e-mails", "apaga minhas notas antigas"])
    func askedForMoreThanOne(_ request: String) {
        #expect(!refuses(press("n"), after: press("n"), request: request))
    }

    @Test(arguments: ["cria uma nota", "delete the draft", "apaga o rascunho", "open a new tab", "manda a mensagem",
                      "abre uma aba com os preços do hotel", "open a tab with the hotel prices", "cria uma nota com as compras",
                      "abre uma aba e depois escreve oi", "cria uma nota e escreve os ingredientes", "abre o Mapas e o Safari",
                      "abre uma aba sobre o hotel mais barato", "cria um lembrete pra segunda", "create a note about my trips",
                      "cria uma nota e abre o Mapas"])
    func askedForOne(_ request: String) {
        #expect(refuses(press("n"), after: press("n"), request: request))
    }

    private final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var history: [JournalEntry] = []
        func set(_ history: [JournalEntry]) { lock.withLock { self.history = history } }
        var last: JournalEntry? { lock.withLock { history.last } }
    }

    /// Every step leaves another window in front.
    private static let anotherWindow: @Sendable (Int?) -> AccessibilitySnapshot = { index in
        var snapshot = LoopTestFixtures.snapshot()
        snapshot.windowTitle = "Aba \(index.map { $0 + 1 } ?? 0)"
        return snapshot
    }

    @Test("What was done is told to the next round by name and effect, for this turn only")
    func scenesReachTheRouter() async throws {
        let seen = Seen()
        let observer = FakeObserver(snapshot: Self.anotherWindow(nil), reobserveHandler: { _, index in
            ObservationUpdate(snapshot: Self.anotherWindow(index), elementsInvalidated: true, generation: UInt64(index + 2))
        })
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.action(ActionStep(id: UUID(), action: .typeText(text: "oi", into: nil), origin: .planner))])) },
            continueHandler: { _, context in
                seen.set(context.history)
                return makePlannedStream([.control(.done)])
            })
        let harness = LoopTestHarness(observer: observer, router: router, executor: FakeStepExecutor())
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("escreve oi"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })
        let entry = try #require(seen.last)
        #expect(entry.scene?.windowTitle == "Aba 0")
        #expect(await harness.journal.entries().allSatisfy { $0.scene == nil }, "the journal itself never holds it")
        await harness.coordinator.stop()
    }

    @Test("The second new item is refused, the model is told, and what is left still runs")
    func refusedInTheLoop() async {
        let model = TimedPlannerModel(rounds: [["press cmd+t"], ["press cmd+t", "type \"oi\""], ["type \"oi\"", "done"]], screen: Self.anotherWindow)
        let run = await model.run("abre uma aba nova e escreve oi")
        #expect(run.executedVerbs == ["press", "type"])
        #expect(run.typedTexts == ["oi"])
        #expect(run.shownErrors.isEmpty)
        #expect(model.plannerNotes.compactMap { $0 }.contains { $0.contains("press cmd+t did not run") })
    }

    @Test("A model that insists ends the turn; the step never runs twice")
    func insisting() async {
        let model = TimedPlannerModel(rounds: [["press cmd+t"], ["press cmd+t"], ["press cmd+t"], ["press cmd+t"]], screen: Self.anotherWindow)
        let run = await model.run("abre uma aba nova")
        #expect(run.executedVerbs == ["press"])
        #expect(model.account.calls == 3)
    }

    @Test("The person is told when a second refusal ends the request, and only then")
    func toldAtTheEnd() async {
        let again = { @Sendable in makePlannedStream([.action(ActionStep(id: UUID(), action: .press(try! KeyCombo(key: "t", modifiers: [.command])), origin: .planner))]) }
        for insists in [true, false] {
            let observer = FakeObserver(snapshot: Self.anotherWindow(nil), reobserveHandler: { _, index in
                ObservationUpdate(snapshot: Self.anotherWindow(index), elementsInvalidated: true, generation: UInt64(index + 2))
            })
            let router = FakeTurnRouter(routeHandler: { _, _ in .planner(stream: again()) }, continueHandler: { _, context in
                insists || context.plannerNote == nil ? again() : makePlannedStream([.control(.done)])
            })
            let harness = LoopTestHarness(observer: observer, router: router, executor: FakeStepExecutor())
            await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre uma aba nova"))
            #expect(await harness.executor.executedSteps.count == 1)
            #expect(await harness.overlay.states.contains { $0.1 == SpokenMessages.repeatedOnce() } == insists)
            await harness.coordinator.stop()
        }
    }
}
