import Foundation

/// A request about a piece of text: to write one ("escreva um poema"), to put the one there already is somewhere ("escreva nas
/// notas"), to write it again another way ("faça um poema maior", "mais curto") or to go on with it ("escreve mais").
///
/// Closed classes of words, and all that was said has to fit in them. What people also say of anything else ("maior",
/// "continua", "põe aqui") is read only when the last request left some text (`afterText`).
public struct WritingRequest: Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        /// New text.
        case compose
        /// Only the place was said: the text is the one there already is.
        case put
        /// The same text, changed.
        case remake
        /// More of the same text.
        case goOn
    }

    public enum Place: Hashable, Sendable {
        /// Where the person is writing: "aqui", "no campo".
        case here
        /// "Nas notas", "no documento": the name, normalized.
        case named(String)
    }

    /// What else the words are said of, when they name no text: "continua" and "põe no YouTube" of a video, "traduz isso" and
    /// "adiciona mais um" of a page, "um embaixo do outro" and "em ordem alfabética" of windows and of files.
    public enum Other: Hashable, Sendable { case video, page, things }

    public var kind: Kind
    public var place: Place?
    /// It says what the text is ("um poema", "esse parágrafo"): it is about writing, whatever came before it.
    public var namesText: Bool
    /// The words are enough to do all of it. False when they point at something that has to be read somewhere else ("um resumo
    /// desta página"), or ask for something else too ("… e envia").
    public var isWhole = true
    /// People say it of anything ("mais uma", "põe aqui"): with no name, it is about the text only right after it.
    public var isLoose = false
    public var mayBeOf: Other?
    /// "O texto", "esse e-mail", "(um resumo) do poema": the one it points at by name, which may be one on the screen.
    public var pointed: String?
    /// What tells that one from any other: "(o e-mail) que chegou ontem", "(a lista) de compras".
    public var told: [String] = []
    /// "Troca mar por lua": the words to be taken out. It is about the text only if they are in it.
    public var swapped: String?
    /// "Poema": what it calls the text.
    public var noun: String?
    /// New text made from the one there is: "um resumo do texto".
    public var isAboutText = false
    /// "Escreve mais", "escreve de novo", "write it better": with a verb of writing, and nothing in it that could be the text. With no
    /// text to go on with it is still an order, and never what is typed.
    public var isOrderToWrite = false
    /// What it was, when it was heard as something else (`heardAsRedo`): the text model reads this.
    public var meant: String?
    /// Said of a text and of nothing else, whatever was done before: with none just written, it is about the one the person is in. "Maior"
    /// and "mais claro" are said of the letters and of the screen too, "continua" of a video, and "refaz" of what was undone.
    public var isOfAText = false
    /// Only a part of the text changes, and all the rest stays, word for word: "troca o título pra Maré", "apaga a última estrofe",
    /// "põe um sol no começo", "troca amanhã por sexta".
    public var isOfAPart = false
    /// What it calls that part: "titulo", "estrofe", "emojis". Nil when it only says where something goes, or which words are to be others.
    public var part: String?
    /// "Põe um título", "add a title: Compras": it is not there yet, and takes the place of nothing.
    public var addsATitle = false
    /// "Põe um embaixo do outro", "em ordem alfabética", "tudo em maiúscula": every word stays, and only how they are laid out is another.
    public var layout: TextLayout?
    /// "Bota macarrão no final": what goes in the list there is, as it was said. Only with `FastPathEngine.addition`.
    public var added: Added?
    public struct Added: Hashable, Sendable {
        public var items: [String], isAtTheTop: Bool
        /// Of what they say it is the end: "no final da nota", "na lista". Nil for "no final" alone, and with no end said.
        public var whole: Whole?
        public enum Whole: Hashable, Sendable { case text, list }
    }

    /// Whether it may be about `text`, which `said` asked for: what is to be taken out is in it, and what is told of it in one of the two.
    public func fits(_ text: String, askedAs said: String) -> Bool {
        func has(_ words: String, _ wanted: String) -> Bool { " \(TextNormalizer.normalize(words)) ".contains(" \(TextNormalizer.normalize(wanted)) ") }
        return swapped.map { has(text, $0) } != false && told.allSatisfy { has(text, $0) || has(said, $0) }
    }

    // MARK: - Reading

    /// `words`: normalized, from the first one. `asks`: said as a question. `isPlace`: whether a name is an application or a site.
    static func read(_ words: [String], afterText: Bool, asks: Bool = false, isPlace: (String) -> Bool = { _ in false }) -> WritingRequest? {
        if afterText, heardAsRedo.contains(words) {
            var request = read([english.contains(words.last ?? "") ? "redo" : "refaz"], afterText: true)
            request?.meant = words.last == "do" ? "Redo it" : "Refaz"
            return request
        }
        var (words, isPolite) = opened(words)
        while let closing = closings.first(where: { words.count > $0.count && Array(words.suffix($0.count)) == $0 }) { words.removeLast(closing.count) }
        // "Escreveu o poema?", "faz uma lista?": only a polite one asks for it.
        guard var first = words.first, isPolite || !asks else { return nil }
        // "Make a list", and "faz a lista": the same letter is another article.
        let rest = words.dropFirst().map { $0 == "a" && english.contains(first) ? "an" : $0 }
        if let whole = withTheTextNamed(first, rest) { return read([first] + whole, afterText: afterText, isPlace: isPlace) }
        // "Sem emoji", "sem o último parágrafo": as "tira o emoji".
        if afterText, let what = without(first, rest), var asked = read(["tira"] + what, afterText: true, isPlace: isPlace) {
            // With no verb it does not say which text: it is of the last one only right after it.
            if what.count == 2 { (asked.noun, asked.pointed, asked.namesText) = (nil, nil, false) }
            return asked
        }
        // "Type" dictates, but for more of a text and for the same again: "type some more", "type it again".
        if first == "type", more(rest) != nil || again.contains(Array(rest.dropFirst(pointed(rest)))) { first = "write" }
        if let place = onlyPlace(first, rest, afterText: afterText, isPlace: isPlace) {
            let noun = noun(naming: rest.prefix(pointed(rest))), isLoose = putting.contains(first)
            let isAnApp = if case let .named(name) = place { !places.contains(name) } else { false }
            return WritingRequest(kind: .put, place: place, namesText: false, isLoose: isLoose, mayBeOf: isLoose && isAnApp ? .video : nil, pointed: noun, noun: noun)
        }
        let (said, place) = withoutPlace(rest, isPlace: isPlace)
        // "O título em negrito", "o título maior": of the letters, which the model that sees the screen changes.
        if isOfTheLetters(first, said) { return nil }
        // "Põe três corações embaixo": under the text, and not where the cursor is.
        let isUnder = rest.last.map(under.contains) == true
        if var part = afterText ? ofAPart(first, isUnder ? rest : said) : nil {
            part.place = isUnder ? nil : place
            return part
        }
        guard var request = goingOn(first, said, afterText: afterText) ?? remaking(first, said, afterText: afterText)
                ?? composing(first, said, afterText: afterText) else { return nil }
        request.place = place
        request.noun = noun(naming: said[...])
        request.isAboutText = afterText && request.kind == .compose && pointsAtAText(said)
        // The words to swap are given, whatever they name.
        request.isWhole = request.swapped == nil ? isWhole(said, kind: request.kind) : !needsMore(said)
        let isNext = request.kind != .remake && isNextPart(said)
        if writing.contains(first), request.kind == .remake || request.kind == .goOn {
            request.isOrderToWrite = request.kind == .goOn || !request.namesText || saysOnlyHow(Array(said.dropFirst(pointed(said))), makes: true)
        }
        request.isOfAText = request.isOrderToWrite || request.kind == .remake && !isOfAnything(first, said) || request.namesText && request.kind != .compose
            || request.kind == .goOn && more([first] + said) == true
        if request.layout != nil {
            (request.pointed, request.mayBeOf) = (named(said, by: first)?.0, .things)
        } else if !isNext, let named = named(said, by: first) {
            (request.pointed, request.told) = named
        } else if request.isAboutText || !request.namesText {
            let goesOn = continuing.contains(first) || first == "keep" || first == "resume" && (rest.isEmpty || rest == ["it"])
            let isOfAPage = request.isAboutText || request.isLoose || changing.contains(first) && !redoing.contains(first) || turning.contains(first)
            // "Põe em francês" may be of what a player says.
            request.mayBeOf = goesOn || request.kind == .remake && putting.contains(first) ? .video : isOfAPage ? .page : nil
        }
        return request
    }

    /// "Corrige os erros", "revisa a ortografia do resumo", "fix the typos in it": what is wrong in a text stands for the text, "o texto" or the
    /// one that is named after it. Nil for anything else.
    private static func withTheTextNamed(_ verb: String, _ rest: [String]) -> [String]? {
        guard correcting.contains(verb) || tidying.contains(verb) else { return nil }
        let told = Array(rest.drop { definite.contains($0) || ["todos", "todas", "all", "any", "some", "an"].contains($0) })
        func isWrong(_ word: String) -> Bool { mistakes.contains(word) }
        // "Corrige o português", "fix my English".
        guard let first = told.first, isWrong(first) || languages.contains(first) && told.count < rest.count else { return nil }
        var end = 1
        while end < told.count {
            if isWrong(told[end]) { end += 1; continue }
            // "Erros de português", "a gramática e a pontuação".
            let next = told[(end + 1)...].drop(while: definite.contains).startIndex
            guard ["de", "e", "and", "of"].contains(told[end]), next < told.count, isWrong(told[next]) || told[end] == "de" && languages.contains(told[next]) else { break }
            end = next + 1
        }
        let tail = Array(told[end...]), text = english.contains(verb) ? ["the", "text"] : ["o", "texto"]
        guard let joint = tail.first else { return text }
        if ["in", "of", "from", "on"].contains(joint), tail.count > 1 { return Array(tail.dropFirst()) }
        let whose = ["disso": "isso", "nisso": "isso", "disto": "isto", "dele": "ele", "dela": "ela"]
        if let it = whose[joint] { return [it] + tail.dropFirst() }
        // "Do" is "de" with "o", and "nessa" is "em" with "essa".
        if ofTheText.contains(joint), tail.count > 1, let article = joint.first.map({ ["d", "n"].contains(String($0)) ? String(joint.dropFirst()) : "o" }) { return [article] + tail.dropFirst() }
        return text + tail
    }

    /// `words` without what only opens a request: "por favor", "você pode". That one is no question.
    private static func opened(_ words: [String]) -> (words: [String], isPolite: Bool) {
        var words = joined(words), isPolite = false
        while let opening = openings.first(where: { words.count > $0.count && words.starts(with: $0) }) {
            isPolite = isPolite || !polite.isDisjoint(with: opening)
            words.removeFirst(opening.count)
        }
        return (words, isPolite)
    }

    /// Whether `words` ask for another text, or give the very words to write or to send: nothing that is there is to change.
    static func asksForNewWords(_ words: [String]) -> Bool {
        let said = opened(words).words
        // "Deixa esse texto curto mais formal": the one there is.
        if let verb = said.first, leaving.contains(verb) || making.contains(verb), said.dropFirst().first.map(definite.contains) == true, sayHow(said) { return false }
        if read(words, afterText: false)?.kind == .compose { return true }
        guard let verb = said.first, writing.contains(verb) || typing.contains(verb) || telling.contains(verb) else { return false }
        return read(words, afterText: true) == nil
    }

    /// Whether what follows a verb of writing says what to write or where, and is not the text itself: "nas notas", "outro
    /// poema", "aqui uma lista", "mais", "de novo". "A versão final" is dictated.
    static func isNoDictation(_ words: [String], isPlace: (String) -> Bool) -> Bool {
        if read(words, afterText: true, isPlace: isPlace)?.isOrderToWrite == true { return true }
        guard let request = read(words, afterText: false, isPlace: isPlace) else { return false }
        if request.kind == .put { return true }
        let what = withoutPlace(Array(joined(words).dropFirst()), isPlace: isPlace).words
        return request.kind == .compose && what.first.map { !definite.contains($0) || $0 == "a" && english.contains(words[0]) } == true
    }

    /// Whether what follows the verb was marked as the text itself, whatever it says: "Escreve: mais", "write "more"".
    static func isMarkedAsText(_ said: String) -> Bool {
        let pieces = said.split(whereSeparator: \.isWhitespace)
        guard let at = pieces.firstIndex(where: { piece in
            let verb = CalledByName.words(String(piece)).first ?? ""
            return writing.contains(verb) || typing.contains(verb)
        }) else { return false }
        if pieces[at].hasSuffix(":") { return true }
        return at + 1 < pieces.count && pieces[at + 1].first.map { "\"'\u{201C}\u{2018}\u{AB}".contains($0) } == true
    }

    // MARK: - Only the place

    /// "Escreva nas notas", "põe isso aqui", "type it in the document".
    private static func onlyPlace(_ verb: String, _ rest: [String], afterText: Bool, isPlace: (String) -> Bool) -> Place? {
        guard writing.contains(verb) || typing.contains(verb) || afterText && putting.contains(verb), !rest.isEmpty else { return nil }
        let object = pointed(rest)
        // "Escreve isso", and "escreve o poema" with one there: where the person is.
        if object == rest.count {
            return object == 1 && ["isso", "isto", "it", "this", "that"].contains(rest[0]) || object == 2 && afterText && !putting.contains(verb) ? .here : nil
        }
        return place(Array(rest.dropFirst(object)), isPlace: isPlace)
    }

    /// How many words at the start point at the text there is: "isso", "esse texto", "the poem".
    private static func pointed(_ words: [String]) -> Int {
        guard let first = words.first else { return 0 }
        if words.count > 1, definite.contains(first), isText(words[1]) || ["resposta", "answer", "resultado", "result"].contains(words[1]) { return 2 }
        return pointers.contains(first) ? 1 : 0
    }

    /// The text `words` point at by its name, and what tells it from any other, which is not how it is to be.
    private static func named(_ words: [String], by verb: String) -> (String, [String])? {
        if pointsAtAText(words), let last = words.last, isText(last) { return (last, []) }
        guard let index = noun(in: words), let first = words[..<index].first(where: { !["me", "mim", "pra", "para"].contains($0) }), definite.contains(first) else { return nil }
        // "… e deixa em maiúsculas": what else is to be done tells nothing of it.
        let next = words.indices.dropFirst(index + 1).first { ["e", "and"].contains(words[$0]) && $0 + 1 < words.count && CalledByName.imperatives.contains(words[$0 + 1]) }
        let owner = words[..<index].filter(["meu", "minha", "my"].contains), after = words[(index + 1)..<(next ?? words.count)]
        // "Refaz o poema sem rimas", "troca o título por outro nome".
        let saysHow = redoing.contains(verb) && ["com", "sem", "with", "without"].contains(after.first)
            || replacing.contains(verb) && titles.contains(words[index]) && ["por", "para", "pra", "for", "with", "to"].contains(after.first)
        return (words[index], owner + (saysHow ? [] : after.filter { !tellsNothing.contains($0) && !isText($0) }))
    }

    private static func place(_ words: [String], isPlace: (String) -> Bool) -> Place? {
        if hereWords.contains(words) { return .here }
        // "Lá nas notas", "down in the notes".
        let words = words.count > 2 && ["la", "ai", "ali", "aqui", "direto", "down", "over", "right"].contains(words[0]) ? Array(words.dropFirst()) : words
        guard let first = words.first, prepositions.contains(first) else { return nil }
        var name = Array(words.dropFirst())
        while name.count > 1, articles.contains(name[0]) || ["meu", "minha", "meus", "minhas", "um", "uma", "my", "an"].contains(name[0]) { name.removeFirst() }
        // "No app de notas", "in the notes app".
        if name.count > 1, ["app", "aplicativo"].contains(name[0]) {
            name.removeFirst()
            if name.count > 1, ["de", "do", "da"].contains(name[0]) { name.removeFirst() }
        } else if name.count > 1, name.last == "app" {
            name.removeLast()
        }
        guard let head = name.first, name.count <= 3 else { return nil }
        let said = name.joined(separator: " ")
        if ["campo", "field", "box"].contains(said) { return .here }
        if let keeper = keepers[said] { return .named(keeper) }
        if places.contains(said) { return .named(said) }
        return !CommandGrammar.isCommonWord(head) && !languages.contains(head) && isPlace(said) ? .named(said) : nil
    }

    /// What is left without the words that only say where: "um poema nas notas", "aqui um poema".
    private static func withoutPlace(_ words: [String], isPlace: (String) -> Bool) -> (words: [String], place: Place?) {
        for start in words.indices.dropFirst() where words.count - start <= 5 {
            if let place = place(Array(words[start...]), isPlace: isPlace) { return (Array(words[..<start]), place) }
        }
        for end in words.indices.dropFirst().reversed() where end <= 4 && indefinite.contains(words[end]) {
            if let place = place(Array(words[..<end]), isPlace: isPlace) { return (Array(words[end...]), place) }
        }
        return (words, nil)
    }

    // MARK: - More of it

    private static func goingOn(_ first: String, _ rest: [String], afterText: Bool) -> WritingRequest? {
        func request(_ names: Bool) -> WritingRequest? { names || afterText ? .init(kind: .goOn, namesText: names) : nil }
        if continuing.contains(first) {
            let object = pointed(rest)
            guard object == rest.count || rest == ["escrevendo"] || rest == ["writing"] else { return nil }
            return request(object == 2 || object == 0 && !rest.isEmpty)
        }
        if first == "keep" { return rest == ["writing"] || rest == ["going"] ? request(rest == ["writing"]) : nil }
        if adding.contains(first) || afterText && putting.contains(first) {
            guard let noun = noun(in: rest) else {
                guard let names = more(rest) else { return nil }
                var asked = request(names)
                asked?.isLoose = !names
                return asked
            }
            // "Coloca a legenda", "adiciona esse post aos salvos": of something that is there.
            guard rest[..<noun].allSatisfy({ !definite.contains($0) }) else { return nil }
            // "Acrescenta um título": it is not at the end, so the text is written again with it.
            if titles.contains(rest[noun]) || !tops.isDisjoint(with: rest) { return .init(kind: .remake, namesText: true) }
            // "Acrescenta uma lista": another text, and not more of this one.
            if sort(of: rest[noun]) != nil, !ofAPoem.contains(rest[noun]) { return adding.contains(first) ? .init(kind: .compose, namesText: true) : nil }
            return request(true)
        }
        if writing.contains(first) || making.contains(first) {
            if isNextPart(rest) || afterText && isTheEnd(rest) { return .init(kind: afterText ? .goOn : .compose, namesText: true) }
            guard let names = more(rest) else { return nil }
            // "Mais um parágrafo", "outro poema", with nothing written before.
            if names, !afterText { return .init(kind: .compose, namesText: true) }
            var asked = request(names)
            asked?.isLoose = !names && making.contains(first)
            return asked
        }
        // "Mais uma estrofe", "mais uma".
        guard afterText, let names = more([first] + rest), rest.count > 0 else { return nil }
        return .init(kind: .goOn, namesText: false, isLoose: !names)
    }

    /// "Mais", "mais uma", "mais duas estrofes", "one more stanza": whether it says of what; nil when it is anything else.
    private static func more(_ words: [String]) -> Bool? {
        guard let at = words.prefix(3).firstIndex(where: another.contains) else { return nil }
        // "2 mais 2" is a sum, and "a outra" is the one that was not taken.
        if at > 0, words[at] == "mais" ? numbers.contains(words[at - 1]) : ["outra", "outro"].contains(words[at]) && ["a", "o"].contains(words[at - 1]) { return nil }
        let left = words.drop { another.contains($0) || amounts.contains($0) }
        guard let noun = left.first, !["sobre", "about"].contains(noun) else { return false }
        // "Outra versão" takes the place of this one.
        guard isText(noun) || lines.contains(noun), !versions.contains(noun) else { return nil }
        let after = left.dropFirst().first
        return after == nil || ["sobre", "about", "com", "with", "de"].contains(after) ? true : nil
    }

    /// "O próximo parágrafo", "a estrofe seguinte", "the second stanza": a part of the text that is not there yet.
    private static func isNextPart(_ words: [String]) -> Bool {
        let rest = Array(words.drop(while: definite.contains))
        guard rest.count < words.count, rest.count == 2 || rest.count > 2 && ["sobre", "about", "com", "with"].contains(rest[2]) else { return false }
        return parts.contains(rest[0]) && ["seguinte"].contains(rest[1]) || following.contains(rest[0]) && parts.contains(rest[1])
    }

    /// "Uma conclusão": of the text there is, when it does not say of what.
    private static func isTheEnd(_ words: [String]) -> Bool {
        words.count >= 2 && indefinite.contains(words[0]) && ["conclusao", "conclusion"].contains(words[1]) && saysNoSubject(words[2...])
    }

    // MARK: - The same, another way

    private static func remaking(_ first: String, _ rest: [String], afterText: Bool) -> WritingRequest? {
        func request(_ names: Bool) -> WritingRequest? { names || afterText ? .init(kind: .remake, namesText: names) : nil }
        // "Maior", "bem mais curto", "em inglês".
        if afterText, isManner([first] + rest) { return request(false) }
        if afterText, let (layout, namesText) = laidOut(first, rest) {
            var asked = request(namesText)
            asked?.layout = layout
            return asked
        }
        if changing.contains(first) {
            if noun(in: rest) != nil { return request(true) }
            let tail = Array(rest.dropFirst(pointed(rest)))
            // "Aumenta" alone is the volume, and "expandir tudo" is of the screen.
            if tail.isEmpty { return ofASize.contains(first) && (rest.isEmpty || ["tudo", "everything"].contains(rest[0])) ? nil : request(false) }
            if isManner(tail) || again.contains(tail) { return request(false) }
            let says = ["com", "sem", "with", "without"].contains(tail[0]) && (2...5).contains(tail.count) && !isOfTheHouse(tail)
            return redoing.contains(first) && says ? request(false) : nil
        }
        // "Passa isso pro espanhol", "põe em francês", "turn it into English": the same text, in another language.
        if turning.contains(first) || putting.contains(first) {
            let noun = noun(in: rest)
            return isInALanguage(Array(rest[(noun.map { $0 + 1 } ?? pointed(rest))...])) ? request(noun != nil) : nil
        }
        // "Arruma o texto". "Arruma isso", and "arruma a mesa", are of the room.
        if tidying.contains(first) { return noun(in: rest) != nil ? request(true) : nil }
        if replacing.contains(first) { return afterText ? replaced(first, rest) : nil }
        let makes = making.contains(first) || writing.contains(first)
        guard makes || leaving.contains(first) else { return nil }
        let object = pointed(rest), after = Array(rest.dropFirst(object))
        if makes, again.contains(after) { return request(object == 2) }
        // "Faz maior", "deixa ele mais curto", "make it longer", "make a longer one".
        if saysOnlyHow(after, makes: makes) { return request(object == 2) }
        guard makes || object == 2, let noun = noun(in: rest) else { return nil }
        // "Faz um título pro poema": it goes on top of it.
        if makes, afterText, titles.contains(rest[noun]), noun + 1 == rest.count || pointsAtAText(rest) { return request(true) }
        // "Um poema maior sobre o sol" is another poem: nothing is taken away for it.
        guard rest[noun...].allSatisfy({ !["sobre", "about"].contains($0) }) else { return nil }
        let isAnother = versions.contains(rest[noun]) || rest.contains(where: isComparative)
        let isThatOne = definite.contains(rest[0]) && (noun + 1 == rest.count || isManner(Array(rest[(noun + 1)...])))
        guard isAnother || afterText && isThatOne else { return nil }
        return .init(kind: afterText ? .remake : .compose, namesText: true)
    }

    /// "Põe um embaixo do outro", "coloca a lista em ordem alfabética", "um por linha", "numera os itens": how the words are to be laid out, by a closed
    /// class of words, and after "o", "esse" or "tudo" what is. "Põe um copo embaixo do outro" and "o leite embaixo do arroz" name one more thing.
    private static func laidOut(_ first: String, _ rest: [String]) -> (TextLayout, namesText: Bool)? {
        let said = TextIntent.arranging.contains(first) || [putting, turning, leaving, making, replacing, organizing].contains { $0.contains(first) } ? rest : [first] + rest
        let named = pointed(said), start = said.indices.first { ($0 >= named || TextIntent.cases(said[$0...])) && TextIntent.laysOut(said[$0...]) } ?? said.count, object = said[..<start]
        guard object.count <= 5, object.first.map({ definite.contains($0) || pointers.contains($0) || ["them", "eles", "elas"].contains($0) }) != false, noun(in: said).map({ definite.contains(said[0]) && $0 < start }) != false,
              !object.contains(where: { OpenMicrophoneFilter.isOfAPage($0) && !isText($0) && $0 != "tudo" && !smallParts.contains($0) }), !isOfTheHouse(Array(object)) else { return nil }
        var layout = TextLayout(Array(said[start...]))
        if ActionVerbs.forms(["numerar", "enumerar"]).contains(first) || first == "number" { layout = TextLayout(shape: .numbers, isSorted: layout?.isSorted == true) }
        // "Ordena" alone is of anything, and by the date it needs more than the words.
        if ActionVerbs.forms(["ordenar"]).contains(first) || first == "sort", start == said.count, !object.isEmpty { layout = TextLayout(isSorted: true) }
        // "Numera a página" was left out above; of what follows the verb, nothing else may be left.
        guard let layout, start < said.count || object.count <= 2 || pointsAtAText(said) else { return nil }
        return (layout, object.contains(where: isText))
    }

    /// "Organiza em ordem alfabética", and with nothing said of how it is any other request.
    private static let organizing = ActionVerbs.forms(["organizar", "arrumar"]).union(["organize"])

    /// "(Sem) emoji", "(sem) o título": what is to go, as after a verb. "Sem palavras" says that somebody has none.
    private static func without(_ first: String, _ rest: [String]) -> [String]? {
        guard ["sem", "without"].contains(first), let next = rest.first else { return nil }
        if definite.contains(next) { return aPart(rest) != nil || ofATitle("tira", rest) != nil ? rest : nil }
        guard rest.count == 1, smallParts.contains(next) && !["palavra", "palavras", "word", "words"].contains(next) || titles.contains(next) else { return nil }
        return [first == "without" ? "the" : "o", next]
    }

    /// What follows a verb of making says how, and nothing else: "de novo", "maior", "um mais curto", "bem melhor".
    private static func saysOnlyHow(_ words: [String], makes: Bool) -> Bool {
        if makes, again.contains(words) { return true }
        let bare = words.filter { !(makes && indefinite.contains($0)) && $0 != "one" }
        // Alone, "melhor" is said of anything.
        return !bare.isEmpty && (isManner(bare) || ["melhor", "better"].contains(bare.drop { degrees.contains($0) }.joined(separator: " ")))
    }

    /// "Maior", "aumenta isso", "mais claro", "refaz", "faz de novo", "resume isso", "troca mar por lua": with no text named.
    private static func isOfAnything(_ first: String, _ rest: [String]) -> Bool {
        let all = [first] + rest, after = Array(rest.dropFirst(pointed(rest)))
        if ofASize.contains(first) || summing.contains(first) || replacing.contains(first) || !ofTheScreenToo.isDisjoint(with: all) { return true }
        return undoing.contains(first) && (after.isEmpty || again.contains(after)) || making.contains(first) && again.contains(after) || again.contains(all)
    }

    /// "Troca por um mais curto", "troca o título", "troca mar por lua", "muda sábado pra domingo".
    private static func replaced(_ first: String, _ rest: [String]) -> WritingRequest? {
        if noun(in: rest) != nil { return .init(kind: .remake, namesText: true) }
        let turns = ActionVerbs.forms(["mudar"]).union(["change"]).contains(first) ? ["para", "pra", "pro", "to"] : []
        // "Muda pro português".
        if isManner(Array(rest.dropFirst(pointed(rest)))) { return .init(kind: .remake, namesText: false) }
        guard let by = rest.firstIndex(where: (["por", "for", "with"] + turns).contains), by + 1 < rest.count, rest.count <= 9 else { return nil }
        let new = Array(rest[(by + 1)...])
        if by == 0 || by == 1 && pointers.contains(rest[0]) {
            return noun(in: new) != nil || isManner(new.filter { !indefinite.contains($0) && $0 != "one" }) ? .init(kind: .remake, namesText: false) : nil
        }
        let out = rest[..<by].drop { definite.contains($0) || ["palavra", "word", "trecho", "de"].contains($0) }
        return out.isEmpty ? nil : .init(kind: .remake, namesText: false, swapped: out.joined(separator: " "))
    }

    /// "Maior", "um pouco mais curto", "less formal", "para o inglês".
    private static func isManner(_ words: [String]) -> Bool {
        let rest = Array(words.drop { degrees.contains($0) })
        guard let first = rest.first else { return false }
        if isInALanguage(rest) { return true }
        if comparatives.contains(first) { return rest.count == 1 }
        return ["mais", "menos", "more", "less"].contains(first) && rest.count == 2 && manners.contains(rest[1])
    }

    /// "Em inglês", "pro espanhol", "into French".
    private static func isInALanguage(_ words: [String]) -> Bool {
        guard let first = words.first, ["em", "para", "pra", "pro", "no", "in", "into", "to"].contains(first) else { return false }
        let language = words.dropFirst().drop { articles.contains($0) }
        return language.count == 1 && language.allSatisfy(languages.contains)
    }

    static func isLanguage(_ word: String) -> Bool { languages.contains(word) }
    /// "Mais formal", "friendlier", wherever it is said in `words`.
    static func sayHow(_ words: [String]) -> Bool {
        words.contains(where: comparatives.contains)
            || zip(words, words.dropFirst()).contains { ["mais", "menos", "more", "less"].contains($0) && manners.contains($1) }
    }

    /// "Um bolo maior": something compared to another.
    static func isComparative(_ word: String) -> Bool { comparatives.contains(word) || ["mais", "menos", "more", "less", "melhor", "better"].contains(word) }

    // MARK: - A part of it

    private static func isOfTheLetters(_ verb: String, _ said: [String]) -> Bool {
        guard let at = said.prefix(3).firstIndex(where: titles.contains), !writing.contains(verb), let last = said.last else { return false }
        let tail = said[(at + 1)...]
        return ofASize.contains(verb) && tail.isEmpty || tail.first.map(["font", "color", "colour", "size", "style"].contains) == true
            || (1...3).contains(tail.count) && (ofTheLetters.contains(last) || ofTheScreenToo.contains(last))
    }

    /// What changes one part of the text there is, and nothing else of it. Nil for what is said of anything else.
    private static func ofAPart(_ verb: String, _ said: [String]) -> WritingRequest? {
        guard !said.isEmpty else { return nil }
        // "Take out the second line", "get rid of the emoji".
        let isInTwo = ["take", "leave", "get"].contains(verb) && ["out", "rid"].contains(said[0])
        let first = isInTwo ? "remove" : verb, rest = isInTwo ? Array(said.drop { ["out", "rid", "of"].contains($0) }) : said
        func part(_ named: String? = nil, of text: String? = nil, swapped: [String] = [], isOfAText: Bool = true, isLoose: Bool = false) -> WritingRequest {
            let isPointed = rest.first.map(definite.contains) == true || pointsAtAText(rest), noun = text ?? named
            var request = WritingRequest(kind: .remake, namesText: noun != nil, isLoose: isLoose, pointed: isPointed ? noun : nil,
                                         swapped: swapped.isEmpty ? nil : swapped.joined(separator: " "), noun: noun)
            // A title and the words to swap are given, whatever they name: "põe o título Reunião de quarta".
            let isGiven = !swapped.isEmpty || isTitle(named)
            (request.isWhole, request.isOfAText, request.isOfAPart, request.part) = (isGiven ? !needsMore(rest) : isWhole(rest, kind: .remake), isOfAText, true, named)
            return request
        }
        func isElsewhere(_ words: some Sequence<String>) -> Bool { words.contains { OpenMicrophoneFilter.isOfAPage($0) || isText($0) } || isOfTheHouse(Array(words)) }
        if let (title, text) = ofATitle(first, rest) {
            var request = part(title, of: text)
            request.addsATitle = ![replacing, renaming, erasing, changing, tidying, leaving].contains { $0.contains(first) }
            // "Traduz o título", with an article there too.
            if changing.contains(first) { request.mayBeOf = .page }
            return request
        }
        if erasing.contains(first) {
            if let named = aPart(rest) {
                guard items.contains(named) else { return part(named) }
                // Of a list that was just written, and of a cart on the screen.
                var request = part(isOfAText: false, isLoose: true)
                request.mayBeOf = .page
                return request
            }
            // "Tira o leite", "tira o leite da lista": only of a text that has it. "Apaga a luz" is of the room, whatever the poem says.
            let out = rest.drop { definite.contains($0) }, what = out.prefix { !ofTheText.contains($0) && !["of", "from"].contains($0) }
            guard out.count < rest.count, (1...3).contains(what.count), !what.contains(where: { OpenMicrophoneFilter.isOfAPage($0) || isText($0) }),
                  out.count == what.count ? takingOut.contains(first) || !isOfTheHouse(Array(what)) : isOfText(out.last) else { return nil }
            return part(swapped: Array(what), isOfAText: false, isLoose: true)
        }
        if putting.contains(first) || adding.contains(first), let end = atAnEnd(rest) {
            // "Um solzinho no começo", "a smiley at the end".
            let what = rest[..<end]
            guard (2...6).contains(what.count), indefinite.contains(what[0]) || numbers.contains(what[0]), !isElsewhere(what) else { return nil }
            return part()
        }
        if replacing.contains(first) {
            guard let swapped = replaced(first, rest)?.swapped, !isElsewhere(swapped.split(separator: " ").map(String.init)) else { return nil }
            return part(swapped: [swapped], isOfAText: false)
        }
        return corrected([first] + rest).map { part(swapped: $0, isOfAText: false, isLoose: true) }
    }

    /// "Troca o título pra Maré", "põe o título Compras", "add a title: Compras", "apaga o título", "traduz o título": the title, and what it
    /// calls the text it is of ("o título do poema").
    private static func ofATitle(_ first: String, _ rest: [String]) -> (title: String, of: String?)? {
        // "Give it a title".
        let said = Array(rest.drop { $0 == "it" })
        guard let at = said.prefix(3).firstIndex(where: titles.contains), said[..<at].allSatisfy({ definite.contains($0) || indefinite.contains($0) || ["novo", "new"].contains($0) })
        else {
            // "Põe conta do jantar como título".
            guard putting.contains(first), let last = said.last, titles.contains(last) else { return nil }
            return ["como", "de", "as"].contains(said.dropLast().last { !definite.contains($0) && !indefinite.contains($0) }) ? (last, nil) : nil
        }
        let changes = replacing.contains(first) || renaming.contains(first), makes = making.contains(first) || writing.contains(first)
        var tail = Array(said[(at + 1)...]), text: String?
        guard changes || putting.contains(first) || adding.contains(first) || giving.contains(first) || erasing.contains(first) || changing.contains(first)
                || tidying.contains(first) || makes && (tail.isEmpty || pointsAtAText(said)) || (makes || leaving.contains(first)) && isManner(tail) else { return nil }
        // "O título do poema", "a title for it".
        let owner = tail.dropFirst().first { !definite.contains($0) }
        if let joint = tail.first, ofTheText.contains(joint) || ["of", "for", "on", "to", "pra", "para"].contains(joint), let owner, isOfText(owner) {
            if isText(owner) { text = owner }
            tail = Array(tail.drop { $0 != owner }.dropFirst())
        }
        // "No centro da página" is no title, and "no começo" is where one goes.
        guard let how = tail.first, ["em", "no", "na", "ao", "in", "on", "at"].contains(how) else { return (said[at], text) }
        return isManner(tail) || atAnEnd(tail) == 0 ? (said[at], text) : nil
    }

    /// "A última estrofe", "as duas primeiras linhas", "o emoji", "a palavra talvez", "the last sentence of the poem": the part they name.
    private static func aPart(_ words: [String]) -> String? {
        // "Essa frase" is the one they are in.
        let rest = words.drop { ["o", "a", "os", "as", "the", "todo", "toda", "todos", "todas", "all"].contains($0) }
        let named = rest.drop { following.contains($0) || following.contains(String($0.dropLast())) || numbers.contains($0) }
        guard rest.count < words.count else { return nil }
        // "O último", "the last one".
        guard let part = named.first else { return rest.isEmpty ? nil : "item" }
        let tail = named.dropFirst()
        if items.contains(part) { return tail.isEmpty || isOfText(tail.last) ? part : nil }
        // "A parte do bolo", "the part about the cake".
        if ["parte", "trecho", "part", "bit"].contains(part) { return tail.count > 1 && !tail.contains(where: OpenMicrophoneFilter.isOfAPage) ? part : nil }
        guard parts.contains(part) || parts.contains(String(part.dropLast())) || smallParts.contains(part) else { return nil }
        guard let next = tail.first, !["palavra", "word"].contains(part), !["que", "sobre", "com", "seguinte", "that", "about", "with", "where"].contains(next) else { return part }
        // "A linha do tempo" is no line of a text.
        return (ofTheText.contains(next) || ["de", "of", "from", "in"].contains(next)) && isOfText(tail.last) ? part : nil
    }

    /// Which of `words` go in the list there is, and whether they go first: "bota macarrão no final", "põe café e açúcar na lista", "add pasta to the
    /// list". Nil for what has to be made out before it is written ("a data", "um coração"), and for what is of the screen.
    static func added(_ words: [String]) -> (what: Range<Int>, isAtTheTop: Bool, whole: Added.Whole?)? {
        // "E-mail" is heard as two words, and is one here.
        let heard = words.indices.filter { !(words[$0] == "mail" && $0 > 0 && words[$0 - 1] == "e") } + [words.count], words = joined(words)
        var left = opened(words).words
        while let closing = (closings + [["tambem"], ["too"]]).first(where: { left.count > $0.count && Array(left.suffix($0.count)) == $0 }) { left.removeLast(closing.count) }
        if left.first == "also" || left.first == "tambem" { left.removeFirst() }
        guard let start = words.indices.first(where: { words[$0...].starts(with: left) }), let verb = left.first, putting.contains(verb) || adding.contains(verb) || noting.contains(verb) else { return nil }
        // "No final da página" is of what is written there, as "no final do texto".
        if let last = left.last, ["pagina", "folha", "page"].contains(last) { left[left.count - 1] = "texto" }
        // "To the end of the list" is "at the end of the list".
        if let to = left.lastIndex(of: "to"), to + 2 < left.count, left[to + 1] == "the", ends.contains(left[to + 2]) { left[to] = "at" }
        let rest = Array(left.dropFirst()), lists = [["na", "lista"], ["nessa", "lista"], ["nesta", "lista"], ["a", "lista"], ["to", "the", "list"], ["on", "the", "list"], ["in", "the", "list"], ["to", "this", "list"], ["nela"], ["to", "it"]]
        let ofAList = lists.first { rest.count > $0.count && Array(rest.suffix($0.count)) == $0 }.map { rest.count - $0.count }
        // "Acrescenta macarrão", "add milk": in few words, and no "adiciona 5 minutos".
        let isShort = adding.contains(verb) && rest.count <= 4 && prepositions.union(["para", "pra", "pro", "ao", "aos", "at", "for"]).isDisjoint(with: rest)
            && rest.first.map { !numbers.contains($0) && $0.first?.isNumber != true } == true
        let isLast = [["por", "ultimo"], ["last"]].first { rest.count > $0.count && Array(rest.suffix($0.count)) == $0 }.map { rest.count - $0.count }
        guard let end = ofAList ?? isLast ?? atAnEnd(rest) ?? (isShort ? rest.count : nil), let what = itself(rest, 0..<end), what.count <= 12 else { return nil }
        // "Põe a música no final" may be of a player. "Pasta" is a folder in Portuguese alone.
        guard ofAList != nil || !rest[what].contains(where: { (OpenMicrophoneFilter.isOfAPage($0) || isText($0)) && !($0 == "pasta" && english.contains(verb)) }) else { return nil }
        return (heard[start + 1 + what.lowerBound]..<heard[start + 1 + what.upperBound], !tops.isDisjoint(with: rest[end...]), ofAList != nil ? .list : whole(rest[end...]))
    }
    /// "No final da nota" is of all of it, "no final da lista" of the list, and "no final dela" says no more than "no final".
    private static func whole(_ place: ArraySlice<String>) -> Added.Whole? {
        if place.contains(where: ["lista", "listas", "list", "lists"].contains) { return .list }
        return place.last.map { isText($0) || places.contains($0) || ["tudo", "everything"].contains($0) } == true ? .text : nil
    }
    /// Of "e café também", "and milk too" and "bota sal também", the things. Nil without one of those words, and for what may be a sentence of
    /// somebody's ("e eu também", "e comprei café"), of a day, or the end of it all ("e pronto").
    static func oneMore(_ words: [String]) -> Range<Int>? {
        var left = opened(words).words
        guard let start = words.indices.first(where: { words[$0...].elementsEqual(left) }) else { return nil }
        var says = !Set(words[..<start]).isDisjoint(with: ["e", "and"])
        if left.count > 1, putting.contains(left[0]) || noting.contains(left[0]) { (says, left) = (left.contains("tambem") || left.contains("too"), Array(left.dropFirst())) }
        if left.count > 1, left[0] == "also" || left[0] == "tambem" { (says, left) = (true, Array(left.dropFirst())) }
        let first = words.count - left.count, extra = [["tambem"], ["too"], ["as", "well"]]
        while let closing = (closings + extra).first(where: { left.count > $0.count && Array(left.suffix($0.count)) == $0 }) {
            says = says || extra.contains(closing)
            left.removeLast(closing.count)
        }
        guard says, let what = itself(words, first..<first + left.count), what.count <= 8 else { return nil }
        guard !StopPhrases.isStopSaidAlone(Array(words[what])) else { return nil }
        // "A can of beans".
        let isACan = what.count > 2 && words[what.lowerBound] == "can" && words[what.lowerBound + 1] == "of"
        return words[what].dropFirst(isACan ? 1 : 0).contains { sentences.contains($0) || $0.count >= 4 && $0.hasSuffix("ei") || OpenMicrophoneFilter.isOfAPage($0) || isText($0) } ? nil : what
    }
    /// Whether `words`, said with no verb of putting, are a thing and not a sentence: "papel higiênico", "dois quilos de arroz". "O arroz acabou", "a carne
    /// custa caro" and "as crianças" are talk, and so is what may be: a word that agrees with "o papel" is no verb, and nobody knows of "chega".
    static func isAThing(_ words: ArraySlice<String>) -> Bool {
        let isTheOne = words.first.map { ["o", "a", "os", "as", "the"].contains($0) } == true, rest = Array(words.drop(while: owning.contains))
        // "Dog food" is of the shop, and "custa dez reais" says how much.
        guard let first = rest.first, !isSomebody(first) || !isTheOne && rest.count > 1 && ["dog", "cat", "baby", "kids", "cachorro"].contains(first), !(rest.count == 1 && remarks.contains(first)), !["muito", "muita", "tao", "bastante", "very", "really"].contains(first),
              rest.count < 2 || isANumber(first) || !isANumber(rest[1]), !rest.contains(where: { ["tambem", "too", "also"].contains($0) }) else { return false }
        for (index, word) in rest.enumerated() where isAVerb(word) {
            // "Sliced bread", "a can of beans".
            if index == 0 && rest.count > 1 && word.hasSuffix("ed") || word == "can" && index + 1 < rest.count && rest[index + 1] == "of" { continue }
            return false
        }
        // "O leite" with more after it: "integral", "de coco", and no verb.
        guard isTheOne, rest.count > 1 else { return true }
        let more = rest.indices.dropFirst().filter { !linking.contains(rest[$0]) && !linking.contains(rest[$0 - 1]) }
        if words.first == "the" { return !first.hasSuffix("s") && more.allSatisfy { !rest[$0].hasSuffix("s") && !["out", "up", "down", "off", "away", "over", "back", "again"].contains(rest[$0]) } }
        return more.allSatisfy { index in ["o", "s", "l", "z", "r", "ada", "ida", "osa", "aria"].contains(where: rest[index].hasSuffix) && !rest[index].hasSuffix("mos") }
    }
    private static func isANumber(_ word: String) -> Bool { numbers.contains(word) || word.first?.isNumber == true }
    private static let owning: Set<String> = ["o", "a", "os", "as", "the", "meu", "minha", "meus", "minhas", "seu", "sua", "seus", "suas", "teu", "tua", "nosso", "nossa", "my", "your", "our", "his", "her", "their"]
    private static func isAVerb(_ word: String) -> Bool {
        word != "s" && DictatedWords.verbs.contains(word) || CalledByName.isPast(word) && !["fava", "favas", "guava"].contains(word) || irregular.contains(word)
    }
    private static let irregular: Set<String> = [
        "ran", "broke", "left", "quit", "sold", "said", "told", "found", "spent", "froze", "woke", "slept", "ate", "drank", "bought", "brought", "thought", "forgot", "threw", "hurt", "spoke", "wrote", "drove", "rang", "stole", "blew",
        "flew", "knew", "met", "paid", "sent", "wore",
    ]
    /// "As crianças", "o pessoal", "dad": who may come too.
    private static func isSomebody(_ word: String) -> Bool {
        [word, word.hasSuffix("s") ? String(word.dropLast()) : word].contains { OpenMicrophoneFilter.family.contains($0) || OpenMicrophoneFilter.vocatives.contains($0) || people.contains($0) }
    }
    private static let people: Set<String> = [
        "familia", "turma", "povo", "amigo", "amiga", "colega", "chefe", "professor", "professora", "neto", "neta", "sobrinho", "sobrinha", "cunhado", "cunhada", "genro", "nora", "moca", "moco", "rapaz", "visita", "pais",
        "family", "friend", "boss", "teacher", "boy", "girl", "guy", "people", "folk", "everybody", "everyone", "somebody", "someone", "nephew", "niece", "cousin",
    ]
    /// What is told of a thing, said alone: "e caro", "and far".
    private static let remarks: Set<String> = [
        "caro", "cara", "barato", "barata", "longe", "perto", "bom", "boa", "otimo", "otima", "ruim", "lindo", "linda", "bonito", "bonita", "feio", "feia", "certo", "errado", "facil", "dificil", "cedo", "tarde", "rapido", "devagar", "gostoso",
        "gostosa", "legal", "triste", "feliz", "expensive", "cheap", "far", "close", "good", "great", "nice", "bad", "right", "wrong", "easy", "hard", "early", "late", "fast", "slow", "cool", "fun",
    ]
    private static let linking: Set<String> = ["de", "do", "da", "dos", "das", "com", "sem", "em", "no", "na", "para", "pra", "pro", "ao", "of", "with", "for", "without"]
    /// Whether words that begin with "e", right after something went in a list, only tell something: "e aí ele foi", "e a carne é cara".
    static func isTalk(_ words: [String]) -> Bool {
        let left = opened(words).words
        guard left.count < words.count, !Set(words.prefix(words.count - left.count)).isDisjoint(with: ["e", "and"]) else { return false }
        let subject = left.drop(while: owning.contains).first
        // "Mais café" and "um pão" may go in it: the model tells.
        guard left.first.map({ indefinite.contains($0) || another.contains($0) }) != true else { return false }
        return left.contains(where: sentences.contains) || left.contains { isAVerb($0) || speakers.contains($0) } || left.dropLast().contains { ["tambem", "too", "also"].contains($0) } && left.first != "tambem" && left.first != "also" || subject.map(isSomebody) == true
    }
    private static let speakers: Set<String> = ["eu", "ele", "ela", "eles", "elas", "gente", "voce", "voces", "vc", "i", "he", "she", "we", "they", "you"]
    /// They are in what people tell and ask, and in the name of nothing that goes in a list.
    private static let sentences: Set<String> = [
        "eu", "voce", "vc", "ele", "ela", "eles", "elas", "nos", "gente", "me", "te", "se", "que", "quem", "qual", "quando", "onde", "como", "quanto", "porque", "nao", "sim", "so", "mais", "menos", "tudo", "nada", "assim",
        "hoje", "amanha", "ontem", "agora", "depois", "logo", "tem", "tenho", "quer", "quero", "vou", "vai", "vamos", "foi", "ta", "esta", "estou", "sou", "era", "gosto", "gosta", "acho", "preciso", "precisa", "sei", "sabe",
        "i", "you", "he", "she", "we", "they", "it", "my", "what", "who", "when", "where", "how", "why", "not", "yes", "more", "less", "today", "tomorrow", "yesterday", "later", "then", "is", "are", "was", "have", "has", "want",
        "need", "like", "will", "can", "do", "did", "does", "pronto", "chega", "basta", "beleza", "fim", "dai", "entao", "proximo", "proxima", "outro", "outra", "done", "enough", "all", "next", "other",
    ]
    /// The thing itself, with no article and none of the "aí" and "também" around it; nil when it says no more than "isso", "mais um" or "a data".
    static func itself(_ words: [String], _ item: Range<Int>) -> Range<Int>? {
        var (start, end) = (item.lowerBound, item.upperBound)
        while start < end, around.contains(words[start]) || ["o", "a", "os", "as", "the", "some"].contains(words[start]) { start += 1 }
        while start < end, around.contains(words[end - 1]) { end -= 1 }
        // "Uma dúzia de ovos" says how much, and "um coração" what to draw.
        let isAMeasure = end - start > 3 && measures.contains(words[start + 1]) && ["de", "of"].contains(words[start + 2])
        guard start < end, isAMeasure || ![definite, indefinite, pointers, another, function, toMakeOut].contains(where: { $0.contains(words[start]) }) else { return nil }
        let thing = Array(words[start..<end])
        return isAGoodbye(thing) || isToSomebody(thing) ? nil : start..<end
    }
    private static let measures: Set<String> = [
        "quilo", "duzia", "litro", "pacote", "caixa", "lata", "garrafa", "pote", "saco", "maco", "cabeca", "barra", "fatia", "metro", "grama", "pound", "dozen", "gallon", "bottle", "bag", "box", "can", "jar", "loaf", "pack", "bunch", "carton",
    ]
    /// "Te amo", "me avisa", "call me", "take care": words of somebody to somebody. "Me matricular na academia" and "ligar pra ela" are things to do.
    static func isToSomebody(_ words: [String]) -> Bool {
        guard let first = words.first else { return false }
        if ["me", "se", "te"].contains(first), words.count > 1 { return !SearchSites.isInfinitive(words[1]) }
        if words.starts(with: ["take", "care"]) || words.starts(with: ["all", "the", "best"]) { return words.dropFirst(2).first != "of" }
        if words.count < 3, first == "best" || first == "talk" { return true }
        return first == "nos" || feeling.contains(first) || words.last == "love" || words.contains { told.contains($0) }
    }
    private static let feeling: Set<String> = [
        "fica", "fique", "fiquem", "amo", "sinto", "espero", "esperamos", "conto", "contamos", "estamos", "tamo", "tamos", "desculpa", "desculpe", "desculpem", "perdao", "stay", "keep", "sorry", "yours", "looking", "have",
    ]
    private static let told: Set<String> = ["te", "ti", "mim", "voce", "voces", "vc", "vcs", "eu", "comigo", "contigo", "deus", "you", "me", "us", "we", "i", "god"]
    /// "Obrigado", "um abraço", "bom dia", "por favor", "best regards": what is said to somebody, and no thing.
    static func isAGoodbye(_ text: String) -> Bool { isAGoodbye(TextNormalizer.words(TextNormalizer.normalize(text))) }
    private static func isAGoodbye(_ words: [String]) -> Bool {
        guard let first = words.first else { return false }
        // A candle "de parabéns" is a thing.
        if !courtesies.isDisjoint(with: words.prefix { !["de", "do", "da", "of"].contains($0) }) { return true }
        if words.count > 1, ["bom", "boa", "bons", "boas", "feliz", "good", "happy", "merry"].contains(first), occasions.contains(words[1]) { return true }
        return ["oi", "ola", "hi", "hey", "hello", "dear", "prezado", "prezada", "prezados", "prezadas"].contains(first) || words.count > 1 && ["ate", "see"].contains(first)
    }
    private static let occasions: Set<String> = [
        "dia", "tarde", "noite", "manha", "semana", "fim", "sorte", "viagem", "trabalho", "descanso", "festas", "ferias", "natal", "ano", "aniversario", "pascoa",
        "morning", "afternoon", "evening", "night", "day", "week", "weekend", "luck", "trip", "holidays", "birthday", "christmas", "new", "easter",
    ]
    private static let courtesies: Set<String> = [
        "obrigado", "obrigada", "obrigados", "obrigadas", "obg", "valeu", "vlw", "grato", "grata", "gratos", "agradeco", "agradecido", "agradecida", "abraco", "abracos", "abs", "beijo", "beijos", "bjs", "bjo", "att",
        "abracao", "beijao", "saudade", "saudades", "aguardo", "hugs", "kisses",
        "atenciosamente", "cordialmente", "respeitosamente", "saudacoes", "tchau", "adeus", "parabens", "favor", "carinhosamente",
        "thanks", "thank", "thx", "cheers", "regards", "sincerely", "bye", "goodbye", "congrats", "congratulations", "xoxo", "please",
    ]
    private static let around: Set<String> = ["ai", "la", "aqui", "ali", "tambem", "there", "here", "also", "too"]
    /// "Anota macarrão na lista", "joga no final": only of a place that is said.
    private static let noting = ActionVerbs.forms(["anotar", "meter", "jogar"])
    /// They stand for something else: the sign, the day, who writes, how much it all is, where it is.
    private static let toMakeOut: Set<String> = [
        "ponto", "pontos", "virgula", "espaco", "exclamacao", "interrogacao", "carinha", "coracao", "coracoes", "data", "hora", "horario", "nome", "nomes", "total", "soma", "numero", "numeros", "todos", "todas",
        "telefone", "endereco", "preco", "precos", "valor", "valores", "senha", "phone", "address", "price", "prices", "password",
        "period", "dot", "comma", "space", "exclamation", "question", "smiley", "heart", "hearts", "date", "time", "name", "names", "sum", "number", "numbers",
    ]

    static func isAtTheTop(_ words: [String]) -> Bool { !tops.isDisjoint(with: words) }
    /// "No final", "at the beginning", which a story has too.
    static func isOfATextEnd(_ words: ArraySlice<String>) -> Bool { !ends.isDisjoint(with: words) }

    /// Where "no começo", "lá no fim da nota", "at the top" begin, when that is how `words` end.
    static func atAnEnd(_ words: [String]) -> Int? {
        words.indices.first { start in
            if under.contains(words[start]) { return start + 1 == words.count || isOfText(words.last) }
            guard ["no", "ao", "at", "on", "em", "la"].contains(words[start]) else { return false }
            let place = words[start...].drop { ["la", "bem", "no", "ao", "em", "at", "on", "the", "very"].contains($0) }
            guard let end = place.first, ends.contains(end) || end == "cima" && words[place.startIndex - 1] == "em" else { return false }
            return place.count == 1 || isOfText(place.last)
        }
    }

    /// "Do poema", "da nota", "dele": the last word says it is of the text.
    private static func isOfText(_ word: String?) -> Bool {
        word.map { isText($0) || places.contains($0) || pointers.contains($0) || ["dele", "dela", "disso"].contains($0) } == true
    }

    /// "(Não,) melhor amanhã cedo", "quer dizer, sexta", "não é equipe, é fornecedores": the last words were to be others. The ones that are
    /// to go, when they are said.
    private static func corrected(_ words: [String]) -> [String]? {
        func isWhat(_ new: ArraySlice<String>) -> Bool {
            guard let one = new.first, new.count <= 6 else { return false }
            return !CalledByName.imperatives.contains(one) && !HeardOrder.isInfinitive(one) && !ofTheTalk.contains(one)
                && !new.contains { isText($0) || OpenMicrophoneFilter.isOfAPage($0) || somebody.contains($0) }
        }
        let turns: [(no: [String], yes: [[String]])] = [
            (["nao", "e"], [["e"]]), (["it's", "not"], [["it's"], ["but"]]), (["it", "is", "not"], [["it", "is"], ["it's"], ["but"]]), (["not"], [["but"], ["it's"]]),
        ]
        for (no, yes) in turns where words.starts(with: no) {
            guard let turn = words.indices.dropFirst(no.count + 1).first(where: { at in yes.contains { words[at...].starts(with: $0) } }), turn - no.count <= 4,
                  let said = yes.first(where: { words[turn...].starts(with: $0) }), isWhat(words[(turn + said.count)...]) else { continue }
            let gone = words[no.count..<turn].drop { definite.contains($0) }
            return gone.isEmpty ? nil : Array(gone)
        }
        let openings = [["melhor"], ["better"], ["quer", "dizer"], ["na", "verdade"], ["i", "mean"], ["actually"], ["make", "that"]]
        return openings.contains { words.starts(with: $0) && isWhat(words.dropFirst($0.count)) } ? [] : nil
    }

    // MARK: - New text

    private static func composing(_ first: String, _ rest: [String], afterText: Bool) -> WritingRequest? {
        let writes = writing.contains(first)
        guard writes || making.contains(first) else { return nil }
        if noun(in: rest) != nil {
            // "Faz a lista" is asked of whoever goes to the market.
            if !writes, definite.contains(rest[0]), isOfTheHouse(rest) || !Set(rest).isDisjoint(with: ["lista", "listas", "list", "lists"]) { return nil }
            return .init(kind: .compose, namesText: true)
        }
        return WrittenComposition.isComposition(rest.joined(separator: " ")) ? .init(kind: .compose, namesText: writes) : nil
    }

    /// Where the piece of writing is named, right after what introduces it: "um poema", "outra versão", "a short funny story".
    private static func noun(in words: [String]) -> Int? {
        let start = words.prefix { ["me", "mim", "pra", "para"].contains($0) }.count
        guard start < words.count, definite.contains(words[start]) || indefinite.contains(words[start]) else { return nil }
        for index in (start + 1)..<max(start + 1, min(words.count, start + 5)) {
            if isText(words[index]) { return index }
            if function.contains(words[index]) || definite.contains(words[index]) || indefinite.contains(words[index]) || isOfTheHouse([words[index]]) { return nil }
        }
        return nil
    }

    private static func isWhole(_ words: [String], kind: Kind) -> Bool {
        if words.contains(where: DirectWriteRequest.followUpWords.contains) { return false }
        // "… e abre o Safari": another order.
        if zip(words, words.dropFirst()).contains(where: { ["e", "and"].contains($0) && CalledByName.imperatives.contains($1) }) { return false }
        // "Refaz isso com os dados da página".
        guard elsewhere.isDisjoint(with: words) else { return false }
        guard kind == .compose else { return true }
        // "Mais um parágrafo", "um resumo do texto", "o que eu escrevi": of what is written there, which has to be read.
        if more(words) == true || pointsAtAText(words) || isNextPart(words) || !ofTheirs.isDisjoint(with: words) { return false }
        // "Um resumo", "uma legenda divertida": it does not say of what.
        if let noun = words.firstIndex(where: madeFromAnother.contains), saysNoSubject(words[(noun + 1)...]) { return false }
        // "Um resumo do documento", "um texto explicando o gráfico", "um título pra nota".
        for index in words.indices.dropFirst(2) where shown.contains(words[index]) {
            if ofTheText.contains(words[index - 1]) || definite.contains(words[index - 1]) || ["pra", "nos", "nas", "aos"].contains(words[index - 1]) { return false }
        }
        // "Uma lista dos e-mails" too. A poem and a story may be known by heart.
        let heart = [sort(of: "poema"), sort(of: "historia")]
        for index in words.indices.dropFirst(2) where isText(words[index]) && !heart.contains(sort(of: words[index])) {
            if ["do", "da", "dos", "das"].contains(words[index - 1]) || definite.contains(words[index - 1]) && ["of", "from"].contains(words[index - 2]) { return false }
        }
        // To somebody: there are other fields to fill.
        if let noun = words.firstIndex(where: ["email", "mensagem", "message", "carta", "letter", "convite", "invitation"].contains), noun + 1 < words.count,
           ["para", "pra", "pro", "ao", "to"].contains(words[noun + 1]) { return false }
        // "… no começo da nota", "… at the end": the cursor has to go there first.
        for (index, word) in words.enumerated() where ends.contains(word) && index > 0 {
            if ["no", "ao"].contains(words[index - 1]) || index > 1 && words[index - 2] == "at" { return false }
        }
        return pointing.isDisjoint(with: words)
    }

    /// Whether the words they give are followed by another order ("… e depois salva"), or are to be read first ("pelo nome do arquivo").
    private static func needsMore(_ words: [String]) -> Bool {
        words.indices.contains { index in
            if ["e", "and"].contains(words[index]) {
                return words[(index + 1)...].drop { ["depois", "entao", "then", "ai"].contains($0) }.first.map(CalledByName.imperatives.contains) == true
            }
            return elsewhere.contains(words[index]) && index > 0
                && (definite.contains(words[index - 1]) || ofTheText.contains(words[index - 1]) || ["desse", "dessa", "deste", "desta"].contains(words[index - 1]))
        }
    }

    /// "Resume essa página", "faz uma lista do que tem nesse site", "a summary of this article": a new text, made from what the last words point at.
    /// `kind`: "essa nota" is what is in the notes.
    static func isMadeFromWhatIsShown(_ words: [String], butNot kind: NewItemKind) -> Bool {
        let words = opened(words).words
        guard let verb = words.first, words.count > 1, let last = words.last, !NewItemKind.kinds(in: [last]).contains(kind) else { return false }
        // "(A nota) que está aberta": with no accents, the verb is written as "this".
        let before = words.count > 2 && words[words.count - 3] == "que" ? "" : words[words.count - 2]
        guard ["isso", "isto", "disso", "disto", "this", "that", "it"].contains(last) || demonstratives.contains(before)
                || elsewhere.contains(last) && (definite.contains(before) || ofTheText.contains(before)) else { return false }
        return summing.contains(verb) || ["traduz", "traduza", "traduzir", "translate"].contains(verb)
            || !writing.union(making).union(putting).union(keeping).isDisjoint(with: [verb]) && read(["escreve"] + words.dropFirst(), afterText: false)?.kind == .compose
    }

    private static let demonstratives: Set<String> = ["esse", "essa", "este", "esta", "desse", "dessa", "deste", "desta", "nesse", "nessa", "neste", "nesta", "this", "that"]
    private static let keeping = ActionVerbs.forms(["anotar", "salvar", "guardar"]).union(["save"])

    /// Whether `words`, right after the name of a text, leave out what it is about. "Em três linhas" is how long it is.
    private static func saysNoSubject(_ words: ArraySlice<String>) -> Bool {
        !words.indices.contains { index in
            guard ["sobre", "de", "do", "da", "dos", "das", "para", "pra", "pro", "about", "of", "for", "on"].contains(words[index]), index + 1 < words.endIndex else { return false }
            return !numbers.contains(words[index + 1]) && !words[index + 1].allSatisfy(\.isNumber)
        }
    }

    /// "(Um resumo) do texto", "(a title) for it": what the new text is for, or is made from, is the one there is.
    private static func pointsAtAText(_ words: [String]) -> Bool {
        guard let noun = words.firstIndex(where: isText) else { return false }
        let rest = words[(noun + 1)...], joints = rest.prefix { ofTheText.contains($0) || definite.contains($0) || ["de", "para", "pra", "of", "for", "to", "on"].contains($0) }
        guard rest.count == joints.count + 1, let last = rest.last else { return false }
        return pointers.contains(last) || ["disso", "disto", "nisso", "dele", "dela", "nele", "nela"].contains(last)
            || isText(last) && joints.contains { ofTheText.contains($0) || definite.contains($0) }
    }

    /// Whether `request` points at something the person is looking at, or that is kept somewhere: "um resumo desta página", "uma lista com
    /// isso". The text for it has to be read first, and nothing of it is written from the words alone.
    public static func pointsAtTheScreen(_ request: String) -> Bool {
        let words = joined(CalledByName.words(request))
        return !pointing.union(elsewhere).isDisjoint(with: words) || pointsAtAText(words)
    }

    // MARK: - Words

    /// How large a part of a text is: whole lines of it, sentences of a line, or words of a sentence.
    public enum Size: Hashable, Sendable { case lines, sentences, words }
    /// Nil for what is no part of one ("título", "texto").
    public static func size(of part: String) -> Size? {
        let one = parts.contains(part) ? part : String(part.dropLast())
        if ["frase", "sentence", "parte", "trecho", "part", "bit"].contains(one) || ["parte", "part", "bit"].contains(part) { return .sentences }
        return parts.contains(one) ? .lines : smallParts.contains(part) ? .words : nil
    }

    static func isText(_ word: String) -> Bool { texts.contains(word) }
    static var textNames: Set<String> { texts }
    public static func isTitle(_ noun: String?) -> Bool { noun.map(titles.contains) == true }

    /// What `words` call the text: the piece of writing they name before a part of it ("um título pro poema").
    public static func noun(naming words: ArraySlice<String>) -> String? {
        words.first { sort(of: $0) != nil } ?? words.first(where: isText)
    }

    /// What the text that `request` left is called. `isOfTheScreen`: one it points at is not it. "Resume esse e-mail" leaves a
    /// summary, and "o que diz essa mensagem?" nothing with a name.
    public static func noun(leftBy request: String, isOfTheScreen: Bool) -> String? {
        let words = joined(CalledByName.words(request))
        func isPointedAt(_ index: Int) -> Bool {
            let before = words[..<index].suffix(2).last { definite.contains($0) || indefinite.contains($0) || ofTheText.contains($0) }
            return before.map { !indefinite.contains($0) && !($0 == "a" && englishTexts.contains(words[index])) } == true
        }
        return noun(naming: words.indices.filter { !isOfTheScreen || !isPointedAt($0) }.map { words[$0] }[...])
            ?? (summing.isDisjoint(with: words) ? nil : "resumo")
    }

    /// Which piece of writing `noun` is, among the ones that are surely not each other. Nil for what is said of any of them
    /// ("texto", "versão") and for a part of one ("título", "estrofe").
    public static func sort(of noun: String?) -> Int? { noun.flatMap { noun in sorts.firstIndex { $0.contains(noun) } } }

    /// Whether what `noun` names may be the text asked for as `other`; nil when it is said of any. "A última estrofe" may be of one
    /// nobody said the kind of.
    public static func isSame(_ noun: String?, as other: String?) -> Bool? {
        guard let noun, let sort = sort(of: noun) else { return nil }
        return self.sort(of: other).map { $0 == sort } ?? ofAPoem.contains(noun)
    }

    private static func isOfTheHouse(_ words: [String]) -> Bool {
        words.contains { OpenMicrophoneFilter.house.contains($0) || OpenMicrophoneFilter.family.contains($0) }
    }

    /// "E-mail" is one word here, however it was split.
    private static func joined(_ words: [String]) -> [String] {
        words.reduce(into: []) { result, word in
            if word == "mail", result.last == "e" { result[result.count - 1] = "email" } else { result.append(["e-mail": "email", "e-mails": "emails"][word] ?? word) }
        }
    }

    private static let english: Set<String> = [
        "write", "compose", "draft", "type", "make", "create", "generate", "put", "insert", "continue", "add", "append", "include", "rewrite", "redo", "expand",
        "extend", "shorten", "lengthen", "improve", "fix", "correct", "proofread", "translate", "summarize", "simplify", "rephrase", "polish", "replace", "swap",
        "change",
    ]
    private static let writing = ActionVerbs.forms(["escrever", "compor"]).union(["redija", "redige", "redigir", "componha", "compoe", "write", "compose", "draft"])
    private static let typing = ActionVerbs.forms(["digitar"]).union(["type"])
    private static let telling = ActionVerbs.send.union(ActionVerbs.forward).union(ActionVerbs.forms(["anotar", "falar"]))
        .union(["diz", "diga", "dizer", "note", "jot", "say", "tell"])
    static let making = ActionVerbs.forms(["criar", "gerar"]).union(["faz", "faca", "fazer", "make", "create", "generate"])
    private static let putting = ActionVerbs.forms(["colocar", "botar", "inserir"]).union(["poe", "ponha", "por", "put", "insert"])
    /// Said of a text only with a language after them: "vira pro inglês".
    private static let turning = ActionVerbs.forms(["passar", "virar", "converter", "transformar", "verter"]).union(["turn", "convert", "switch", "render"])
    private static let continuing = ActionVerbs.forms(["continuar"]).union(["continue"])
    private static let adding = ActionVerbs.forms(["acrescentar", "adicionar"]).union(["inclui", "inclua", "incluir", "add", "append", "include"])
    /// Said of what was just undone too.
    private static let undoing: Set<String> = ["refaz", "refaca", "refazer", "redo"]
    private static let redoing = ActionVerbs.forms(["reescrever"]).union(["rewrite"]).union(undoing)
    /// Also said of the volume, and of what is on the screen.
    private static let ofASize = ActionVerbs.forms(["aumentar", "expandir", "ampliar"]).union([
        "diminuir", "diminui", "diminua", "reduz", "reduza", "reduzir", "expand", "extend",
    ])
    private static let summing = ActionVerbs.forms(["resumir"]).union(["summarize"])
    private static let correcting = ActionVerbs.forms(["revisar"]).union(["corrige", "corrija", "corrigir", "fix", "correct", "proofread"])
    /// Said of a room more than of a text.
    private static let tidying = ActionVerbs.forms(["arrumar", "ajeitar", "consertar"])
    private static let changing = redoing.union(ofASize).union(summing).union(correcting)
        .union(ActionVerbs.forms(["encurtar", "alongar", "melhorar", "simplificar", "estender"]))
        .union(["traduz", "traduza", "traduzir", "shorten", "lengthen", "improve", "translate", "simplify", "rephrase", "polish"])
    /// What is wrong in a text. "O erro", of only one, is of anything.
    private static let mistakes: Set<String> = [
        "erros", "errinhos", "ortografia", "gramatica", "pontuacao", "concordancia", "acentuacao", "acentos", "digitacao",
        "typo", "typos", "mistakes", "errors", "misspellings", "spelling", "grammar", "punctuation",
    ]
    private static let replacing = ActionVerbs.forms(["trocar", "mudar", "substituir"]).union(["replace", "swap", "change"])
    private static let leaving = ActionVerbs.forms(["deixar", "tornar"])
    private static let erasing = ActionVerbs.delete.union(ActionVerbs.forms(["tirar", "cortar", "suprimir"])).union(["lose", "drop", "cut", "omit", "strip"])
    /// Said of what is in a list, and hardly of what is in a room: "tira o leite".
    private static let takingOut = ActionVerbs.forms(["tirar", "cortar", "remover"]).union(["remove", "cut", "drop", "omit", "strip"])
    private static let renaming: Set<String> = ["renomeia", "renomeie", "renomear", "rename"]
    private static let giving: Set<String> = ["da", "de", "dar", "give", "set"]

    private static let texts = englishTexts.union([
        "poema", "poemas", "poesia", "poesias", "texto", "textos", "paragrafo", "paragrafos", "frase", "frases", "titulo", "titulos", "lista", "listas",
        "mensagem", "mensagens", "legenda", "legendas", "resumo", "resumos", "historia", "historias", "historinha", "versao", "versoes",
        "soneto", "haicai", "haikai", "verso", "versos", "estrofe", "estrofes", "rascunho", "artigo",
    ])
    /// "A" before one of these is no "the" of Portuguese.
    private static let englishTexts: Set<String> = [
        "email", "emails", "post", "posts", "poem", "poems", "text", "texts", "paragraph", "paragraphs", "sentence", "sentences", "title", "titles", "list",
        "lists", "message", "messages", "caption", "captions", "summary", "story", "stories", "version", "versions", "sonnet", "haiku", "verse", "verses",
        "stanza", "stanzas", "draft", "article",
    ]
    /// Said of more of a text, and of anything else on the screen too.
    private static let lines: Set<String> = ["linha", "linhas", "line", "lines"]
    private static let parts: Set<String> = [
        "paragrafo", "estrofe", "verso", "frase", "linha", "paragraph", "stanza", "verse", "sentence", "line",
    ]
    /// Smaller than a sentence.
    private static let smallParts: Set<String> = [
        "palavra", "palavras", "emoji", "emojis", "hashtag", "hashtags", "aspas", "word", "words", "quotes",
    ]
    /// Of a list, whether it is a text or on the screen.
    private static let items: Set<String> = ["item", "itens", "items", "one"]
    /// How the letters look, and not what they say.
    private static let ofTheLetters: Set<String> = [
        "negrito", "italico", "sublinhado", "centralizado", "colorido", "destacado", "grande", "pequeno", "vermelho", "azul", "verde", "amarelo", "preto", "branco", "roxo", "rosa",
        "laranja", "cinza", "bold", "italic", "italics", "underlined", "centered", "large", "big", "small", "red", "blue", "green", "yellow", "black", "white", "purple", "pink",
        "orange", "gray", "grey",
    ]
    /// What follows "melhor" and "na verdade" in a talk, and is no word of a text: "melhor assim", "na verdade eu gosto".
    private static let ofTheTalk: Set<String> = [
        "assim", "nao", "agora", "ainda", "que", "do", "se", "isso", "isto", "ja", "sim", "ta", "esta", "foi", "era", "so", "nada", "tudo", "impossivel", "ideia", "not", "now",
        "than", "it", "that", "yes", "no", "yet", "still", "if", "idea", "one", "way", "luck", "safe",
    ]
    /// Whoever does something: "melhor a gente ir", "actually we are late".
    private static let somebody: Set<String> = ["eu", "ele", "ela", "eles", "elas", "voce", "vc", "nos", "gente", "i", "he", "she", "we", "they", "you", "i'm", "we're"]
    private static let following: Set<String> = [
        "proximo", "proxima", "seguinte", "primeiro", "primeira", "segundo", "segunda", "terceiro", "terceira", "quarto", "quarta", "quinto", "quinta", "ultimo",
        "ultima", "next", "following", "first", "second", "third", "fourth", "fifth", "last", "final",
    ]
    /// Made from another text, or from a picture.
    private static let madeFromAnother: Set<String> = [
        "resumo", "resumos", "titulo", "titulos", "legenda", "legendas", "conclusao", "introducao", "versao", "summary", "title", "titles", "caption", "captions",
        "conclusion", "introduction", "version",
    ]
    /// What the person did with their own hands: "o que eu escrevi".
    private static let ofTheirs: Set<String> = ["escrevi", "digitei", "anotei", "wrote", "typed"]
    /// What has to be seen, said with an article. People write of music and of a language too.
    private static let shown = OpenMicrophoneFilter.screenThings.union(["grafico", "graficos", "chart", "charts", "graph", "graphs"]).subtracting([
        "musica", "musicas", "song", "songs", "music", "som", "sound", "portugues", "ingles", "espanhol", "frances", "portuguese", "english", "spanish", "french",
        "lixeira", "bluetooth", "wifi", "wi-fi", "tudo",
    ])
    private static let ofAPoem: Set<String> = ["verso", "versos", "estrofe", "estrofes", "verse", "verses", "stanza", "stanzas"]
    private static let sorts: [Set<String>] = [
        ofAPoem.union(["poema", "poemas", "poesia", "poesias", "soneto", "haicai", "haikai", "poem", "poems", "sonnet", "haiku"]),
        ["lista", "listas", "list", "lists"],
        ["email", "emails", "mensagem", "mensagens", "message", "messages"],
        ["post", "posts", "legenda", "legendas", "caption", "captions"],
        ["resumo", "resumos", "summary"],
        ["historia", "historias", "historinha", "story", "stories"],
        ["artigo", "article"],
    ]
    private static let titles: Set<String> = ["titulo", "title"]
    private static let tops: Set<String> = ["comeco", "inicio", "topo", "beginning", "start", "top"]
    private static let ends = tops.union(["fim", "final", "end", "bottom"])
    private static let under: Set<String> = ["embaixo", "abaixo", "below"]
    private static let ofTheText: Set<String> = [
        "do", "da", "dos", "das", "no", "na", "pro", "ao", "desse", "dessa", "deste", "desta", "nesse", "nessa", "neste", "nesta",
    ]
    private static let versions: Set<String> = ["versao", "versoes", "version", "versions"]
    private static let places: Set<String> = [
        "nota", "notas", "bloco de notas", "documento", "doc", "arquivo", "texto", "email", "corpo do email", "mensagem", "post", "postagem", "publicacao",
        "legenda", "comentario", "editor", "note", "notes", "document", "file", "text", "text field", "text box", "body", "message", "caption", "comment",
    ]
    /// The application, said by what it is for.
    static let keepers = ["app de notas": "notas", "aplicativo de notas": "notas", "notes app": "notes"]
    private static let hereWords: Set<[String]> = [
        ["aqui"], ["ai"], ["ali"], ["aqui", "embaixo"], ["aqui", "mesmo"], ["ai", "embaixo"], ["ai", "mesmo"], ["here"], ["there"], ["right", "here"],
        ["down", "here"], ["over", "here"], ["over", "there"], ["below"], ["abaixo"], ["embaixo"],
    ]
    private static let prepositions: Set<String> = [
        "em", "no", "na", "nos", "nas", "num", "numa", "nesse", "nessa", "neste", "nesta", "naquele", "naquela", "nessas", "nestas", "in", "into", "on", "to",
    ]
    private static let articles: Set<String> = ["o", "a", "os", "as", "the", "this", "that"]
    private static let definite = articles.union(["esse", "essa", "este", "esta", "aquele", "aquela", "meu", "minha", "my"])
    private static let indefinite: Set<String> = ["um", "uma", "uns", "umas", "1", "an", "some", "outro", "outra", "outros", "outras", "another"]
    private static let pointers: Set<String> = ["isso", "isto", "ele", "ela", "tudo", "it", "this", "that", "everything"]
    private static let another: Set<String> = ["mais", "more", "another", "outra", "outro"]
    /// Not between the article and the noun it goes with: "um bolo com texto".
    private static let function: Set<String> = [
        "de", "do", "da", "dos", "das", "com", "sem", "para", "pra", "pro", "no", "na", "em", "num", "numa", "ao", "aos", "e", "que", "sobre", "por", "of", "with",
        "for", "to", "in", "into", "on", "and", "about", "from",
    ]
    private static let numbers: Set<String> = [
        "um", "uma", "1", "2", "3", "4", "5", "dois", "duas", "tres", "quatro", "cinco", "one", "two", "three", "four", "five",
    ]
    private static let amounts = numbers.union(["uns", "umas", "pouco", "pouquinho", "a", "an", "bit", "little", "some", "of"])
    private static let degrees: Set<String> = ["um", "pouco", "pouquinho", "bem", "muito", "ainda", "a", "an", "bit", "little", "much", "even", "way"]
    private static let comparatives: Set<String> = [
        "maior", "maiores", "menor", "menores", "longer", "shorter", "bigger", "smaller", "simpler", "funnier", "happier", "sadder", "clearer", "larger",
        "friendlier", "nicer", "warmer", "kinder", "softer", "politer",
    ]
    /// Of the letters, and of the light of the screen.
    private static let ofTheScreenToo: Set<String> = [
        "maior", "maiores", "menor", "menores", "bigger", "smaller", "larger", "claro", "clara", "leve", "clearer", "softer", "warmer",
    ]
    private static let manners: Set<String> = [
        "curto", "curta", "curtos", "curtas", "longo", "longa", "longos", "longas", "comprido", "comprida", "simples", "formal", "informal", "alegre", "triste",
        "engracado", "engracada", "divertido", "divertida", "bonito", "bonita", "direto", "direta", "claro", "clara", "objetivo", "objetiva", "serio", "seria",
        "leve", "detalhado", "detalhada", "romantico", "romantica", "poetico", "poetica", "criativo", "criativa", "profissional", "educado", "educada",
        "amigavel", "elegante", "casual", "gentil", "simpatico", "simpatica", "cordial", "natural", "conciso", "concisa", "resumido", "resumida", "completo", "completa",
        "enxuto", "enxuta", "tecnico", "tecnica", "delicado", "delicada", "animado", "animada", "detailed", "direct", "concise", "creative", "professional",
        "friendly", "polite", "romantic", "serious", "poetic", "cheerful", "fun", "warm", "gentle", "kind", "nice", "confident", "neutral",
    ]
    private static let languages: Set<String> = [
        "portugues", "ingles", "espanhol", "frances", "italiano", "alemao", "japones", "portuguese", "english", "spanish", "french", "italian", "german", "japanese",
    ]
    /// After the name of a text, how it is to be, how much of it, or that the assistant wrote it.
    private static let tellsNothing = function.union(definite).union(indefinite).union(ofTheText).union(manners).union(comparatives).union(degrees).union(languages)
        .union(another).union(amounts).union([
            "inteiro", "inteira", "todo", "toda", "whole", "all", "novo", "vez", "again", "over", "less", "menos", "voce", "vc", "escreveu", "fez", "criou", "you", "wrote",
            "made", "linha", "linhas", "palavras", "pontos", "topicos", "line", "lines", "words", "points",
        ])
    private static let again: Set<[String]> = [
        ["de", "novo"], ["outra", "vez"], ["mais", "uma", "vez"], ["novamente"], ["again"], ["over"], ["over", "again"], ["once", "more"], ["one", "more", "time"],
    ]
    /// All that is heard of a "refaz" cut in two, or of a "redo". Alone, and right after a text, it is nothing else.
    private static let heardAsRedo: Set<[String]> = [
        ["e", "faz"], ["re", "faz"], ["re-faz"], ["refas"], ["e", "faca"], ["re", "faca"], ["re-faca"], ["re", "do"], ["re-do"],
    ]
    /// What the text is to be made from is on the screen or in another app, and has to be read: "resumindo o que tá aí em cima".
    private static let pointing: Set<String> = [
        "isso", "isto", "disso", "disto", "esse", "essa", "este", "esta", "desse", "dessa", "deste", "desta", "nesse", "nessa", "aqui", "acima", "selecionado",
        "selecionada", "copiei", "this", "that", "these", "those", "it", "above", "selected", "copied", "ele", "ela", "dele", "dela", "ai", "ali", "cima", "abaixo",
        "embaixo", "anterior", "anteriores", "daqui", "dai", "below", "here", "there", "previous", "earlier",
    ]
    private static let elsewhere: Set<String> = [
        "tela", "pagina", "site", "video", "aba", "abas", "arquivo", "arquivos", "reuniao", "reunioes", "agenda", "compromissos", "screen", "page", "tab", "tabs",
        "file", "files", "meeting", "meetings", "calendar", "appointments", "clipboard",
    ]
    private static let polite: Set<String> = ["pode", "poderia", "podia", "consegue", "can", "could", "would"]
    private static let openings: [[String]] = [
        ["por", "favor"], ["voce", "pode"], ["vc", "pode"], ["voce", "poderia"], ["voce", "consegue"], ["quero", "que", "voce"], ["i", "want", "you", "to"],
        ["can", "you"], ["could", "you"], ["would", "you"], ["pode"], ["poderia"], ["podia"], ["consegue"], ["please"], ["agora"], ["entao"], ["e"], ["ai"],
        ["ok"], ["okay"], ["now"], ["so"], ["then"], ["and"], ["me"], ["ih"], ["ah"], ["opa"], ["ops"], ["oops"], ["eita"], ["oh"],
    ]
    private static let closings: [[String]] = [["por", "favor"], ["pra", "mim"], ["para", "mim"], ["please"], ["for", "me"], ["agora"], ["now"], ["mesmo"]]
}

extension FastPathEngine {
    /// The request `text` makes about a piece of writing; nil for any other. `afterText`: the last request left some.
    public func writing(in text: String, afterText: Bool) -> WritingRequest? {
        let said = withoutTheCall(text)
        var words = CalledByName.words(said)
        // "Não, mais curto" corrects; "não escreve isso" forbids.
        if words.count > 1, ["nao", "no"].contains(words[0]), said.dropFirst(words[0].count).first == "," { words.removeFirst() }
        func read(_ words: [String]) -> WritingRequest? { WritingRequest.read(words, afterText: afterText, asks: text.contains("?"), isPlace: isApplicationOrSite) }
        var asked = read(words)
        // "Deixa mais curto, se puder": known without the courtesy, when no word of theirs goes in the text. Who writes reads them all.
        if case let plain = Courtesy.without(said, isWhole: true), plain != said,
           let known = read(CalledByName.words(plain)), known.swapped == nil, known.added == nil, asked == nil || known.told.isEmpty { asked = known }
        return asked?.isOrderToWrite == true && WritingRequest.isMarkedAsText(said) ? nil : asked
    }

    /// "Bota macarrão no final", "adiciona café e açúcar na lista": things to go in a list. Only the text that is there says whether it is one,
    /// so these words are read apart from `writing`. `earlier`: what was asked for just before. After something went in a list, or it was laid out, one more
    /// thing needs no verb: "e café também".
    public func addition(in text: String, after earlier: String? = nil) -> WritingRequest? {
        addition(in: text, goingOn: earlier.map { addition(in: $0, goingOn: true) != nil || writing(in: $0, afterText: true)?.layout != nil } == true)
    }
    func addition(in text: String, goingOn: Bool) -> WritingRequest? {
        guard !text.contains("?"), writing(in: text, afterText: true) == nil else { return nil }
        let heard = LiveSpeechTokens(Self.additionAlone(withoutTheCall(text)))
        let added = WritingRequest.added(heard.words)
        guard let (what, isAtTheTop, whole) = added ?? (goingOn ? WritingRequest.oneMore(heard.words) : nil).map({ ($0, false, nil) }) else { return nil }
        var items: [String] = [], start = what.lowerBound
        // "A carne é cara": no "e".
        guard !what.contains(where: { Self.isBeing(heard, at: $0) }) else { return nil }
        for index in what {
            let joins = ["e", "and"].contains(heard.words[index]) && !(index + 1 < heard.words.count && heard.words[index + 1] == "mail"), isLast = index + 1 == what.upperBound || heard.tokens[index].punctuationAfter
            if joins || isLast {
                if start < index || !joins {
                    let words = start..<(joins ? index : index + 1)
                    // "E as crianças também vêm": with no verb of putting, only a thing goes in.
                    let articles = heard.words.contains("and") ? ["the"] : ["o", "a", "os", "as", "the"]
                    let from = words.lowerBound - (words.lowerBound > 0 && articles.contains(heard.words[words.lowerBound - 1]) ? 1 : 0)
                    guard let item = WritingRequest.itself(heard.words, words), added != nil || WritingRequest.isAThing(heard.words[from..<item.upperBound]) else { return nil }
                    items.append(heard.text(of: item))
                }
                start = index + 1
            }
        }
        // "E liga a luz" is an order of its own.
        guard added != nil || items.allSatisfy({ CalledByName.reading(of: $0, paused: true) != .request }) else { return nil }
        var asked = WritingRequest(kind: .remake, namesText: false)
        (asked.isOfAPart, asked.added) = (true, .init(items: items, isAtTheTop: isAtTheTop, whole: whole))
        return asked
    }
    /// "Bota leite na lista, se puder" and "e café, por gentileza" name the thing alone. A task may be for when somebody can, so there the end is
    /// of its words: "e ligar pra Ana quando puder".
    private static func additionAlone(_ said: String) -> String {
        let asked = Courtesy.without(said, isWhole: true), words = LiveSpeechTokens(asked).words
        guard let what = WritingRequest.added(words)?.what ?? WritingRequest.oneMore(words), what.upperBound == words.count,
              SearchSites.isInfinitive(words[what.lowerBound]) || !WritingRequest.isAThing(words[what]) else { return asked }
        return Courtesy.without(said, isWhole: true, keepsTheEnd: true)
    }
    /// Whether `text`, said with no name right after `earlier` had something put in a list, only tells something of somebody or of a thing.
    public func isTalk(_ text: String, after earlier: String) -> Bool {
        guard !text.contains("?"), addition(in: "e sal", after: earlier) != nil, writing(in: text, afterText: true) == nil, CalledByName.reading(of: text, paused: true) != .request else { return false }
        let heard = LiveSpeechTokens(text)
        guard ["e", "and"].contains(heard.words.first) else { return false }
        // "E a Bia também": a name with its article is of somebody.
        let isOfSomebody = heard.words.indices.dropFirst(2).first.map { ["o", "a"].contains(heard.words[$0 - 1]) && heard.text(of: $0..<$0 + 1).first?.isUppercase == true } == true
        // What looks like one more thing and may be none is left alone too.
        return isOfSomebody || WritingRequest.isTalk(heard.words) || WritingRequest.oneMore(heard.words) != nil && addition(in: text, after: earlier) == nil || heard.words.indices.contains { Self.isBeing(heard, at: $0) }
    }
    /// "É", "está" and "vêm" lose their accent with the rest of the words.
    private static func isBeing(_ heard: LiveSpeechTokens, at index: Int) -> Bool {
        ["\u{E9}", "est\u{E1}", "t\u{E1}", "est\u{E3}o", "v\u{EA}m", "t\u{EA}m"].contains(heard.text(of: index..<index + 1).lowercased().precomposedStringWithCanonicalMapping)
    }

    /// The words without the assistant's name in front, as they were said.
    public func withoutTheCall(_ text: String) -> String {
        Addressing.stripWake(normalized: TextNormalizer.normalize(text), original: text, config: config).originalRemainder ?? text
    }
}
