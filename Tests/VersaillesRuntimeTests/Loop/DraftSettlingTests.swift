import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// A draft was planned on an earlier screen and on words the recognizer had not settled: what of it still counts at
/// the final (21/12/2026).
@Suite("What is left of a planner draft at the final", .timeLimit(.minutes(1)))
struct DraftSettlingTests {
    private let review = DraftReviewTests()
    private static let ask = "manda uma mensagem pra ana falando "

    private func field(_ id: String = "e1", _ label: String = "Mensagem", y: Double = 0) -> ScreenElement {
        review.element(id, .textArea, "AXTextArea", label: label, at: Rect(x: 0, y: y, width: 300, height: 40))
    }

    private func button(_ id: String, _ label: String, y: Double) -> ScreenElement {
        review.element(id, .button, "AXButton", label: label, at: Rect(x: 0, y: y, width: 80, height: 30), actions: ["AXPress"])
    }

    private func text(_ id: String, _ words: String, y: Double, parent: String? = nil) -> ScreenElement {
        review.element(id, .staticText, "AXStaticText", value: words, at: Rect(x: 0, y: y, width: 300, height: 20), parent: parent)
    }

    private func sheet() -> ScreenElement {
        review.element("e7", .group, "AXSheet", label: "Novo evento", at: Rect(x: 80, y: 150, width: 400, height: 200))
    }

    private func typed(_ session: DraftReviewTests.Session) async -> [String] {
        await session.executor.executedSteps.compactMap { if case let .typeText(text, _) = $0.action { text } else { nil } }
    }

    // MARK: Words

    @Test(arguments: [
        ("não, arquiva a nota", "Não arquiva a nota.", false), ("não arquiva a nota", "Não arquiva a nota.", true),
        ("não, arquiva a nota", "Não, arquiva a nota.", true), ("não , arquiva a nota", "Não, arquiva a nota", true),
        ("don't archive it", "Don't, archive it.", false), ("apaga tudo menos a primeira", "Apaga tudo, menos a primeira.", false),
        ("abre a nota e arquiva", "Abre a nota, e arquiva.", false), ("abre a nota", "Abre a nota?", false),
        ("abre a nota", "abre a nota nova", false), ("abre a nota,", "Abre a nota.", true),
        ("versailles arquiva a nota", "Versailles, arquiva a nota.", true), ("ei versailles arquiva a nota", "Ei, Versailles! Arquiva a nota.", true),
        ("arquiva a nota da versailles hoje", "Arquiva a nota da Versailles, hoje.", false),
        ("rola para baixo até o fim", "Rola para baixo. Até o fim.", true),
        ("Rola para baixo até o fim.", "Rola para baixo. Até o fim.", true),
        ("abre o mail fecha o safari", "Abre o Mail. Fecha o Safari!", true),
        ("manda oi pra ana e pro bruno", "Manda oi pra Ana, e pro Bruno.", false),
        ("rola até o fim", "Rola até o fim?", false), ("rola até o fim? sim", "rola até o fim sim", false),
        ("rola para baixo para", "Rola para baixo. Para.", false), ("scroll down no stop there", "Scroll down, no, stop there.", false),
        ("manda oi pra ana não", "Manda oi pra Ana, não.", false), ("manda oi pra ana não", "Manda oi pra Ana não.", true),
        ("seleciona ana, maria, joão", "Seleciona Ana Maria, João.", false),
        ("seleciona ana maria e joão", "Seleciona Ana, Maria e João.", false),
        // A comma that comes or goes inside the request; at the end, or right after the name, it changes nothing.
        ("manda oi pra ana maria", "Manda oi pra Ana, Maria.", false), ("salva antes, fecha a janela", "Salva antes fecha a janela.", false),
        ("abre a nota da ana", "Abre a nota da Ana,", true), ("versailles, abre a nota", "Versailles abre a nota.", true),
        ("arquiva a da ana e a do bruno fica", "Arquiva a da Ana. E a do Bruno fica.", false),
    ])
    func aMarkCountsOnlyWhereItTurnsTheRequest(partial: String, final: String, same: Bool) {
        #expect(SpokenWords.same(partial, final) == same)
    }

    @Test(arguments: [
        // Written alike, the sentence's own capital and point aside.
        ("bom dia", "bom dia", "Manda uma mensagem pra ana falando bom dia.", DictatedText.asDrafted),
        // Something else changed, not the text.
        ("bom dia", "bom dia", "Manda uma mensagem pra Ana falando: bom dia.", .asDrafted),
        ("bom dia ana", "bom dia ana", "Manda uma mensagem pra Ana falando bom dia, Ana.", .asFinal("bom dia, Ana")),
        ("Bom dia, Ana", "bom dia ana", "Manda uma mensagem pra Ana falando bom dia, Ana.", .asDrafted),
        ("Bom dia ana!", "bom dia ana", "Manda uma mensagem pra Ana falando bom dia, Ana.", .unsettled),
        ("bom dia até amanhã", "bom dia até amanhã", "Manda uma mensagem pra Ana falando: Bom dia! Até amanhã.", .unsettled),
        ("bom dia", "bom dia", "Manda uma mensagem pra Ana falando \"Bom dia\".", .unsettled),
        // The model's own words, with a name the person said, written another way in the end.
        ("Oi ana, tudo certo", "bom dia", "Manda uma mensagem pra Ana falando bom dia.", .unsettled),
        ("Olá, tudo certo", "bom dia", "Manda uma mensagem pra Ana falando bom dia.", .asDrafted),
    ])
    func theTextOfADraftIsSettledAgainstTheFinal(written: String, said: String, final: String, expected: DictatedText) {
        #expect(DictatedText.settle(written, partial: Self.ask + said, final: final) == expected)
    }

    @Test func aTextWhoseCapitalsChangedIsWrittenAsTheFinalWithoutANewCall() async {
        let session = review.makeSession([.text("type \"bom dia, ana\" @e1\ndone\n")])
        await session.observer.setObservation(review.screen([field()], focus: "e1", generation: 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: review.spoken(Self.ask + "bom dia, ana"))
        #expect(await waitUntil { session.generator.starts == 1 })
        await session.coordinator.runTurn(
            transcript: review.spoken("Manda uma mensagem pra Ana falando bom dia, Ana.", final: true))
        #expect(await typed(session) == ["bom dia, Ana"])
        #expect(session.generator.starts == 1)
    }

    // MARK: Answers about an earlier screen

    @Test(arguments: ["cannot \"não há\"\n", "ask \"qual deles?\"\n", "done\n"])
    func anAnswerAboutAnEarlierScreenIsAskedAgain(answer: String) async {
        let session = review.makeSession([.text(answer), .text("click @e2\ndone\n")])
        await review.run(session, on: review.screen([field()], generation: 1),
                         then: review.screen([field(), button("e2", "Organizar", y: 100)], generation: 2))
        #expect(session.generator.starts == 2)
        #expect(await session.verbs == ["click"])
        #expect(session.log.events.contains(.cut("answer")))
    }

    /// The same screen read again: the answer is about it, and stands.
    @Test func anAnswerAboutTheScreenInFrontStands() async {
        let session = review.makeSession([.text("cannot \"não há\"\n"), .text("click @e1\ndone\n")])
        await review.run(session, on: review.screen([field()], generation: 1), then: review.screen([field()], generation: 2))
        #expect(session.generator.starts == 1)
        #expect(await session.verbs.isEmpty)
    }

    // MARK: Dialogs and focus

    /// The sheet the draft's own click opened is what the next step was planned for.
    @Test func whatTheDraftOpenedItselfDoesNotCutIt() async {
        let new = button("e2", "Novo", y: 100)
        let opened = review.screen([field(), new, sheet()], focus: "e1", generation: 3)
        let session = review.makeSession([.text("click @e2\ntype \"reunião\"\ndone\n")], reobserve: { _, _ in opened })
        await review.run(session, on: review.screen([field(), new], generation: 1),
                         then: review.screen([field(), new], generation: 2))
        #expect(await session.verbs == ["click", "type"])
        #expect(session.generator.starts == 1)
    }

    @Test func aDialogThatOpensAfterAScrollCutsTheRest() async {
        let save = button("e2", "Salvar", y: 100)
        let covered = review.screen([field(), save, sheet()], generation: 3)
        let session = review.makeSession([.text("scroll @e1 0,-100\nclick @e2\ndone\n"), .text("done\n")],
                                         reobserve: { _, _ in covered })
        await review.run(session, on: review.screen([field(), save], generation: 1),
                         then: review.screen([field(), save], generation: 2))
        #expect(await session.verbs == ["scroll"])
        #expect(session.generator.starts == 2)
    }

    @Test func onlyAStepMeantToMoveTheFocusFreesTheOnesAfterIt() throws {
        let e1 = ActionTarget.element(ElementID(rawValue: "e1"))
        let moves: [Action] = [
            .click(target: e1, button: .left, count: 1), .typeText(text: "a", into: e1), .openApplication(name: "Notas"),
            .press(try KeyCombo(key: "tab")), .press(try KeyCombo(key: "n", modifiers: [.command])),
        ]
        let stays: [Action] = [
            .scroll(target: e1, dx: 0, dy: -100), .wait(milliseconds: 100), .moveMouse(to: Point(x: 1, y: 1)),
            .typeText(text: "a", into: nil), .press(try KeyCombo(key: "down")),
            .press(try KeyCombo(key: "c", modifiers: [.command])),
        ]
        #expect(moves.allSatisfy(PlannerRoundPolicy.movesFocus))
        #expect(!stays.contains(where: PlannerRoundPolicy.movesFocus))
    }

    // MARK: Lists and clocks

    @Test func aListOrAClockThatChangedIsStillTheSamePage() {
        func page(_ order: String, _ clock: String, _ message: String) -> AccessibilitySnapshot {
            review.screen([
                text("e1", order, y: 0), text("e2", clock, y: 30),
                review.element("e3", .list, "AXList", at: Rect(x: 0, y: 60, width: 300, height: 300)),
                text("e4", message, y: 60, parent: "e3"),
            ], generation: 1).snapshot
        }
        let planned = page("Pedido 1001", "17:55", "Oi")
        #expect(DraftScreen.isStillInFront(planned, now: page("Pedido 1001", "17:56", "Tudo bem?")))
        #expect(!DraftScreen.isStillInFront(planned, now: page("Pedido 1002", "17:55", "Oi")))
    }

    // MARK: Which page

    /// How the page says which order it is. Same title, same single button in the same place.
    enum Naming: String, CaseIterable, Sendable { case textWithNumber, numberAlone, inATable, centeredHeading, link, groupLabel, hidden }

    private func order(_ naming: Naming, _ number: String, _ client: String, _ generation: UInt64) -> ObservationUpdate {
        func text(_ id: String, _ words: String, x: Double = 0, width: Double = 300, raw: String = "AXStaticText", parent: String? = nil) -> ScreenElement {
            review.element(id, .staticText, raw, value: words, at: Rect(x: x, y: 60, width: width, height: 30), parent: parent, depth: parent == nil ? 1 : 2)
        }
        let row = Rect(x: 0, y: 60, width: 300, height: 30)
        let name: [ScreenElement] = switch naming {
        case .textWithNumber: [text("n", "Pedido \(number)")]
        case .numberAlone: [text("l", "Pedido nº", width: 100), text("n", number, x: 110, width: 100)]
        case .inATable: [review.element("r", .row, "AXRow", at: row), text("n", "Cliente: \(client)", parent: "r")]
        case .centeredHeading: [text("n", "Pedido de \(client)", x: 300 - Double(client.count) * 5, width: 100 + Double(client.count) * 10, raw: "AXHeading")]
        case .link: [review.element("n", .link, "AXLink", label: "Pedido \(number)", at: row)]
        case .groupLabel: [review.element("n", .group, "AXGroup", label: "Pedido \(number)", at: row)]
        case .hidden: [text("n", "Pedido de <redacted:email>"), text("t", "Total \(number)")]
        }
        return review.screen(name + [button("b", "Marcar como entregue", y: 300)], title: "Pedidos", generation: generation)
    }

    @Test(arguments: Naming.allCases)
    func theButtonOfAnotherPageIsNotClicked(naming: Naming) async {
        let session = review.makeSession([.text("click @b\ndone\n"), .text("done\n")], realGate: true)
        await review.run(session, on: order(naming, "1001", "Ana", 1), then: order(naming, "1002", "Bernardo", 2))
        #expect(await session.verbs.isEmpty, "\(naming): acted on order 1002; the plan was for 1001")
    }

    /// Nothing on the page says which order it is, the address does. A page without one is taken for the same.
    @Test(arguments: [(UInt64(1), UInt64(2), false), (1, 1, true), (1, nil, true)] as [(UInt64, UInt64?, Bool)])
    func theAddressTellsPagesThatReadAlike(before: UInt64, after: UInt64?, same: Bool) async {
        var planned = review.screen([button("b", "Entregar", y: 300)], title: "Pedidos", generation: 1)
        var now = review.screen([button("b", "Entregar", y: 300)], title: "Pedidos", generation: 2)
        planned.snapshot.pageFingerprint = before
        now.snapshot.pageFingerprint = after
        let session = review.makeSession([.text("click @b\ndone\n"), .text("done\n")])
        await review.run(session, on: planned, then: now)
        #expect(await session.verbs == (same ? ["click"] : []))
        #expect(session.generator.starts == (same ? 1 : 2))
    }

    /// A text the reader hid is not trusted, unless the address says it is the same page.
    @Test(arguments: [true, false])
    func aHiddenTextNeedsTheAddress(addressKnown: Bool) async {
        func page(_ clock: String, _ generation: UInt64) -> ObservationUpdate {
            var update = review.screen([text("e", "Conta <redacted:email>", y: 0), text("c", clock, y: 30), button("b", "Entregar", y: 300)],
                                       title: "Pedidos", generation: generation)
            update.snapshot.pageFingerprint = addressKnown ? 7 : nil
            return update
        }
        let session = review.makeSession([.text("click @b\ndone\n"), .text("done\n")])
        await review.run(session, on: page("17:55", 1), then: page("17:56", 2))
        #expect(await session.verbs == (addressKnown ? ["click"] : []))
    }

    @Test(arguments: ["Termina em 12 s|Termina em 11 s", "Salvo há 1 min|Salvo há 2 min", "0:42|0:43", "Enviando 40%|Enviando 55%"])
    func aTextThatCountsOnTheSamePageKeepsTheDraft(texts: String) async {
        let parts = texts.split(separator: "|").map(String.init)
        func page(_ words: String, _ generation: UInt64) -> ObservationUpdate {
            review.screen([text("n", words, y: 60), button("b", "Organizar", y: 300)], generation: generation)
        }
        let session = review.makeSession([.text("click @b\ndone\n")])
        await review.run(session, on: page(parts[0], 1), then: page(parts[1], 2))
        #expect(session.generator.starts == 1)
        #expect(await session.verbs == ["click"])
    }

    @Test(arguments: [("Pedido 1001", "Pedido 1001"), ("Mesa 12", "Mesa 12"), ("Sala 3 da ala", "Sala 3 da ala"), ("às 9:30", "às #"),
                      ("faltam 3 dias", "faltam #"), ("Lote 4 minas", "Lote 4 minas")])
    func onlyWhatCountsByItselfIsLeftOut(text: String, compared: String) {
        #expect(DraftScreen.withoutClocks(text) == compared)
    }

    /// A menu opened while the person spoke, and no focus is known: Return picks from the menu.
    @Test(arguments: [false, true])
    func returnDoesNotGoToAMenuThatOpened(realGate: Bool) async {
        let menu = [review.element("m", .menu, "AXMenu", at: Rect(x: 0, y: 0, width: 200, height: 100)),
                    review.element("i", .menuItem, "AXMenuItem", label: "Apagar tudo", at: Rect(x: 0, y: 0, width: 200, height: 30), parent: "m", depth: 2)]
        let organize = button("b", "Organizar", y: 300)
        let session = review.makeSession([.text("press return\ndone\n"), .text("done\n")], realGate: realGate)
        await review.run(session, on: review.screen([organize], generation: 1), then: review.screen([organize] + menu, generation: 2))
        #expect(await session.verbs.isEmpty)
    }

    // MARK: What is said at the end

    static let endings = ["não faz isso", "espera", "não, a outra", "não", "cancela", "deixa pra lá", "a do bruno", "peraí", "mentira"]

    @Test(arguments: endings, [", ", " ", ". "])
    func whatIsSaidAtTheEndNeverLeavesTheEarlierDraftActing(ending: String, joint: String) async {
        let session = review.makeSession([.text("click @b\ndone\n"), .text("done\n")])
        await session.observer.setObservation(review.screen([button("b", "Arquivar", y: 300)], generation: 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: review.spoken("arquiva a nota da ana"))
        #expect(await waitUntil { session.generator.starts == 1 })
        await session.coordinator.runTurn(transcript: review.spoken("Arquiva a nota da Ana\(joint)\(ending).", final: true))
        #expect(await session.verbs.isEmpty)
    }

    // MARK: Calls to the model

    /// One partial per second, each with the words said so far, as the recognizer sends them.
    private func say(_ words: [String], pauseAtTheEnd: Bool, to session: DraftReviewTests.Session) async {
        for (index, text) in words.enumerated() {
            var partial = review.spoken(text)
            partial.endsSegment = pauseAtTheEnd && index == words.count - 1
            await session.coordinator.speculate(partial: partial)
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test(arguments: [false, true])
    func aLongRequestPaysForItsDraftOnlyAtThePause(pause: Bool) async {
        let session = review.makeSession([.text("click @b\ndone\n")])
        await session.observer.setObservation(review.screen([button("b", "Arquivar", y: 300)], generation: 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await say(["arquiva a", "arquiva a fatura de dezembro", "arquiva a fatura de dezembro que chegou",
                   "arquiva a fatura de dezembro que chegou hoje"], pauseAtTheEnd: pause, to: session)
        if pause { #expect(await waitUntil { session.generator.starts == 1 }) }
        await session.coordinator.runTurn(transcript: review.spoken("Arquiva a fatura de dezembro que chegou hoje.", final: true))
        #expect(session.generator.starts == 1, "one call either way")
        #expect(session.log.events.contains { if case .reused = $0 { true } else { false } } == pause)
        #expect(session.log.events.contains(.skipped(.noPause)) == !pause)
        #expect(await session.verbs == ["click"])
    }

    /// Both drafts of the speech, the last one taken and cut, then the round that plans again.
    @Test func callsBeforeTheFirstStepInTheWorstCase() async {
        let session = review.makeSession([.never, .text("cannot \"não achei\"\n"), .text("click @b\ndone\n")])
        await session.observer.setObservation(review.screen([text("n", "Agenda", y: 0)], generation: 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        for (index, words) in ["organiza os compromissos", "organiza os compromissos de amanhã"].enumerated() {
            await session.coordinator.speculate(partial: review.spoken(words))
            #expect(await waitUntil { session.generator.starts == index + 1 })
        }
        await session.observer.setObservation(review.screen([text("n", "Agenda", y: 0), button("b", "Organizar", y: 300)], generation: 2))
        await session.coordinator.runTurn(transcript: review.spoken("Organiza os compromissos de amanhã.", final: true))
        #expect(session.generator.starts == 3)
        #expect(await session.verbs == ["click"])
    }

    /// Clauses said and run while the key is held are one speech. The next opening is another.
    @Test func theLimitIsPerSpeechNotPerClause() async {
        @Sendable func drafts(_ session: DraftReviewTests.Session) -> Int {
            session.log.events.filter { if case .started = $0 { true } else { false } }.count
        }
        let session = review.makeSession([.text("done\n")])
        await session.observer.setObservation(review.screen([button("b", "Organizar", y: 300)], generation: 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        var said = 0
        for clause in ["organiza os compromissos", "resume as mensagens", "separa os convites"] {
            for words in [" de hoje", " de hoje cedo"] {
                await session.coordinator.speculate(partial: review.spoken(clause + words))
                // A draft starts on a task of its own: it must be out before the next words take it back. Past the
                // speech's two, none starts and there is nothing to wait for.
                said += 1
                let out = min(said, 2)
                #expect(await waitUntil { drafts(session) == out })
            }
            await session.coordinator.runTurn(transcript: review.spoken(clause + " agora", final: true))
        }
        #expect(drafts(session) == 2)
        await session.coordinator.cancelPanelSpeech()
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: review.spoken("organiza os convites"))
        #expect(await waitUntil { drafts(session) == 3 })
        await session.coordinator.stop()
    }

    /// The pause came before the screen, and the same words again, unmarked, before it too.
    @Test func aPauseBeforeTheScreenIsNotForgotten() async {
        let session = review.makeSession([.never])
        await session.observer.setObservation(review.screen([button("b", "Organizar", y: 300)], generation: 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: review.spoken())
        var again = review.spoken()
        again.endsSegment = false
        await session.coordinator.speculate(partial: again)
        #expect(await waitUntil { session.generator.starts == 1 })
        await session.coordinator.stop()
    }

    // MARK: Opening again

    /// Words said before the new opening read its screen wait for it: the one of the last opening is not used.
    @Test func wordsBeforeTheNewScreenAreNotPlannedOnTheOldOne() async {
        let session = review.makeSession([.never])
        await review.runOpening(session, button("e1", "TelaAntiga", y: 0), generation: 1)
        #expect(await waitUntil { session.generator.starts == 1 })
        await session.coordinator.cancelPanelSpeech()
        await review.runOpening(session, button("e1", "TelaNova", y: 0), generation: 2)
        #expect(await waitUntil { session.generator.starts == 2 })
        #expect(session.generator.prompts.last?.contains("TelaNova") == true)
        #expect(session.generator.prompts.last?.contains("TelaAntiga") == false)
        await session.coordinator.stop()
    }

    // MARK: The pause

    @Test func thePauseReachesTheRouterFromTheHeldPanel() async {
        let router = FakeTurnRouter { _, _ in .ignore }
        let harness = LoopTestHarness(router: router)
        await harness.coordinator.beginPanelSpeech(handsOverPartials: true)
        await harness.coordinator.speculate(partial: review.spoken())
        #expect(await waitUntil { await router.speculatedTranscripts.contains { $0.endsSegment } })
    }

    @Test func aTranscriptWithoutTheMarkIsNotAPause() throws {
        // The microphone's origin is the default one, which is not written.
        var marked = review.spoken()
        marked.origin = .openMicrophone
        let data = try JSONEncoder().encode(marked)
        #expect(try JSONDecoder().decode(Transcript.self, from: data).endsSegment)
        var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        fields["endsSegment"] = nil
        let old = try JSONSerialization.data(withJSONObject: fields)
        #expect(try !JSONDecoder().decode(Transcript.self, from: old).endsSegment)
    }
}

extension DraftReviewTests {
    /// Opens the pill on a screen with one element and says the request right away.
    func runOpening(_ session: Session, _ element: ScreenElement, generation: UInt64) async {
        await session.observer.setObservation(screen([element], generation: generation))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: spoken())
    }
}
