import Foundation
import Testing
@testable import VersaillesCore

/// Which list of a text is meant, and what is in it. Wherever a person would have to think, it is none, and the text model says.
@Suite("The list that is meant")
struct WhichListTests {
    private static let mail = "Oi Ana,\n\nPreciso de:\n- leite\n- arroz\n- café\n\nObrigado\nDavi", two = "Mercado:\n- leite\n- arroz\n\nFarmácia:\n- dipirona\n- gaze"

    /// `at`: the cursor is right after this. Nil when nobody knows where it is.
    private static func list(_ text: String, at said: String?) -> ListInText? {
        ListInText(text, near: said.flatMap { text.range(of: $0) }.map { let place = $0.upperBound.utf16Offset(in: text); return place..<place })
    }
    private static func layout(_ said: String) -> TextLayout? { FastPathEngine().writing(in: said, afterText: true)?.layout }

    // MARK: - Which one

    /// A thank-you and a name under a list are no list, wherever the cursor is.
    @Test(arguments: ["Oi Ana,", "- arroz", "Davi", nil]) func theOneInTheMiddleOfAMail(_ cursor: String?) {
        #expect(Self.list(Self.mail, at: cursor)?.adding(["macarrão"]) == Self.mail.replacingOccurrences(of: "- café", with: "- café\n- macarrão"))
    }

    @Test func theOneTheCursorIsIn() {
        #expect(Self.list(Self.two, at: "- leite")?.adding(["pão"]) == Self.two.replacingOccurrences(of: "- arroz", with: "- arroz\n- pão"))
        #expect(Self.list(Self.two, at: "Farmácia:")?.adding(["soro"]) == Self.two + "\n- soro")
        #expect(Self.list(Self.two + "\n", at: "- gaze\n")?.adding(["soro"]) == Self.two + "\n- soro\n", "on the line where the next one goes")
        // In none of them, and with nobody to say where it is.
        #expect(Self.list("Pra hoje\n\n" + Self.two, at: "Pra hoje") == nil && Self.list(Self.two, at: nil) == nil && ListInText.isIn(Self.two))
    }

    /// Short lines with something else in the text, a signature, and commas in the middle of a letter.
    @Test(arguments: [
        ("Num mail sem lista nenhuma.\n\nUm abraço\nDavi Moreno", "Davi Moreno"), ("Um abraço\nDavi Moreno", nil), ("Obrigado\nDavi", "Davi"), ("Thanks,\nJohn", nil), ("Te vejo lá.\n\nDavi Moreno\nVendas", nil),
        ("Traz arroz, feijão e leite.\n\nObrigado\nDavi", "Davi"), ("Oi Ana,\n\nleite\narroz\n\nBeijo", "leite"), ("Vi a Ana, a Bia e a Carla.\n\n- leite\n- arroz", "Carla."), ("A vida é bela.\n\u{2014} Clarice", "Clarice"),
    ])
    func isNotSure(_ text: String, _ cursor: String?) { #expect(Self.list(text, at: cursor)?.adding(["macarrão"]) == nil || text.contains("- leite") && Self.list(text, at: cursor)?.adding(["macarrão"]) == text + "\n- macarrão") }

    @Test func theSentenceTheCursorIsIn() {
        let text = "Oi Ana,\n\nCompra: arroz, feijão e leite.\n\nObrigado\nDavi"
        for cursor in ["feijão", "Davi", nil] { #expect(Self.list(text, at: cursor)?.adding(["sal"]) == text.replacingOccurrences(of: " e leite.", with: ", leite e sal."), "\(cursor ?? "-")") }
    }

    // MARK: - What is in it

    /// Whatever it says, a line with a mark is one of them.
    @Test func everyLineWithAMarkIsOneOfThem() throws {
        let text = "- pão\n- não esquecer o carvão\n- se der, vinho?\n- leite\n- arroz, do bom"
        #expect(ListInText(text)?.items.count == 5)
        #expect(Self.layout("numera os itens")?.of(text) == "1. pão\n2. não esquecer o carvão\n3. se der, vinho?\n4. leite\n5. arroz, do bom")
        #expect(Self.layout("em ordem alfabética")?.of(text) == "- arroz, do bom\n- leite\n- não esquecer o carvão\n- pão\n- se der, vinho?")
        #expect(ListInText("- arroz\n- feijão\n- ")?.adding(["sal"]) == "- arroz\n- feijão\n- sal", "the one they were about to write")
    }

    /// One under another of them, a line that goes on with the one above, and marks of two sorts.
    @Test(arguments: [
        "1. Mercado\n   1. arroz\n   2. feijão\n2. Farmácia\n   1. dipirona", "- Mercado\n  - arroz\n- Farmácia\n  - dipirona", "Mercado\n  arroz\n  feijão\nFarmácia\n  dipirona", "- pão\n  integral, do bom\n- leite",
        "- pão\nintegral\n- leite", "- arroz\n1. feijão\n2. leite", "- arroz\n\n- feijão\n\n- leite", "- pão\n- leite\n  desnatado, do bom", "- pão\n- leite\ndesnatado",
    ])
    func whatIsInItIsNotSure(_ text: String) {
        #expect(ListInText(text)?.adding(["fralda"]) == nil && ListInText.isIn(text))
        for said in ["em ordem alfabética", "numera os itens", "separado por vírgula"] { #expect(Self.layout(said)?.of(text) == nil, "\(said)") }
    }

    /// One more thing that a model puts in leaves none of the others out.
    @Test(arguments: ["Bota sal no final.", "Adiciona sal na lista.", "e sal também"]) func noneOfTheOthersIsLeftOut(_ said: String) {
        let old = "Oi Ana,\n\nTraz arroz, feijão e leite.\n\nObrigado\nDavi", intent = TextIntent(said) ?? .revise
        #expect(!TextChange.loses(old, in: old.replacingOccurrences(of: " e leite", with: ", leite e sal"), for: intent, said: said))
        #expect(TextChange.loses(old, in: old.replacingOccurrences(of: "feijão e leite", with: "leite e sal"), for: intent, said: said))
    }

    /// The model that writes them again keeps each one under its own.
    @Test func theLevelsStay() {
        let old = "- Mercado\n  - leite\n  - arroz\n- Farmácia\n  - gaze"
        for (new, isTheSame) in [("- Farmácia\n  - gaze\n- Mercado\n  - arroz\n  - leite", true), ("1. Mercado\n   1.1. leite\n   1.2. arroz\n2. Farmácia\n   2.1. gaze", true),
                                 ("- arroz\n- Farmácia\n- gaze\n- leite\n- Mercado", false), ("- Mercado\n  - gaze\n  - leite\n- Farmácia\n  - arroz", false)] {
            #expect(TextChange.loses(old, in: new, for: .revise, said: "coloca em ordem alfabética") != isTheSame, "\(new)")
        }
        #expect(!TextChange.loses(old, in: old + "\n  - soro", for: .add, said: "bota soro no final"))
        #expect(TextChange.loses(old, in: "- Mercado\n- leite\n- arroz\n- Farmácia\n- gaze\n- soro", for: .add, said: "bota soro no final"))
    }

    /// "Comprar" is of all of them. Where it may be, and nobody can tell, it is left to the model.
    @Test(arguments: [
        ("comprar pão, leite e arroz", "comprar arroz, leite e pão"), ("Traz pão, leite integral e arroz.", "Traz arroz, leite integral e pão."), ("Buy rice, beans and milk.", "Buy beans, milk and rice."), ("comprei pão, leite e arroz", "comprei arroz, leite e pão"),
        ("lavar o carro, buscar a Bia e pagar a luz", "buscar a Bia, lavar o carro e pagar a luz"), ("pão, leite e arroz", "arroz, leite e pão"), ("Compras: pão integral, leite e arroz.", "Compras: arroz, leite e pão integral."),
    ])
    func whatIsOfThemAllStaysFirst(_ text: String, _ wanted: String) { #expect(Self.layout("em ordem alfabética")?.of(text) == wanted) }

    @Test(arguments: ["reunião com Ana, Bruno e Carla", "suco de uva, limão e manga", "quero pão, leite e arroz", "agendar luz, água e gás", "arroz integral, leite e café", "comprar pão, leite e lavar o carro", "Levar: suco de uva, limão e manga"])
    func whatMayBeOfThemAll(_ text: String) {
        #expect(Self.layout("em ordem alfabética")?.of(text) == nil && Self.layout("numera")?.of(text) == nil && ListInText(text)?.adding(["sal"], atTheTop: true) == nil)
        #expect(ListInText(text)?.adding(["sal"]) != nil, "at the end there is no doubt")
    }

    @Test func oneMoreGoesAfterWhatIsOfThemAll() {
        #expect(ListInText("comprar pão, leite e arroz")?.adding(["sal"], atTheTop: true) == "comprar sal, pão, leite e arroz")
        #expect(Self.layout("um por linha")?.of("comprar pão, leite e arroz") == nil)
        // And what is said at the end may be of them all too.
        #expect(ListInText("Levar gelo, carvão e pão na sexta")?.adding(["sal"]) == nil && ListInText("Compras: arroz, feijão e leite de coco.")?.adding(["sal"]) == "Compras: arroz, feijão, leite de coco e sal.")
    }

    // MARK: - No things

    /// A goodbye, a thank-you and a greeting go in no list.
    @Test(arguments: [
        "coloca obrigado no final", "coloca beijos no final", "põe muito obrigada no final", "bota abraços no fim", "põe bom dia no começo", "coloca atenciosamente no final", "põe até amanhã no final", "bota valeu no final", "escreve tchau no final",
        "put thanks at the end", "add best regards at the end", "put good morning at the top", "add see you tomorrow at the end", "põe por favor no final", "bota feliz natal no final",
    ])
    func aGoodbyeIsNoItem(_ said: String) { #expect(FastPathEngine().addition(in: said) == nil) }

    // MARK: - The first line

    /// With no mark, no name and nothing else to tell, the first line may be what the list is called, in small letters too.
    @Test(arguments: ["compras\nsal\narroz", "churrasco\ncarne\ncarvão", "Compras\nsal\narroz", "sal\narroz\ncafé"])
    func theFirstLineMayBeItsName(_ text: String) {
        for said in ["em ordem alfabética", "numera os itens", "põe em tópicos"] { #expect(Self.layout(said)?.of(text) == nil && Self.layout(said)?.fits(text) == true) }
        #expect(ListInText(text)?.adding(["café preto"], atTheTop: true) == nil && ListInText(text)?.adding(["café preto"]) == text + "\ncafé preto")
        // What the assistant wrote itself has no name but one in capitals.
        #expect((Self.layout("em ordem alfabética")?.of(text, isOwn: true) != nil) == (text.first?.isLowercase == true))
    }

    // MARK: - One more, right after another

    @Test(arguments: [
        ("e café também", ["café"]), ("ah, e sal", ["sal"]), ("e duas caixas de leite", ["duas caixas de leite"]), ("e tomate, cebola e alho", ["tomate", "cebola", "alho"]), ("leite também, por favor", ["leite"]),
        ("bota sal também", ["sal"]), ("coloca aí também o fermento", ["fermento"]), ("and two lemons too", ["two lemons"]), ("and some cheese", ["cheese"]), ("Versailles, e pão de forma", ["pão de forma"]),
    ])
    func oneMoreNeedsNoVerb(_ said: String, _ items: [String]) {
        let engine = FastPathEngine()
        #expect(engine.addition(in: said) == nil)
        for earlier in ["Bota macarrão no final.", "e café também", "Põe um embaixo do outro.", "add pasta to the list"] { #expect(engine.addition(in: said, after: earlier)?.added?.items == items, "\(earlier)") }
        for earlier in ["Abre o Notas.", "Escreve um poema.", "Que horas são?"] { #expect(engine.addition(in: said, after: earlier) == nil, "\(earlier)") }
    }

    @Test(arguments: [
        "e liga a luz", "e abre o Notas", "e queijo e liga a luz", "e pronto", "e chega", "e é isso", "and done", "and that's all", "e eu também", "e você", "e amanhã", "e na sexta", "e o próximo", "e a música", "e obrigado", "e comprei café também",
        "e café?", "e que horas são", "and turn it up", "e vamos embora",
    ])
    func whatIsNoThing(_ said: String) { #expect(FastPathEngine().addition(in: said, after: "Bota macarrão no final.") == nil) }

    @Test func aGreetingIsNoneAndACandleIs() {
        let engine = FastPathEngine()
        for thing in ["vela de parabéns", "bom bril", "boa mortadela", "cartão de feliz aniversário"] { #expect(engine.addition(in: "Bota \(thing) no final.")?.added?.items == [thing], "\(thing)") }
        #expect(ListInText("Festa:\n\n- vela")?.adding(["bolo"]) == "Festa:\n\n- vela\n- bolo")
    }

    // MARK: - A name and a comma

    /// "Local: Rua Augusta, centro" is read as a list only with the cursor in it, and an address or who comes at what time never is.
    @Test func aCommaAfterANameMayBeOfAnAddress() {
        let text = "Oi Ana,\n\nLocal: Rua Augusta, centro\n\nTe espero lá"
        #expect(ListInText(text) == nil && Self.list(text, at: "Te espero lá") == nil && ListInText.isIn(text))
        #expect(Self.list(text, at: "centro")?.adding(["sala 2"]) == text.replacingOccurrences(of: "centro", with: "centro, sala 2"))
        for text in ["Endereço: Rua Augusta, 120", "Reunião: Ana, Bruno e Carla às dez, sala 2"] { #expect(ListInText(text) == nil && !ListInText.isIn(text), "\(text)") }
    }

    /// Thousands of sentences with commas, and one list with marks.
    @Test func aLongNoteOfSentencesHasOneList() {
        let text = (0..<3_000).map { $0 % 4 == 3 ? "" : "linha comum número \($0), com vírgula e mais nada." }.joined(separator: "\n") + "\n\nCompras:\n- arroz\n- leite"
        #expect(ListInText(text)?.items == ["arroz", "leite"])
    }
}
