import Testing
@testable import VersaillesCore

/// The same text after the system corrected it while it was typed, and what is another text by then.
@Suite("A typed text, as the field holds it")
struct TypedTextTests {
    private static let poem = "o mar não guarda o que recebe,\ndevolve em espuma o que lhe damos.\ncada onda chega, beija a areia\ne volta, sem pressa, para o fundo."

    private static func kept(_ typed: String, _ value: String, _ corrections: TypedText.Corrections = .none) -> String? {
        TypedText.place(of: typed, in: value, allowing: corrections).map { String(decoding: Array(value.utf16)[$0], as: UTF16.self) }
    }

    /// What each correction of the system leaves, with something of the person's above and below.
    @Test(arguments: [
        (poem, "O mar não guarda o que recebe,\nDevolve em espuma o que lhe damos.\nCada onda chega, beija a areia\ne volta, sem pressa, para o fundo."),
        (poem, "O mar não guarda o que recebe,\r\nDevolve em espuma o que lhe damos.\r\nCada onda chega, beija a areia\r\nE volta, sem pressa, para o fundo."),
        (#"Ela disse "volto já" e não voltou"#, "Ela disse \u{201C}volto já\u{201D} e não voltou"),
        (#"Ela disse "volto já" e não voltou"#, "Ela disse «volto já» e não voltou"),
        ("o mar \"azul\"\ne a lua", "O mar \u{201C}azul\u{201D}\nE a lua"),
        ("It's what the sea doesn't say", "It\u{2019}s what the sea doesn\u{2019}t say"),
        ("Um dia -- talvez -- eu volte", "Um dia \u{2014} talvez \u{2014} eu volte"),
        ("Um dia -- talvez -- eu volte", "Um dia \u{2013} talvez \u{2013} eu volte"),
        ("Era uma vez... e outra", "Era uma vez\u{2026} e outra"),
        ("Acabou  começa outra coisa", "Acabou. Começa outra coisa"),
        ("Depois do fim\nde novo o mar 🌊 e a lua", "Depois do fim\nDe novo o mar 🌊 e a lua"),
    ])
    func whatTheSystemCorrectsIsStillTheText(_ typed: String, _ held: String) {
        #expect(Self.kept(typed, held) == held)
        #expect(Self.kept(typed, "Comprar pão\n\n" + held + "\n\nLigar pra Ana") == held)
        #expect(Self.kept(typed, "Comprar pão e leite\nAmanhã") == nil)
    }

    /// As it was typed, whatever is around it.
    @Test func withNothingCorrectedItIsTheTextItself() {
        #expect(Self.kept(Self.poem, "Título\n\n" + Self.poem + "\n") == Self.poem)
        #expect(Self.kept("\n" + Self.poem + "\n\n", Self.poem) == Self.poem, "the line breaks around it are of the field")
    }

    /// Somebody changed it: another line, a line less, a word in the middle, a number.
    @Test(arguments: TypedText.Corrections.all)
    func aLineChangedByHandIsAnotherText(_ corrections: TypedText.Corrections) {
        let lines = Self.poem.split(separator: "\n").map(String.init)
        for changed in [
            [lines[0], "leva embora o meu chapéu de palha", lines[2], lines[3]],
            [lines[0], lines[2], lines[3]],
            [lines[0], lines[1], "(isto é da Ana, não mexer)", lines[2], lines[3]],
            [lines[0], lines[1] + " E mais um verso meu aqui.", lines[2], lines[3]],
        ] {
            #expect(Self.kept(Self.poem, changed.joined(separator: "\n"), corrections) == nil, "\(changed)")
        }
        #expect(Self.kept("A reunião com a loja nova é às 10 da manhã de sexta", "A reunião com a loja nova é às 15 da manhã de sexta", corrections) == nil)
        #expect(Self.kept("Pago 120 reais por mês no aluguel da sala de cima", "Pago 1200 reais por mês no aluguel da sala de cima", corrections) == nil)
    }

    /// A letter put right by the person, or by the system a moment later, comes back as it is there now.
    @Test func aWordSpelledRightIsNotAnotherText() {
        let typed = "A chuva desce a rua devagar e lava o chao da praca", held = "A chuva desce a rua devagar e lava o chão da praca"
        #expect(Self.kept(typed, held) == nil)
        #expect(Self.kept(typed, held, .aWord) == held)
        #expect(Self.kept(typed, "A chuva desce a rua devagar e lava o chão da praça", .aWord) == nil, "two words are somebody's work")
        #expect(Self.kept(typed, "A chuva desce a rua devagar e lava o céu da praca", .aWord) == nil, "another word, not another spelling")
        #expect(Self.kept("Lava o chao", "Lava o chão", .aWord) == nil, "too short to tell")
    }

    /// A shortcut the person set up is written out as it is typed: what came of it is in the text, with the rest of the line.
    @Test func whatTheSystemWroteOutIsPartOfTheText() {
        let typed = "Oi Ana, omw e chego em dez minutos no portão", held = "Oi Ana, On my way! e chego em dez minutos no portão"
        #expect(Self.kept(typed, held, .justTyped(from: nil)) == held)
        #expect(Self.kept(typed, held, .aWord) == nil, "a moment later it may be the person's")
        #expect(Self.kept("Todos os direitos (c) da loja nova aqui", "Todos os direitos © da loja nova aqui", .justTyped(from: nil)) == "Todos os direitos © da loja nova aqui")
    }

    /// Where the cursor was, what is there is the text, however much of it was corrected and whatever is alike around it.
    @Test func whereItBeganSaysWhichOneItIs() {
        let typed = "voce viu a feira, abs, na praca", held = "Você viu a feira, Abraços a todos, na praça", above = "voce viu a feira, abs, na praca\n"
        #expect(Self.kept(typed, held, .justTyped(from: nil)) == nil)
        #expect(Self.kept(typed, held, .justTyped(from: 0)) == held)
        #expect(Self.kept(typed, above + "\n" + held + "\nfim", .justTyped(from: above.utf16.count)) == held, "the blank line before it is of the field")
        #expect(Self.kept(typed, held + "\n" + above, .justTyped(from: 3)) == typed, "elsewhere it is looked for as any other")
        #expect(Self.kept(typed, "Ligar pra Ana\n" + held, .justTyped(from: 0)) == nil)
        #expect(Self.kept(typed, held, .justTyped(from: 900)) == nil)
    }

    @Test func thereTwiceItSaysNothingOfWhichIsOurs() {
        #expect(Self.kept("e volta", "e volta\ne volta") == nil)
        #expect(Self.kept(Self.poem, Self.poem + "\n\n" + Self.poem.capitalizedLines) == Self.poem, "the one just as it was typed is the one")
        #expect(Self.kept(Self.poem, Self.poem.capitalizedLines + "\n\n" + Self.poem.capitalizedLines) == nil)
    }

    // MARK: - In pieces

    /// A list, one more line below it, a title above and a line put in the middle: one text, with the person's left out of it.
    @Test func whatIsTypedRightByItIsMoreOfTheSameText() {
        let list = "Toalha\nChapéu\nÁgua gelada", mine = "Comprar pão\n\n"
        func whole(_ value: String, _ piece: String) -> String? {
            guard let place = TypedText.place(of: piece, in: value, allowing: .none) else { return nil }
            return String(decoding: Array(value.utf16)[TypedText.whole(of: place, with: list, in: value)], as: UTF16.self)
        }
        #expect(whole(mine + list + "\nProtetor 🧴\n\nLigar pra Ana", "Protetor 🧴") == list + "\nProtetor 🧴")
        #expect(whole(mine + list + ", protetor", "protetor") == list + ", protetor" || whole(mine + list + ", protetor", ", protetor") == list + ", protetor")
        #expect(whole(mine + "Praia\n\n" + list, "Praia") == "Praia\n\n" + list)
        #expect(whole(mine + "Toalha\nChapéu\nProtetor\nÁgua gelada\nfim", "Protetor") == "Toalha\nChapéu\nProtetor\nÁgua gelada")
        #expect(whole(mine + list.replacingOccurrences(of: "Água gelada", with: "Água Gelada") + "\nProtetor", "Protetor") == "Toalha\nChapéu\nÁgua Gelada\nProtetor", "as the field holds it")
    }

    /// With anything of anybody else's between the two, and with the other one changed, it is a text of its own.
    @Test(arguments: [
        "Toalha\nChapéu\nÁgua gelada\nisto é meu\nProtetor", "Toalha\nboné do Rui\nÁgua gelada\nProtetor", "Chapéu\nÁgua gelada\nProtetor", "Protetor\nisto é meu\nToalha\nChapéu\nÁgua gelada",
        "Toalha\nChapéu\nProtetor",
    ])
    func whatIsApartIsATextOfItsOwn(_ value: String) {
        let place = TypedText.place(of: "Protetor", in: value, allowing: .none)
        #expect(place != nil && place.map { TypedText.whole(of: $0, with: "Toalha\nChapéu\nÁgua gelada", in: value) } == place)
    }

    @Test func aPieceOfAnotherWordIsNoText() {
        #expect(Self.kept("mar", "O Marcos") == nil)
        #expect(Self.kept("mar", "O Mar bravo") == "Mar")
        #expect(Self.kept("", "nada") == nil && Self.kept(" \n ", "nada") == nil && Self.kept("nada", "") == nil)
    }

    /// The new version takes the place of the corrected one, and of nothing else; a word changed by hand keeps it all.
    @Test func theCorrectedTextIsTheOneReplaced() {
        let held = "O mar não guarda o que recebe,\nDevolve em espuma o que lhe damos.\nCada onda chega, beija a areia\ne volta, sem pressa, para o fundo."
        let value = "Comprar pão\n" + held + "\nAté logo", place = TextPlacement.replacing(Self.poem).selection(in: value, selected: nil)
        #expect(place.foundText && String(decoding: Array(value.utf16)[place.range], as: UTF16.self) == held)
        let after = TextPlacement.after(Self.poem).selection(in: value, selected: nil)
        #expect(after.foundText && after.range == place.range.upperBound..<place.range.upperBound)
        let changed = value.replacingOccurrences(of: "espuma", with: "sal")
        let below = TextPlacement.replacing(Self.poem).selection(in: changed, selected: nil)
        #expect(!below.foundText && below.range == changed.utf16.count..<changed.utf16.count && below.before == "\n\n")
    }
}

private extension TypedText.Corrections {
    static let all: [TypedText.Corrections] = [.none, .aWord, .justTyped(from: nil), .justTyped(from: 0)]
}

private extension String {
    var capitalizedLines: String { split(separator: "\n").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "\n") }
}
