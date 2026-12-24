import Foundation

/// What a request asks to be done with a text the person has: how much of it may be gone in the new one.
///
/// Read from their own words, by closed classes of words, and never from what a model or the screen says.
public enum TextIntent: Hashable, Sendable {
    /// Something of it is to go: "apaga a última estrofe", "tira o emoji".
    case erase
    /// "Mais curto", "resume".
    case shorten
    /// The same in another language, with none of its words.
    case translate
    /// "Corrige", "mais formal", "troca amanhã por sexta": as long as it was, or nearly.
    case revise
    /// "Acrescenta", "põe um título": all of it stays.
    case add

    /// Nil: `request` asks for no change in a text, but for another one ("escreve um texto em inglês"), or says the words to write
    /// ("escreve que o texto ficou mais curto"). `request`: without the assistant's name in front.
    public init?(_ request: String) {
        let words = TextNormalizer.words(TextNormalizer.normalize(request)), said = Set(words)
        if WritingRequest.asksForNewWords(words) { return nil }
        func says(_ some: Set<String>) -> Bool { !some.isDisjoint(with: said) }
        // "Lose the emoji", "leave out the second line", "deixa só o primeiro".
        func says(_ pair: String...) -> Bool { zip(words, words.dropFirst()).contains { [$0, $1] == pair } }
        // "Bota sexta no lugar de amanhã", "coloca sexta onde tá amanhã".
        if says("no", "lugar") || says("em", "vez") || says("in", "place") || says("instead", "of")
            || ["ta", "esta", "tem", "diz", "it"].contains(where: { says("onde", $0) || says("where", $0) }) {
            self = .revise
        } else if says(Self.shortening) || says("less", "words") || says("menos", "palavras") {
            self = .shorten
        } else if says(Self.erasing) || says("leave", "out") || says("take", "out") || says("take", "off") || says("get", "rid")
            || ["deixa", "deixe", "deixar", "leave", "keep"].contains(where: { says($0, "so") || says($0, "apenas") || says($0, "only") || says($0, "just") }) {
            self = .erase
        } else if says(Self.translating) || Self.namesALanguage(words) {
            self = .translate
        } else if says(Self.adding) {
            self = .add
        } else if says(Self.revising) || WritingRequest.sayHow(words) {
            self = .revise
        } else {
            return nil
        }
    }

    /// "Agora em inglês", "pro espanhol", "in French", "to English".
    private static func namesALanguage(_ words: [String]) -> Bool {
        words.indices.contains { index in
            guard WritingRequest.isLanguage(words[index]), index > 0 else { return false }
            let before = words[index - 1] == "o" && index > 1 ? words[index - 2] : words[index - 1]
            return ["em", "para", "pra", "pro", "no", "in", "into", "to"].contains(before)
        }
    }

    private static let shortening = ActionVerbs.forms(["resumir", "encurtar", "enxugar", "cortar", "simplificar"]).union([
        "reduz", "reduza", "reduzir", "diminui", "diminua", "diminuir", "curto", "curta", "curtos", "curtas", "menor", "menores", "resumo", "conciso", "concisa",
        "objetivo", "objetiva", "direto", "direta", "summarize", "shorten", "shorter", "shortest", "short", "trim", "cut", "condense", "concise", "simplify", "simpler",
        "smaller", "summary",
    ])
    private static let erasing = ActionVerbs.delete.union(ActionVerbs.clear).union(ActionVerbs.destroy)
        .union(ActionVerbs.forms(["tirar", "eliminar", "suprimir"])).union(["lose", "drop", "strip", "omit"])
    private static let translating: Set<String> = ["traduz", "traduza", "traduzir", "translate"]
    private static let adding = ActionVerbs.forms(["acrescentar", "adicionar", "colocar", "botar", "inserir", "completar", "continuar"]).union([
        "inclui", "inclua", "incluir", "poe", "ponha", "add", "append", "insert", "include", "put", "continue",
    ])
    private static let revising = ActionVerbs.forms([
        "trocar", "mudar", "substituir", "melhorar", "arrumar", "ajeitar", "ajustar", "alterar", "revisar", "reescrever", "adaptar", "deixar", "tornar", "formatar",
        "organizar", "passar", "alongar", "aumentar", "expandir", "ampliar",
    ]).union([
        "corrige", "corrija", "corrigir", "refaz", "refaca", "refazer", "replace", "swap", "change", "fix", "correct", "improve", "rewrite", "redo", "rephrase", "reword",
        "polish", "revise", "edit", "adjust", "adapt", "make", "turn", "tidy", "proofread", "expand", "extend", "lengthen", "longer", "maior", "maiores", "melhor", "better",
    ])
}

/// A new text against the one that is there, for what the person wrote never to be lost with nobody asking for it.
public enum TextChange {
    /// Whether `new`, in the place of `old`, would lose more of it than `intent` lets go.
    public static func loses(_ old: String, in new: String, for intent: TextIntent?) -> Bool {
        let was = weight(of: old), left = weight(of: new)
        guard left > 0 else { return was > 0 }
        let hasFewerLines = paragraphs(new).count < paragraphs(old).count
        switch intent {
        case .shorten: return false
        // What stays is what was there: a few words may be put right, and no other text takes its place.
        case .erase: return kept(new, in: old) < min(0.9, 1 - 1 / Double(max(1, words(new).count)))
        // Another language takes more or fewer words, and has none of the old ones to look for.
        case .translate: return left < was * (hasFewerLines ? 0.85 : 0.45)
        case .add: return kept(old, in: new) < 0.8
        case .revise, nil: return left < was * 0.6 || lostParagraph(of: old, in: new, hasFewerLines: hasFewerLines)
        }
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
        // All of it is still there, with something more.
        let left = kept(old, in: new)
        if left >= 0.95 { return .inItsPlace }
        func holds(_ text: String) -> Bool { !words(new).isEmpty && " \(words(text).joined(separator: " ")) ".contains(" \(words(new).joined(separator: " ")) ") }
        let isTold = holds(said)
        // A piece of it is no text to put beside it, unless they said that very piece.
        let isAnother = isTold || !isAVersion(new, of: old) && !holds(old)
        switch intent {
        case nil: return isAnother ? .besideIt : loses(old, in: new, for: nil) ? .losesSome : .inItsPlace
        // A title may take the place of another one.
        case .add: return left >= 0.8 ? .inItsPlace : isAnother ? .besideIt : .losesSome
        // A summary of the text keeps some of its words; one of a page beside it has none of them.
        case .shorten: return own(of: new, in: old) >= 0.4 ? .inItsPlace : .losesSome
        case .translate: return loses(old, in: new, for: .translate) || weight(of: new) > weight(of: old) * 2.2 + 4 ? .losesSome : .inItsPlace
        // "Troca o título pra Maré": the word they said is a piece of the new text, and never all of it.
        case .erase, .revise: return loses(old, in: new, for: intent) ? .losesSome : .inItsPlace
        }
    }

    // MARK: - Only what changes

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
    static func kept(_ text: String, in other: String) -> Double {
        let wanted = words(text)
        guard !wanted.isEmpty else { return 1 }
        var held = Dictionary(words(other).map { ($0, 1) }, uniquingKeysWith: +), found = 0
        for word in wanted {
            guard let left = held[word], left > 0 else { continue }
            (held[word], found) = (left - 1, found + 1)
        }
        return Double(found) / Double(wanted.count)
    }

    /// A paragraph with nearly none of its own words left. In another tone it still tells the same things, and one or two short lines may
    /// be all other words: only with fewer lines than there were did one of those go away.
    private static func lostParagraph(of old: String, in new: String, hasFewerLines: Bool) -> Bool {
        let there = own(new)
        return paragraphs(old).contains { paragraph in
            let own = own(paragraph), left = Double(own.count { there.contains($0) })
            return !own.isEmpty && left < Double(own.count) * (hasFewerLines ? 0.34 : own.count >= 6 ? 0.15 : 0)
        }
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

    private static func words(_ text: String) -> [String] { TextNormalizer.words(TextNormalizer.normalize(text)) }

    /// In words, whichever way they are written: a language with no spaces has them of about two signs.
    private static func weight(of text: String) -> Double {
        words(text).reduce(0) { sum, word in
            let signs = word.unicodeScalars.count { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) || (0x0E00...0x0E7F).contains($0.value) }
            return sum + (signs > 0 ? max(1, Double(signs) / 2) : 1)
        }
    }
}
