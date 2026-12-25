import Foundation
import Testing
import VersaillesProviders
@testable import VersaillesCore
@testable import VersaillesRuntime

/// "No final da nota" and "no final" of a list, a list of the assistant's with the cursor anywhere, and what is only talk of the room.
@Suite("The end of what, by voice")
struct EndOfWhatTests {
    private static let shut = ["say \"no\"\nend"]
    private static let meeting = "Reunião de segunda\n\nParticipantes:\n- Ana\n- Bruno\n\nA entrega sai na sexta."
    private static let market = "Mercado:\n- pão\n- leite\n\nligar pra Ana\npagar a luz"

    // MARK: - Of the note, and of a list

    /// Wherever the cursor is, the end of the note is not the end of a list in the middle of it: the text model reads all of the note.
    @Test(arguments: [
        "Bota revisar o contrato no final da nota.", "coloca revisar o contrato no fim do texto", "Adiciona revisar o contrato no final do documento.", "põe revisar o contrato lá no fim do e-mail",
        "Bota revisar o contrato no final da página.", "Add revisar o contrato at the end of the note.",
    ], ["Reunião de segunda", "Participantes:", "- Ana", "- Bruno", "sexta."])
    func theEndOfTheNote(_ said: String, _ place: String) async throws {
        let new = Self.meeting + "\nRevisar o contrato."
        let editor = EditorOnScreen(Self.meeting, corrections: .none), desk = Desk(editor, plans: Self.shut, texts: [new])
        editor.click(after: place)
        await desk.say(said, locale: said.hasPrefix("Add ") ? "en-US" : "pt-BR")
        #expect(editor.text == new && desk.model.requests.count == 1, "\(editor.text) \(desk.steps) \(desk.notices)")
        #expect(try #require(desk.told(0)).contains(Self.meeting))
    }

    @Test(arguments: ["Põe urgente no começo da nota.", "bota urgente no início do texto"], ["- Ana", "sexta."])
    func theStartOfTheNote(_ said: String, _ place: String) async {
        let new = "urgente\n" + Self.meeting
        let editor = EditorOnScreen(Self.meeting, corrections: .none), desk = Desk(editor, plans: Self.shut, texts: [new])
        editor.click(after: place)
        await desk.say(said)
        #expect(editor.text == new && desk.model.requests.count == 1, "\(editor.text) \(desk.steps) \(desk.notices)")
    }

    /// "No final" alone, below a list with a sentence after it, may be of the two.
    @Test func onlyTheEndIsInDoubtBelowASentence() async {
        let new = Self.meeting + "\nRevisar o contrato."
        for place in ["Reunião de segunda", "sexta."] {
            let editor = EditorOnScreen(Self.meeting, corrections: .none), desk = Desk(editor, plans: Self.shut, texts: [new])
            editor.click(after: place)
            await desk.say("Bota revisar o contrato no final.")
            #expect(editor.text == new && desk.model.requests.count == 1, "\(place): \(editor.text) \(desk.steps)")
        }
        // In the list, it is of the list.
        let editor = EditorOnScreen(Self.meeting, corrections: .none), desk = Desk(editor, plans: Self.shut)
        editor.click(after: "- Ana")
        await desk.say("Bota Davi no final.")
        #expect(editor.text == Self.meeting.replacingOccurrences(of: "- Bruno", with: "- Bruno\n- Davi") && desk.model.requests.isEmpty, "\(editor.text) \(desk.notices)")
    }

    /// The end of the note is the end of the list, when the note is that list and its title. A list with a name, below other things, is only a part of it.
    @Test func theyMayBeTheSame() async {
        for text in ["Compras da semana\n\n- arroz\n- feijão", "Compras:\n- arroz\n- feijão", "arroz\nfeijão"] {
            let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: Self.shut)
            editor.goToTheTop()
            for said in ["Bota sal no final da nota.", "Bota pão no final do texto."] { await desk.say(said) }
            let mark = text.contains("- ") ? "- " : ""
            #expect(editor.text == text + "\n\(mark)sal\n\(mark)pão" && desk.model.requests.isEmpty, "\(editor.text) \(desk.notices)")
        }
        let text = "Reunião de segunda\n\nParticipantes:\n- Ana\n- Bruno", new = text + "\n\nRevisar o contrato"
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: Self.shut, texts: [new])
        await desk.say("Bota revisar o contrato no final da nota.")
        #expect(editor.text == new && desk.model.requests.count == 1, "\(editor.text) \(desk.notices)")
    }

    /// The lines they are writing have no mark, and the list above has nothing to do with them.
    @Test(arguments: [
        ("Bota buscar o terno no final.", market + "\nbuscar o terno"), ("Coloca em ordem alfabética.", "Mercado:\n- pão\n- leite\n\npagar a luz\nligar pra Ana"),
        ("numera os itens", "Mercado:\n- pão\n- leite\n\n1. ligar pra Ana\n2. pagar a luz"),
    ], ["pra Ana", "pagar a luz"])
    func inLinesOfTheirOwn(_ said: (asked: String, new: String), _ place: String) async throws {
        let editor = EditorOnScreen(Self.market, corrections: .none), desk = Desk(editor, plans: Self.shut, texts: [said.new])
        editor.click(after: place)
        await desk.say(said.asked)
        #expect(editor.text == said.new && desk.model.requests.count == 1, "\(editor.text) \(desk.steps) \(desk.notices)")
        #expect(try #require(desk.told(0)).contains(Self.market))
    }

    @Test func inTheListAboveThem() async {
        let editor = EditorOnScreen(Self.market, corrections: .none), desk = Desk(editor, plans: Self.shut)
        editor.click(after: "- pão")
        for said in ["Bota café no final.", "Em ordem alfabética."] { await desk.say(said) }
        #expect(editor.text == Self.market.replacingOccurrences(of: "- pão\n- leite", with: "- café\n- leite\n- pão") && desk.model.requests.isEmpty, "\(editor.text) \(desk.notices)")
    }

    // MARK: - A list of the assistant's

    /// What they did to the note once the list was there: the cursor somewhere else, and more words of theirs before it or after it.
    enum Since: CaseIterable { case nothing, atTheTop, onTheirLine, wroteBefore, wroteAfter }
    private static func desk(_ since: Since, texts: [String] = [], list: String = "sal\narroz\ncafé") async -> (Desk, EditorOnScreen) {
        let editor = EditorOnScreen("Semana que vem", corrections: .none), desk = Desk(editor, plans: shut, texts: [list] + texts)
        await desk.say("Escreve uma lista de compras com sal, arroz e café.")
        switch since {
        case .nothing: break
        case .atTheTop: editor.goToTheTop()
        case .onTheirLine: editor.click(after: "Semana")
        case .wroteBefore:
            editor.change { "Lembrar da festa da Bia\n\n" + $0 }
            editor.click(after: "festa")
        case .wroteAfter: editor.change { $0 + "\n\nLigar pra Ana amanhã cedo." }
        }
        return (desk, editor)
    }

    /// The list is changed where it is, and never written again below.
    @Test(arguments: Since.allCases, ["sal\narroz\ncafé", "- sal\n- arroz\n- café"])
    func itIsThereOnlyOnce(_ since: Since, _ list: String) async {
        let mark = list.hasPrefix("- ") ? "- " : "", sorted = "\(mark)arroz\n\(mark)café\n\(mark)sal", english = "\(mark)salt\n\(mark)rice\n\(mark)coffee"
        for (said, new, asks) in [("Em ordem alfabética.", sorted, false), ("Agora em inglês.", english, true), ("Mais curto.", "\(mark)sal\n\(mark)arroz", true)] {
            let (desk, editor) = await Self.desk(since, texts: asks ? [new] : [], list: list), before = editor.text
            await desk.say(said)
            #expect(editor.text == before.replacingOccurrences(of: list, with: new) && desk.asked.isEmpty && desk.model.requests.count == (asks ? 2 : 1), "\(since) \(said) \(editor.text) \(desk.steps) \(desk.notices)")
            await desk.say("Volta como estava.")
            #expect(editor.text == before, "\(since) \(said) \(editor.text)")
        }
    }

    @Test(arguments: [Since.nothing, .atTheTop, .onTheirLine, .wroteBefore], ["sal\narroz\ncafé", "- sal\n- arroz\n- café"])
    func oneMoreThingInIt(_ since: Since, _ list: String) async {
        let (desk, editor) = await Self.desk(since, list: list), before = editor.text, mark = list.hasPrefix("- ") ? "- " : ""
        for said in ["Bota pão no final.", "E alho também."] { await desk.say(said) }
        #expect(editor.text == before.replacingOccurrences(of: list, with: list + "\n\(mark)pão\n\(mark)alho") && desk.model.requests.count == 1 && desk.asked.isEmpty, "\(since) \(editor.text) \(desk.steps) \(desk.notices)")
    }

    /// Two lines may be of any note, and are still the ones it wrote here.
    @Test(arguments: [Since.atTheTop, .onTheirLine, .wroteAfter])
    func oneOfTwoLinesToo(_ since: Since) async {
        for (said, new, asks) in [("Em ordem alfabética.", "mel\npão", false), ("Agora em inglês.", "bread\nhoney", true), ("Bota sal na lista.", "pão\nmel\nsal", false)] {
            let (desk, editor) = await Self.desk(since, texts: asks ? [new] : [], list: "pão\nmel"), before = editor.text
            await desk.say(said)
            #expect(editor.text == before.replacingOccurrences(of: "pão\nmel", with: new) && desk.asked.isEmpty && desk.model.requests.count == (asks ? 2 : 1), "\(since) \(said) \(editor.text) \(desk.steps) \(desk.notices)")
        }
    }

    /// With a sentence of theirs below it the text model tells, and it is still there once.
    @Test func oneMoreThingAboveWhatTheyWrote() async {
        let list = "sal\narroz\ncafé", editor: EditorOnScreen, desk: Desk
        (desk, editor) = await Self.desk(.wroteAfter, texts: ["Semana que vem\n\(list)\npão\n\nLigar pra Ana amanhã cedo."])
        await desk.say("Bota pão no final.")
        #expect(editor.text.components(separatedBy: "arroz").count == 2 && editor.text.contains("café\npão\n\nLigar") && desk.model.requests.count == 2, "\(editor.text) \(desk.steps) \(desk.notices)")
    }

    /// Still the assistant's: "refaz" writes it again with nobody asked, and what is theirs stays.
    @Test func itIsStillTheAssistants() async {
        let (desk, editor) = await Self.desk(.onTheirLine, texts: ["leite\nmel"])
        await desk.say("Bota pão no final.", overSound: true)
        #expect(editor.text.contains("café\npão") && desk.asked.isEmpty, "\(editor.text) \(desk.asked)")
        editor.goToTheTop()
        await desk.say("Refaz.")
        #expect(editor.text.trimmingCharacters(in: .newlines) == "Semana que vem\nleite\nmel" && desk.asked.isEmpty, "\(editor.text) \(desk.steps) \(desk.notices) \(desk.asked)")
    }

    /// The cursor in a list of theirs, or in lines of theirs, says which one they mean.
    @Test func theirsBesideIt() async {
        let theirs = "Farmácia:\n- soro\n- gaze"
        for (said, new) in [("Em ordem alfabética.", "Farmácia:\n- gaze\n- soro"), ("Bota dipirona no final.", theirs + "\n- dipirona")] {
            let (desk, editor) = await Self.desk(.nothing)
            editor.change { $0 + "\n\n" + theirs }
            let before = editor.text
            editor.click(after: "- soro")
            await desk.say(said)
            #expect(editor.text == before.replacingOccurrences(of: theirs, with: new) && desk.model.requests.count == 1, "\(said) \(editor.text) \(desk.steps) \(desk.notices)")
        }
        let lines = "ligar pra Ana\npagar a luz"
        for (said, new) in [("Em ordem alfabética.", "pagar a luz\nligar pra Ana"), ("Bota buscar o terno no final.", lines + "\nbuscar o terno")] {
            let whole = "Semana que vem\nsal\narroz\ncafé\n\n"
            let (desk, editor) = await Self.desk(.nothing, texts: [whole + new])
            editor.change { _ in whole + lines }
            await desk.say(said)
            #expect(editor.text == whole + new && desk.model.requests.count == 2, "\(said) \(editor.text) \(desk.steps) \(desk.notices)")
        }
    }

    /// They write while the model does: a line put below stays there, and with the list itself changed nothing is typed.
    @Test func whatTheyChangeMeanwhileIsNotWrittenOver() async {
        final class Late: GeneratorProvider, @unchecked Sendable {
            let id = ProviderID(rawValue: "test"), displayName = "Test", kind = ProviderKind.generator
            let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]
            let model = WritingByVoiceTests.Model(plans: [], texts: ["sal\narroz\ncafé", "sal\narroz"]), editor: EditorOnScreen, change: @Sendable (String) -> String
            init(_ editor: EditorOnScreen, _ change: @escaping @Sendable (String) -> String) { (self.editor, self.change) = (editor, change) }
            func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
                if !model.requests.isEmpty { editor.change(change) }
                return model.generate(request)
            }
        }
        func after(_ change: @escaping @Sendable (String) -> String) async -> (EditorOnScreen, Desk) {
            let editor = EditorOnScreen("Semana que vem", corrections: .none), desk = Desk(editor, generator: Late(editor, change))
            await desk.say("Escreve uma lista de compras com sal, arroz e café.")
            await desk.say("Mais curto.")
            return (editor, desk)
        }
        let (below, _) = await after { $0 + "\n\nLigar pra Ana amanhã cedo." }
        #expect(below.text.split(separator: "\n") == ["Semana que vem", "sal", "arroz", "Ligar pra Ana amanhã cedo."], "\(below.text)")
        let (inside, desk) = await after { $0.replacingOccurrences(of: "arroz", with: "feijão") }
        #expect(inside.text.split(separator: "\n") == ["Semana que vem", "sal", "feijão", "café"] && desk.notices.last == SpokenMessages.textChangedMeanwhile(), "\(inside.text) \(desk.notices)")
    }

    // MARK: - Talk of the room

    /// Whether words with no name, right after something went in a list, are for the assistant.
    private static func afterAList(_ text: String = "Compras: arroz, feijão e leite.", _ said: String = "Bota macarrão no final.", locale: String = "pt-BR") async -> (String) -> (goesOn: Bool?, mayGoOn: Bool) {
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: shut)
        await desk.say(said, locale: locale)
        let now = desk.time.source.now(), conversation = desk.recent.conversation
        return { (conversation.goesOn($0, locale: locale, now: now), conversation.mayGoOn($0, locale: locale, now: now)) }
    }

    @Test func whatPeopleTellIsNoThing() async {
        let heard = await Self.afterAList()
        for said in [
            "E as crianças também vêm.", "e o pessoal também vem", "e a carne é cara", "E o arroz acabou.", "e aí ele foi", "e depois a gente vê", "E os meninos também querem.", "e a carne está cara", "e a gente também vai",
            "e o leite também acabou", "e o vizinho reclamou", "e ela também gosta", "e a festa é amanhã", "e o carro quebrou", "e a Bia também", "e a vovó também", "e as crianças também", "e o pessoal também",
            "e a aula começa às oito", "e a festa começa cedo", "e o seu irmão também", "e muito caro", "e caro", "e custa dez reais", "e a conta de luz chegou", "e a vizinha reclama muito", "e o gás tá acabando", "e os meninos querem pizza",
        ] {
            let told = heard(said)
            #expect(told.goesOn != true && !told.mayGoOn, "\(said) \(told)")
        }
    }

    @Test func inEnglishToo() async {
        let heard = await Self.afterAList("To buy: rice, beans, and milk.", "Add pasta to the list.", locale: "en-US")
        for said in [
            "And the kids are coming too.", "and the guys are coming too", "and the meat is expensive", "and the milk ran out", "and then he left", "and we'll see later", "and the neighbor complained", "and the kids too", "and she likes it too",
            "and dad also wants some", "and the party is tomorrow", "and the meat costs a lot", "and the car broke down", "and the show starts at eight", "and it's cold", "and so expensive", "and my mom too",
        ] {
            let told = heard(said)
            #expect(told.goesOn != true && !told.mayGoOn, "\(said) \(told)")
        }
        for said in ["and salt", "and coffee too", "and toilet paper", "and two pounds of rice", "and some milk", "and the milk too", "and a can of beans", "and sliced bread", "and dog food", "and the olive oil", "and a dozen eggs"] { #expect(heard(said).goesOn == true, "\(said)") }
    }

    @Test func aThingStillGoesIn() async {
        let heard = await Self.afterAList()
        for said in ["e sal", "e café também", "e papel higiênico", "e dois quilos de arroz", "E o papel higiênico também.", "e sabão em pó", "e uma dúzia de ovos", "e pão de queijo", "e sal, alho e cebola", "e também leite condensado",
                     "e um quilo de carne", "e a água sanitária", "e as frutas secas também", "e o leite integral", "e ração de cachorro", "e cachorro quente", "e cebola roxa", "e bacalhau"] {
            #expect(heard(said).goesOn == true, "\(said)")
        }
    }
}
