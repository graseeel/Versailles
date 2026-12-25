import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// "Põe um embaixo do outro", "bota macarrão no final", "agora em inglês": a few words about the text in front, done at once and undone at once.
@Suite("A text laid out another way, and one more thing in a list")
struct LaidOutTextTests {
    private static let list = "Lista de compras: arroz, feijão e leite.", shut = ["cannot \"Não sei\"", "cannot \"Não sei\""]

    /// With the words that are there, and no model.
    @Test(arguments: [
        ("Põe um embaixo do outro.", "pt-BR", list, "Lista de compras:\narroz\nfeijão\nleite"), ("um por linha", "pt-BR", "arroz, feijão e leite", "arroz\nfeijão\nleite"),
        ("Coloca em ordem alfabética.", "pt-BR", "Compras:\n- leite\n- arroz\n- café", "Compras:\n- arroz\n- café\n- leite"), ("numera os itens", "pt-BR", "Compras:\nleite\narroz", "Compras:\n1. leite\n2. arroz"),
        ("Tudo em maiúscula.", "pt-BR", "Reunião na sexta às dez.", "REUNIÃO NA SEXTA ÀS DEZ."), ("junta tudo numa linha só", "pt-BR", "leite\narroz\ncafé", "leite, arroz, café"),
        ("Put one under the other.", "en-US", "To buy: rice, beans, and milk.", "To buy:\nrice\nbeans\nmilk"), ("sort it alphabetically", "en-US", "- milk\n- beans\n- rice", "- beans\n- milk\n- rice"),
    ])
    func isLaidOutAtOnce(_ said: String, _ locale: String, _ text: String, _ wanted: String) async {
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: Self.shut)
        await desk.say(said, locale: locale)
        #expect(editor.text == wanted && desk.model.requests.isEmpty && desk.asked.isEmpty, "\(desk.steps) \(desk.notices)")
        await desk.say(locale == "pt-BR" ? "Volta como estava." : "Put it back the way it was.", locale: locale)
        #expect(editor.text == text && desk.model.requests.isEmpty, "\(desk.notices)")
    }

    /// Of a text that is no list, the model writes all of it again; what it leaves out or makes up of a list is not typed.
    @Test func theModelLaysOutTheRest() async {
        let text = "Cheguei cedo. Fiz o almoço. Dormi a tarde toda.", new = "Cheguei cedo.\nFiz o almoço.\nDormi a tarde toda."
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: Self.shut, texts: [new])
        await desk.say("Põe um embaixo do outro.")
        #expect(editor.text == new && desk.model.requests.count == 1, "\(desk.steps) \(desk.notices)")
        let mixed = "Leite, arroz e sal"
        for wrong in ["arroz\nleite", "arroz\nleite\nsal\novos"] {
            let editor = EditorOnScreen(mixed, corrections: .none), desk = Desk(editor, plans: Self.shut, texts: [wrong, wrong])
            await desk.say("Coloca em ordem alfabética.")
            #expect(editor.text == mixed && desk.notices.contains(SpokenMessages.newTextLeftSomeOut()), "\(desk.notices)")
        }
    }

    /// It is that way already: nothing is typed, and the pill says so.
    @Test func whatIsSoAlreadyStays() async {
        let editor = EditorOnScreen("arroz\nfeijão\nleite", corrections: .none), desk = Desk(editor, plans: Self.shut)
        await desk.say("Põe um embaixo do outro.")
        #expect(editor.text == "arroz\nfeijão\nleite" && desk.model.requests.isEmpty && desk.steps.isEmpty && desk.notices.contains(SpokenMessages.nothingToChange()))
    }

    /// Of windows, of the table or of files, and with nothing in the text to be put in order.
    @Test(arguments: [
        ("Põe um copo embaixo do outro.", list), ("Bota um do lado do outro.", list), ("Põe as janelas uma embaixo da outra.", list), ("Coloca os arquivos em ordem alfabética.", list),
        ("Põe um embaixo do outro.", "Bom dia"), ("Põe um embaixo do outro.", ""),
    ])
    func whatIsOfSomethingElseTouchesNoText(_ said: String, _ text: String) async throws {
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: Self.shut)
        await desk.say(said)
        #expect(editor.text == text && desk.steps.isEmpty && desk.model.requests.count == 1)
        #expect(try !#require(desk.told(0)).contains("asks for a text"), "the model is not told that it is of a text")
    }

    // MARK: - One more thing

    @Test(arguments: [
        ("Bota macarrão no final.", "pt-BR", list, "Lista de compras: arroz, feijão, leite e macarrão."), ("adiciona café e sal na lista", "pt-BR", "arroz, feijão e leite", "arroz, feijão, leite, café e sal"),
        ("Coloca o macarrão no fim.", "pt-BR", "Compras:\n- arroz\n- leite", "Compras:\n- arroz\n- leite\n- macarrão"), ("bota sal no começo", "pt-BR", "Compras: arroz e leite.", "Compras: sal, arroz e leite."),
        ("Add pasta to the list.", "en-US", "rice\nbeans\nmilk", "rice\nbeans\nmilk\npasta"), ("put salt at the end", "en-US", "To buy: rice, beans, and milk.", "To buy: rice, beans, milk, and salt."),
    ])
    func oneMoreThingGoesInTheList(_ said: String, _ locale: String, _ text: String, _ wanted: String) async {
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: Self.shut)
        await desk.say(said, locale: locale)
        #expect(editor.text == wanted && desk.model.requests.isEmpty && desk.asked.isEmpty, "\(desk.steps) \(desk.notices)")
        await desk.say(locale == "pt-BR" ? "Volta como estava." : "Put it back the way it was.", locale: locale)
        #expect(editor.text == text, "\(desk.notices)")
    }

    /// In a text that is no list it goes after all of it, as the model says.
    @Test(arguments: ["Reunião na sexta às dez, levar o relatório.", "Chego às dez, levo o bolo e o suco.", "Lista de compras: arroz, macarrão e leite."])
    func elsewhereTheModelSaysWhere(_ text: String) async {
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: ["press cmd+end\ntype \" macarrão\" focused\ndone"])
        await desk.say("Bota macarrão no final.")
        #expect(editor.text == text + " macarrão" && desk.model.requests.count == 1, "\(desk.steps)")
    }

    /// After a text of the assistant's own too, and what comes next is still of all of it.
    @Test func afterItsOwnTextTheModelSaysWhere() async {
        let editor = EditorOnScreen(corrections: .none), desk = Desk(editor, plans: ["press cmd+end\ntype \"macarrão\" focused\ndone"], texts: ["A chuva cai\nno telhado velho\ne a casa canta.", "Chove."])
        await desk.say("Escreve um poema curto sobre a chuva.")
        await desk.say("Bota macarrão no final.")
        #expect(editor.text.hasPrefix("A chuva cai\nno telhado velho\ne a casa canta.") && editor.text.hasSuffix("macarrão") && desk.model.requests.count == 2, "\(editor.text) \(desk.steps)")
        await desk.say("Mais curto.")
        #expect(desk.told(2)?.contains("telhado velho") == true, "\(editor.text) \(desk.steps)")
    }

    /// The whole of what was seen: one more thing, one under the other, and back, one step at a time.
    @Test func aListIsMadeInAFewWords() async {
        let editor = EditorOnScreen(Self.list, corrections: .none), desk = Desk(editor, plans: Self.shut), more = "Lista de compras: arroz, feijão, leite e macarrão."
        await desk.say("Bota macarrão no final.")
        await desk.say("Põe um embaixo do outro.")
        #expect(editor.text == "Lista de compras:\narroz\nfeijão\nleite\nmacarrão", "\(desk.steps)")
        await desk.say("Volta como estava.")
        #expect(editor.text == more)
        await desk.say("Volta como estava.")
        #expect(editor.text == Self.list && desk.model.requests.isEmpty)
    }

    /// One word the model typed at the end is no text to be laid out: all that is there is.
    @Test func afterAWordAtTheEndItIsOfAllThatIsThere() async throws {
        let text = "Reunião na sexta. Levar o relatório.", more = text + " Macarrão", new = "Reunião na sexta.\nLevar o relatório.\nMacarrão"
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: ["press cmd+end\ntype \" Macarrão\" focused\ndone"], texts: [new])
        await desk.say("Bota macarrão no final.")
        #expect(editor.text == more, "\(desk.steps)")
        await desk.say("Põe um embaixo do outro.")
        #expect(editor.text == new && desk.model.requests.count == 2, "\(desk.steps) \(desk.notices)")
        #expect(try #require(desk.told(1)).contains(more))
    }

    /// A password in the list: nobody reads it, and it is as it was.
    @Test func aSecretStays() async {
        let text = "Senha do banco: Girassol#4471, arroz e leite"
        for said in ["Põe um embaixo do outro.", "Bota sal no final."] {
            let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: Self.shut)
            await desk.say(said)
            #expect(editor.text == text)
        }
    }

    /// A list the assistant typed is laid out where it is, and what comes before it stays.
    @Test func itsOwnListIsLaidOutToo() async {
        let editor = EditorOnScreen("Semana que vem", corrections: .none), desk = Desk(editor, plans: Self.shut, texts: ["sal\narroz\ncafé"])
        func text() -> String { editor.text.trimmingCharacters(in: .newlines) }
        await desk.say("Escreve uma lista de compras com sal, arroz e café.")
        #expect(text() == "Semana que vem\nsal\narroz\ncafé", "\(desk.steps)")
        await desk.say("Em ordem alfabética.")
        #expect(text() == "Semana que vem\narroz\ncafé\nsal" && desk.model.requests.count == 1, "\(desk.steps) \(desk.notices)")
        await desk.say("Em ordem alfabética.")
        #expect(desk.steps.isEmpty && desk.notices.contains(SpokenMessages.nothingToChange()))
        await desk.say("Volta como estava.")
        #expect(text() == "Semana que vem\nsal\narroz\ncafé" && desk.model.requests.count == 1)
    }

    // MARK: - With no name, right after

    /// The window that stays open takes them after any request about a text, and nothing else than before without one.
    @Test(arguments: ["Agora em inglês.", "Mais curto.", "Sem emoji.", "Põe um embaixo do outro.", "Um por linha.", "Em ordem alfabética.", "Tudo em maiúscula.", "Now in English."])
    func rightAfterTheNameIsNotNeeded(_ said: String) async {
        let editor = EditorOnScreen("oi ana, chego tarde hoje, me espera", corrections: .none), desk = Desk(editor, texts: ["Olá, Ana. Chegarei tarde hoje; por favor, me espere."])
        func goesOn() -> Bool? { desk.recent.conversation.goesOn(said, locale: "pt-BR", now: desk.time.source.now()) }
        #expect(goesOn() == nil)
        await desk.say("Deixa mais formal.")
        #expect(goesOn() == true)
        desk.time.advance(by: .seconds(60))
        #expect(goesOn() != true)
    }

    // MARK: - After the name

    private static func words(_ said: String) -> String? {
        let engine = FastPathEngine(), names = WakePhraseDetector(phrases: ["Versailles"], isOrder: { engine.isAnOrderHeardWrong($0) })
        guard case let .match(_, request) = names.evaluate(said, isFinal: true) else { return nil }
        return request
    }

    @Test(arguments: [
        "Versalhes, agora em inglês.", "Versailles, em espanhol.", "Versailles, mais curto.", "Versailles, mais educado.", "Versailles, sem emoji.", "Versailles, now in English.", "Versailles agora em inglês",
        "Versailles, um por linha.", "Versailles, em ordem alfabética.", "Versailles, tudo em maiúscula.", "Ei Versailles, agora em francês.", "Versailles, põe um embaixo do outro.", "Versailles, bota macarrão no final.",
    ])
    func aFewWordsAreACall(_ said: String) { #expect(Self.words(said) != nil) }

    @Test(arguments: [
        "Versailles em inglês se escreve igual", "Versalhes, agora em reforma, reabre em março", "Versailles, agora em inglês eu não sei falar", "Versailles em inglês", "Versailles, em obras até março", "Versailles, em francês é nome de cidade",
        "Versailles, sem palavras", "Versailles, sem visitantes desde maio", "Versailles, now in English translation at last",
    ])
    func talkAboutTheNameIsNone(_ said: String) { #expect(Self.words(said) == nil) }

    /// Over the sound of this Mac nothing is easier than it was.
    @Test func overSoundItIsNone() {
        let names = WakePhraseDetector(phrases: ["Versailles"])
        #expect(names.evaluate("Versailles, agora em inglês.", isFinal: true, overSound: true) == .noMatch)
    }

    @Test func calledByNameItIsOfTheTextThereIs() async {
        let text = "Oi Ana, chego tarde hoje, me espera.", new = "Hi Ana, I'll be late today, wait for me."
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: Self.shut, texts: [new])
        // Nobody told this gate whether the Mac was silent, so it asks before the text gives way.
        await desk.say("agora em inglês.", origin: .wakePhrase, approves: true)
        #expect(editor.text == new && desk.model.requests.count == 1, "\(desk.steps) \(desk.notices)")
    }

    /// What was seen: one change, and then the name and the language alone.
    @Test func calledByNameItGoesOnWithTheLastChange() async {
        let formal = "Olá, Ana. Chegarei tarde hoje; por favor, me espere.", english = "Hello, Ana. I will be late today; please wait for me."
        let editor = EditorOnScreen("oi ana, chego tarde hoje, me espera", corrections: .none), desk = Desk(editor, plans: Self.shut, texts: [formal, english])
        await desk.say("Deixa mais formal.")
        await desk.say("agora em inglês.", origin: .wakePhrase, approves: true)
        #expect(editor.text == english && desk.model.requests.count == 2, "\(desk.steps) \(desk.notices)")
        await desk.say("Volta como estava.")
        #expect(editor.text == formal)
    }

    /// With nothing there to change, the pill goes away and says nothing, as it did. So it does over a video.
    @Test func calledByNameWithNoTextNothingIsDone() async {
        for (editor, isOver) in [(EditorOnScreen("", corrections: .none), false), (EditorOnScreen("Oi Ana, chego tarde hoje.", corrections: .none), true)] {
            for said in ["agora em inglês.", "sem emoji.", "um por linha."] {
                let desk = Desk(editor, plans: Self.shut), before = editor.text
                await desk.say(said, origin: .wakePhrase, overSound: isOver)
                #expect(editor.text == before && desk.model.requests.isEmpty && desk.steps.isEmpty && desk.asked.isEmpty && desk.notices.isEmpty, "\(said) \(desk.notices)")
            }
        }
    }
}
