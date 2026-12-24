import Foundation
import Testing
@testable import VersaillesCore

/// What a request lets go of a text of the person's, and what a new version leaves out of it.
@Suite("A text of the person's, and its new version")
struct TextChangeTests {
    // MARK: - What is asked

    @Test(arguments: [
        ("Apaga a última estrofe.", TextIntent.erase), ("tira o emoji", .erase), ("Limpa o texto", .erase), ("remove the last line", .erase),
        ("Take out the second paragraph", .erase), ("leave out the date", .erase), ("lose the emoji", .erase), ("get rid of the title", .erase),
        ("Deixa só a primeira linha", .erase), ("keep only the title", .erase), ("leave just the date", .erase),
        ("Coloca sexta onde tá amanhã", .revise), ("put Friday where it says Monday", .revise), ("Bota sexta no lugar de amanhã", .revise), ("põe Ana em vez de Rui", .revise), ("put Friday in place of Monday", .revise), ("use Friday instead of Monday", .revise),
        ("Mais curto", .shorten), ("Encurta isso", .shorten), ("resume o texto", .shorten), ("corta pela metade", .shorten), ("com menos palavras", .shorten),
        ("Make it shorter", .shorten), ("Shorter.", .shorten), ("trim it", .shorten), ("with less words", .shorten),
        ("Traduz pro inglês", .translate), ("Agora em inglês.", .translate), ("Não, em português mesmo.", .translate), ("passa para o espanhol", .translate),
        ("translate it", .translate), ("now in French", .translate), ("turn it into Spanish", .translate),
        ("Acrescenta protetor solar", .add), ("Põe o título conta do jantar.", .add), ("Põe um solzinho no começo.", .add), ("inclui a data", .add),
        ("Add a title: Quarterly review.", .add), ("Add sunscreen.", .add), ("put a heart at the end", .add),
        ("Troca amanhã por sexta.", .revise), ("corrige o texto", .revise), ("deixa mais formal", .revise), ("mais educado", .revise), ("Muda o tom", .revise),
        ("Make it friendlier.", .revise), ("fix the typos", .revise), ("swap Monday for Friday", .revise), ("reescreve de novo", .revise), ("a bit more polite", .revise),
    ])
    func whatIsAskedOfTheTextIsRead(_ said: String, _ intent: TextIntent) { #expect(TextIntent(said) == intent) }

    /// Another text, or the very words to write or to send: whatever they tell of, what is there is not to change.
    @Test(arguments: [
        "Escreve um texto em inglês", "faz um resumo do texto", "escreva um poema mais curto", "faz uma lista do que tirar da mala", "acrescenta uma lista de compras",
        "Escreve em inglês que a loja abriu", "escreve que o texto ficou mais curto", "digita apaga a luz da sala", "manda que eu traduzo amanhã",
        "responde pra Ana trocar a data", "Você pode escrever que eu mudei o título?", "anota trocar a lâmpada",
        "Write a text in Spanish", "write a shorter story", "write that I will fix it tomorrow", "type delete the old one", "tell Ana to change the date",
        "reply that the title is in English", "make a list of what to remove",
    ])
    func newWordsChangeNothingThatIsThere(_ said: String) { #expect(TextIntent(said) == nil) }

    @Test(arguments: ["Que horas são?", "abre as notas", "é isso", "de novo", "what time is it", "open the notes", ""])
    func theRestAsksNothingOfAText(_ said: String) { #expect(TextIntent(said) == nil) }

    // MARK: - What is lost

    private static let note = "Feira de sábado\nLevar a caixa de plantas e a mesa dobrável.\nChegar antes das sete, porque a rua fecha.\nO Rui traz o troco e as sacolas de papel."

    /// One line, and even half of them, of a text nobody asked to make shorter.
    @Test(arguments: [TextIntent.revise, .translate, .add, nil])
    func aPieceLeftOutIsLost(_ intent: TextIntent?) {
        #expect(TextChange.loses(Self.note, in: "Feira de sábado", for: intent))
        #expect(TextChange.loses(Self.note, in: "O resto do texto continua igual.", for: intent))
        #expect(TextChange.loses(Self.note, in: "", for: intent) && TextChange.loses(Self.note, in: " \n", for: intent))
        #expect(!TextChange.loses(Self.note, in: Self.note, for: intent))
        #expect(!TextChange.loses("", in: "Feira", for: intent) && !TextChange.loses(" \n ", in: "", for: intent))
    }

    @Test func aLineOfItsOwnMayNotGoEither() {
        let lines = Self.note.split(separator: "\n").map(String.init)
        for index in 1..<lines.count {
            var some = lines
            some.remove(at: index)
            #expect(TextChange.loses(Self.note, in: some.joined(separator: "\n"), for: .revise), "line \(index)")
        }
        #expect(TextChange.loses("Pão\nLeite\nOvos\nCafé", in: "Pão\nOvos\nCafé", for: .revise), "an item of a list")
        #expect(!TextChange.loses("oi ana\nvaleu, beijo\nrui", in: "Olá, Ana.\nAgradeço, até breve.\nRui", for: .revise), "short lines, all said in other words")
    }

    /// The same things told in another way, a word swapped, a letter put right.
    @Test(arguments: [
        "Feira de domingo\nLevar a caixa de plantas e a mesa dobrável.\nChegar antes das sete, porque a rua fecha.\nO Rui traz o troco e as sacolas de papel.",
        "FEIRA DE SÁBADO\nLevem a caixa com as plantas e a mesa dobrável, por favor.\nCheguem antes das sete, pois a rua será fechada.\nO Rui levará o troco e as sacolas de papel.",
        "Feira de sábado: levar a caixa de plantas e a mesa dobrável, chegar antes das sete (a rua fecha); o Rui traz troco e sacolas de papel.",
    ])
    func theSameThingsToldAnotherWayAreAllThere(_ new: String) { #expect(!TextChange.loses(Self.note, in: new, for: .revise)) }

    @Test func whatWasAskedToGoMayGo() {
        #expect(!TextChange.loses(Self.note, in: "Feira de sábado, antes das sete.", for: .shorten))
        #expect(!TextChange.loses(Self.note, in: "Feira de sábado", for: .erase))
        #expect(TextChange.loses(Self.note, in: "", for: .erase) && TextChange.loses(Self.note, in: "", for: .shorten), "nothing at all is no version of it")
    }

    /// Another language has none of its words, and takes more or fewer of them.
    @Test func anotherLanguageIsTheSameText() {
        let english = "Saturday fair\nTake the box of plants and the folding table.\nArrive before seven, because the street closes.\nRui brings the change and the paper bags."
        #expect(!TextChange.loses(Self.note, in: english, for: .translate) && !TextChange.loses(english, in: Self.note, for: .translate))
        #expect(!TextChange.loses(Self.note, in: english.replacingOccurrences(of: "\n", with: " "), for: .translate), "on one line, and all there")
        #expect(!TextChange.loses(Self.note, in: "土曜日の市\n植物の箱と折りたたみ机を持って行く。\n七時前に着くこと。通りが閉まるから。\nルイがお釣りと紙袋を持って来る。", for: .translate))
        let lines = english.split(separator: "\n").map(String.init)
        for index in 1..<lines.count {
            var some = lines
            some.remove(at: index)
            #expect(TextChange.loses(Self.note, in: some.joined(separator: "\n"), for: .translate), "line \(index)")
        }
    }

    @Test func whatIsAddedTakesNothingAway() {
        #expect(!TextChange.loses(Self.note, in: "☀️ " + Self.note, for: .add))
        #expect(!TextChange.loses(Self.note, in: Self.note + "\nProtetor solar", for: .add))
        #expect(TextChange.loses(Self.note, in: "Protetor solar", for: .add))
        #expect(TextChange.loses(Self.note, in: "Protetor solar\n" + Self.note.split(separator: "\n").prefix(2).joined(separator: "\n"), for: .add))
    }

    // MARK: - Only what changes

    /// What leaves the field, what is typed in its place, and all the rest where it was.
    @Test(arguments: [
        // "Troca amanhã por sexta": the word, whole, and never a letter of it.
        ("Te ligo amanhã. Beijo!", "Te ligo sexta. Beijo!", "amanhã", "sexta"), ("Te ligo amanhã. Beijo!", "Te ligo na sexta. Beijo!", "amanhã", "na sexta"),
        ("Domingo na praia", "Sábado na praia", "Domingo", "Sábado"), ("Chego sábado", "Chego sexta", "sábado", "sexta"), ("a mesa 12", "a mesa 125", "12", "125"),
        // A title, in the place of the old one and above a text with none.
        ("Lua\n\nO mar acorda\ne chama", "Maré\n\nO mar acorda\ne chama", "Lua", "Maré"), ("O mar acorda", "Maré\n\nO mar acorda", "", "Maré\n\n"), ("Bom dia!", "☀️ Bom dia!", "", "☀️ "),
        // More of it, at the end and in the middle.
        ("Pão\nLeite", "Pão\nLeite\nOvos", "", "\nOvos"), ("Pão\nLeite", "Pão\nOvos\nLeite", "", "\nOvos"), ("Te ligo.", "Te ligo amanhã.", "", " amanhã"),
        // Less of it: the word beside what goes is typed again.
        ("Um.\n\nDois.\n\nTrês.", "Um.\n\nDois.", "Dois.\n\nTrês.", "Dois."), ("Um.\n\nDois.\n\nTrês.", "Um.\n\nTrês.", "Um.\n\nDois.", "Um."),
        ("Um.\n\nDois.\n\nTrês.", "Dois.\n\nTrês.", "Um.\n\nDois.", "Dois."), ("muito muito bom", "muito bom", "muito muito", "muito"), ("Bom dia 🎉", "Bom dia", "dia 🎉", "dia"),
        ("Pão\nLeite", "Pão\n\nLeite", "Pão\n", "Pão\n\n"),
        // Two words apart: all that is between them too.
        ("O chao da praca é frio", "O chão da praça é frio", "chao da praca", "chão da praça"), ("tudo", "nada disso", "tudo", "nada disso"),
        // The editor's own quotes, spaces and line ends are no difference.
        ("Ele disse \u{201C}oi\u{201D}\r\ne\u{A0}foi", "Ele disse \"oi\"\ne saiu", "foi", "saiu"), ("  Oi, Ana \n", "Oi, Rui", "Ana", "Rui"),
        ("👩‍👩‍👧 em casa", "👨‍👩‍👧 em casa", "👩‍👩‍👧", "👨‍👩‍👧"),
    ])
    func onlyWhatIsAnotherIsTouched(_ old: String, _ new: String, _ out: String, _ typed: String) {
        let change = TextChange.difference(from: old, to: new), place = change.map { TextPlacement.instead(of: old, only: $0.range).selection(in: "Antes\n" + old + "\nDepois", selected: nil) }
        var units = Array(("Antes\n" + old + "\nDepois").utf16)
        #expect(change?.text == typed && place?.foundText == true)
        guard let change, let place else { return }
        #expect(String(decoding: units[place.range], as: UTF16.self) == out)
        units.replaceSubrange(place.range, with: Array(change.text.utf16))
        // As the editor writes it, where nothing was to change.
        func plain(_ text: String) -> String {
            text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{A0}", with: " ").replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
        }
        let left = plain(String(decoding: units, as: UTF16.self)), spaces = old.prefix { $0 == " " }, after = old.reversed().prefix(while: \.isWhitespace).reversed()
        #expect(left == "Antes\n" + spaces + new + String(after) + "\nDepois")
    }

    @Test func withNothingAnotherThereIsNothingToType() {
        for (old, new) in [("O mar", "O mar"), (" O mar\n", "O mar"), ("\u{201C}O mar\u{201D}\r\ne a lua", "\"O mar\"\ne a lua"), ("O mar", ""), ("", "")] {
            #expect(TextChange.difference(from: old, to: new) == nil, "\(old)")
        }
        #expect(TextChange.difference(from: "", to: "O mar")?.text == "O mar")
    }

    /// The quotes, the dots and the dashes the text has stay, whichever ones the model writes, and what is typed has them too.
    @Test func theSignsOfTheTextStay() {
        let theirs = "Vou\u{2026} \u{2014} disse \u{201C}ela\u{201D}, amanhã", plain = "Vou... -- disse \"ela\", amanhã"
        for (old, new) in [(theirs, plain), (plain, theirs)] {
            #expect(TextChange.difference(from: old, to: new) == nil, "nothing they asked for is another")
            #expect(TextChange.difference(from: old, to: new.replacingOccurrences(of: "amanhã", with: "sexta"))?.text == "sexta")
        }
        #expect(TextChange.difference(from: "\u{201C}Oi\u{201D}", to: "\"Olá\" e \"tchau\"")?.text == "Olá\u{201D} e \u{201C}tchau")
        #expect(TextChange.difference(from: "It\u{2019}s Monday", to: "It's Rui's Monday")?.text == " Rui\u{2019}s")
        // With both in it, or with neither, it is as the model wrote it.
        #expect(TextChange.difference(from: "a\u{2026} b...", to: "a\u{2026} b... c...")?.text == " c...")
        #expect(TextChange.difference(from: "Oi", to: "Oi \u{2014} tudo bem?")?.text == " \u{2014} tudo bem?")
    }

    // MARK: - Another text over it

    /// In the place of the text only when it is that text, as they asked for it to be. Beside it, one of its own. Else nothing.
    @Test(arguments: [
        ("Troca sábado por domingo", note.replacingOccurrences(of: "sábado", with: "domingo"), TextChange.Fit.inItsPlace), ("Deixa mais formal", "Feira de sábado", .losesSome),
        ("Acrescenta protetor solar", note + "\nProtetor solar", .inItsPlace), ("Acrescenta protetor solar", "Protetor solar", .besideIt),
        ("Põe o título Barraca", note.replacingOccurrences(of: "Feira de sábado", with: "Barraca"), .inItsPlace),
        ("Coloca a hora", "Feira de sábado", .losesSome), ("Coloca a hora", "Começa às nove.", .besideIt), ("Coloca feira de sábado", "Feira de sábado", .besideIt),
        ("Acrescenta o troco", "Levar a caixa de plantas e a mesa dobrável.\nO Rui traz o troco.", .losesSome),
        ("Traduz pro inglês", "Saturday fair\nTake the box of plants and the folding table.\nArrive before seven, because the street closes.\nRui brings the change and the paper bags.", .inItsPlace),
        ("Traduz pro inglês", "Saturday fair", .losesSome), ("Traduz a segunda linha", String(repeating: "Take the box of plants and the folding table. ", count: 12), .losesSome),
        ("Mais curto", "Feira de sábado, antes das sete.", .inItsPlace), ("Resume isso", "O artigo conta como as baleias dormem.", .losesSome),
        ("Tira a última linha", note.split(separator: "\n").dropLast().joined(separator: "\n"), .inItsPlace), ("Tira a última linha", "Baleias dormem de pé.", .losesSome),
        ("Deixa só a primeira linha", "Feira de sábado", .inItsPlace), ("Troca o título pra Barraca", "Barraca", .losesSome), ("Troca sábado por domingo", "domingo", .losesSome),
        ("E agora?", "Baleias dormem de pé.", .besideIt), ("E agora?", "Feira de sábado", .losesSome), ("Escreve que a feira mudou", "A feira mudou.", .besideIt),
        ("Make it friendlier", note + " 😊", .inItsPlace), ("Add sunscreen", "Sunscreen", .besideIt), ("Fix the typos", "Levar a caixa", .losesSome),
    ])
    func whatIsWrittenOverTheTextIsWeighed(_ said: String, _ new: String, _ fit: TextChange.Fit) {
        #expect(TextChange.fit(new, over: Self.note, for: TextIntent(said), said: said) == fit)
    }

    // MARK: - Of the same text

    @Test func aVersionHasMostOfItsWords() {
        #expect(TextChange.isAVersion(Self.note.replacingOccurrences(of: "sábado", with: "domingo"), of: Self.note))
        #expect(TextChange.isAVersion("Levar a caixa de plantas e a mesa", of: Self.note), "a part of it")
        #expect(TextChange.isAVersion(Self.note + "\nE um guarda-sol para a barraca do canto", of: Self.note), "all of it, and more")
        #expect(!TextChange.isAVersion("O mar não guarda o que recebe, devolve em espuma", of: Self.note))
        #expect(!TextChange.isAVersion("a mesa", of: Self.note), "two words are of any text")
    }
}
