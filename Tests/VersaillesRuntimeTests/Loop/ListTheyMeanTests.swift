import Foundation
import Testing
@testable import VersaillesCore
@testable import VersaillesRuntime

@Suite("The list they mean, by voice")
struct ListTheyMeanTests {
    private static let shut = ["say \"no\"\nend"]
    private static let mail = "Oi Ana,\n\nPreciso de:\n- leite\n- arroz\n- café\n\nObrigado\nDavi"

    // MARK: - One after another

    @Test(arguments: [
        ("Compras: arroz, feijão e leite.", "Compras: arroz, feijão, leite, macarrão, sal, açúcar, café e pão."), ("arroz\nfeijão\nleite", "arroz\nfeijão\nleite\nmacarrão\nsal\naçúcar\ncafé\npão"),
        ("Compras:\n1. arroz\n2. leite", "Compras:\n1. arroz\n2. leite\n3. macarrão\n4. sal\n5. açúcar\n6. café\n7. pão"),
    ])
    func asManyAsTheySay(_ text: String, _ wanted: String) async {
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: Self.shut)
        for said in ["Bota macarrão no final.", "Bota sal no final.", "Adiciona açúcar.", "E café também.", "coloca pão na lista"] { await desk.say(said) }
        #expect(editor.text == wanted && desk.model.requests.isEmpty && desk.asked.isEmpty, "\(editor.text) \(desk.steps) \(desk.notices)")
        await desk.say("Volta como estava.")
        #expect(!editor.text.contains("pão") && editor.text.contains("café"), "\(editor.text)")
    }

    @Test func inEnglishToo() async {
        let editor = EditorOnScreen("To buy: rice, beans, and milk.", corrections: .none), desk = Desk(editor, plans: Self.shut)
        for said in ["Add pasta to the list.", "and salt too", "Put coffee at the end."] { await desk.say(said, locale: "en-US") }
        #expect(editor.text == "To buy: rice, beans, milk, pasta, salt, and coffee." && desk.model.requests.isEmpty, "\(editor.text) \(desk.notices)")
    }

    /// It was laid out in between, and it is the same list.
    @Test func afterItIsLaidOutToo() async {
        let editor = EditorOnScreen("Compras: sal, feijão e leite.", corrections: .none), desk = Desk(editor, plans: Self.shut)
        for said in ["Bota macarrão no final.", "Põe um embaixo do outro.", "Bota pão no final.", "E café também.", "Em ordem alfabética.", "Adiciona alho."] { await desk.say(said) }
        #expect(editor.text == "Compras:\ncafé\nfeijão\nleite\nmacarrão\npão\nsal\nalho" && desk.model.requests.isEmpty, "\(editor.text) \(desk.notices)")
    }

    /// The assistant wrote it below what is theirs: it takes one more, and is still what comes next is about.
    @Test func inAListOfItsOwnToo() async {
        let editor = EditorOnScreen("Semana que vem", corrections: .none), desk = Desk(editor, plans: Self.shut, texts: ["sal\narroz\ncafé", "sal\npão"])
        func text() -> String { editor.text.trimmingCharacters(in: .newlines) }
        await desk.say("Escreve uma lista de compras com sal, arroz e café.")
        await desk.say("Bota pão no final.")
        await desk.say("E alho também.")
        #expect(text() == "Semana que vem\nsal\narroz\ncafé\npão\nalho" && desk.model.requests.count == 1, "\(desk.steps) \(desk.notices)")
        await desk.say("Mais curto.")
        #expect(text() == "Semana que vem\nsal\npão", "\(desk.steps) \(desk.notices)")
    }

    /// With no name, only right after something went in the list.
    @Test(arguments: ["E café também.", "e sal", "E o papel higiênico também.", "and coffee too"])
    func rightAfterOneTheNameIsNotNeeded(_ said: String) async {
        let editor = EditorOnScreen("Compras: arroz, feijão e leite.", corrections: .none), desk = Desk(editor, plans: Self.shut)
        func goesOn(_ said: String) -> Bool? { desk.recent.conversation.goesOn(said, locale: "pt-BR", now: desk.time.source.now()) }
        #expect(goesOn(said) != true)
        await desk.say("Bota macarrão no final.")
        #expect(goesOn(said) == true)
        for other in ["E eu também.", "E você?", "e amanhã", "E a Bia também.", "E comprei café também.", "E um abraço.", "E liga a luz.", "Põe a mesa também."] { #expect(goesOn(other) != true, "\(other)") }
        desk.time.advance(by: .seconds(40))
        #expect(goesOn(said) != true)
    }

    // MARK: - Which one

    /// Wherever the cursor is in a letter with one list, it goes there and not under the signature.
    @Test(arguments: [nil, "Oi Ana,", "- leite", "Davi"]) func theOneInTheLetter(_ place: String?) async {
        for (said, wanted) in [("Bota macarrão no final.", "- leite\n- arroz\n- café\n- macarrão"), ("Coloca em ordem alfabética.", "- arroz\n- café\n- leite"), ("numera os itens", "1. leite\n2. arroz\n3. café")] {
            let editor = EditorOnScreen(Self.mail, corrections: .none), desk = Desk(editor, plans: Self.shut)
            if let place { editor.click(after: place) } else { editor.goToTheTop() }
            await desk.say(said)
            #expect(editor.text == Self.mail.replacingOccurrences(of: "- leite\n- arroz\n- café", with: wanted) && desk.model.requests.isEmpty, "\(editor.text) \(desk.notices)")
        }
    }

    @Test func ofTwoTheOneTheCursorIsIn() async {
        let text = "Mercado:\n- pão\n- leite\n\nFarmácia:\n- soro\n- gaze\n\nVolto às seis."
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: Self.shut)
        editor.click(after: "- pão")
        await desk.say("Bota sal no final.")
        #expect(editor.text == text.replacingOccurrences(of: "- leite", with: "- leite\n- sal") && desk.model.requests.isEmpty, "\(editor.text) \(desk.notices)")
        editor.click(after: "- gaze")
        await desk.say("Em ordem alfabética.")
        #expect(editor.text == "Mercado:\n- pão\n- leite\n- sal\n\nFarmácia:\n- gaze\n- soro\n\nVolto às seis." && desk.model.requests.isEmpty, "\(editor.text) \(desk.notices)")
    }

    /// With nothing said before.
    @Test func ofTwoOnlyThatOneIsPutInOrder() async {
        let editor = EditorOnScreen("Mercado:\n- pão\n- leite\n\nFarmácia:\n- soro\n- gaze", corrections: .none), desk = Desk(editor, plans: Self.shut)
        editor.click(after: "- leite")
        await desk.say("Em ordem alfabética.")
        #expect(editor.text == "Mercado:\n- leite\n- pão\n\nFarmácia:\n- soro\n- gaze" && desk.model.requests.isEmpty, "\(editor.text) \(desk.notices)")
    }

    /// In doubt the text model reads all of it.
    @Test(arguments: [
        ("Bota sal no final.", "Mercado:\n- pão\n- leite\n\nFarmácia:\n- soro\n- gaze\n\nVolto às seis.", "Mercado:\n- pão\n- leite\n- sal\n\nFarmácia:\n- soro\n- gaze\n\nVolto às seis."),
        ("Bota sal no final.", "1. Mercado\n   1. arroz\n   2. feijão\n2. Farmácia\n   1. soro", "1. Mercado\n   1. arroz\n   2. feijão\n   3. sal\n2. Farmácia\n   1. soro"),
        ("Põe um embaixo do outro.", "Oi Ana,\n\nTraz arroz, feijão e leite.\n\nObrigado\nDavi", "Oi Ana,\n\nTraz:\narroz\nfeijão\nleite\n\nObrigado\nDavi"),
    ])
    func inDoubtTheTextModelReadsItAll(_ said: String, _ text: String, _ new: String) async throws {
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: Self.shut, texts: [new])
        await desk.say(said)
        #expect(editor.text == new && desk.model.requests.count == 1, "\(editor.text) \(desk.steps) \(desk.notices)")
        #expect(try #require(desk.told(0)).contains(text))
        await desk.say("Volta como estava.")
        #expect(editor.text == text)
    }

    /// Under another one, or gone: the text stays as it was.
    @Test(arguments: [
        ("Em ordem alfabética.", "1. arroz\n2. Farmácia\n3. feijão\n4. Mercado\n5. soro"), ("Em ordem alfabética.", "1. Farmácia\n   1. arroz\n2. Mercado\n   1. feijão\n   2. soro"),
        ("Bota sal no final.", "1. Mercado\n   1. arroz\n2. Farmácia\n   1. soro\n   2. sal"), ("Bota sal no final.", "1. Mercado\n2. arroz\n3. feijão\n4. Farmácia\n5. soro\n6. sal"),
    ])
    func aModelThatMixesTheLevelsTypesNothing(_ said: String, _ new: String) async {
        let text = "1. Mercado\n   1. arroz\n   2. feijão\n2. Farmácia\n   1. soro"
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: Self.shut, texts: [new, new])
        await desk.say(said)
        #expect(editor.text == text && desk.notices.contains(SpokenMessages.newTextLeftSomeOut()), "\(editor.text) \(desk.notices)")
    }

    /// It puts the new one in, and leaves another out.
    @Test func aModelThatLosesOneTypesNothing() async {
        let text = "Mercado:\n- pão\n- leite\n- arroz\n\nFarmácia:\n- soro\n- gaze\n\nVolto às seis.", new = text.replacingOccurrences(of: "- gaze", with: "- sal")
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: Self.shut, texts: [new, new])
        await desk.say("Bota sal no final.")
        #expect(editor.text == text && desk.notices.contains(SpokenMessages.newTextLeftSomeOut()), "\(editor.text) \(desk.notices)")
    }

    // MARK: - What is no thing, and what may be its name

    @Test(arguments: [("Coloca obrigado no final.", "Obrigado"), ("Coloca beijos no final.", "Beijos"), ("bota abraços no final", "Abraços"), ("bota bom dia no começo", "Bom dia")])
    func aGoodbyeIsNoThingOfTheList(_ said: String, _ typed: String) async {
        let text = "Traz arroz, feijão e leite."
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: ["press cmd+end\ntype \"\\n\(typed)\" focused\ndone"])
        await desk.say(said)
        #expect(editor.text == text + "\n" + typed && desk.model.requests.count == 1, "\(editor.text) \(desk.steps)")
    }

    @Test(arguments: [
        ("Em ordem alfabética.", "compras\nsal\narroz", "compras\narroz\nsal"), ("numera os itens", "compras\nsal\narroz", "compras\n1. sal\n2. arroz"), ("Bota café no começo.", "compras\nsal\narroz", "compras\ncafé\nsal\narroz"),
        ("Em ordem alfabética.", "reunião com Ana, Bruno e Carla", "reunião com Ana, Bruno e Carla."), ("Bota sal no começo.", "arroz integral, leite e café", "sal, arroz integral, leite e café"),
    ])
    func whatMayBeOfThemAllIsForTheTextModel(_ said: String, _ text: String, _ new: String) async {
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: Self.shut, texts: [new])
        await desk.say(said)
        #expect(editor.text == new && desk.model.requests.count == 1, "\(editor.text) \(desk.notices)")
    }

    // MARK: - A draft in view

    /// Called by its name, with the focus somewhere else: the one draft in view is what is to change, and the model is told what it holds.
    @Test(arguments: [("agora em inglês.", "oi ana, chego tarde hoje"), ("mais curto.", "oi ana, chego tarde hoje"), ("em ordem alfabética.", "Compras:\n- sal\n- arroz")])
    func aDraftInViewIsATextToo(_ said: String, _ text: String) async throws {
        let editor = EditorOnScreen(text, corrections: .none), desk = Desk(editor, plans: ["done"])
        editor.focus(on: nil)
        await desk.say(said, origin: .wakePhrase, approves: true)
        #expect(desk.model.requests.count == 1, "\(desk.steps) \(desk.notices)")
        #expect(desk.told(0)?.contains(text) == true)
    }
}
