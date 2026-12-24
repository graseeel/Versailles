import Foundation
import Testing
@testable import VersaillesCore

/// A list in a sentence or in lines gets one more thing, and is laid out another way, with the words that are there.
@Suite("A list in a text")
struct ListInTextTests {
    @Test(arguments: [
        ("Lista de compras: arroz, feijão e leite.", ["macarrão"], "Lista de compras: arroz, feijão, leite e macarrão."),
        ("arroz, feijão e leite", ["macarrão"], "arroz, feijão, leite e macarrão"), ("Arroz, Feijão, Leite", ["macarrão"], "Arroz, Feijão, Leite, Macarrão"),
        ("Compras: arroz e feijão", ["pão de queijo"], "Compras: arroz, feijão e pão de queijo"), ("Ligar pro banco, lavar o carro e buscar a Bia", ["sacar"], "Ligar pro banco, lavar o carro, buscar a Bia e sacar"),
        ("Comprei arroz, feijão e 2 kg de batata!", ["sal"], "Comprei arroz, feijão, 2 kg de batata e sal!"),
        ("Rice, beans, and milk.", ["pasta"], "Rice, beans, milk, and pasta."), ("To buy: rice, beans and milk", ["pasta", "salt"], "To buy: rice, beans, milk, pasta and salt"),
        ("Convidados: Ana; Caio; Bia", ["Davi"], "Convidados: Ana; Caio; Bia; Davi"), ("Festa no sábado!\nLevar: gelo, carvão e pão.\n", ["copos"], "Festa no sábado!\nLevar: gelo, carvão, pão e copos.\n"),
        ("arroz\nfeijão\nleite", ["macarrão"], "arroz\nfeijão\nleite\nmacarrão"), ("Arroz\nFeijão\n", ["macarrão", "sal"], "Arroz\nFeijão\nMacarrão\nSal\n"),
        ("Compras:\n- arroz\n- feijão", ["sal"], "Compras:\n- arroz\n- feijão\n- sal"), ("Compras:\narroz", ["sal"], "Compras:\narroz\nsal"),
        ("1. acordar\n2. correr", ["dormir"], "1. acordar\n2. correr\n3. dormir"), ("Fazer hoje\n\u{2022} ligar pro banco\n\u{2022} lavar o carro", ["buscar a Bia"], "Fazer hoje\n\u{2022} ligar pro banco\n\u{2022} lavar o carro\n\u{2022} buscar a Bia"),
        ("- [x] arroz\n- [x] sal", ["café"], "- [x] arroz\n- [x] sal\n- [ ] café"),
    ])
    func oneMoreGoesIn(_ text: String, _ new: [String], _ wanted: String) { #expect(ListInText(text)?.adding(new) == wanted) }

    @Test(arguments: [
        ("Compras: arroz, feijão e leite.", "Compras: sal, arroz, feijão e leite."), ("Compras:\n- arroz\n- feijão", "Compras:\n- sal\n- arroz\n- feijão"), ("1) ler\n2) correr", "1) sal\n2) ler\n3) correr"),
    ])
    func andGoesFirst(_ text: String, _ wanted: String) { #expect(ListInText(text)?.adding(["sal"], atTheTop: true) == wanted) }

    /// A sentence has commas for other things, and a text in lines is no list either.
    @Test(arguments: [
        "Reunião na sexta às dez, levar o relatório.", "Oi Ana, tudo bem?", "Fui à feira, comprei pão, voltei pra casa e dormi.", "Dormi cedo, acordei tarde e comi pão.", "Cheguei cedo hoje.", "O mar dorme.\nA lua sobe.\nTudo cala.",
        "Ele veio, mas não ficou, e ela saiu.", "", "macarrão", "Vou lá. Arroz, feijão e leite.", "Você quer arroz, feijão ou leite?", "Reunião às 15:30 com Ana e Bia", "Oi, Ana, tudo bem",
        "Prezada Ana,\n\nEnvio o relatório amanhã.", "Chego às dez, levo o bolo e o suco.", "Ana: levo o bolo, faço um café e trago as bebidas", "Local: escritório", "Nome: Ana\nIdade: 10",
        "I bring the cake, the juice and the plates",
    ])
    func anyOtherTextIsNone(_ text: String) { #expect(ListInText(text) == nil) }

    /// "Bota o arroz no final", with rice in it, moves the rice.
    @Test func whatIsThereDoesNotGoInAgain() {
        #expect(ListInText("arroz, feijão e leite")?.adding(["Feijao"]) == nil && ListInText("arroz\nfeijão")?.adding([]) == nil)
        // Nobody knows whether the first line is the name of the list.
        #expect(ListInText("Compras\nArroz\nFeijão")?.adding(["Sal"], atTheTop: true) == nil)
        #expect(ListInText("Arroz, feijão e leite")?.adding(["sal"], atTheTop: true) == nil)
        #expect(ListInText("Lista: arroz e leite.")?.adding(["Mercado"], atTheTop: true) == nil)
        #expect(ListInText("Vêm: Ana e Rui.")?.adding(["Bia"], atTheTop: true) == "Vêm: Bia, Ana e Rui.")
    }

    private static func layout(_ said: String) -> TextLayout? { FastPathEngine().writing(in: said, afterText: true)?.layout }

    @Test(arguments: [
        ("põe um embaixo do outro", "Lista de compras: arroz, feijão e leite.", "Lista de compras:\narroz\nfeijão\nleite"), ("um por linha", "arroz, feijão, leite e sal", "arroz\nfeijão\nleite\nsal"),
        ("one per line", "Rice, beans, and milk.", "Rice\nbeans\nmilk"), ("em tópicos", "Levar: gelo e pão", "Levar:\n- gelo\n- pão"), ("numera os itens", "Compras:\n- sal\n- arroz", "Compras:\n1. sal\n2. arroz"),
        ("em ordem alfabética", "Compras: leite, arroz e açúcar.", "Compras: açúcar, arroz e leite."), ("sort it alphabetically", "- milk\n- beans\n- rice", "- beans\n- milk\n- rice"),
        ("coloca em ordem alfabética", "1. pão\n2. café\n3. água", "1. água\n2. café\n3. pão"), ("em ordem alfabética", "- [x] pão\n- [ ] café", "- [ ] café\n- [x] pão"),
        ("separado por vírgula", "Compras:\n- arroz\n- sal", "Compras: arroz, sal"), ("junta tudo numa linha só", "arroz\nfeijão\nsal", "arroz, feijão, sal"), ("tudo em maiúscula", "Oi, Ana. Chego às dez.", "OI, ANA. CHEGO ÀS DEZ."),
        ("in lowercase", "OI ANA", "oi ana"), ("em ordem alfabética um por linha", "sal, arroz e café", "arroz\ncafé\nsal"),
    ])
    func theSameWordsAnotherWay(_ said: String, _ text: String, _ wanted: String) { #expect(Self.layout(said)?.of(text) == wanted) }

    /// The model does what the words that are there are not enough for.
    @Test(arguments: [
        ("em ordem alfabética", "Leite, arroz e sal"), ("em ordem alfabética", "Compras\nSal\nArroz"), ("numera", "- [x] sal\n- [ ] arroz"), ("um por linha", "Cheguei cedo. Fiz o almoço. Dormi."),
        ("tudo em maiúscula", "Veja https://exemplo.com/Abc"), ("um por linha", "Feira: pão e leite\nMercado: sal e arroz"),
    ])
    func isLeftToTheModel(_ said: String, _ text: String) {
        #expect(Self.layout(said) != nil && Self.layout(said)?.of(text) == nil && Self.layout(said)?.fits(text) == true)
    }

    /// Of a list laid out another way the model may leave out nothing, and make up nothing.
    @Test(arguments: [
        ("Lista de compras:\n- Arroz\n- Feijão\n- Leite", true), ("Lista de compras:\n1. arroz\n2. feijão\n3. leite", true), ("Lista de compras: feijão, leite, arroz.", true),
        ("Lista de compras:\narroz\nfeijão", false), ("Lista de compras:\narroz\nfeijão\nleite\novos", false), ("Lista de compras:\narroz\nfeijão\nqueijo", false),
    ])
    func eachThingStays(_ new: String, _ isTheSame: Bool) {
        let old = "Lista de compras: arroz, feijão e leite."
        for said in ["põe um embaixo do outro", "coloca em ordem alfabética"] {
            #expect(TextChange.loses(old, in: new, for: TextIntent(said), said: said) != isTheSame)
            #expect((TextChange.fit(new, over: old, for: TextIntent(said), said: said) == .inItsPlace) == isTheSame)
        }
    }
}
