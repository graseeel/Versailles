import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// "Volta como estava", after a change of a text: what was there is there again, one change at a time, and no model is asked.
@Suite("A text as it was, put back")
struct TextAsItWasTests {
    private static let note = "Oi Bia, passa lá em casa sábado pra gente combinar a festa do Léo. Leva o caderno.\nBeijo, Rui"
    private static let formal = "Prezada Bia, solicito sua presença em minha residência no sábado para tratarmos da festa do Léo. Traga o caderno.\nAtenciosamente, Rui"
    private static let english = "Dear Bia, please come to my house on Saturday so that we can arrange Léo's party. Bring the notebook.\nSincerely, Rui"

    /// A note of the person's own, made formal and then put in English.
    private static func changedTwice(_ text: String = note) async -> (editor: EditorOnScreen, desk: Desk) {
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, texts: [formal, english])
        await desk.say("Deixa mais formal.")
        #expect(editor.text == formal)
        await desk.say("Agora em inglês.")
        #expect(editor.text == english)
        return (editor, desk)
    }

    @Test(arguments: [("Volta como estava.", "pt-BR"), ("Desfaz isso.", "pt-BR"), ("volta o de antes", "pt-BR"), ("Não gostei, volta como tava.", "pt-BR"),
                      ("Put it back.", "en-US"), ("undo that", "en-US")])
    func oneChangeAtATime(_ said: String, _ locale: String) async {
        let (editor, desk) = await Self.changedTwice(), asked = desk.model.requests.count
        await desk.say(said, locale: locale)
        #expect(editor.text == Self.formal, "\(desk.notices)")
        await desk.say(said, locale: locale)
        #expect(editor.text == Self.note)
        #expect(desk.model.requests.count == asked && desk.asked.isEmpty, "no model, and no question")
    }

    @Test(arguments: [("Volta o primeiro.", "pt-BR"), ("volta pro original", "pt-BR"), ("Desfaz tudo.", "pt-BR"), ("go back to the first one", "en-US")])
    func allTheWay(_ said: String, _ locale: String) async {
        let (editor, desk) = await Self.changedTwice(), asked = desk.model.requests.count
        await desk.say(said, locale: locale)
        #expect(editor.text == Self.note && desk.model.requests.count == asked && desk.asked.isEmpty)
    }

    /// The next change is of what is there again.
    @Test func whatComesNextIsOfTheTextThatIsBack() async throws {
        let editor = EditorOnScreen(Self.note, corrections: .none), desk = Desk(editor, texts: [Self.formal, "Oi Bia, passa aqui sábado? Leva o caderno.\nBeijo, Rui"])
        await desk.say("Deixa mais formal.")
        await desk.say("Volta como estava.")
        await desk.say("Mais curto.")
        #expect(editor.text == "Oi Bia, passa aqui sábado? Leva o caderno.\nBeijo, Rui")
        let told = try #require(desk.told(1))
        #expect(told.contains("passa lá em casa") && !told.contains("Prezada"))
        await desk.say("Desfaz isso.")
        #expect(editor.text == Self.note)
    }

    /// A text of the assistant's, changed, and one more line in a list of theirs.
    @Test func whatTheAssistantWroteAndWhatItAdded() async {
        let poem = "A chuva cai\nno telhado velho\ne a casa canta.", short = "Chove,\ne a casa canta."
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, texts: [poem, short])
        await desk.say("Escreve um poema curto sobre a chuva.")
        await desk.say("Mais curto.")
        #expect(editor.text.trimmingCharacters(in: .newlines) == short)
        await desk.say("Volta como estava.")
        #expect(editor.text.trimmingCharacters(in: .newlines) == poem)

        // By the planner in a text, and with no model in a list.
        for (was, now, plans) in [("Fui à feira e esqueci a lista.", "Fui à feira e esqueci a lista. macarrão", ["press cmd+end\ntype \"macarrão\" focused\ndone"]),
                                  ("Compras: arroz, feijão e leite.", "Compras: arroz, feijão, leite e macarrão.", [])] {
            let other = EditorOnScreen(was, corrections: .none), added = Desk(other, plans: plans)
            await added.say("bota macarrão no final")
            #expect(other.text == now)
            await added.say("volta como estava")
            #expect(other.text == was && added.model.requests.count == plans.count)
        }
    }

    /// The first version of a poem is a poem, and not the note as it was with none.
    @Test func theFirstOfATextWrittenBelowTheirs() async {
        let poem = "A chuva cai\nno telhado velho\ne a casa canta.", short = "Chove,\ne a casa canta.", other = "Chove e a casa dança."
        let editor = EditorOnScreen("Ideias da semana", corrections: .none), desk = Desk(editor, texts: [poem, short, other])
        await desk.say("Escreve um poema sobre a chuva.")
        let first = editor.text
        #expect(first.hasPrefix("Ideias da semana") && first.contains(poem))
        await desk.say("Mais curto.")
        await desk.say("Mais alegre.")
        #expect(editor.text.contains(other) && !editor.text.contains(poem))
        await desk.say("Volta o primeiro.")
        #expect(editor.text.trimmingCharacters(in: .newlines) == first.trimmingCharacters(in: .newlines))
        await desk.say("Desfaz isso.")
        #expect(editor.text.trimmingCharacters(in: .newlines) == "Ideias da semana", "said once more, it is of the poem itself")
    }

    /// A value set by the system has no Command-Z, and goes back too.
    @Test func whatWasSetAtOnce() async {
        let list = "arroz, feijão, leite, café"
        let editor = EditorOnScreen(list, corrections: .none), desk = Desk(editor, plans: ["set-value @e1 \"café, leite, feijão, arroz\"\ndone"])
        await desk.say("bota essa lista ao contrário")
        #expect(editor.text == "café, leite, feijão, arroz", "\(desk.notices) \(desk.steps)")
        await desk.say("volta como estava")
        #expect(editor.text == list && desk.asked.isEmpty)
    }

    /// In the box of a chat no line break goes out as a Return.
    @Test func inAChatNothingIsSent() async {
        let editor = EditorOnScreen(Self.note, height: 60, corrections: .none, returnSends: true), desk = Desk(editor, texts: ["Olá, Bia."])
        await desk.say("Mais curto.")
        await desk.say("Volta como estava.")
        #expect(editor.messages.isEmpty)
    }

    /// All of it was taken away as they asked, and is there again, with nobody asked. In a chat its lines go back as lines, and send nothing.
    @Test func whatWasErasedComesBack() async {
        for (text, isAChat) in [(Self.note, false), ("Oi Bia, chego às dez.", true), (Self.note, true)] {
            let editor = EditorOnScreen(text, height: isAChat ? 60 : 600, corrections: .none, returnSends: isAChat)
            let desk = Desk(editor, plans: ["press cmd+a\npress delete\ndone"])
            await desk.say("apaga tudo", approves: true)
            #expect(editor.text.isEmpty, "\(desk.steps)")
            await desk.say("volta como estava")
            #expect(editor.text == text && editor.messages.isEmpty, "\(editor.text) \(desk.notices)")
            #expect(desk.asked.isEmpty && desk.model.requests.count <= 1)
        }
    }

    /// A message that was sent is no text that changed: its words do not come back to the box.
    @Test func whatWasSentIsNotTypedAgain() async {
        let editor = EditorOnScreen("Oi Bia, chego às dez.", height: 60, corrections: .none, returnSends: true)
        let desk = Desk(editor, plans: ["press return\ndone", "cannot \"Não sei\""])
        await desk.say("manda", approves: true)
        #expect(editor.messages == ["Oi Bia, chego às dez."] && editor.text.isEmpty, "\(desk.steps)")
        await desk.say("volta como estava", approves: true)
        #expect(editor.text.isEmpty && editor.messages.count == 1, "\(editor.text)")
    }

    /// Where a line break could send the text nothing is typed, and what did not go back may still go.
    @Test func whatIsRefusedIsStillKept() async {
        let editor = EditorOnScreen(Self.note, height: 60, corrections: .none, takesInsertion: false, returnSends: true), desk = Desk(editor, texts: ["Olá, Bia."])
        await desk.say("Mais curto.")
        await desk.say("Volta como estava.")
        #expect(editor.text == "Olá, Bia." && editor.messages.isEmpty && !desk.notices.isEmpty, "\(desk.notices)")
        #expect(desk.recent.conversation.changes(now: desk.time.source.now()).count == 1)
    }

    /// After a change that was stopped nobody knows what is there, and nothing is put back over it.
    @Test(arguments: [true, false]) func aChangeThatWasStoppedIsNotKept(_ isHalfway: Bool) async {
        let search = EditorOnScreen.Field(key: "search", role: .textField, rawRole: "AXTextField", label: "Buscar", frame: Rect(x: 0, y: 0, width: 300, height: 24))
        let editor = EditorOnScreen(Self.note, others: [search], corrections: .none, takesInsertion: false)
        let desk = Desk(editor, plans: ["cannot \"Não sei\""], texts: [Self.formal, Self.english])
        await desk.say("Deixa mais formal.")
        #expect(desk.recent.conversation.changes(now: desk.time.source.now()).count == 1)
        await desk.say("Agora em inglês.", stopsAt: 1) { if isHalfway { editor.focus(on: "search") } }
        #expect(desk.recent.conversation.changes(now: desk.time.source.now()).isEmpty)
        editor.focus(on: "body")
        let left = editor.text
        #expect(left != Self.formal && (left == Self.english) == !isHalfway)
        await desk.say("Volta como estava.")
        #expect(editor.text == left)
    }

    /// Somebody who typed since keeps what they typed, and only the change goes back.
    @Test func whatThePersonTypedSinceStays() async {
        let editor = EditorOnScreen("Reunião na sexta às dez, levar o relatório.", corrections: .none)
        let desk = Desk(editor, texts: ["Reunião na segunda às dez, levar o relatório."])
        await desk.say("Troca sexta por segunda.")
        #expect(editor.text == "Reunião na segunda às dez, levar o relatório.")
        editor.change { $0 + "\nAvisar a Nina." }
        await desk.say("Volta como estava.")
        #expect(editor.text == "Reunião na sexta às dez, levar o relatório.\nAvisar a Nina.")
    }

    /// One change further back, with a line of theirs below what came back.
    @Test func whatThePersonTypedBetweenTheTwo() async {
        let (editor, desk) = await Self.changedTwice(), asked = desk.model.requests.count
        await desk.say("Volta como estava.")
        editor.change { $0 + "\nPS: traz o cabo." }
        await desk.say("Volta como estava.")
        #expect(editor.text == Self.note + "\nPS: traz o cabo." && desk.model.requests.count == asked)
    }

    /// The model has a go at it then. A text that nobody knows from before is no way back: it neither takes the place of this one nor stays beside it.
    @Test func whatTheModelMakesUpIsNoWayBack() async {
        let editor = EditorOnScreen(Self.note, corrections: .none), desk = Desk(editor, plans: ["press cmd+a\ntype \"Tudo certo pra amanhã cedo?\" focused\ndone"], texts: [Self.formal])
        await desk.say("Deixa mais formal.")
        editor.change { $0.replacingOccurrences(of: "sua presença", with: "sua ilustre presença") }
        let there = editor.text
        await desk.say("Volta como estava.")
        #expect(editor.text == there, "\(desk.steps)")
    }

    /// With words of theirs in the middle of what was changed, nobody takes them away.
    @Test func whatThePersonChangedInTheMiddleIsLeftToTheModel() async {
        let editor = EditorOnScreen(Self.note, corrections: .none), desk = Desk(editor, plans: ["cannot \"Não sei\""], texts: [Self.formal])
        await desk.say("Deixa mais formal.")
        editor.change { $0.replacingOccurrences(of: "sua presença", with: "sua ilustre presença") }
        let there = editor.text
        await desk.say("Volta como estava.")
        #expect(editor.text == there && desk.model.requests.count == 2)
    }

    /// What was undone with the keys is undone, and the words are then of the one before it.
    @Test func afterACommandZ() async {
        let (editor, desk) = await Self.changedTwice()
        await desk.say("Desfaz.")
        #expect(editor.text == Self.formal && desk.steps.last?.line == "press cmd+z")
        await desk.say("Volta como estava.")
        #expect(editor.text == Self.note)
    }

    /// The same words with no change before them, and after something else was done: as any other request.
    @Test func withNothingToPutBackItIsAsAnyOther() async {
        let editor = EditorOnScreen(Self.note, corrections: .none), desk = Desk(editor, plans: ["cannot \"Não sei\"", "cannot \"Não sei\""], texts: [Self.formal])
        await desk.say("Volta como estava.")
        #expect(editor.text == Self.note && desk.model.requests.count == 1)
        await desk.say("Deixa mais formal.")
        editor.change { _ in "Outra coisa, escrita à mão." }
        await desk.say("Volta como estava.")
        #expect(editor.text == "Outra coisa, escrita à mão.")
    }

    /// With something else done since, "como estava" may be of that. A text they name is still the one.
    @Test func afterSomethingElseTheyHaveToNameTheText() async {
        let editor = EditorOnScreen(Self.note, corrections: .none), desk = Desk(editor, plans: ["cannot \"Não sei\""], texts: [Self.formal])
        await desk.say("Deixa mais formal.")
        await desk.say("aumenta o volume")
        #expect(desk.steps.last?.outcome == .success && desk.model.requests.count == 1, "\(desk.steps)")
        await desk.say("Volta como estava.")
        #expect(editor.text == Self.formal && desk.model.requests.count == 2)
        await desk.say("Volta o texto como estava.")
        #expect(editor.text == Self.note && desk.model.requests.count == 2)
    }

    // MARK: - What is kept, and for how long

    @Test func theTimeAndALockedScreenTakeItAway() async {
        for forgets in [{ (desk: Desk) in desk.recent.conversation.forget() }, { $0.recent.conversation.forgetWhatWasSaid() }, { $0.recent.conversation.forgetExchanges() },
                        { $0.time.advance(by: .seconds(200)) }] as [(Desk) -> Void] {
            let editor = EditorOnScreen(Self.note, corrections: .none), desk = Desk(editor, plans: ["cannot \"Não sei\""], texts: [Self.formal])
            await desk.say("Deixa mais formal.")
            #expect(desk.recent.conversation.changes(now: desk.time.source.now()).count == 1)
            forgets(desk)
            #expect(desk.recent.conversation.changes(now: desk.time.source.now()).isEmpty)
            await desk.say("Volta como estava.")
            #expect(editor.text == Self.formal)
        }
    }

    /// Neither the journal nor the model has any of the words that were put back.
    @Test func noLogAndNoModelHasTheText() async {
        let editor = EditorOnScreen(Self.note, corrections: .none), desk = Desk(editor, plans: ["done"], texts: [Self.formal])
        await desk.say("Deixa mais formal.")
        await desk.say("Volta como estava.")
        #expect(desk.steps.allSatisfy { !$0.line.contains("Bia") && !$0.line.contains("festa") }, "\(desk.steps.map(\.line))")
        await desk.say("aumenta o contraste da tela um pouquinho")
        let told = desk.told(1) ?? ""
        #expect(!told.contains("Prezada") && !told.contains("solicito"), "what is gone is told to nobody")
    }

    /// What is in the box of a search is no text to have back.
    @Test func whatIsInASearchBoxIsNotKept() async {
        let search = EditorOnScreen.Field(
            key: "search", role: .textField, rawRole: "AXTextField", label: "Buscar", frame: Rect(x: 0, y: 0, width: 300, height: 24), text: "hotéis em Recife")
        let editor = EditorOnScreen(Self.note, others: [search], corrections: .none), desk = Desk(editor, plans: ["press cmd+a\ntype \"hotéis em Natal\" focused\ndone"])
        editor.focus(on: "search")
        await desk.say("busca em Natal em vez de Recife")
        #expect(editor.text(in: "search") == "hotéis em Natal" && editor.text == Self.note, "\(desk.steps)")
        #expect(desk.recent.conversation.changes(now: desk.time.source.now()).isEmpty)
    }

    @Test func aTextWithASecretIsNotKept() {
        let place = ChangedText.Place(app: AppRef(bundleID: "com.example.editor", name: "Editor", pid: 720))
        #expect(ChangedText(before: "Senha do cofre: 4471-azul", after: "Senha do cofre: 4471-verde", at: place) == nil)
        #expect(ChangedText(before: "Cartão 4111 1111 1111 1111", after: "Cartão novo", at: place) == nil)
        #expect(ChangedText(before: " \n", after: "Oi", at: place) == nil && ChangedText(before: "Oi", after: "Oi", at: place) == nil)
        #expect(ChangedText(before: "Dinheiro ou cartão", after: "Dinheiro", at: place) != nil)
        #expect(ChangedText(before: String(repeating: "mar ", count: 15_001), after: "mar", at: place) == nil, "too long to keep")
    }

    // MARK: - Who asks

    /// With sound coming out of the Mac that may have said it, nothing goes back by itself, and nobody is asked for it to.
    @Test func whatTheLoudspeakerMayHaveSaid() async {
        let editor = EditorOnScreen(Self.note, corrections: .none), desk = Desk(editor, plans: ["cannot \"Não sei\""], texts: [Self.formal])
        await desk.say("Deixa mais formal.")
        await desk.say("Volta como estava.", origin: .openMicrophone, overSound: true, approves: true)
        #expect(editor.text == Self.formal && desk.asked.isEmpty)
    }

    /// The text that is back is whose it was: the person's note is theirs again, and a poem of the assistant's is still its own.
    @Test func whatIsBackIsWhoseItWas() async {
        let desk = Desk(EditorOnScreen(Self.note, corrections: .none), texts: [Self.formal])
        for said in ["Deixa mais formal.", "Volta como estava."] { await desk.say(said) }
        #expect(desk.recent.conversation.exchanges(now: desk.time.source.now()).last?.text?.isOfThePerson == true)
        let table = Desk(EditorOnScreen("", corrections: .none), texts: ["A chuva cai\nno telhado velho\ne a casa canta.", "Chove,\ne a casa canta."])
        for said in ["Escreve um poema curto sobre a chuva.", "Mais curto.", "Volta como estava."] { await table.say(said) }
        #expect(table.recent.conversation.exchanges(now: table.time.source.now()).last?.text?.isOfThePerson == false)
        // With one word of the assistant's in it, the list was never the assistant's.
        let list = Desk(EditorOnScreen("Compras: arroz, feijão e leite.", corrections: .none), plans: ["press cmd+end\ntype \"macarrão\" focused\ndone"])
        for said in ["bota macarrão no final", "volta como estava"] { await list.say(said) }
        #expect(list.recent.conversation.exchanges(now: list.time.source.now()).last?.text?.isOfThePerson == true)
    }

    /// Whoever talks to it right after the change may have it back, and is not asked; much later the words may be somebody's talk.
    @Test func withNobodyCalledItIsOnlyForAMoment() async {
        let editor = EditorOnScreen(Self.note, corrections: .none), desk = Desk(editor, plans: ["cannot \"Não sei\""], texts: [Self.formal])
        await desk.say("Deixa mais formal.")
        await desk.say("Volta como estava.", after: .seconds(8), origin: .openMicrophone)
        #expect(editor.text == Self.note && desk.asked.isEmpty)
        let late = EditorOnScreen(Self.note, corrections: .none), table = Desk(late, plans: ["cannot \"Não sei\""], texts: [Self.formal])
        await table.say("Deixa mais formal.")
        await table.say("Volta como estava.", after: .seconds(60), origin: .openMicrophone)
        #expect(late.text == Self.formal)
    }

    /// With no name, in a silent room: said to the assistant while its change is the last thing that was done.
    @Test func withNoNameItGoesOn() async {
        let editor = EditorOnScreen(Self.note, corrections: .none), desk = Desk(editor, texts: [Self.formal]), conversation = desk.recent.conversation
        let now = { desk.time.source.now() }
        #expect(conversation.goesOn("Volta como estava.", locale: "pt-BR", now: now()) != true)
        await desk.say("Deixa mais formal.")
        #expect(conversation.goesOn("Volta como estava.", locale: "pt-BR", now: now()) == true && conversation.goesOn("Put the text back.", locale: "en-US", now: now()) == true)
        #expect(conversation.goesOn("Volta pra casa.", locale: "pt-BR", now: now()) != true)
        desk.time.advance(by: .seconds(40))
        #expect(conversation.goesOn("Volta como estava.", locale: "pt-BR", now: now()) != true)
    }

    // MARK: - By itself

    private static let here = ChangedText.Place(app: AppRef(bundleID: "com.example.editor", name: "Editor", pid: 720))
    private static func change(_ before: String, _ after: String) -> ChangedText { ChangedText(before: before, after: after, at: here)! }

    @Test func goingBackStopsWhereTheTextIsAnother() throws {
        let one = Self.change("Um texto qualquer", "Dois textos quaisquer"), two = Self.change("Dois textos quaisquer", "Três textos quaisquer")
        let last = try #require(ChangedText.goBack(.last, from: "Três textos quaisquer", in: Self.here, after: [one, two]))
        #expect(last.whole == "Dois textos quaisquer" && last.left == [one])
        let first = try #require(ChangedText.goBack(.first, from: "Três textos quaisquer\n", in: Self.here, after: [one, two]))
        #expect(first.whole == "Um texto qualquer" && first.left.isEmpty)
        #expect(ChangedText.goBack(.last, from: "Nada disso", in: Self.here, after: [one, two]) == nil)
        #expect(ChangedText.goBack(.last, from: "Três textos quaisquer, e outros Três textos quaisquer", in: Self.here, after: [one, two]) == nil, "nobody can say which")
        #expect(ChangedText.goBack(.last, from: "Três textos quaisquer", in: .init(app: AppRef(bundleID: "com.example.other", name: "Outro", pid: 9)), after: [one, two]) == nil)
        #expect(ChangedText.goBack(.last, from: "Dois textos quaisquer", in: Self.here, after: [one, two])?.whole == "Um texto qualquer", "the last one was undone by hand")
    }

    /// The last change is of this text, and too much of it is another by now: the one before it is no way back from here.
    @Test func whatWasBeforeIsNoWayBack() {
        let one = Self.change("Ana traz a torta e Léo traz o suco", "Ana traz o bolo e Léo traz o suco"), two = Self.change(one.after, "Ana traz o bolo de cenoura e Léo traz o suco de uva amanhã")
        #expect(ChangedText.goBack(.last, from: "Ana traz o bolo e Léo traz o suco, de tarde", in: Self.here, after: [one, two]) == nil)
        #expect(ChangedText.goBack(.last, from: one.after, in: Self.here, after: [one, two])?.whole == one.before, "undone by hand")
    }

    /// A word as short as a number may be another one by now: "3 chaves" is no "sala 3".
    @Test func aFewLettersAreNobodysChange() {
        #expect(Self.change("Sala 12 às dez", "Sala 3 às dez").undone(in: "Levar 3 chaves") == nil)
        #expect(Self.change("Sala azul às dez", "Sala amarela às dez").undone(in: "Aviso: sala amarela às dez") == "Aviso: sala azul às dez")
    }

    /// A picture is one sign that nobody can type.
    @Test func whatHasAPictureIsLeftToTheKeys() {
        let taken = Self.change("Antes \u{FFFC} da foto, um texto", "Antes, um texto")
        #expect(ChangedText.goBack(.last, from: "Antes, um texto", in: Self.here, after: [taken]) == nil)
        let beside = Self.change("Foto \u{FFFC} e um texto comprido", "Foto \u{FFFC} e um texto curto")
        #expect(ChangedText.goBack(.last, from: "Foto \u{FFFC} e um texto curto", in: Self.here, after: [beside])?.whole == "Foto \u{FFFC} e um texto comprido")
    }
}
