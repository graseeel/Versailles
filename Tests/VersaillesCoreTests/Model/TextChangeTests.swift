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
        ("Coloca sexta onde tá amanhã", .correct), ("put Friday where it says Monday", .correct), ("Bota sexta no lugar de amanhã", .correct), ("põe Ana em vez de Rui", .correct),
        ("put Friday in place of Monday", .correct), ("use Friday instead of Monday", .correct),
        ("Mais curto", .shorten), ("Encurta isso", .shorten), ("resume o texto", .shorten), ("corta pela metade", .shorten), ("com menos palavras", .shorten),
        ("Make it shorter", .shorten), ("Shorter.", .shorten), ("trim it", .shorten), ("with less words", .shorten),
        ("Traduz pro inglês", .translate), ("Agora em inglês.", .translate), ("Não, em português mesmo.", .translate), ("passa para o espanhol", .translate),
        ("translate it", .translate), ("now in French", .translate), ("turn it into Spanish", .translate),
        ("Acrescenta protetor solar", .add), ("Põe o título conta do jantar.", .entitle), ("Põe um solzinho no começo.", .add), ("inclui a data", .add),
        ("Add a title: Quarterly review.", .entitle), ("Add sunscreen.", .add), ("put a heart at the end", .add),
        ("Troca amanhã por sexta.", .correct), ("corrige o texto", .correct), ("deixa mais formal", .revise), ("mais educado", .revise), ("Muda o tom", .revise),
        ("Make it friendlier.", .revise), ("fix the typos", .correct), ("swap Monday for Friday", .correct), ("reescreve de novo", .revise), ("a bit more polite", .revise),
        ("troca o último parágrafo por um agradecimento", .revise), ("replace the last line with a thank you", .revise),
    ])
    func whatIsAskedOfTheTextIsRead(_ said: String, _ intent: TextIntent) { #expect(TextIntent(said) == intent) }

    /// The verb rules, and not a word that names the text or tells of it: "o resumo" is what is to be put right, and none is asked for.
    @Test(arguments: [
        ("Corrige o resumo.", TextIntent.correct), ("Corrige esse texto curto.", .correct), ("corrige o texto mais curto", .revise), ("Corrige o parágrafo direto ao ponto", .correct),
        ("Arruma o resumo", .correct), ("revisa meu resumo", .correct), ("Você pode corrigir o resumo?", .correct), ("Corrige o texto em inglês", .correct),
        ("Traduz o resumo pro inglês.", .translate), ("Traduz esse texto curto", .translate), ("passa o resumo pro inglês", .translate), ("põe o resumo em inglês", .translate),
        ("Melhora o resumo", .revise), ("Deixa o resumo mais formal", .revise), ("Deixa esse texto curto mais formal", .revise), ("deixa o texto em inglês mais formal", .revise),
        ("Põe um título no resumo", .entitle), ("Acrescenta a data no resumo", .add), ("Acrescenta uma frase em inglês", .add), ("Tira a data do resumo", .erase),
        ("Acrescenta comprar leite e cortar a grama", .add), ("Acrescenta: corrigir a prova e cortar o cabelo", .add), ("Corta a última frase", .erase),
        ("Fix the summary.", .correct), ("Fix this short text", .correct), ("correct my summary", .correct), ("Fix my resume", .correct), ("Translate the summary", .translate),
        ("Make the summary friendlier", .revise), ("Make this short text more formal", .revise), ("Add a title to the summary", .entitle), ("Add buy milk and cut the grass", .add),
        ("cut the last line", .erase), ("Improve the summary", .revise),
    ])
    func theVerbRules(_ said: String, _ intent: TextIntent) { #expect(TextIntent(said) == intent) }

    /// Said of how it is to be, after a verb that says nothing or with none, and after another verb in the same request.
    @Test(arguments: [
        ("Deixa o texto curto", TextIntent.shorten), ("deixa mais curto e formal", .shorten), ("deixa bem direto", .shorten), ("refaz mais curto", .shorten), ("reescreve de forma mais direta", .shorten),
        ("Transforma isso num resumo", .shorten), ("Resumo.", .shorten), ("em poucas palavras", .shorten), ("Corrige o texto e deixa mais curto", .shorten), ("corrige e encurta", .shorten),
        ("Corrige o texto, deixa mais curto", .shorten), ("Traduz e resume", .shorten), ("Make it short", .shorten), ("rewrite it shorter", .shorten), ("turn this into a summary", .shorten),
        ("fix it and make it shorter", .shorten), ("in fewer words", .shorten), ("Corrige o texto e traduz pro inglês", .translate), ("corrige o resumo e depois traduz", .translate),
        ("Fix the text and translate it into French", .translate), ("Corrige e deixa mais formal", .revise), ("Corrige o texto e põe um título", .correct), ("Corrige o texto e tira os emojis", .erase),
    ])
    func whatLetsGoOfMoreIsStillRead(_ said: String, _ intent: TextIntent) { #expect(TextIntent(said) == intent) }

    /// What is not to be done to the text, the words to trade, and a summary to put in it: none asks for fewer words.
    @Test(arguments: [
        ("Não encurta, só corrige.", TextIntent.correct), ("Só corrige, não resume.", .correct), ("Corrige o texto sem encurtar", .correct), ("Corrige o texto sem deixar menor", .correct),
        ("Corrige, mas não deixa mais curto", .correct), ("Melhora o texto sem deixar mais curto", .revise), ("deixa mais formal, mas não mais curto", .revise),
        ("Não, mais curto.", .shorten), ("Não ficou bom, encurta.", .shorten), ("Deixa o texto sem emojis", .revise),
        ("Fix the text, don't shorten it.", .correct), ("Fix the text without making it shorter", .correct), ("Make it friendlier without making it shorter", .revise),
        ("Translate it without cutting anything", .translate), ("No, shorter.", .shorten),
        ("Troca menor por maior", .correct), ("Troca resumo por síntese", .correct), ("Troca a palavra menor por maior no texto", .correct), ("Muda menor pra maior", .revise), ("Muda inglês pra espanhol", .revise),
        ("swap smaller for larger", .correct), ("Change smaller to larger", .revise),
        ("Troca o resumo por um mais curto", .shorten), ("Troca pra inglês", .translate), ("Muda o texto pra inglês", .translate), ("Muda a língua pra inglês", .translate),
        ("Replace it with a shorter one", .shorten), ("Change it to English", .translate), ("Change the language to English", .translate),
        ("Põe um resumo no começo", .add), ("Põe um resumo curto no fim", .add), ("Put a summary at the top", .add),
        ("Põe tudo num resumo", .shorten), ("Put it in a summary", .shorten),
        ("Põe no fim: mais curto é melhor", .add), ("Põe um título: Agora em inglês", .entitle), ("Put at the end: shorter is better", .add),
    ])
    func whatDoesNotAskForLess(_ said: String, _ intent: TextIntent) { #expect(TextIntent(said) == intent) }

    /// One part is to be shorter. How long all of it is to be names a size, and no part.
    @Test(arguments: [
        ("Encurta a última frase.", TextIntent.shortenAPart), ("Resume o segundo parágrafo", .shortenAPart), ("Deixa o título mais curto", .shortenAPart), ("Encurta o título", .shortenAPart),
        ("Troca o título por um mais curto", .shortenAPart), ("Põe um título mais curto", .shortenAPart), ("Resume isso num título", .shorten), ("deixa a primeira linha mais curta", .shortenAPart), ("Shorten the last sentence.", .shortenAPart),
        ("Make the second paragraph shorter", .shortenAPart), ("Summarize the first paragraph", .shortenAPart), ("Make the title shorter", .shortenAPart),
        ("Resume em três linhas", .shorten), ("Encurta pra uma frase", .shorten), ("Resume o texto em um parágrafo", .shorten), ("Encurta o texto pra duas frases", .shorten),
        ("Summarize it in one sentence", .shorten), ("Shorten the text to two lines", .shorten), ("Encurta a última frase e resume o texto", .shorten), ("Apaga o título e encurta a última frase", .erase),
        ("Corrige o texto e encurta a última frase", .shortenAPart), ("Traduz e encurta a última frase", .translate), ("Deixa mais formal e encurta a última frase", .revise),
    ])
    func onePartIsToBeShorter(_ said: String, _ intent: TextIntent) { #expect(TextIntent(said) == intent) }

    /// The model may answer with that part alone, and the rest of the text goes nowhere.
    @Test func theRestStaysWhenOnePartIsShorter() {
        let poem = "Mar aberto e profundo\n\nMar sem fim, azul e largo,\nas ondas cantam segredos do mundo.\n\nE a lua desce devagar\npara ouvir o que o mar diz."
        for new in ["E a lua desce para ouvir.", "Mar aberto\n\nMar sem fim, azul e largo,\nas ondas cantam segredos do mundo.", "Mar aberto e profundo\n\nE a lua desce para ouvir.", "Mar\n\nMar sem fim.\n\nE a lua desce."] {
            #expect(TextChange.loses(poem, in: new, for: .shortenAPart) && TextChange.fit(new, over: poem, for: .shortenAPart) == .losesSome, "\(new)")
        }
        for new in ["Mar aberto\n\nMar sem fim, azul e largo,\nas ondas cantam segredos do mundo.\n\nE a lua desce devagar\npara ouvir o que o mar diz.", "Mar aberto e profundo\n\nMar sem fim, azul e largo,\nas ondas cantam segredos do mundo.\n\nE a lua ouve."] {
            #expect(!TextChange.loses(poem, in: new, for: .shortenAPart) && TextChange.fit(new, over: poem, for: .shortenAPart) == .inItsPlace, "\(new)")
        }
        let line = "A loja abre às nove. Quem chegar depois das seis da tarde vai ter de voltar no outro dia."
        #expect(TextChange.loses(line, in: "Depois das seis, volte no outro dia.", for: .shortenAPart) && !TextChange.loses(line, in: "A loja abre às nove. Depois das seis, volte no outro dia.", for: .shortenAPart))
        // It is all there is.
        #expect(!TextChange.loses("Quem chegar depois das seis da tarde vai ter de voltar no outro dia.", in: "Depois das seis, volte no outro dia.", for: .shortenAPart))
    }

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
    @Test(arguments: [TextIntent.revise, .correct, .translate, .add, .entitle, nil])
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

    /// The lines of a list are alike: the one that is gone is told by the word that only it had, whatever the others say.
    @Test(arguments: [
        "Reunião com Ana às 10h.\nReunião com Bia às 11h.\nReunião com Caio às 15h.", "Comprar leite\nComprar pão\nComprar ovos", "Ligar pra Carla\nLigar pra Carlos\nLigar pra Carol",
        "Call Ana at 10.\nCall Bea at 11.\nCall Carl at 3.", "Buy milk\nBuy bread\nBuy eggs", "Pão\nLeite\nPão", "Turma A: sala 12\nTurma B: sala 14\nTurma C: sala 15",
        (1...30).map { "Item \($0) da lista de compras da casa" }.joined(separator: "\n"),
    ])
    func aLineLikeTheOthersMayNotGoEither(_ list: String) {
        let lines = list.split(separator: "\n").map(String.init)
        for intent in [TextIntent.revise, .correct, .translate, .add, .entitle, nil] {
            #expect(!TextChange.loses(list, in: list, for: intent))
            for index in lines.indices where lines.count < 9 || index % 14 == 0 {
                var some = lines
                some.remove(at: index)
                #expect(TextChange.loses(list, in: some.joined(separator: "\n"), for: intent), "line \(index), \(String(describing: intent))")
                #expect(TextChange.fit(some.joined(separator: "\n"), over: list, for: intent) != .inItsPlace, "line \(index), \(String(describing: intent))")
                // Another one said twice in its place is no more of it.
                some.insert(lines[(index + 1) % lines.count], at: index)
                guard intent != .translate, some != lines else { continue }
                #expect(TextChange.loses(list, in: some.joined(separator: "\n"), for: intent), "line \(index), \(String(describing: intent))")
            }
        }
    }

    /// Each word put right, and no line gone.
    @Test(arguments: [
        ("comprar leiti\ncomprar pao\ncomprar ovoz", "Comprar leite\nComprar pão\nComprar ovos"), ("reuniao com ana as 10h\nreuniao com bia as 11h", "Reunião com Ana às 10:00.\nReunião com Bia às 11:00."),
        ("kd vc? to te esperando", "Cadê você? Estou te esperando."), ("oi ana. tudo bem. me liga", "Oi, Ana, tudo bem? Me liga."), ("mim vai fazer isso ai", "Eu vou fazer isso aí."),
        ("o sr. silva chega as 15.30. avisa a dra. bia", "O senhor Silva chega às 15.30. Avisa a doutora Bia."),
        ("o sr. e a sra. lima chegam as 15h", "O senhor e a senhora Lima chegam às 15h."), ("dr. and mrs. lima arrive at noon", "Doctor and Mrs Lima arrive at noon."), ("leite, pao, ovoz e cafe", "Leite, pão, ovos e café"),
        ("i dont no were he is. call me", "I don't know where he is. Call me."), ("buy milc\nbuy bred\nbuy egs", "Buy milk\nBuy bread\nBuy eggs"),
        ("vlw flw\naté amanha", "Valeu, falou\nAté amanhã"), ("Te ligo amanhã. Beijo!", "Te ligo sexta. Beijo!"),
    ])
    func whatIsPutRightIsNotLost(_ old: String, _ new: String) { #expect(!TextChange.loses(old, in: new, for: .correct)) }

    /// A list told in one sentence has as many things in another language. Commas between other things are the language's own.
    @Test func aThingOfAListMayNotGoInAnotherLanguage() {
        let list = "Comprar leite, pão, ovos e café. Volto às seis."
        for new in ["Buy milk, bread and coffee. Back at six.", "Buy milk and coffee. Back at six."] { #expect(TextChange.loses(list, in: new, for: .translate), "\(new)") }
        for new in ["Buy milk, bread, eggs and coffee. Back at six.", "Buy milk, bread, eggs, and coffee. Back at six.", "Comprar leche, pan, huevos y café. Vuelvo a las seis.", "买牛奶、面包、鸡蛋和咖啡。六点回来。"] {
            #expect(!TextChange.loses(list, in: new, for: .translate), "\(new)")
        }
        for (talk, new) in [("Olha, Ana, sinceramente, eu acho que, se der, a gente vai.", "Look, Ana, honestly, I think we'll go if we can."), ("Oi, Ana, tudo bem, né?", "Hi Ana, how are you?")] {
            #expect(!TextChange.loses(talk, in: new, for: .translate), "\(new)")
        }
    }

    /// All that a long line told is in no other one, whatever came in its place.
    @Test func anotherLineIsNotALongOne() {
        let old = "Comprar leite\nO Rui traz o troco, as sacolas de papel e a mesa dobrável antes das sete\nVolto sábado"
        let new = "Comprar leite\nObrigado pela ajuda de sempre, e até a próxima semana com todo mundo na praça\nVolto sábado"
        for intent in [TextIntent.revise, .correct, nil] { #expect(TextChange.loses(old, in: new, for: intent), "\(String(describing: intent))") }
        #expect(!TextChange.loses(old, in: old.replacingOccurrences(of: "traz o troco", with: "fica de trazer o troco"), for: .revise))
    }

    /// A sentence left out of a paragraph, and what a sentence tells one after the other.
    @Test func aSentenceMayNotGoEither() {
        let texts = [
            "Cheguei cedo na feira. A barraca do canto estava fechada. O Rui trouxe as sacolas de papel. Vendemos quase tudo antes do almoço. Volto no sábado que vem.",
            "I got to the fair early. The stall on the corner was closed. Rui brought the paper bags. We sold almost everything before lunch. I will be back next Saturday.",
            "Sim. Obrigado. Te espero na porta da escola amanhã bem cedo, com as caixas da mudança e a chave do carro que ficou na oficina.",
        ]
        for text in texts {
            let sentences = text.split(separator: ".").map { $0.trimmingCharacters(in: .whitespaces) + "." }
            #expect(!TextChange.loses(text, in: text.replacingOccurrences(of: ". ", with: ", "), for: .correct), "one sentence of them all")
            for index in sentences.indices {
                var some = sentences
                some.remove(at: index)
                #expect(TextChange.loses(text, in: some.joined(separator: " "), for: .correct), "sentence \(index) of \(text)")
            }
        }
        #expect(TextChange.loses(texts[0], in: "I got to the fair early. The stall on the corner was closed. Rui brought the paper bags.", for: .translate))
        #expect(!TextChange.loses(texts[0], in: texts[1], for: .translate) && !TextChange.loses(texts[1], in: texts[0], for: .translate))
        #expect(TextChange.loses("Levar leite, pão, ovos e café.", in: "Levar leite, pão e café.", for: .correct))
        #expect(TextChange.loses("Take milk, bread, eggs and coffee.", in: "Take milk, bread and eggs.", for: .correct))
        #expect(TextChange.loses("Te ligo amanhã pra gente combinar a feira de sábado e a lista de compras da semana.", in: "Te ligo amanhã pra gente combinar a feira de sábado.", for: .correct))
    }

    /// Another one where it was is a line in other words. One more at the end is not.
    @Test func aLineInOtherWordsIsWhereItWas() {
        let old = "oi ana\nvaleu, beijo\nrui", list = "Pão\nLeite\nOvos"
        #expect(!TextChange.loses(old, in: "Olá, Ana.\nAgradeço, até breve.\nRui", for: .revise))
        #expect(TextChange.loses(old, in: "Olá, Ana.\nRui\nAté breve.", for: .revise))
        #expect(TextChange.loses(list, in: "Protetor solar\nLeite\nOvos", for: .add), "in its place, and it was to stay")
        #expect(!TextChange.loses("Compras\n" + list, in: "Feira\n" + list, for: .entitle) && TextChange.loses("Compras\n" + list, in: "Feira\n" + list, for: .add))
        #expect(TextChange.loses("Compras\n" + list, in: "Feira\nCompras\nPão\nLeite", for: .entitle))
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
        #expect(TextChange.loses(Self.note, in: english.replacingOccurrences(of: "\n", with: " "), for: .translate), "its lines are as many")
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

    /// One thing out of a short list, with the "e" that the last two get: one word is new, however few there are.
    @Test(arguments: [
        ("Tira o ovo", "Pão, ovo, uva", "Pão e uva"), ("tira o feijão da lista", "arroz, feijão, leite, café", "arroz, leite e café"), ("tira o feijão da lista", "arroz\nfeijão\nleite", "arroz\nleite"),
        ("tira a água da lista de compras", "Pão, ovo, uva, sal, chá, mel, água", "Pão, ovo, uva, sal, chá e mel"), ("remove the beans", "rice, beans, milk", "rice and milk"),
        ("take the beans off the list", "rice, beans, milk", "rice and milk"), ("corta o Caio dessa lista", "Ana, Caio, Bia", "Ana e Bia"), ("deixa só o arroz", "arroz, feijão, leite", "arroz"),
    ])
    func oneThingOfAListGoes(_ said: String, _ old: String, _ new: String) {
        #expect(TextChange.fit(new, over: old, for: TextIntent(said), said: said) == .inItsPlace)
    }

    /// What goes is what they named, in whatever words, and what comes in is what they said.
    @Test(arguments: [
        ("Tira o leite e põe café e açúcar", "Lista: arroz, feijão e leite", "Lista: arroz, feijão, café e açúcar"), ("já comprei o leite", "arroz\nfeijão\nleite", "arroz\nfeijão"),
        ("não precisa mais do leite", "arroz\nfeijão\nleite", "arroz\nfeijão"), ("risca o leite", "arroz\nfeijão\nleite", "arroz\nfeijão"), ("I don't need the milk anymore", "rice\nbeans\nmilk", "rice\nbeans"),
        ("cross out the milk", "rice\nbeans\nmilk", "rice\nbeans"), ("já paguei a luz", "pagar luz\nlevar o Thor no veterinário\ncomprar ração", "levar o Thor no veterinário\ncomprar ração"),
    ])
    func whatTheyNamedMayGo(_ said: String, _ old: String, _ new: String) {
        #expect(TextChange.fit(new, over: old, for: TextIntent(said), said: said) == .inItsPlace)
    }

    /// And nothing else does: another line, all of the list, or the order typed over it.
    @Test(arguments: [
        ("já comprei o leite", "arroz\nfeijão\nleite\ncafé", "arroz"), ("já paguei a luz", "pagar luz\nlevar o Thor no veterinário\ncomprar ração", "comprar ração"),
        ("tira o leite", "Lista: arroz, feijão e leite", "tira o leite"), ("acrescenta café", "arroz\nfeijão\nleite", "arroz\ncafé"), ("tira o leite", "arroz\nfeijão\nleite", "Baleias dormem de pé no mar"),
        ("põe café", "arroz\nfeijão\nleite", "feijão\ncafé"), ("põe em ordem alfabética", "arroz\nfeijão\nleite\ncafé", "arroz\ncafé"), ("um por linha", "Ana, Caio, Bia e Davi", "Ana\nBia"),
    ])
    func whatNobodyNamedStays(_ said: String, _ old: String, _ new: String) {
        #expect(TextChange.fit(new, over: old, for: TextIntent(said), said: said) != .inItsPlace)
    }

    private static let long = (1...44).map { "peça\($0)" }.joined(separator: "\n") + "\nleite\ncafé"

    /// Item by item: with one gone that nobody named the list stays as it was, whether they asked for another to go or only told of it.
    @Test(arguments: [
        ("já comprei o leite", "arroz\nfeijão\nleite\ncafé", "arroz\nfeijão"), ("já comprei o leite", "arroz, feijão, leite, café", "arroz, feijão"), ("tira o leite", "arroz\nfeijão\nleite\ncafé", "arroz\nfeijão"),
        ("tira o leite", "arroz, feijão, leite, café, pão, ovos", "arroz"), ("já comprei o leite e o pão", "arroz, feijão, leite, pão, café e ovos", "arroz e feijão"),
        ("tira o leite", "leite\npão\npão de queijo\ncafé", "pão de queijo\ncafé"), ("remove the milk", "rice, beans, milk and coffee", "rice and beans"), ("I already got the milk", "rice\nbeans\nmilk\ncoffee", "rice\nbeans"),
        ("tira o leite", long, (1...44).map { "peça\($0)" }.joined(separator: "\n")), ("tira o leite", "Compras: arroz, feijão, leite e café.\nLigar pra Ana.", "Compras: arroz, feijão e café."),
        ("apaga o leite e o café", "arroz\nfeijão\nleite\ncafé", "arroz"), ("tira o leite e deixa o resto", "arroz\nfeijão\nleite\ncafé", "arroz\nfeijão"), ("primeiro tira o leite", "arroz\nfeijão\nleite\ncafé", "arroz\nfeijão"),
        ("I got the milk last night", "rice\nbeans\nmilk\ncoffee", "rice\nbeans"), ("já comprei o leite", "comprar pão\ncomprar leite\nligar pra Ana", "ligar pra Ana"),
        ("tira o pão de queijo", "pão\npão de queijo\ncafé", "café"), ("já comprei o leite pra Ana", "bolo pra festa\nleite\ncafé", "café"),
    ])
    func anItemNobodyNamedStays(_ said: String, _ old: String, _ new: String) {
        #expect(TextChange.fit(new, over: old, for: TextIntent(said), said: said) == .losesSome)
    }

    /// What they named goes, and so does what they told by its place, by what is left or by how it is said.
    @Test(arguments: [
        ("já comprei o leite", "arroz\nfeijão\nleite integral\ncafé", "arroz\nfeijão\ncafé"), ("tira o leite", "arroz, feijão, leite, café", "arroz, feijão e café"), ("tira o leite e o café", "arroz\nfeijão\nleite\ncafé", "arroz\nfeijão"),
        ("deixa só o arroz", "arroz\nfeijão\nleite\ncafé", "arroz"), ("tira tudo menos o arroz", "arroz\nfeijão\nleite\ncafé", "arroz"), ("tira os dois últimos", "arroz\nfeijão\nleite\ncafé", "arroz\nfeijão"),
        ("tira o leite e o último", "arroz\nleite\nfeijão\ncafé", "arroz\nfeijão"), ("apaga do leite pra baixo", "arroz\nleite\nfeijão\ncafé", "arroz"), ("remove the milk and the last 2", "rice\nmilk\nbeans\ncoffee\nsugar", "rice\nbeans"),
        ("tira o leite", "arroz\nleite integral\nleite desnatado\ncafé", "arroz\ncafé"), ("tira as gírias", "E aí mano, bora fechar o rolê de sexta? Tamo junto.", "Olá, vamos confirmar o encontro de sexta? Estamos juntos."),
        ("tira o relatório", "A reunião, que era na sexta, ficou pra segunda, e o relatório, que o Léo fez, vai junto.", "A reunião, que era na sexta, ficou pra segunda."),
        ("remove the milk", "rice, beans, milk and coffee", "rice, beans and coffee"), ("leave only the rice", "rice\nbeans\nmilk", "rice"), ("tira a parte do relatório", "Reunião na sexta às dez, levar o relatório.", "Reunião na sexta às dez."),
        ("tira o leite", long, (1...44).map { "peça\($0)" }.joined(separator: "\n") + "\ncafé"),
    ])
    func whatTheyNamedGoes(_ said: String, _ old: String, _ new: String) {
        #expect(TextChange.fit(new, over: old, for: TextIntent(said), said: said) == .inItsPlace)
    }

    /// "Põe um embaixo do outro" names nothing to put in: it is the same text in other lines. "Põe o leite embaixo do arroz" does.
    @Test(arguments: [
        ("põe um embaixo do outro", TextIntent.revise), ("Coloca um por linha.", .revise), ("um item por linha", .revise), ("põe em ordem alfabética", .revise), ("bota tudo em maiúsculas", .revise),
        ("separa em linhas", .revise), ("numera os itens", .revise), ("put each one on its own line", .revise), ("one per line", .revise), ("sort it alphabetically", .revise),
        ("põe o leite embaixo do arroz", .add), ("coloca mais uma linha com o total", .add), ("põe uma linha", .add), ("bota café na lista", .add), ("put milk on the list", .add), ("add a line", .add),
    ])
    func theSameWordsInOtherLines(_ said: String, _ intent: TextIntent) { #expect(TextIntent(said) == intent) }

    /// "macarrão" typed at the top by mistake is glued to the word there, and comes apart again.
    @Test func whatIsLaidOutAnotherWayIsStillThere() {
        let glued = "macarrãoLista de compras: arroz, feijão e leite.", said = "põe um embaixo do outro"
        #expect(TextChange.fit("Lista de compras:\narroz\nfeijão\nleite\nmacarrão", over: glued, for: TextIntent(said), said: said) == .inItsPlace)
        #expect(TextChange.fit("Lista:\narroz", over: glued, for: TextIntent(said), said: said) == .losesSome)
    }

    /// Lines that became a sentence are all in it, and one that nothing tells is gone.
    @Test func linesInOneSentence() {
        let old = "Reunião adiada.\nNova data: quinta.\nTragam os papéis."
        #expect(!TextChange.loses(old, in: "Olá, pessoal! A reunião foi adiada para quinta-feira. Por favor, tragam os papéis. Obrigado!", for: .revise))
        #expect(TextChange.loses(old, in: "Olá, pessoal! A reunião foi adiada. Por favor, tragam os papéis. Obrigado!", for: .revise))
    }

    /// "Tira as gírias" changes words, and leaves out nothing of what was said.
    @Test func whatGoesMayBeAWayOfSpeaking() {
        let old = "E aí mano, bora fechar o rolê de sexta? Tamo junto.", said = "tira as gírias"
        #expect(TextChange.fit("Olá, vamos confirmar o encontro de sexta? Estamos juntos.", over: old, for: TextIntent(said), said: said) == .inItsPlace)
        #expect(TextChange.fit("Olá, tudo bem com você?", over: old, for: TextIntent(said), said: said) == .losesSome)
    }

    /// With no word of how, a third of the words tell that it is the same text; new words, and the very ones they said, are another.
    @Test func theSameToldAnotherWay() {
        let old = "Preciso do relatório hoje.", kinder = "Oi! Tudo bem? Quando puder, me manda o relatório ainda hoje, por favor? Obrigado!"
        #expect(TextChange.tellsTheSame(kinder, as: old, said: "tá muito seco") && TextChange.tellsTheSame(kinder, as: old, said: "too blunt"))
        #expect(!TextChange.tellsTheSame(kinder, as: old, said: "escreve um pedido do relatório"), "they asked for another text")
        #expect(!TextChange.tellsTheSame("Comprar pão e leite", as: old, said: "tá muito seco") && !TextChange.tellsTheSame("macarrão", as: "arroz\nfeijão\nleite", said: "e macarrão"))
        #expect(!TextChange.tellsTheSame("Hoje", as: "Oi", said: "hum"))
    }

    // MARK: - Of the same text

    /// Most of a text, in another one: the same, changed by hand. A few words may be of any.
    @Test func mostOfATextIsStillIt() {
        let poem = "O mar acorda cedo\ne chama a lua para dançar.\nA areia guarda o passo\nde quem não quis voltar."
        #expect(TextChange.isMostly(poem, in: "Comprar pão\n" + poem.replacingOccurrences(of: "A areia guarda o passo", with: "aqui lembrei do meu avô")))
        #expect(!TextChange.isMostly(poem, in: Self.note) && !TextChange.isMostly(Self.note, in: poem) && !TextChange.isMostly(poem, in: ""))
        #expect(!TextChange.isMostly("Pão\nLeite", in: "Coisas da casa\nPão\nLeite\nOvos"))
    }

    /// The text a change left, with more around it. Another note may have all of its words, and has them in other places.
    @Test func aTextIsStillItWithMoreAroundIt() {
        let was = "Reunião na segunda às dez, levar o relatório."
        #expect(TextChange.isStill(was, in: was + "\nE a chave da sala, que ficou com o Léo."))
        #expect(TextChange.isStill(was, in: "Trabalho\n" + was.replacingOccurrences(of: "levar", with: "trazer")))
        #expect(!TextChange.isStill(was, in: "Segunda: reunião com o Léo às dez na sede, levar o carro e o relatório"))
        #expect(TextChange.isStill("Comprar leite", in: "Comprar leite hoje") && !TextChange.isStill("Comprar leite", in: "Comprar leite, arroz e café"))
    }

    @Test func onlyWhatChangedIsUndone() {
        let old = "\n Oi, a reunião é sexta às dez.", new = "\n Oi, a reunião é segunda às dez."
        #expect(TextChange.undoing(new, from: old, in: "🎉\n" + new + "\nAté!") == "🎉\n" + old + "\nAté!")
        #expect(TextChange.undoing(new, from: old, in: new + " Ou segunda às onze.") == nil, "nobody can say which")
        #expect(TextChange.undoing(new, from: old, in: "Oi, a reunião é terça às dez.") == nil)
        #expect(TextChange.undoing("Sala 3 às dez", from: "Sala 12 às dez", in: "Levar 3 chaves") == nil)
        #expect(TextChange.undoing("Arroz\nleite\ncafé", from: "Arroz\ncafé", in: "Arroz\nleite\ncafé\npão") == "Arroz\ncafé\npão")
    }

    @Test func aVersionHasMostOfItsWords() {
        #expect(TextChange.isAVersion(Self.note.replacingOccurrences(of: "sábado", with: "domingo"), of: Self.note))
        #expect(TextChange.isAVersion("Levar a caixa de plantas e a mesa", of: Self.note), "a part of it")
        #expect(TextChange.isAVersion(Self.note + "\nE um guarda-sol para a barraca do canto", of: Self.note), "all of it, and more")
        #expect(!TextChange.isAVersion("O mar não guarda o que recebe, devolve em espuma", of: Self.note))
        #expect(!TextChange.isAVersion("a mesa", of: Self.note), "two words are of any text")
    }
}
