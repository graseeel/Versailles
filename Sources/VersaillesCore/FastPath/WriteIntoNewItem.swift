import Foundation

/// Text to be composed, not dictated word for word: "um poema", "uma carta curta", "um texto sobre o mar",
/// "a short poem" (N1).
///
/// Read from the words: an indefinite article, at most one size word ("curto", "pequeno", "short"…), then a
/// noun for a piece of writing. "escreve um abraço" or "escreve uma ótima semana" stay dictation: the noun
/// after the article names no kind of text.
public enum WrittenComposition {
    /// Indefinite articles that open a piece of writing.
    static let articles: Set<String> = ["um", "uma", "uns", "umas", "a", "an", "some"]
    /// Size words allowed between the article and the noun.
    static let sizeWords: Set<String> = [
        "curto", "curta", "curtos", "curtas", "pequeno", "pequena", "breve", "longo", "longa", "grande",
        "novo", "nova", "short", "little", "brief", "long", "quick", "new",
    ]
    /// Nouns for pieces of writing, normalized (`TextNormalizer`). "e-mail" normalizes to "e mail".
    static let nouns: [[String]] = [
        ["poema"], ["poemas"], ["poesia"], ["poesias"], ["soneto"], ["haicai"], ["haikai"], ["verso"], ["versos"],
        ["carta"], ["cartas"], ["bilhete"], ["recado"], ["convite"], ["email"], ["e", "mail"], ["mensagem"],
        ["texto"], ["textos"], ["resumo"], ["lista"], ["historia"], ["historinha"], ["conto"], ["cronica"],
        ["redacao"], ["artigo"], ["paragrafo"], ["paragrafos"], ["frase"], ["frases"], ["piada"], ["discurso"],
        ["relatorio"], ["roteiro"], ["post"], ["legenda"], ["descricao"], ["introducao"], ["conclusao"],
        ["musica"], ["cancao"], ["letra"], ["rascunho"], ["agradecimento"], ["parabens"], ["dedicatoria"],
        ["poem"], ["poems"], ["haiku"], ["letter"], ["note"], ["message"], ["mail"], ["text"], ["summary"],
        ["list"], ["story"], ["essay"], ["article"], ["paragraph"], ["sentence"], ["joke"], ["speech"],
        ["report"], ["script"], ["caption"], ["description"], ["song"], ["draft"], ["invitation"], ["introduction"], ["conclusion"],
    ]

    /// Whether `text` (what comes after the writing verb) asks for a piece of writing to be composed.
    public static func isComposition(_ text: String) -> Bool {
        var words = TextNormalizer.words(TextNormalizer.normalize(text))
        // "me escreve um poema", "pra mim um poema": a pronoun before the article changes nothing.
        while let first = words.first, ["me", "pra", "para", "mim", "for"].contains(first), words.count > 1 {
            words.removeFirst()
        }
        guard let first = words.first, articles.contains(first) else { return false }
        var index = 1
        if index < words.count, sizeWords.contains(words[index]) { index += 1 }
        return nouns.contains { NewItemRequest.words(words, at: index, are: $0) }
    }
}

extension FastPathEngine {
    /// "Cria uma nota escrito comprar pão", "cria uma nota nas notas que diga X": a new item with the words said for it (`DictatedItem`).
    func itemWithItsWords(_ request: String) -> TextPlace? {
        let said = Self.withoutCourtesy(LiveSpeechTokens(SpokenName.written(in: withoutTheCall(request))))
        func place(_ index: Int) -> (found: TextPlace, end: Int)? { TextPlace.prepositions.contains(said.words[index]) ? named(in: said, at: index) : nil }
        guard let asked = DictatedItem.reading(said, place: { place($0)?.end }) else { return nil }
        var words = Self.kept(said, asked.words)
        // "Pode criar uma nota escrito mercado?": what is asked is the note.
        if words.hasSuffix("?"), said.words.first.map(NoteRequest.isLeadIn) == true { words.removeLast() }
        // The quote that closes what was typed as one.
        if let last = words.last, "\"\u{201D}\u{BB}".contains(last), !words.dropLast().contains(where: "\"\u{201C}\u{AB}".contains) { words.removeLast() }
        return TextPlace(kind: asked.item.kind, application: asked.place.flatMap { place($0)?.found.application }, name: "", content: .words(words))
    }
}

extension CompoundRequest {
    /// Verbs that put text somewhere: dictated ("digita") or composed ("escreve", "anota").
    static let textVerbs: Set<String> = [
        "escreve", "escreva", "escrever", "digita", "digite", "digitar", "anota", "anote", "anotar", "redige",
        "redija", "write", "type", "jot", "draft", "compose",
    ]
    /// Prepositions that put the new item as the place of the writing: "num", "numa", "em um", "no", "in a".
    static let placePrepositions: Set<String> = ["num", "numa", "em", "no", "na", "in", "into", "on"]
    /// Words that make the item a new one, before or after it.
    static let freshItemWords: Set<String> = ["novo", "nova", "new", "vazio", "vazia", "blank", "empty"]

    /// A writing request whose place is a new item: "escreve num documento novo um poema", "escreve um poema
    /// numa nota nova", "write a poem in a new document" (N1; retest 7c, case 2.2).
    ///
    /// The phrase for the item ("num documento novo") comes out of the request: the new item's shortcut runs
    /// locally and at once in the app in front, and the rest, verb and words as said ("escreve um poema"),
    /// goes on as a remainder: written straight into the new item when it only writes (`DirectWriteRequest`),
    /// else planned. Nothing is ever typed into the item already open. A tab never takes writing. Nil when
    /// the request is not this.
    static func writeIntoNewItem(
        words: [String], original: String?
    ) -> (actions: [Action], itemKinds: [NewItemKind?], remainder: String)? {
        guard words.count >= 4, let verb = words.first, textVerbs.contains(verb) else { return nil }
        guard let phrase = newItemPlace(in: words), let combo = phrase.request.shortcut else { return nil }
        let alignment = OriginalAlignment(words: words, original: original)
        // The words kept: the verb, then everything but the phrase, in the person's own spelling.
        let before = 0..<phrase.range.lowerBound
        let after = phrase.range.upperBound..<words.count
        var pieces: [String] = []
        for range in [before, after] where !range.isEmpty {
            pieces.append(alignment.originalText(wordRange: range) ?? words[range].joined(separator: " "))
        }
        let remainder = pieces.joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ,;:").union(.whitespacesAndNewlines))
        // Something must be left to write besides the verb.
        guard TextNormalizer.words(TextNormalizer.normalize(remainder)).count >= 2 else { return nil }
        return ([.press(combo)], [phrase.request.kind], remainder)
    }

    /// The phrase that names a new item as the place of the writing, and the item it asks for.
    ///
    /// "num documento novo", "numa nova nota", "em um arquivo novo", "no documento novo", "in a new note",
    /// "into a blank document". The item must be marked as new; "no outro documento" names one that exists.
    private static func newItemPlace(in words: [String]) -> (range: Range<Int>, request: NewItemRequest)? {
        var start = 1
        while start < words.count {
            defer { start += 1 }
            guard placePrepositions.contains(words[start]) else { continue }
            var index = start + 1
            if index < words.count, NewItemRequest.articles.contains(words[index]) { index += 1 }
            var saysNew = false
            if index < words.count, freshItemWords.contains(words[index]) {
                saysNew = true
                index += 1
            }
            guard let entry = NewItemRequest.items.first(where: { NewItemRequest.words(words, at: index, are: $0.words) }),
                  entry.kind != .tab else { continue }
            index += entry.words.count
            if index < words.count, freshItemWords.contains(words[index]) {
                saysNew = true
                index += 1
            } else if NewItemRequest.words(words, at: index, are: ["em", "branco"]) {
                saysNew = true
                index += 2
            }
            guard saysNew else { continue }
            let request = NewItemRequest(key: entry.key, item: entry.item, kind: entry.kind, hasCreatingVerb: true, hasVerb: true)
            return (start..<index, request)
        }
        return nil
    }
}
