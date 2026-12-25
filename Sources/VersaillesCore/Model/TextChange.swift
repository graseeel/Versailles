import Foundation

/// What a request asks to be done with a text the person has: how much of it may be gone in the new one.
///
/// Read from their own words, by closed classes of words, and never from what a model or the screen says. The verb rules: "corrige o
/// resumo" names a text, and asks for no summary.
public enum TextIntent: Hashable, Sendable {
    /// Something of it is to go: "apaga a última estrofe", "tira o emoji".
    case erase
    /// "Mais curto", "resume".
    case shorten
    /// "Encurta a última frase", "deixa o título mais curto": that part, and the rest stays.
    case shortenAPart
    /// The same in another language, with none of its words.
    case translate
    /// "Mais formal", "reescreve": the same things, told in another way.
    case revise
    /// "Corrige o texto", "troca amanhã por sexta": every sentence stays, with a word put right or another one in its place.
    case correct
    /// "Acrescenta": all of it stays.
    case add
    /// "Põe um título": the same, but for the title it had.
    case entitle

    /// Nil: `request` asks for no change in a text, but for another one ("escreve um texto em inglês"), or says the words to write
    /// ("escreve que o texto ficou mais curto"). `request`: without the assistant's name in front.
    public init?(_ request: String) {
        if WritingRequest.asksForNewWords(Self.words(request)) { return nil }
        // Of two orders in one request, the one that lets go of more. In other words, or in another language, no line stays as it was.
        let asked = Set(Self.orders(in: request).compactMap(Self.read))
        guard let most = [TextIntent.shorten, .erase, .translate, .revise, .shortenAPart, .correct, .entitle, .add].first(where: asked.contains) else { return nil }
        self = most
    }

    private static func words(_ text: some StringProtocol) -> [String] { TextNormalizer.words(TextNormalizer.normalize(String(text))) }

    /// "Corrige o texto e deixa mais curto": one for each verb that is said of the text. What is told after a colon, or between quotes, is
    /// no order.
    private static func orders(in request: String) -> [[String]] {
        var own = "", isTold = false
        for character in request {
            if character == ":", own.contains(where: \.isLetter) { break }
            if "\"\u{201C}\u{201D}\u{AB}\u{BB}".contains(character) { isTold.toggle() } else if !isTold { own.append(character) }
        }
        var orders: [[String]] = []
        for clause in own.split(whereSeparator: { ",;.!?\n".contains($0) }).map(words) {
            var order: [String] = []
            for index in clause.indices {
                // "Sem encurtar", "mas não deixa menor": what is not to be done.
                if denying.contains(clause[index]), isDone(clause[(index + 1)...], isFirst: index == 0) { break }
                if joining.contains(clause[index]), isAnOrder(clause[(index + 1)...]) {
                    orders.append(order)
                    order = []
                } else {
                    order.append(clause[index])
                }
            }
            orders.append(order)
        }
        return orders
    }

    /// Whether what follows an "e" is another order about the text, and not more of what the first one tells: "e traduz", "and make it
    /// shorter", and not "comprar leite e cortar a grama".
    private static func isAnOrder(_ words: ArraySlice<String>) -> Bool {
        let words = words.drop { ["depois", "then", "also", "tambem", "me", "ja"].contains($0) }
        guard let verb = words.first, verbs.contains(verb) else { return false }
        let object = words.dropFirst()
        guard let first = object.first else { return true }
        return ofTheSame.contains(first) || WritingRequest.isComparative(first) || object.prefix(3).contains { WritingRequest.isText($0) || WritingRequest.size(of: $0) != nil }
    }

    private static func isDone(_ words: ArraySlice<String>, isFirst: Bool) -> Bool {
        guard let next = words.drop(while: { ["precisa", "quero", "que", "e", "para", "pra", "me", "need", "want", "to", "you", "it", "please"].contains($0) }).first else { return false }
        // "Não mais curto" may be "não, mais curto".
        return verbs.contains(next) || doing.contains(next) || !isFirst && WritingRequest.isComparative(next)
    }

    /// "O título", "a última frase", "the second paragraph". "Em uma frase" and "em três linhas" say how long all of it is to be.
    private static func namesOnePart(_ words: [String]) -> Bool {
        words.indices.contains { index in
            // "Um título mais curto" is of the title, and "num título" is of all of it.
            if WritingRequest.isTitle(words[index]) { return !words[..<index].suffix(2).contains(where: ["num", "em", "in", "into", "as"].contains) }
            guard WritingRequest.size(of: words[index]) != nil else { return false }
            return words[..<index].reversed().drop(while: ordinals.contains).first.map { naming.contains($0) || articles.contains($0) } == true
        }
    }

    /// "Troca menor por maior", "muda inglês pra espanhol": words of the text, which say nothing of how it is to be. "Troca o resumo por um menor" does.
    private static func tradesWords(_ words: [String], from verb: Int?) -> Bool {
        guard let verb, swapping.contains(words[verb]) || changing.contains(words[verb]),
              let joint = words[(verb + 1)...].firstIndex(where: ["por", "for", "with", "by", "para", "pra", "pro", "to"].contains) else { return false }
        let object = words[(verb + 1)..<joint]
        // "Troca resumo por síntese": two words, with no article.
        if let first = object.first, !naming.contains(first), !articles.contains(first), !ofTheSame.contains(first) { return true }
        return !object.allSatisfy {
            naming.contains($0) || articles.contains($0) || ofTheSame.contains($0) || brief.contains($0) || WritingRequest.isText($0) || WritingRequest.isTitle($0)
                || ["lingua", "idioma", "language", "tom", "tone", "estilo", "style", "jeito"].contains($0)
        }
    }

    /// What one order asks for.
    private static func read(_ words: [String]) -> TextIntent? {
        // "Lose the emoji", "leave out the second line", "deixa só o primeiro".
        func says(_ pair: String...) -> Bool { zip(words, words.dropFirst()).contains { [$0, $1] == pair } }
        // "Bota sexta no lugar de amanhã", "coloca sexta onde tá amanhã".
        if says("no", "lugar") || says("em", "vez") || says("in", "place") || says("instead", "of")
            || ["ta", "esta", "tem", "diz", "it"].contains(where: { says("onde", $0) || says("where", $0) }) { return .correct }
        // "Você pode pôr": with no accents it is written as the "por" of "um por linha".
        let at = words.firstIndex(where: verbs.contains) ?? (["voce", "vc", "pode", "poderia", "consegue"].contains(words.first) ? words.firstIndex(of: "por") : nil)
        let verb = at.map { words[$0] == "por" ? "poe" : words[$0] }
        let namesAPart = words.contains { WritingRequest.size(of: $0) != nil || WritingRequest.isTitle($0) }, less: TextIntent = namesOnePart(words) ? .shortenAPart : .shorten
        let trades = tradesWords(words, from: at), how: TextIntent? = trades ? nil : asksForLess(words, after: verb) ? less : namesALanguage(words) ? .translate : nil
        if says("leave", "out") || says("take", "out") || says("take", "off") || says("get", "rid")
            || ["deixa", "deixe", "deixar", "leave", "keep"].contains(where: { says($0, "so") || says($0, "apenas") || says($0, "only") || says($0, "just") }) { return .erase }
        switch verb {
        // "Corta a última frase", and "corta pela metade".
        case let verb? where erasing.contains(verb) || cutting.contains(verb) && namesAPart: return .erase
        case let verb? where shortening.contains(verb) || cutting.contains(verb): return less
        case let verb? where translating.contains(verb): return .translate
        // "Troca o último parágrafo por um agradecimento": all of a part is to be another.
        case let verb? where correcting.contains(verb): return WritingRequest.sayHow(words) ? .revise : .correct
        // "Troca o texto por um mais curto".
        case let verb? where swapping.contains(verb) && (!namesAPart || trades && words.contains { WritingRequest.size(of: $0) == .words }):
            return how ?? (WritingRequest.sayHow(words) && !trades ? .revise : .correct)
        case let verb? where adding.contains(verb) && !putting.contains(verb): return words.contains { WritingRequest.isTitle($0) } ? .entitle : .add
        // "Põe em inglês", "coloca mais curto", "põe um título".
        case let verb? where putting.contains(verb): return how ?? (words.contains { WritingRequest.isTitle($0) } ? .entitle : laysOut(words, after: at) ? .revise : .add)
        case _?: return how ?? .revise
        // "Sem emoji", "sem o título".
        case nil where words.prefix(2).contains(where: ["sem", "without"].contains) && namesAPart: return .erase
        case nil: return how ?? (WritingRequest.sayHow(words) || !revised.isDisjoint(with: words) || laysOut(words, after: nil) ? .revise : nil)
        }
    }

    /// "Põe um embaixo do outro", "coloca em ordem alfabética", "one per line": the same words in another order or in lines of their own. Nothing
    /// is named to go in, and what is ("põe o leite embaixo do arroz") is one thing more.
    private static func laysOut(_ words: [String], after verb: Int?) -> Bool { laysOut(words[(verb.map { $0 + 1 } ?? 0)...]) }
    /// `how`: what comes after the verb, when there is one.
    static func laysOut(_ how: ArraySlice<String>) -> Bool {
        !laying.isDisjoint(with: how) && (how.contains(where: relating.contains) || zip(how, how.dropFirst()).contains { $0 == ("da", "outra") } || cases(how)) && how.allSatisfy { laying.contains($0) || relating.contains($0) || placing.contains($0) }
    }
    /// "Tudo maiúsculo", "all caps": said of all of it, with no "em".
    static func cases(_ how: ArraySlice<String>) -> Bool {
        !cased.isDisjoint(with: how) && how.contains(where: ["tudo", "todo", "toda", "todos", "todas", "all", "everything"].contains)
    }
    private static let cased: Set<String> = ["maiuscula", "maiusculas", "maiusculo", "maiusculos", "minuscula", "minusculas", "minusculo", "minusculos", "uppercase", "lowercase", "caps"]
    /// The one that `request` asks for, when that is all it asks for.
    static func layout(of request: String) -> TextLayout? { request.isEmpty ? nil : FastPathEngine().writing(in: request, afterText: true)?.layout }
    private static let laying: Set<String> = [
        "embaixo", "debaixo", "abaixo", "baixo", "lado", "linha", "linhas", "ordem", "alfabetica", "alfabetico", "coluna", "colunas", "topico", "topicos", "lista", "itens", "item", "virgula", "virgulas",
        "maiuscula", "maiusculas", "maiusculo", "maiusculos", "minuscula", "minusculas", "minusculo", "minusculos", "caixa", "alta", "baixa", "letra", "letras", "alfabeticamente", "numeros", "numerado", "numerada", "numerados",
        "numeradas", "marcador", "marcadores", "under", "below", "underneath", "line", "lines", "order", "alphabetical", "alphabetically", "column", "columns", "bullet",
        "bullets", "points", "list", "items", "comma", "commas", "uppercase", "lowercase", "caps", "capitals", "capital", "letters", "numbers", "numbered",
    ]
    private static let relating: Set<String> = ["em", "num", "numa", "por", "do", "ao", "in", "into", "on", "per", "under", "below", "underneath", "by", "with", "as", "alphabetically", "alfabeticamente", "com", "mesma", "same"]
    private static let placing: Set<String> = [
        "um", "uma", "1", "one", "o", "a", "os", "as", "da", "dos", "das", "no", "na", "de", "outro", "outra", "outros", "outras", "cada", "tudo", "todo", "toda", "todos", "todas", "coisa", "coisas", "isso", "ele", "ela", "eles", "elas", "so",
        "separado", "separada", "separados", "separadas", "junto", "juntos", "agora", "favor", "ai", "aqui", "the", "an", "other", "another", "each", "every", "all", "everything", "thing", "things", "it", "them", "its", "own", "their",
        "separate", "separated", "of", "please", "now", "just", "single", "unica", "unico", "propria", "formato", "forma", "format",
    ]

    /// Fewer words are asked for: "mais curto", "shorter", "em poucas palavras", "num resumo", "deixa o texto curto". "Melhora o resumo" and
    /// "deixa esse texto curto mais formal" only say which text.
    private static func asksForLess(_ words: [String], after verb: String?) -> Bool {
        if words.contains(where: lesser.contains) { return true }
        for (index, word) in words.enumerated() {
            let before = index > 0 ? words[index - 1] : nil
            if ["palavras", "words"].contains(word), let before, ["menos", "poucas", "less", "fewer", "few"].contains(before) { return true }
            if summaries.contains(word), before.map(naming.contains) != true {
                // "Põe um resumo no começo" is one more thing in it, and "põe num resumo" is all of it.
                let isInOne = index > 1 && ["um", "uma", "a", "an"].contains(words[index - 1]) ? words[index - 2] : before
                if verb.map(putting.contains) != true || isInOne.map({ ["em", "num", "numa", "in", "into", "to", "as"].contains($0) }) == true { return true }
            }
            guard brief.contains(word) else { continue }
            if let before, ["mais", "more", "bem", "muito", "super", "bastante", "very", "really"].contains(before) { return true }
            if index == words.count - 1, verb == nil || verb.map(leaving.contains) == true { return true }
        }
        return zip(words, words.dropFirst()).contains { ["menos", "less"].contains($0) && ["longo", "longa", "comprido", "comprida", "long", "wordy"].contains($1) }
    }

    /// "Agora em inglês", "pro espanhol", "in French", "to English". "Deixa o texto em inglês mais formal" only says which text.
    private static func namesALanguage(_ words: [String]) -> Bool {
        words.indices.contains { index in
            guard WritingRequest.isLanguage(words[index]), index > 0 else { return false }
            let at = words[index - 1] == "o" && index > 1 ? index - 2 : index - 1
            let isOfTheText = ["em", "in"].contains(words[at]) && at > 0 && WritingRequest.isText(words[at - 1]) && WritingRequest.sayHow(words)
            return ["em", "para", "pra", "pro", "no", "in", "into", "to"].contains(words[at]) && !isOfTheText
        }
    }

    private static let shortening = ActionVerbs.forms(["resumir", "encurtar", "enxugar", "simplificar"]).union([
        "reduz", "reduza", "reduzir", "diminui", "diminua", "diminuir", "summarize", "shorten", "trim", "condense", "simplify",
    ])
    private static let cutting = ActionVerbs.forms(["cortar"]).union(["cut"])
    private static let erasing = ActionVerbs.delete.union(ActionVerbs.clear).union(ActionVerbs.destroy)
        .union(ActionVerbs.forms(["tirar", "eliminar", "suprimir"])).union(["lose", "drop", "strip", "omit"])
    private static let translating: Set<String> = ["traduz", "traduza", "traduzir", "translate"]
    private static let correcting = ActionVerbs.forms(["consertar", "arrumar", "ajeitar", "revisar"]).union(["corrige", "corrija", "corrigir", "fix", "correct", "proofread"])
    private static let swapping = ActionVerbs.forms(["trocar", "substituir"]).union(["replace", "swap"])
    /// They trade words too: "muda sábado pra domingo".
    private static let changing = ActionVerbs.forms(["mudar", "alterar"]).union(["change"])
    private static let putting = ActionVerbs.forms(["colocar", "botar"]).union(["poe", "ponha", "put"])
    private static let adding = putting.union(ActionVerbs.forms(["acrescentar", "adicionar", "inserir", "completar", "continuar"])).union([
        "inclui", "inclua", "incluir", "add", "append", "insert", "include", "continue",
    ])
    /// They say nothing by themselves: how it is to be follows them.
    private static let leaving = ActionVerbs.forms(["deixar", "tornar"]).union(["make", "keep", "leave", "faz", "faca", "fazer"])
    private static let revising = leaving.union(ActionVerbs.forms([
        "mudar", "melhorar", "ajustar", "alterar", "reescrever", "adaptar", "formatar", "organizar", "passar", "alongar", "aumentar", "expandir", "ampliar", "escrever",
        "transformar", "converter",
    ])).union([
        "refaz", "refaca", "refazer", "change", "improve", "rewrite", "redo", "rephrase", "reword", "polish", "revise", "edit", "adjust", "adapt", "turn", "tidy", "expand",
        "extend", "lengthen", "write", "convert",
    ])
    /// The same words, in another order or in other lines.
    static let arranging = ActionVerbs.forms(["separar", "quebrar", "dividir", "ordenar", "numerar", "enumerar", "juntar", "alinhar"]).union(["sort", "split", "arrange", "number"])
    private static let verbs = shortening.union(cutting).union(erasing).union(translating).union(correcting).union(swapping).union(adding).union(revising).union(arranging)
        .union(["take", "get"])
    private static let revised: Set<String> = ["longer", "maior", "maiores", "melhor", "better"]

    private static let lesser: Set<String> = ["menor", "menores", "shorter", "shortest", "smaller", "simpler", "briefer"]
    private static let brief: Set<String> = [
        "curto", "curta", "curtos", "curtas", "conciso", "concisa", "objetivo", "objetiva", "direto", "direta", "enxuto", "enxuta", "sucinto", "sucinta", "breve",
        "resumido", "resumida", "short", "concise", "direct", "succinct", "brief",
    ]
    private static let summaries: Set<String> = ["resumo", "summary"]
    /// Before the name of the text there is: "o resumo", "do resumo", "my summary".
    private static let naming: Set<String> = [
        "o", "esse", "este", "aquele", "meu", "nosso", "seu", "do", "no", "ao", "pro", "desse", "deste", "nesse", "neste", "the", "this", "that", "my", "our", "your",
    ]
    private static let articles: Set<String> = ["a", "os", "as", "essa", "esta", "minha", "nossa", "sua", "da", "na", "dessa", "desta"]
    private static let ordinals: Set<String> = [
        "primeiro", "primeira", "segundo", "segunda", "terceiro", "terceira", "quarto", "quarta", "ultimo", "ultima", "penultimo", "penultima",
        "first", "second", "third", "fourth", "last", "final",
    ]
    private static let joining: Set<String> = ["e", "and", "mas", "but", "depois", "then"]
    /// "Don't" comes in two words.
    private static let denying: Set<String> = ["nao", "nunca", "sem", "t", "dont", "not", "never", "without"]
    /// Said after "sem" and "without" of what is not to happen to the text.
    private static let doing: Set<String> = [
        "ficar", "fique", "ser", "perder", "perca", "mexer", "making", "losing", "cutting", "changing", "shortening", "removing", "summarizing", "dropping", "leaving", "getting", "being",
    ]
    /// What an order says next of the text that the one before it named.
    private static let ofTheSame: Set<String> = [
        "isso", "isto", "ele", "ela", "tudo", "it", "this", "that", "everything", "em", "pro", "pra", "para", "in", "into", "to", "com", "with", "so", "only", "just", "bem",
    ]
}

/// A new text against the one that is there, for what the person wrote never to be lost with nobody asking for it.
public enum TextChange {
    /// Whether `new`, in the place of `old`, would lose more of it than `intent` lets go.
    public static func loses(_ old: String, in new: String, for intent: TextIntent?) -> Bool {
        let was = weight(of: old), left = weight(of: new)
        guard left > 0 else { return was > 0 }
        let hasFewerSentences = sentences(new).count < sentences(old).count
        switch intent {
        case .shorten: return false
        case .shortenAPart:
            // The model may answer with that part alone. A stanza may take fewer lines, and there are as many stanzas.
            let pieces = blocks(old).count > 1 ? blocks : paragraphs(old).count > 1 ? paragraphs : sentences, were = pieces(old)
            return pieces(new).count < were.count || were.count { kept($0, in: new) < 0.7 } > 1
        // What stays is what was there: one word in ten may be put right, or one of a few, and no other text takes its place. "Tira as gírias"
        // tells all of it in other words.
        case .erase: return !isOnlyOf(old, new) && loses(old, in: new, for: .revise)
        // Another language takes more or fewer words, and has none of the old ones to look for. Its lines are as many.
        case .translate:
            return paragraphs(new).count < paragraphs(old).count || left < was * (hasFewerSentences ? 0.85 : 0.45) || commas(new) < leastCommas(toTell: old)
        case .add: return kept(old, in: new) < 0.8 || lacksAPiece(of: old, in: new, for: .add)
        case .entitle:
            let below = paragraphs(old).dropFirst().joined(separator: "\n")
            return kept(below.isEmpty ? old : below, in: new) < 0.8 || lacksAPiece(of: old, in: new, for: .entitle)
        // Two sentences may become one, with all of their words in it.
        case .correct: return left < was * 0.8 - 1 || hasFewerSentences && left < was * 0.9 || lacksAPiece(of: old, in: new, for: intent)
        case .revise, nil: return left < was * 0.6 || lacksAPiece(of: old, in: new, for: intent)
        }
    }

    /// The same, or more than what they named: `said`, the person's own words ("tira o leite").
    public static func loses(_ old: String, in new: String, for intent: TextIntent?, said: String) -> Bool {
        loses(old, in: new, for: intent) || (intent == nil || intent == .erase) && takesAnotherItem(new, from: old, said: said) || changesAnItem(new, from: old, said: said)
    }

    /// Whether they asked only for a list to be laid out another way ("em ordem alfabética"), and `new` says something more, less or else than it did,
    /// or has what was under one thing under another. One more thing in it leaves the others where they were too.
    private static func changesAnItem(_ new: String, from old: String, said: String) -> Bool {
        guard ListInText.isIn(old) else { return false }
        guard let layout = TextIntent.layout(of: said) else {
            return FastPathEngine().addition(in: said, goingOn: true) != nil && !(ListInText.keepsAll(of: old, in: new) && ListInText.keepsLevels(of: old, in: new))
        }
        return !ListInText.isSame(old, new) || layout.shape != .line && !ListInText.keepsLevels(of: old, in: new)
    }

    /// What becomes of the text there is when a model writes another one over it.
    public enum Fit: Hashable, Sendable {
        /// It is that text as the person asked for it to be.
        case inItsPlace
        /// It is another one, and both stay.
        case besideIt
        /// It would leave out what nobody asked to lose, or is no version of that text.
        case losesSome
    }

    /// `said`: the person's own words, which may tell the very text to put beside it.
    public static func fit(_ new: String, over old: String, for intent: TextIntent?, said: String = "") -> Fit {
        // All of it is still there, with something more. In a long list one line is few of the words.
        let left = kept(old, in: new), mayLose = intent == .shorten || intent == .erase
        let takesAnother = (intent == nil || intent == .erase) && takesAnotherItem(new, from: old, said: said)
        if intent == .revise || intent == .add, changesAnItem(new, from: old, said: said) { return .losesSome }
        if left >= 0.95, !takesAnother, mayLose || !loses(old, in: new, for: intent) { return .inItsPlace }
        if takesOnlyWhatWasSaid(new, from: old, said: said, isToGo: intent == .erase) { return takesAnother ? .losesSome : .inItsPlace }
        func holds(_ text: String) -> Bool { !words(new).isEmpty && " \(words(text).joined(separator: " ")) ".contains(" \(words(new).joined(separator: " ")) ") }
        let isTold = holds(said)
        // A piece of it is no text to put beside it, unless they said that very piece.
        let isAnother = isTold || !isAVersion(new, of: old) && !holds(old)
        switch intent {
        case nil: return isAnother ? .besideIt : takesAnother || loses(old, in: new, for: nil) ? .losesSome : .inItsPlace
        // A title may take the place of another one.
        case .add, .entitle: return !loses(old, in: new, for: intent) ? .inItsPlace : isAnother ? .besideIt : .losesSome
        // A summary of the text keeps some of its words; one of a page beside it has none of them.
        case .shorten: return own(of: new, in: old) >= 0.4 ? .inItsPlace : .losesSome
        case .translate: return loses(old, in: new, for: .translate) || weight(of: new) > weight(of: old) * 2.2 + 4 ? .losesSome : .inItsPlace
        // "Troca o título pra Maré": the word they said is a piece of the new text, and never all of it. "Só o arroz" is what is left of it, and
        // "tira o leite" is the order itself.
        case .erase where isTold && !isOnlyOf(old, new): return .losesSome
        case .erase, .shortenAPart, .revise, .correct: return takesAnother || loses(old, in: new, for: intent) ? .losesSome : .inItsPlace
        }
    }

    /// Whether `new` may be `old` told another way, where the request says nothing of how ("tá muito seco"): a third of its words are there, and
    /// nothing of it is gone. Never what they asked to be written, nor the very words they said.
    public static func tellsTheSame(_ new: String, as old: String, said: String) -> Bool {
        let theirs = words(said), told = words(new)
        guard !WritingRequest.asksForNewWords(TextNormalizer.words(TextNormalizer.normalize(said))), words(old).count >= 3,
              !" \(theirs.joined(separator: " ")) ".contains(" \(told.joined(separator: " ")) ") else { return false }
        return kept(old, in: new) >= 0.34 && !loses(old, in: new, for: nil)
    }

    /// Whether all of `new` is of `old`, but for one word in ten, or one when they are fewer.
    private static func isOnlyOf(_ old: String, _ new: String) -> Bool {
        let told = words(new).count
        return told - Int((kept(new, in: old) * Double(told)).rounded()) <= max(1, told / 10)
    }

    /// Whether what is gone from `old` is what the person named, and what is new in it are words of theirs: "já comprei o leite", "tira o leite
    /// e põe café e açúcar". All the rest is as it was, and some of it is there. `isToGo`: they asked for something of it to go.
    private static func takesOnlyWhatWasSaid(_ new: String, from old: String, said: String, isToGo: Bool) -> Bool {
        let theirs = Set(words(said)), rest = words(new).filter { !theirs.contains($0) }.joined(separator: " ")
        guard !theirs.isEmpty, !rest.isEmpty, isOnlyOf(old, rest) else { return false }
        if isToGo { return true }
        var held = Dictionary(words(new).map { ($0, 1) }, uniquingKeysWith: +)
        let gone = telling(old).filter { word in
            guard let left = held[word], left > 0 else { return true }
            held[word] = left - 1
            return false
        }
        return !gone.isEmpty && gone.filter { word in theirs.contains { $0 == word || isNear(word, $0) } }.count * 2 >= gone.count
    }

    /// Whether something else that `old` lists is gone with what they named: "já comprei o leite" and "tira o leite" take the milk, and the
    /// coffee under it stays. Told line by line, and item by item where a line is a list. With none of what is gone named, it was told some
    /// other way ("deixa só o arroz", "tira as gírias"), and so are the ones they point at ("os dois últimos", "do leite pra baixo").
    private static func takesAnotherItem(_ new: String, from old: String, said: String) -> Bool {
        let theirs = Set(words(said)), told = " " + words(said).joined(separator: " ") + " "
        guard !theirs.isEmpty, told.range(of: pointing, options: .regularExpression) == nil else { return false }
        var left = Dictionary(words(new).map { ($0, 1) }, uniquingKeysWith: +), same = Dictionary(listed(new).map { (words($0), 1) }, uniquingKeysWith: +)
        func take(_ words: [String]) { for word in words { left[word, default: 0] -= 1 } }
        // First the ones that are as they were: the "pão" of "pão de queijo" is no bread.
        var gone = listed(old).map(words).filter { item in
            guard let times = same[item], times > 0 else { return true }
            same[item] = times - 1
            take(item)
            return false
        }
        gone = gone.filter { item in
            let own = telling(item.joined(separator: " ")), found = own.filter { left[$0, default: 0] > 0 }
            guard found.count * 2 >= own.count else { return true }
            take(found)
            return false
        }
        guard gone.count > 1 else { return false }
        // "Pra" and "com" name nothing. "Comprar pão" has a word of "já comprei o leite", and "comprar leite" has both: it is the one they named.
        let heard = Set(listed(old).flatMap(telling)).subtracting(linking).filter { word in theirs.contains { $0 == word || isNear(word, $0) } }
        let said = Set(listed(old).map { heard.intersection(words($0)) })
        let named = gone.count { item in
            let own = heard.intersection(item)
            return !own.isEmpty && !said.contains { own.isStrictSubset(of: $0) }
        }
        return named > 0 && named < gone.count
    }
    private static let linking: Set<String> = ["com", "sem", "para", "pra", "pro", "por", "que", "uma", "dos", "das", "and", "the", "for", "with", "from"]
    /// What says which ones by where they are. "Primeiro tira o leite" and "last night" say when.
    private static let pointing = " (o|a|os|as|do|da|dos|das|the) (\\d+ )?(primeir|ultim|penultim|first|last)\\w* | (para|pra|de) (baixo|cima) | em diante "
        + "| (abaixo|acima|adiante|ate|parte|trecho|below|above|down|onwards|until|through|part) "

    /// The lines of `text`, and the things that a line lists. Commas that keep whole clauses apart make no list.
    private static func listed(_ text: String) -> [String] {
        paragraphs(text).flatMap { line in
            let told = items(of: line), isAList = told.dropFirst().allSatisfy { item in
                let words = item.split(separator: " ")
                return words.count <= (words.first?.first?.isNumber == true ? 5 : 3)
            }
            return isAList ? told : [line]
        }
    }

    // MARK: - Only what changes

    /// `there` with what became another in `new` as it was in `old`: that one stretch and nothing around it, wherever it is by now. Nil when
    /// it says too little to be told from any other, and when it is not there, or is there twice.
    public static func undoing(_ new: String, from old: String, in there: String) -> String? {
        guard let change = difference(from: new, to: old) else { return nil }
        let left = String(decoding: Array(TextPlacement.withoutBlanks(new).utf16)[change.range], as: UTF16.self), wanted = left.utf16.map(TextPlacement.plain)
        var units = Array(there.utf16)
        let found = TextPlacement.exactRanges(of: left, in: units)
        guard left.count(where: isOfAWord) >= 4, found.count == 1 else { return nil }
        let start = found[0].lowerBound - wanted.prefix { !TextPlacement.isInk($0) }.count, place = start..<(start + wanted.count)
        guard place.clamped(to: units.indices) == place, units[place].map(TextPlacement.plain) == wanted else { return nil }
        units.replaceSubrange(place, with: Array(change.text.utf16))
        return String(decoding: units, as: UTF16.self)
    }

    /// Whether `text` is still what `other` is: nearly all of its words are there, and most of them beside the ones they were beside. A few
    /// words are in many texts, so they have to be most of it.
    public static func isStill(_ text: String, in other: String) -> Bool {
        let own = words(text), theirs = words(other)
        guard own.count >= 2, kept(text, in: other) >= 0.8, own.count >= 5 || kept(other, in: text) > 0.5 else { return false }
        func pairs(_ words: [String]) -> [String] { zip(words, words.dropFirst()).map { "\($0) \($1)" } }
        var held = Dictionary(pairs(theirs).map { ($0, 1) }, uniquingKeysWith: +), found = 0
        for pair in pairs(own) where held[pair, default: 0] > 0 { (held[pair, default: 0], found) = (held[pair, default: 0] - 1, found + 1) }
        return Double(found) >= Double(own.count - 1) * 0.6
    }

    /// The one stretch of `old` that is another in `new`, by whole words, and what goes in its place: the rest is not touched, and keeps
    /// the bold and the links an editor has in it. In UTF-16 units of `old`, both without the blanks at their two ends. Nil when nothing
    /// is another. There is always something to type: where a piece only goes away, the word beside it is typed again.
    public static func difference(from old: String, to new: String) -> (range: Range<Int>, text: String)? {
        let was = Array(TextPlacement.withoutBlanks(old)), now = Array(TextPlacement.withoutBlanks(inTheSigns(of: old, new))), most = min(was.count, now.count)
        guard !now.isEmpty else { return nil }
        var start = 0, end = 0
        while start < most, isSame(was[start], now[start]) { start += 1 }
        guard start < max(was.count, now.count) else { return nil }
        while end < most - start, isSame(was[was.count - end - 1], now[now.count - end - 1]) { end += 1 }
        func cuts(_ text: [Character], _ place: Int) -> Bool {
            (1..<text.count).contains(place) && isOfAWord(text[place - 1]) && isOfAWord(text[place])
        }
        while start > 0, cuts(was, start) || cuts(now, start) { start -= 1 }
        while end > 0, cuts(was, was.count - end) || cuts(now, now.count - end) { end -= 1 }
        // A line put in or taken out goes with the break before it, not with the one after it.
        if was.count == start + end || now.count == start + end {
            let text = was.count > now.count ? was : now
            func isApart(_ back: Int) -> Bool { text[start - back].isWhitespace && !text[text.count - end - back - 1].isWhitespace }
            var back = 0
            while !isApart(back), start > back, isSame(text[start - back - 1], text[text.count - end - back - 1]) { back += 1 }
            if isApart(back) { (start, end) = (start - back, end + back) }
        }
        while !now[start..<(now.count - end)].contains(where: { !$0.isWhitespace }) {
            if start > 0 {
                repeat { start -= 1 } while start > 0 && (now[start].isWhitespace || !now[start - 1].isWhitespace)
            } else {
                repeat { end -= 1 } while end > 0 && (now[now.count - end - 1].isWhitespace || !now[now.count - end].isWhitespace)
            }
        }
        func units(_ text: ArraySlice<Character>) -> Int { text.reduce(0) { $0 + $1.utf16.count } }
        let first = units(was[..<start])
        return (first..<(first + units(was[start..<(was.count - end)])), String(now[start..<(now.count - end)]))
    }

    /// `new` with the quotes, the dots and the dashes that `old` has: a model writes the ones it likes, and nobody asked for others.
    static func inTheSigns(of old: String, _ new: String) -> String {
        var new = new
        for (one, other) in [("\u{2026}", "..."), ("\u{2014}", "--"), ("\u{2019}", "'")] {
            if old.contains(one), !old.contains(other) { new = new.replacingOccurrences(of: other, with: one) }
            if old.contains(other), !old.contains(one) { new = new.replacingOccurrences(of: one, with: other) }
        }
        guard old.contains(where: { "\u{201C}\u{201D}".contains($0) }), !old.contains("\"") else { return new }
        var last: Character?
        return String(new.map { character in
            defer { last = character }
            guard character == "\"" else { return character }
            return last.map { $0.isWhitespace || "([{\u{2014}-".contains($0) } ?? true ? "\u{201C}" : "\u{201D}"
        })
    }

    /// The same, or what an editor puts in the place of what was typed: its own quotes and line ends stay.
    private static func isSame(_ one: Character, _ other: Character) -> Bool {
        one == other || one.isNewline && other.isNewline || one.utf16.map(TextPlacement.plain) == other.utf16.map(TextPlacement.plain)
    }

    private static func isOfAWord(_ character: Character) -> Bool { character.isLetter || character.isNumber }

    // MARK: - What is lost

    /// Whether they are the same text with something changed: most of the words of either are in the other.
    public static func isAVersion(_ new: String, of old: String) -> Bool {
        kept(old, in: new) >= 0.6 || words(new).count >= 3 && kept(new, in: old) >= 0.6
    }

    /// How much of the words of `text` are in `other`, from 0 to 1.
    public static func kept(_ text: String, in other: String) -> Double {
        let wanted = words(text)
        guard !wanted.isEmpty else { return 1 }
        var held = Dictionary(words(other).map { ($0, 1) }, uniquingKeysWith: +), found = 0
        for word in wanted {
            guard let left = held[word], left > 0 else { continue }
            (held[word], found) = (left - 1, found + 1)
        }
        return Double(found) / Double(wanted.count)
    }

    /// Whether nearly all of `text` is in `other`, in whatever order: a few words of it may be of any text.
    public static func isMostly(_ text: String, in other: String) -> Bool { own(text).count >= 6 && own(of: text, in: other) >= 0.6 }

    /// Whether a line of `old`, or a sentence when it is only put right, is nowhere in `new`. It is told by the words that no other one has:
    /// the lines of a list are alike ("reunião com Ana", "reunião com Caio"), and the ones that stay say nothing of the one that is gone.
    /// In another tone a short line may be all other words: then another one is where it was.
    private static func lacksAPiece(of old: String, in new: String, for intent: TextIntent?) -> Bool {
        let isClose = intent == .correct, staysAsItIs = intent == .add || intent == .entitle
        let were = (isClose ? sentences(old).flatMap(items) : paragraphs(old)).map(telling), are = (isClose ? sentences(new).flatMap(items) : paragraphs(new)).map(words)
        func counted(_ words: [String]) -> [String: Int] { Dictionary(words.map { ($0, 1) }, uniquingKeysWith: +) }
        let before = counted(words(old)), after = counted(are.flatMap { $0 }), holders = counted(were.flatMap { Array(Set($0)) })
        // Words that nothing of the old text has: each may be one of its words, spelled right.
        var newcomers = after.keys.filter { before[$0] == nil }.sorted(), stands: Set<String> = [], places: [Int?] = [], sizes: [Int] = []
        var holding: [String: [Int]] = [:]
        for (index, piece) in are.enumerated() { for word in Set(piece) { holding[word, default: []].append(index) } }
        for piece in were {
            let own = Set(piece).filter { holders[$0] == 1 }
            var found = own.filter { after[$0] != nil }
            if own.isEmpty {
                // All of its words are in others: it is gone when each is there fewer times.
                if !piece.allSatisfy({ after[$0, default: 0] < before[$0, default: 0] }) { found = Set(piece) }
            } else {
                // Lines that became one sentence are told by one word in three: "Nova data: quinta", in "ficou para quinta".
                let least = Double(own.count) * (isClose || staysAsItIs ? 0.34 : are.count < were.count ? 1 / 3 : own.count >= 6 ? 0.15 : 0.01)
                if Double(found.count) < least {
                    for word in own.subtracting(found).sorted() {
                        guard let at = newcomers.firstIndex(where: { isNear(word, $0) }) else { continue }
                        found.insert(newcomers[at])
                        stands.insert(newcomers.remove(at: at))
                    }
                    if Double(found.count) < least { found = [] }
                }
            }
            // Where most of them are now.
            var held: [Int: Int] = [:]
            for word in found { for place in holding[word] ?? [] { held[place, default: 0] += 1 } }
            places.append(held.max { ($0.value, -$0.key) < ($1.value, -$1.key) }?.key)
            sizes.append(own.count)
        }
        let isAnother = are.map { piece in
            let told = telling(piece.joined(separator: " "))
            return Double(told.count { before[$0] != nil || stands.contains($0) }) < Double(told.count) * 0.34
        }
        var index = 0
        while index < places.count {
            guard places[index] == nil else { index += 1; continue }
            let next = places[index...].firstIndex { $0 != nil } ?? places.count
            let start = index > 0 ? (places[index - 1] ?? 0) + 1 : 0, end = next < places.count ? places[next] ?? 0 : are.count
            let others = start < end ? (start..<end).count { isAnother[$0] } : 0
            // A title may be another one, and nothing else is when something is only added.
            if staysAsItIs ? intent == .add || next > 1 : sizes[index..<next].contains(where: { $0 >= 6 }) { return true }
            if next - index > others { return true }
            index = next
        }
        return false
    }

    /// Whether `one` may be `other` spelled right, or said in another form. A number is always the same number.
    private static func isNear(_ one: String, _ other: String) -> Bool {
        guard !one.contains(where: \.isNumber), !other.contains(where: \.isNumber) else {
            let digits = one.prefix(while: \.isNumber)
            return !digits.isEmpty && digits == other.prefix(while: \.isNumber)
        }
        return min(one.count, other.count) >= 4 && one.prefix(4) == other.prefix(4) || abs(one.count - other.count) <= 2 && TypedText.isAlike(one, other)
    }

    /// The words of a piece that say something, or all of them where none is long enough to: "ir a SP".
    private static func telling(_ text: String) -> [String] {
        let all = words(text), long = all.filter { $0.count >= 3 || $0.contains(where: \.isNumber) }
        return long.isEmpty ? all : long
    }

    /// The sentences of each line. The dot of "Sr." and the one of "15.30" end none.
    private static func sentences(_ text: String) -> [String] {
        var found: [String] = [], one = "", isOver = false
        func close() {
            if one.contains(where: { $0.isLetter || $0.isNumber }) { found.append(one) }
            (one, isOver) = ("", false)
        }
        for character in text {
            if character.isNewline || isOver && character.isWhitespace || one.last.map({ "\u{3002}\u{FF01}\u{FF1F}".contains($0) }) == true { close() }
            one.append(character)
            if ".!?\u{2026}".contains(character) {
                isOver = character != "." || !shortened.contains(TextNormalizer.normalize(String(one.dropLast().reversed().prefix { $0.isLetter }.reversed())))
            } else if !")]\"'\u{201D}\u{2019}\u{BB}".contains(character) {
                isOver = false
            }
        }
        close()
        return found
    }
    private static let shortened: Set<String> = [
        "sr", "sra", "srs", "dr", "dra", "prof", "profa", "av", "etc", "ex", "mr", "mrs", "ms", "st", "vs", "pag", "tel", "obs", "art", "cia", "ltda", "inc", "jr",
    ]

    /// The fewest commas that a language needs for the lists `text` tells in a sentence. Only of what is surely a list, four short things with an
    /// "e" before the last one, which may be another word there: people put commas between many other things.
    private static func leastCommas(toTell text: String) -> Int {
        sentences(text).reduce(0) { sum, sentence in
            let told = items(of: sentence)
            let isAList = told.count >= 4 && told.count > commas(sentence) + 1 && told.dropFirst().allSatisfy { $0.split(separator: " ").count <= 2 }
            return isAList ? sum + told.count - 2 : sum
        }
    }

    private static func commas(_ text: String) -> Int { text.count { ",;\u{3001}\u{FF0C}\u{FF1B}\u{60C}".contains($0) } }

    /// What a sentence tells one after the other, when it is a list of three things or more: "leite, pão, ovos e café".
    private static func items(of sentence: String) -> [String] {
        var items: [String] = [""]
        for (index, character) in zip(sentence.indices, sentence) {
            let next = sentence.index(after: index)
            if ",;".contains(character), next == sentence.endIndex || sentence[next].isWhitespace { items.append("") } else { items[items.count - 1].append(character) }
        }
        guard items.count >= 3 else { return [sentence] }
        return items.flatMap { item in
            item.split(whereSeparator: \.isWhitespace).split { ["e", "and", "ou", "or", "&"].contains($0.lowercased()) }.map { $0.joined(separator: " ") }
        }.filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    /// The words that say something, told by how they begin: "atrasou" and "atraso" are the same.
    private static func own(_ text: String) -> Set<Substring> {
        Set(words(text).filter { $0.count >= 3 || $0.contains(where: \.isNumber) }.map { $0.prefix(4) })
    }

    /// How much of what `text` says is in `other`, from 0 to 1.
    private static func own(of text: String, in other: String) -> Double {
        let wanted = own(text), held = own(other)
        return wanted.isEmpty ? 0 : Double(wanted.count { held.contains($0) }) / Double(wanted.count)
    }

    private static func paragraphs(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map(String.init).filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    /// What blank lines keep apart: the stanzas of a poem, the paragraphs of a letter.
    private static func blocks(_ text: String) -> [String] {
        text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).split { $0.allSatisfy(\.isWhitespace) }
            .map { $0.joined(separator: "\n") }.filter { $0.contains { $0.isLetter || $0.isNumber } }
    }

    private static func words(_ text: String) -> [String] { TextNormalizer.words(TextNormalizer.normalize(text)) }

    /// In words, whichever way they are written: a language with no spaces has them of about two signs.
    private static func weight(of text: String) -> Double {
        words(text).reduce(0) { sum, word in
            let signs = word.unicodeScalars.count { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) || (0x0E00...0x0E7F).contains($0.value) }
            return sum + (signs > 0 ? max(1, Double(signs) / 2) : 1)
        }
    }
}
