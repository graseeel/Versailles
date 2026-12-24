import Foundation

/// A new item asked for with the words that go in it: "cria uma nota escrito comprar pão", "cria uma nota que diga X", "a note that says X", "cria uma
/// nota com X escrito", "nova nota: X". The words are the person's, and go as they were said.
///
/// Read from what stands between the item and the words, by its form: writing or saying as a participle ("escrito", "dizendo"), as a clause of the
/// item ("que diga", "onde está escrito", "that says"), what a text is made of ("com o texto"), or a colon. A text to be made ("um poema"), one that
/// is somewhere ("o texto dessa página") and an answer ("quanto custa a obra") are none of it.
public enum DictatedItem {
    /// The new item asked for at the start of `said`, and its words, as indices of the ones said. Nil when it asks for none, or gives it no words.
    /// `place`: the end of a place said at a word, "nas notas".
    static func reading(_ said: LiveSpeechTokens, place: (Int) -> Int? = { _ in nil }) -> (item: NewItemRequest, place: Int?, words: Range<Int>)? {
        guard let (start, wish) = start(in: said.words) else { return nil }
        for end in said.words.indices.dropFirst(start + 1).prefix(12) {
            guard let item = item(in: said.words[start..<end], wish: wish) else { continue }
            let after = place(end)
            // One more order after the words is the model's, with all of the request.
            if let kept = kept(in: said, from: end) ?? after.flatMap({ kept(in: said, from: $0) }) { return kept.goesOn ? nil : (item, after == nil ? nil : end, kept.words) }
        }
        return nil
    }

    /// The item that `words` only ask for: a page of text, with no title.
    private static func item(in words: ArraySlice<String>, wish: Wish?) -> NewItemRequest? {
        var words = Array(words)
        // "Faz pra mim uma nota", "cria uma nota aí": nothing of what is asked for.
        for aside in asides {
            if let at = words.indices.first(where: { NewItemRequest.words(words, at: $0, are: aside) }) { words.removeSubrange(at..<(at + aside.count)) }
        }
        // "Quero uma nota que diga X" has one made. "Quero a nota que diz X" is of one that exists.
        if let wish, let first = words.first, ["um", "uma", "an"].contains(first) || first == "a" && wish == .inEnglish { words.insert("cria", at: 0) }
        guard let item = NewItemRequest.match(words[...]), item.title == nil, ItemApplications.pagesOfText.contains(item.kind) else { return nil }
        return item
    }

    /// The same of what comes after the item, once it was made while the rest was still being said: "escrito comprar pão". As it was said.
    public static func words(afterTheItem rest: String) -> String? {
        let said = LiveSpeechTokens(SpokenName.written(in: rest))
        guard let kept = kept(in: said, from: 0), !kept.goesOn else { return nil }
        return FastPathEngine.kept(said, kept.words)
    }

    private enum Wish { case inPortuguese, inEnglish }

    /// Where the request begins, after "por favor", "você pode" and "quero que você", and whether it was said as a wish.
    private static func start(in words: [String]) -> (Int, Wish?)? {
        let asked = words.drop(while: NoteRequest.isLeadIn)
        let rest = asked.drop { wishes[$0] != nil || ["eu", "i", "que", "voce", "vc", "me", "like", "to", "you", "de"].contains($0) }
        return rest.isEmpty ? nil : (rest.startIndex, asked[..<rest.startIndex].lazy.compactMap { wishes[$0] }.first)
    }
    private static let wishes: [String: Wish] = [
        "quero": .inPortuguese, "queria": .inPortuguese, "gostaria": .inPortuguese, "preciso": .inPortuguese,
        "want": .inEnglish, "need": .inEnglish, "would": .inEnglish, "d": .inEnglish, "id": .inEnglish,
    ]
    private static let asides: [[String]] = [["pra", "mim"], ["para", "mim"], ["for", "me"], ["por", "favor"], ["please"], ["ai"], ["me"]]

    /// The words that go in the item, when what opens them is at `index`, and whether another order comes after them.
    private static func kept(in said: LiveSpeechTokens, from index: Int) -> (words: Range<Int>, goesOn: Bool)? {
        let words = said.words
        guard index < words.count else { return nil }
        var start = index, end = words.count
        if let around = around(words, from: index) {
            (start, end) = (around.lowerBound, around.upperBound)
        } else if let opened = opened(said, at: index) {
            start = opened
        } else if !opens(said, before: index) {
            return nil
        }
        // "Escrito assim: X", "dizendo o seguinte: X", "escrito nela X".
        while let lead = leads.first(where: { NewItemRequest.words(words, at: start, are: $0) && start + $0.count < end }) { start += lead.count }
        guard start < end else { return nil }
        // "Dizendo que ele saiu", and not "dizendo que pena".
        if start + 1 < end, WordsToWrite.withoutThat(said.text(of: start..<end)) != nil { start += 1 }
        let rest = words[start..<end], isAfterAColon = opens(said, before: start)
        guard !rest.allSatisfy(pointers.contains), !WrittenComposition.isComposition(rest.joined(separator: " ")) else { return nil }
        // A password or a card said aloud stays with the model and its rules, as it was.
        guard !WithheldRequestData.isNamed(in: Set(rest)) else { return nil }
        guard !isAfterAColon else { return (start..<end, false) }
        // The answer to a question, which the screen or the web has.
        guard !WritingRequest.asksForAnAnswer(["anota"] + rest) else { return nil }
        let order = order(after: rest, in: said)
        return (start..<(order ?? end), order != nil)
    }

    /// Where the words of the item end when another order comes after them: "escrito comprar pão | e abre o Safari". "Comprar pão e pagar a luz" and "liga
    /// pro Pedro e paga a luz" are lists of what to do.
    private static func order(after words: ArraySlice<String>, in said: LiveSpeechTokens) -> Int? {
        guard let first = words.first, !CalledByName.imperatives.contains(first) || SearchSites.isInfinitive(first) else { return nil }
        var next = said.text(of: words.indices), left = 0
        repeat {
            guard let order = NextOrder.after(next, firstPart: { !$0.isEmpty }) else { return nil }
            next = order
            left = LiveSpeechTokens(next).words.count
        } while SearchSites.isInfinitive(words[words.endIndex - left])
        return words.dropLast(left).lastIndex { !["e", "and", "depois", "then", "dai", "ai"].contains($0) }.map { $0 + 1 }
    }

    /// "Com X escrito nela", "with X written on it": what stands between. With an article it may be of something there is: "com a data escrita".
    private static func around(_ words: [String], from index: Int) -> Range<Int>? {
        guard ["com", "with"].contains(words[index]) else { return nil }
        let end = words.count - (words.last.map(inIt.contains) == true ? 1 : NewItemRequest.words(words, at: words.count - 2, are: ["on", "it"])
            || NewItemRequest.words(words, at: words.count - 2, are: ["in", "it"]) ? 2 : 0)
        guard end - index > 2, writtenOnes.contains(words[end - 1]), !isOfOneThereIs(words, at: index + 1, after: index) else { return nil }
        return (index + 1)..<(end - 1)
    }

    private static func isOfOneThereIs(_ words: [String], at index: Int, after preposition: Int) -> Bool {
        (words[preposition] == "with" ? ofOneThereIsInEnglish : ofOneThereIs).contains(words[index])
    }

    /// Where the words begin after what opens them at `index`; nil when nothing there does.
    private static func opened(_ said: LiveSpeechTokens, at index: Int) -> Int? {
        let words = said.words
        /// Of what, and how it is written, are no words for it: "falando sobre o mar", "escrita em inglês". "No smoking" is, in English.
        func isSaidOfIt(_ next: Int) -> Bool {
            next < words.count && (english.contains(words[next - 1]) ? ofItInEnglish : ofIt).contains(words[next]) && !opens(said, before: next)
                && !NewItemRequest.words(words, at: next, are: ["por", "favor"])
        }
        if writtenOnes.contains(words[index]) || sayingOnes.contains(words[index]) { return isSaidOfIt(index + 1) ? nil : index + 1 }
        // "Em que diz" too.
        let relative = words[index] == "em" ? index + 1 : index
        if relative < words.count, relatives.contains(words[relative]) {
            // "Que esteja escrito", "onde tá escrito", "que venha dizendo": whatever verb stands before it.
            if relative + 2 < words.count, writtenOnes.union(sayingOnes).contains(words[relative + 2]) { return isSaidOfIt(relative + 3) ? nil : relative + 3 }
            var next = relative + 1
            if next < words.count, ["se", "it"].contains(words[next]) { next += 1 }
            guard next < words.count, sayingForms.contains(words[next]) else { return nil }
            return isSaidOfIt(next + 1) ? nil : next + 1
        }
        if ["com", "with"].contains(words[index]) {
            var next = index + 1
            // "Com: X", "com escrito X", "com a seguinte frase: X".
            if opens(said, before: next) { return next }
            if next < words.count, writtenOnes.contains(words[next]) { return isSaidOfIt(next + 1) ? nil : next + 1 }
            if next < words.count, ["o", "a", "os", "as", "the"].contains(words[next]) { next += 1 }
            if next < words.count, ["seguinte", "seguintes", "following"].contains(words[next]) { next += 1 }
            guard next < words.count, texts.contains(words[next]) else { return nil }
            // "Com o texto dessa página", "com a mensagem que ela mandou", "with the text above": one that exists.
            guard next + 1 >= words.count || opens(said, before: next + 1) || !isOfOneThereIs(words, at: next + 1, after: index) && !shown.contains(words[next + 1]),
                  !isSaidOfIt(next + 1) else { return nil }
            return next + 1
        }
        return nil
    }

    /// A colon or an opening quote before word `index`: what comes after is the words themselves.
    private static func opens(_ said: LiveSpeechTokens, before index: Int) -> Bool {
        guard index > 0, index < said.tokens.count else { return false }
        return said.text[said.tokens[index - 1].range.upperBound..<said.tokens[index].range.lowerBound].contains { ":\"\u{201C}\u{AB}".contains($0) }
    }

    // MARK: - What a model types for it

    /// What a model types for `request`, with the words it left out of the ones said for the item: of "teste do pão a pagar" it may keep "pão a pagar".
    /// `earlier`: what it has typed for the same request, since the first words may be on a line of their own. What it wrote its own way stays.
    public static func whole(_ typed: String, asked request: String, after earlier: String = "") -> String {
        guard let (said, range) = saidForAnItem(in: request) else { return typed }
        func words(_ text: String) -> [String] { LiveSpeechTokens(text).words.map { SpokenName.likeness(of: $0) == .whole ? SpokenName.written : $0 } }
        let wanted = words(said.text(of: range)), put = words(typed)
        var start = 0
        for word in words(earlier) where start < wanted.count && wanted[start] == word { start += 1 }
        let rest = wanted[start...]
        // Up to the last of them: what ends before may go on in the next step, or leave a "por favor" out. A word or two of many are for something
        // else, as the hour of a reminder.
        guard put.count < rest.count, put.count * 2 >= rest.count, put.last == rest.last else { return typed }
        var left: [String] = [], next = put[...]
        for word in rest { if word == next.first { next = next.dropFirst() } else { left.append(word) } }
        // Lines and commas do for an "e".
        guard next.isEmpty, !left.allSatisfy(["e", "and"].contains) else { return typed }
        return FastPathEngine.kept(said, (range.lowerBound + start)..<range.upperBound)
    }

    /// The words said for an item of any kind, or to be noted, whoever makes it: "cria um lembrete dizendo X", "anota aí: X".
    private static func saidForAnItem(in request: String) -> (LiveSpeechTokens, Range<Int>)? {
        let said = FastPathEngine.withoutCourtesy(LiveSpeechTokens(SpokenName.written(in: FastPathEngine().withoutTheCall(request)))), words = said.words
        if NoteRequest.reading(said.text) == .newNote, let start = NoteRequest.start(in: words), start < words.count {
            let kept = words[start...]
            guard !WrittenComposition.isComposition(kept.joined(separator: " ")), !WritingRequest.asksForAnAnswer(words),
                  !WithheldRequestData.isNamed(in: Set(kept)) else { return nil }
            return (said, start..<(order(after: kept, in: said) ?? words.count))
        }
        guard let (start, wish) = start(in: words), wish != nil || NewItemRequest.creatingVerbs.contains(words[start]) else { return nil }
        return words.indices.dropFirst(start + 2).prefix(8).lazy.compactMap { kept(in: said, from: $0) }.first.map { (said, $0.words) }
    }

    // MARK: - Words

    private static let writtenOnes: Set<String> = ["escrito", "escrita", "written"]
    private static let sayingOnes: Set<String> = ["dizendo", "falando", "saying"]
    private static let relatives: Set<String> = ["que", "onde", "that", "which", "where"]
    private static let sayingForms: Set<String> = ["diz", "diga", "dissesse", "fala", "fale", "falasse", "le", "leia", "says", "say", "reads", "read"]
    private static let texts: Set<String> = [
        "texto", "frase", "mensagem", "palavra", "palavras", "conteudo", "dizeres", "text", "phrase", "sentence", "message", "word", "words", "content",
    ]
    /// What opens the words in English: what comes next is read in it.
    private static let english: Set<String> = ["written", "saying", "says", "say", "reads", "read", "text", "phrase", "sentence", "message", "word", "words", "content"]
    private static let inIt: Set<String> = ["nela", "nele", "dentro", "ai", "la", "inside"]
    private static let leads: [[String]] = [["assim"], ["o", "seguinte"], ["the", "following"], ["nela"], ["nele"], ["dentro"], ["on", "it"], ["in", "it"]]
    private static let pointers: Set<String> = ["isso", "isto", "aquilo", "tudo", "it", "this", "that", "everything", "all", "por", "favor", "please", "pra", "para", "mim"]
    private static let ofIt: Set<String> = ["sobre", "de", "do", "da", "dos", "das", "em", "no", "na", "por", "pelo", "pela", "com", "para", "pra", "pro"]
    private static let ofItInEnglish: Set<String> = ["about", "of", "in", "by", "from", "on", "with", "to", "for"]
    private static let ofOneThereIs: Set<String> = [
        "o", "a", "os", "as", "meu", "minha", "esse", "essa", "este", "esta", "aquele", "aquela", "desse", "dessa", "deste", "desta", "disso", "daquele", "daquela", "que",
        "nesse", "nessa", "neste", "nesta",
    ]
    private static let ofOneThereIsInEnglish: Set<String> = ["the", "my", "this", "that", "these", "those", "which"]
    /// Said of a text on the screen.
    private static let shown: Set<String> = [
        "selecionado", "selecionada", "copiado", "copiada", "marcado", "marcada", "destacado", "destacada", "traduzido", "traduzida", "acima", "abaixo", "anterior", "todo", "inteiro",
        "completo", "selected", "copied", "highlighted", "translated", "above", "below", "here",
    ]
}
