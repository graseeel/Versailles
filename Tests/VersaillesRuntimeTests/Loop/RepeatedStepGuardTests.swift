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

    @Test("The English \"as\" is no plural", arguments: [("mark the first one as done", 1), ("save it as a draft", 1), ("apaga as notas", nil), ("apaga as 2 notas", 2)])
    func theEnglishAs(request: String, times: Int?) { #expect(RepeatedStepGuard.timesAsked(request) == times) }

    @Test func theDeleteKeyOutsideAText() {
        #expect(refuses(press("delete", []), after: press("delete", [])))
        #expect(!refuses(press("delete", []), after: press("delete", []), typing: true))
    }

    /// The next one of the list is under the focus by then.
    @Test("What deletes an item on Windows goes once too", arguments: ["forward-delete", "cmd+d", "ctrl+d", "cmd+delete", "cmd+option+delete"])
    func theKeysOfWindowsThatDelete(line: String) throws {
        let action = try #require(Action(line: "press \(line)"))
        func refuses(typing: Bool = false, on system: HostSystem) -> Bool {
            RepeatedStepGuard.refuses(
                action, scene: StepScene(), focusTakesText: typing, after: .init(action: action, scene: StepScene(), changedScreen: true, round: 0), round: 1,
                request: "apaga esse arquivo", on: system)
        }
        #expect(refuses(on: .windows))
        #expect(!refuses(typing: true, on: .windows))
        #expect(refuses(on: .mac) == line.hasSuffix("+delete"))
    }

    private func box(_ name: String, y: Double, _ role: ElementRole = .checkbox) -> StepScene {
        var scene = button(name, role)
        scene.targetFrame = Rect(x: 40, y: y, width: 16, height: 16)
        return scene
    }

    @Test("A box just pressed is told by its place: its name says its state", arguments: [ElementRole.checkbox, .radio])
    func aBoxOnce(_ role: ElementRole) {
        let marked = box("Marcar como concluído", y: 100, role), now = box("Marcar como pendente", y: 100, role)
        #expect(refuses(click("e9"), now, after: click("e4"), marked, request: "marca o primeiro como feito"))
        #expect(refuses(click("e9"), now, after: click("e4"), marked, request: "mark the first one as done"))
        #expect(!refuses(click("e9"), box("Marcar como concluído", y: 140, role), after: click("e4"), marked), "the box below")
        #expect(!refuses(click("e9"), now, after: click("e4"), marked, changed: false), "a lost click may be tried again")
        #expect(!refuses(click("e9"), now, after: click("e4"), marked, request: "marca os três primeiros"))
        #expect(!refuses(click("e9"), now, after: click("e4"), marked, request: "marca o arroz e o feijão"), "the list may have moved up")
        #expect(!refuses(click("e9"), button("Pagas", role), after: click("e4"), button("Pagas", role)), "no place, no proof")
    }

    private func type(_ text: String, _ id: String? = "e18") -> Action { .typeText(text: text, into: id.map { .element(ElementID(rawValue: $0)) }) }

    @Test func theSameTextInTheSameFieldOnce() {
        let field = box("Texto do post", y: 100, .textArea), request = "põe uma estrela no começo"
        #expect(refuses(type("⭐️ "), field, after: type("⭐️ ", "e20"), field, request: request))
        #expect(refuses(type("⭐️ ", nil), after: type("⭐️ ", nil), request: "put a star at the start"))
        #expect(!refuses(type("🌙 "), field, after: type("⭐️ "), field, request: request))
        #expect(!refuses(type("10"), box("", y: 160, .textField), after: type("10"), box("", y: 100, .textField), request: request), "another field")
        #expect(!refuses(type("⭐️ "), field, after: type("⭐️ "), field, changed: false, request: request))
        #expect(!refuses(type("⭐️ "), field, after: type("⭐️ "), field, request: "põe três estrelas no começo"))
        #expect(!refuses(type("⭐️ "), field, after: type("⭐️ "), field, request: "put two stars at the start"))
    }

    @Test("What was pasted is not pasted again", arguments: ["cola na nota", "copia o título e cola no Notas", "paste it in the note"])
    func pastedOnce(_ request: String) {
        #expect(refuses(press("v"), after: press("v"), request: request))
        #expect(!refuses(press("v"), after: press("v"), changed: false, request: request), "it went nowhere")
        #expect(!refuses(press("v"), after: click("e4"), request: request), "in another place")
        #expect(!refuses(press("v"), after: press("v"), request: "cola duas vezes") && !refuses(press("v"), after: press("v"), request: "paste it again"))
    }

    @Test func aTextOrABoxAgainInTheLoop() async {
        let typed = TimedPlannerModel(rounds: [["type \"⭐️ \" @e2"], ["type \"⭐️ \" @e2"], ["done"]], screen: Self.anotherWindow)
        let run = await typed.run("põe uma estrela no começo")
        #expect(run.typedTexts == ["⭐️ "])
        #expect(run.shownErrors.isEmpty)
        #expect(typed.plannerNotes.compactMap { $0 }.contains { $0.contains("did not run") && !$0.contains("⭐️") })
        let both = await TimedPlannerModel(rounds: [["type \"a\" @e2", "type \"a\" @e2"], ["done"]], screen: Self.anotherWindow).run("escreve duas vezes a")
        #expect(both.typedTexts == ["a", "a"])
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
                      "abre uma aba e depois escreve oi", "cria uma nota e escreve os ingredientes", "cria uma nota, por favor", "abre o Mapas e o Safari",
                      "abre uma aba sobre o hotel mais barato", "cria um lembrete pra segunda", "create a note about my trips",
                      "cria uma nota e abre o Mapas"])
    func askedForOne(_ request: String) {
        #expect(refuses(press("n"), after: press("n"), request: request))
    }

    @Test(arguments: [
        ("abre duas abas", 2), ("cria 3 pastas", 3), ("cria doze notas", 12), ("abre uma aba três vezes", 3), ("apaga os dois rascunhos", 2),
        ("open two tabs", 2), ("delete both drafts", 2), ("apaga ambos", 2), ("mais duas abas", 2),
        ("abre uma aba e depois abre uma aba", 2), ("open a tab, then open a tab", 2), ("abre uma aba, abre uma aba e abre uma aba", 3),
        ("Versailles, abre uma aba e depois abre uma aba", 2), ("manda oi pra Ana e manda oi pro Caio", 2),
        ("apaga essa nota e apaga a próxima", 2),
        ("apaga esse e-mail e o próximo", 2), ("apaga esse e depois o seguinte", 2), ("delete this email and the next one", 2),
        ("apaga a primeira e a segunda", 2), ("apaga a primeira, a segunda e a terceira", 3), ("apaga a primeira a segunda e a terceira", 3),
        ("apaga a mensagem, a próxima e a seguinte", 3), ("apaga isso, e isso também", 2), ("apaga isso e isso também", 2),
        ("apaga esse, esse e esse", 3), ("fecha a aba da Ana e a próxima", 2), ("fecha essa aba e a próxima e abre o Mapas", 2),
        ("cria uma nota", 1), ("abre uma aba com os preços do hotel", 1), ("cria uma nota com as compras e as contas", 1),
        ("cria uma nota com o título novo e esse texto", 1), ("cria uma nota, por favor", 1),
    ])
    func howManyWereAsked(request: String, times: Int) {
        #expect(RepeatedStepGuard.timesAsked(request) == times)
    }

    @Test("Several with no number, or a number the guard cannot be sure of, has no limit", arguments: [
        "apaga os rascunhos", "apaga todos os e-mails", "delete the old drafts", "cria mais uma nota", "abre outra aba", "faz de novo",
        "apaga esse e os próximos", "abre uma aba com 3 textos", "apaga os e-mails das 2 pastas", "cria 3 pastas e 2 notas",
        "apaga duas notas de cada pasta", "abre duas abas e depois abre uma aba", "manda oi pra Ana e pro Caio", "aperta isso muitas vezes",
        "apaga 2 notas e fecha as janelas",
    ])
    func severalHaveNoLimit(_ request: String) {
        #expect(RepeatedStepGuard.timesAsked(request) == nil)
    }

    private func done(_ names: [(String, Bool)]) -> [RepeatedStepGuard.Worked] {
        names.enumerated().map { index, name in
            var scene = button(name.0)
            scene.isInDialog = name.1
            return .init(action: click("e\(index)"), scene: scene, changedScreen: true, round: index)
        }
    }

    private func refusesDelete(inDialog: Bool = false, after steps: [(String, Bool)], _ request: String) -> Bool {
        var scene = button("Apagar")
        scene.isInDialog = inDialog
        let worked = done(steps)
        return RepeatedStepGuard.refuses(click("e99"), scene: scene, focusTakesText: false, after: worked.last,
                                         before: worked.dropLast(), round: 99, request: request)
    }

    @Test func asManyAsAskedAndNoMore() {
        let two = "apaga esse e-mail e o próximo"
        #expect(!refusesDelete(after: [("Apagar", false)], two))
        #expect(refusesDelete(after: [("Apagar", false), ("Apagar", false)], two))
        #expect(refusesDelete(after: [("Apagar", false), ("Item 2", false), ("Apagar", false), ("Item 3", false)], two),
                "choosing a third one in between does not hide the count")
        #expect(!refusesDelete(after: Array(repeating: ("Apagar", false), count: 6), "apaga os rascunhos"))
    }

    @Test("The answer to the dialog is part of the same deletion")
    func dialogsAreNotCounted() {
        #expect(!refusesDelete(inDialog: true, after: [("Apagar", false)], "apaga o rascunho"))
        #expect(refusesDelete(inDialog: true, after: [("Apagar", false), ("Apagar", true)], "apaga o rascunho"))
        #expect(refusesDelete(after: [("Apagar", false), ("Apagar", true)], "apaga o rascunho"))
        let two = "apaga esse e o próximo"
        let first = [("Apagar", false), ("Apagar", true)]
        #expect(!refusesDelete(after: first, two))
        #expect(!refusesDelete(inDialog: true, after: first + [("Apagar", false)], two))
        #expect(refusesDelete(after: first + first, two))
    }

    @Test(arguments: [("abre uma aba e depois abre uma aba", 2), ("open a tab, then open a tab", 2), ("abre três abas", 3), ("abre uma aba", 1)])
    func theLoopStopsAtTheCount(request: String, times: Int) async {
        let step = ["press cmd+t"]
        let model = TimedPlannerModel(rounds: Array(repeating: step, count: times + 1) + [["done"]], screen: Self.anotherWindow)
        let run = await model.run(request)
        #expect(run.executedVerbs.count == times)
        #expect(run.shownErrors.isEmpty)
    }

    @Test func aSingleAnswerWithMoreThanWasAskedIsCutToo() async {
        let model = TimedPlannerModel(rounds: [Array(repeating: "press cmd+t", count: 4), ["done"]], screen: Self.anotherWindow)
        let run = await model.run("abre duas abas")
        #expect(run.executedVerbs.count == 2)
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

    // MARK: A measure is no count, and one key over and over

    @Test("A number with its unit is not how many times", arguments: [
        ("pula 10 segundos", 1), ("pula dez segundos", 1), ("avança 2 minutos", 1), ("avança 1h30", 1), ("volta 2 horas e 30 minutos", 1), ("skip 10 seconds", 1),
        ("pula 10s", 1), ("espera 10 ou 15 segundos", 1), ("aumenta o brilho 10%", 1), ("aumenta 10 por cento", 1), ("gira 90 graus", 1), ("rotate 90 degrees", 1),
        ("paga 50 reais pra Ana", 1), ("paga R$ 1.250,50 pra Ana", 1), ("pay $20", 1), ("paga 20 dólares", 1),
        ("cria um lembrete pra daqui a 10 minutos", 1), ("pula 10 segundos três vezes", 3), ("cria 3 lembretes de 5 minutos", 3), ("abre duas abas", 2),
    ])
    func measures(request: String, times: Int) { #expect(RepeatedStepGuard.timesAsked(request) == times) }

    @Test("Lines and pages may be made or deleted one by one: no limit", arguments: ["apaga 3 linhas", "cria 3 páginas", "desce 5 páginas", "delete 2 lines"])
    func linesAndPages(_ request: String) { #expect(RepeatedStepGuard.timesAsked(request) == nil) }

    private static func same(_ key: String, _ rounds: Int) -> [[String]] { Array(repeating: ["press \(key)"], count: rounds) + [["done"]] }

    @Test("The same key alone in three rounds ends the request in silence", arguments: [("pula 10 segundos", "right"), ("avança o vídeo", "right"), ("desce mais", "page-down")])
    func theSameKeyOverAndOver(request: String, key: String) async {
        let model = TimedPlannerModel(rounds: Self.same(key, 7), screen: Self.anotherWindow)
        let run = await model.run(request)
        #expect(run.executedVerbs.count == 3)
        #expect(run.shownErrors.isEmpty)
    }

    @Test("As many as the words say", arguments: [("aperta a seta 5 vezes", "right", 5), ("desce 5 páginas", "page-down", 5), ("pula 2 páginas", "page-down", 3)])
    func asManyAsSaid(request: String, key: String, times: Int) async {
        let run = await TimedPlannerModel(rounds: Self.same(key, times), screen: Self.anotherWindow).run(request)
        #expect(run.executedVerbs.count == times)
    }

    @Test("Another key, another step in the answer, or a shortcut, is not the same key alone", arguments: [
        [["press right"], ["press right"], ["press left"], ["press right"], ["press right"]],
        [["press right"], ["press right", "press tab"], ["press right"], ["press right"]],
        [["press ctrl+tab"], ["press ctrl+tab"], ["press ctrl+tab"], ["press ctrl+tab"]],
    ])
    func otherWorkGoesOn(rounds: [[String]]) async {
        let run = await TimedPlannerModel(rounds: rounds + [["done"]], screen: Self.anotherWindow).run("arruma isso")
        #expect(run.executedVerbs.count == rounds.flatMap { $0 }.count)
    }
}
