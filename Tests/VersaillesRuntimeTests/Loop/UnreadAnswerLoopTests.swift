import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// An answer with nothing in it that can be read is asked for again, once, and the model is told why.
@Suite("An answer with nothing readable, in the loop")
struct UnreadAnswerLoopTests {
    private func turn(_ said: String, _ rounds: [[ScriptedTextModel.Step]]) async -> (harness: LoopTestHarness, model: ScriptedTextModel, errors: [String]) {
        let model = ScriptedTextModel(rounds: rounds)
        let engine = TurnRouterEngine(fastPath: FastPathEngine(), generator: model, plannerSpeculationEnabled: false)
        let harness = LoopTestHarness(router: FakeTurnRouter(
            routeHandler: { try await engine.route(transcript: $0, context: $1) },
            continueHandler: { try await engine.continuePlanner(transcript: $0, context: $1) }
        ))
        var transcript = LoopTestFixtures.transcript(said)
        transcript.origin = .shortcut
        await harness.coordinator.runTurn(transcript: transcript)
        #expect(await waitUntil { await harness.coordinator.state == .idle })
        let errors = await harness.overlay.states.filter { $0.0 == .error }.compactMap(\.1)
        await harness.coordinator.stop()
        return (harness, model, errors)
    }

    @Test("A copied marker: one more answer, told which line and why, and the search is done")
    func copiedMarkerIsAskedAgain() async {
        let model = TimedPlannerModel(rounds: [
            ["# changes", "open-url SEARCH_PAGE"], ["open-url https://www.google.com/search?q=novela+das+nove", "done"], ["press cmd+n", "done"],
        ])
        let run = await model.run("o que passa na novela hoje?")
        #expect(run.executedVerbs == ["open-url"])
        #expect(run.shownErrors.isEmpty)
        #expect(model.account.calls == 2, "its `done` ends the request")
        let note = model.plannerNotes.last ?? nil
        #expect(note?.contains("line 2 (open-url") == true)
        #expect(note?.contains("https://") == true)
        #expect(note?.contains("novela") == false, "not a word of the person")
        #expect(note.map { $0.count < 500 } == true)
    }

    @Test("Only words after an order: one more answer, and it is done", arguments: [
        ["# screen", "A nota da viagem já está aberta aqui na tela."], ["Claro!", "done"], ["Claro! Vou abrir a nota agora mesmo."],
    ])
    func wordsAfterAnOrderAreAskedAgain(_ first: [String]) async {
        let model = TimedPlannerModel(rounds: [first, ["click @e1", "done"]])
        let run = await model.run("abre a nota da viagem")
        #expect(run.executedVerbs == ["click"])
        #expect(run.shownErrors.isEmpty)
        #expect(model.account.calls == 2)
    }

    @Test("Once per request: the second time the person is told")
    func onlyOnce() async {
        let model = TimedPlannerModel(rounds: Array(repeating: ["open-url SEARCH_PAGE"], count: 3))
        let run = await model.run("quem ganhou o jogo de ontem?")
        #expect(run.executedVerbs.isEmpty)
        #expect(run.shownErrors == [SpokenMessages.plannerGaveNoAction()])
        #expect(model.account.calls == 2)
    }

    @Test("With no model for one more answer, the person is told too")
    func noModelForIt() async {
        let model = TimedPlannerModel(rounds: [["open-url SEARCH_PAGE"]])
        let run = await model.run("quem ganhou o jogo de ontem?")
        #expect(run.shownErrors == [SpokenMessages.plannerGaveNoAction()])
        #expect(model.account.calls == 1)
    }

    @Test("So many unreadable lines that the parser gives the answer up: asked again just the same")
    func manyLines() async {
        let lines = "tap the button\ntap the menu\ntap the list\ntap the note\ntap the door\nclick @e1\n"
        let (harness, model, errors) = await turn("abre a nota da viagem", [[.text(lines)], [.text("click @e1\ndone\n")]])
        #expect(await harness.executor.executedSteps.count == 1)
        #expect(errors.isEmpty)
        #expect(model.requestCount == 2)
    }

    @Test("Bare words that answer a question are shown and spoken as the answer, with the same care for secrets")
    func proseIsShown() async {
        let (harness, model, errors) = await turn("o que diz essa nota?", [[.text("# screen\nA senha do roteador é girafa42.")]])
        #expect(await harness.overlay.answers.map(\.text) == ["A senha do roteador é ••••"])
        #expect(errors.isEmpty)
        #expect(model.requestCount == 1)
        let long = String(repeating: "Era uma vez um jardim. ", count: 60)
        let (other, _, _) = await turn("me conta uma história", [[.text("# talk\n\(long)")]])
        #expect(await other.overlay.answers.last.map { $0.text.count <= AnswerText.maximumCharacters } == true)
    }

    // MARK: - Words said without the name

    /// What the model answers to `said`, heard with no name in the open window, and what is seen, said and done of it.
    private func inDoubt(
        _ said: String, _ rounds: [String], locale: String = "pt-BR", again: (@Sendable () throws -> AsyncThrowingStream<PlannedStep, Error>?)? = nil
    ) async -> (steps: [String], shown: [AgentState], answers: [String], model: ScriptedTextModel) {
        let model = ScriptedTextModel(rounds: rounds.map { [.text($0)] })
        var engine = TurnRouterEngine(fastPath: FastPathEngine(), generator: model, plannerSpeculationEnabled: false)
        engine.textModelWait = WritingRouter.patient
        let router = engine
        let harness = LoopTestHarness(router: FakeTurnRouter(
            routeHandler: { try await router.route(transcript: $0, context: $1) },
            continueHandler: {
                if let again { return try again() }
                return try await router.continuePlanner(transcript: $0, context: $1)
            }
        ))
        var transcript = LoopTestFixtures.transcript(said)
        (transcript.origin, transcript.locale, transcript.soundWhileSaid, transcript.goesOn) = (.openMicrophone, locale, false, .perhaps)
        await harness.coordinator.runTurn(transcript: transcript)
        #expect(await waitUntil { await harness.coordinator.state == .idle })
        let (steps, shown, answers) = await (harness.executor.executedSteps.compactMap { try? $0.action.line }, harness.overlay.states.map(\.0), harness.overlay.answers.map(\.text))
        await harness.coordinator.stop()
        return (steps, shown, answers, model)
    }

    @Test("with no name said, an answer that could not be read is asked for again too, once", arguments: [
        ("passa pra quatro e quinze", "Achei o compromisso.\nVou abrir a linha.\nDepois mudo a hora.\nPrimeiro o clique.\nAgora vai.\nclick @e1 x2\n", "pt-BR"),
        ("okay, push Ana back half an hour then", "drag @e1 @e1\n", "en-US"), ("joga isso pra baixo", "Claro!\ndone\n", "pt-BR"),
        ("tira a segunda", "tap the button\ntap the menu\ntap the list\ntap the note\ntap the door\nclick @e1\n", "pt-BR"),
    ])
    func wordsInDoubtAreAskedAgain(_ said: String, _ first: String, _ locale: String) async {
        let run = await inDoubt(said, [first, "click @e1\ndone\n"], locale: locale)
        #expect(run.steps == ["click @e1"], "\(said)")
        #expect(run.model.requestCount == 2 && !run.shown.contains(.error), "\(said) \(run.shown)")
    }

    @Test("a question with no name, answered in bare words, is answered after all")
    func aQuestionInDoubt() async {
        let run = await inDoubt("e na quinta cedo, o que eu tenho?", ["Na quinta cedo você tem a reunião das nove com a Bia.\n", "# screen\nanswer \"A reunião das nove com a Bia.\"\n"])
        #expect(run.answers.last == "A reunião das nove com a Bia." && run.steps.isEmpty)
        #expect(run.model.requestCount == 2 && !run.shown.contains(.error))
    }

    @Test("the second answer unreadable too, or not for it: silence, and never a third", arguments: [
        "drag @e1 @e1\n", "Acho que estão conversando entre eles.\n", "not-for-me\n", "done\n", "", "# talk\nanswer \"Que bom!\"\n",
        "tap the button\ntap the menu\ntap the list\ntap the note\ntap the door\nclick @e1\n",
    ])
    func silenceAfterTheSecond(_ second: String) async {
        let run = await inDoubt("passa pra quatro e quinze", ["drag @e1 @e1\n", second, "click @e1\ndone\n"])
        #expect(run.steps.isEmpty && run.answers.isEmpty && run.model.requestCount == 2, "\(run.steps) \(run.answers) \(run.model.requestCount)")
        #expect(!run.shown.contains(.error) && !run.shown.contains(.thinking) && !run.shown.contains(.interrupted), "\(run.shown)")
    }

    @Test("nobody to ask again, or a failure to ask: silence too", arguments: [true, false])
    func silenceWithNobodyToAsk(_ fails: Bool) async {
        let run = await inDoubt("passa pra quatro e quinze", ["drag @e1 @e1\n"], again: { if fails { throw VersaillesError.http(status: 503, bodyPreview: "overloaded") } else { nil } })
        #expect(run.steps.isEmpty && run.answers.isEmpty && run.model.requestCount == 1)
        #expect(!run.shown.contains(.error) && !run.shown.contains(.thinking), "\(run.shown)")
    }

    @Test("what is not for it is never asked again", arguments: [
        "not-for-me\n", "# talk\nnot-for-me\n", "Claro!\nnot-for-me\n", "done\n", "", "# talk\nanswer \"Que bom!\"\n", "Claro!\nanswer \"Que bom!\"\n", "cannot \"Não sei.\"\n",
    ])
    func silenceAfterTheFirst(_ first: String) async {
        let run = await inDoubt("o jogo foi bom demais", [first, "click @e1\ndone\n"])
        #expect(run.steps.isEmpty && run.answers.isEmpty && run.model.requestCount == 1, "\(run.steps) \(run.answers) \(run.model.requestCount)")
        #expect(!run.shown.contains(.error) && !run.shown.contains(.thinking), "\(run.shown)")
    }

    @Test("nothing shows while the second answer is written, and only what takes the words does")
    func nothingShowsMeanwhile() async {
        let quiet = await inDoubt("passa pra quatro e quinze", ["not-for-me\n"]), again = await inDoubt("passa pra quatro e quinze", ["drag @e1 @e1\n", "not-for-me\n"])
        #expect(again.shown == quiet.shown && again.model.requestCount == 2)
        let taken = await inDoubt("passa pra quatro e quinze", ["drag @e1 @e1\n", "click @e1\ndone\n"]), atOnce = await inDoubt("passa pra quatro e quinze", ["click @e1\ndone\n"])
        #expect(taken.shown == atOnce.shown, "\(taken.shown) \(atOnce.shown)")
    }

    // MARK: - A refusal still being written

    @Test("A refusal is not on screen while the rest of it may take it back")
    func refusalWaits() async {
        let (harness, model, errors) = await turn("marca dentista na agenda para sexta às dez", [
            [.text("answer \"Não encontrei a agenda"), .text(" na tela. "), .text("Posso abrir o app Calendário "), .text("se você quiser.\"\n")],
            [.text("open \"Calendar\"\n")], [.text("done\n")],
        ])
        #expect(await harness.overlay.answers.isEmpty)
        #expect(await harness.executor.executedSteps.first?.action == .openApplication(name: "Calendar"))
        #expect(errors.isEmpty)
        #expect(model.requestCount >= 2)
    }

    @Test("A refusal that stands is shown whole, and any other answer as it is written")
    func otherAnswersShowAtOnce() async {
        let (refused, _, _) = await turn("o que diz o rodapé dessa página?", [[.text("# screen\nanswer \"Não encontrei "), .text("rodapé nesta página. "), .text("Ela termina na lista.\"\n")]])
        #expect(await refused.overlay.answers.map(\.isComplete) == [true])
        let (told, _, _) = await turn("o que diz o título dessa página?", [[.text("# screen\nanswer \"O título é Jardins "), .text("de Versalhes. "), .text("Não há subtítulo.\"\n")]])
        #expect(await told.overlay.answers.first?.isComplete == false)
        #expect(await told.overlay.answers.last?.text == "O título é Jardins de Versalhes. Não há subtítulo.")
    }

    @Test("What may be the start of a refusal", arguments: [
        "Não", "Não enc", "Não encontrei", "Não encontrei o evento na tela.", "Não encontrei o evento na tela. Posso abrir", "Não foi poss", "Infelizmente a página",
        "Desculpe,", "O evento não", "O evento não aparece na lista", "I", "I can", "I can't find it", "I couldn", "I'm not able", "There", "There’s no",
        "Sorry, but the", "The event is not", "The event is not listed here", "Desculpe. Não", "Desculpe. Não encontrei o evento.", "I'm sorry. I could",
    ])
    func mayRefuse(_ text: String) { #expect(EndCheck.mayRefuse(text)) }

    @Test("What is none", arguments: [
        "A capital", "A capital da Austrália é Camberra.", "São três notas. Não encontrei outras.", "Não é preciso reiniciar o Mac", "Não, a reunião é na sexta",
        "O Nilo é o mais longo", "Desculpe! A reunião é na sexta", "I can help you with that", "There are three notes", "The meeting is on Friday", "The answer is no, it closes at six", "It isn't raining in the picture",
    ])
    func isNoRefusal(_ text: String) { #expect(!EndCheck.mayRefuse(text)) }
}
