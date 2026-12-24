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
    /// "adiciona mais um" of a page.
    public enum Other: Hashable, Sendable { case video, page }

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
        // "Type" dictates, but for more of a text and for the same again: "type some more", "type it again".
        if first == "type", more(rest) != nil || again.contains(Array(rest.dropFirst(pointed(rest)))) { first = "write" }
        if let place = onlyPlace(first, rest, afterText: afterText, isPlace: isPlace) {
            let noun = noun(naming: rest.prefix(pointed(rest))), isLoose = putting.contains(first)
            let isAnApp = if case let .named(name) = place { !places.contains(name) } else { false }
            return WritingRequest(kind: .put, place: place, namesText: false, isLoose: isLoose, mayBeOf: isLoose && isAnApp ? .video : nil, pointed: noun, noun: noun)
        }
        let (said, place) = withoutPlace(rest, isPlace: isPlace)
        guard var request = goingOn(first, said, afterText: afterText) ?? remaking(first, said, afterText: afterText)
                ?? composing(first, said, afterText: afterText) else { return nil }
        request.place = place
        request.noun = noun(naming: said[...])
        request.isAboutText = afterText && request.kind == .compose && pointsAtAText(said)
        request.isWhole = isWhole(said, kind: request.kind)
        let isNext = request.kind != .remake && isNextPart(said)
        if writing.contains(first), request.kind == .remake || request.kind == .goOn {
            request.isOrderToWrite = request.kind == .goOn || !request.namesText || saysOnlyHow(Array(said.dropFirst(pointed(said))), makes: true)
        }
        request.isOfAText = request.isOrderToWrite || request.kind == .remake && !isOfAnything(first, said) || request.namesText && request.kind != .compose
            || request.kind == .goOn && more([first] + said) == true
        if !isNext, let named = named(said, by: first) {
            (request.pointed, request.told) = named
        } else if request.isAboutText || !request.namesText {
            let goesOn = continuing.contains(first) || first == "keep" || first == "resume" && (rest.isEmpty || rest == ["it"])
            let isOfAPage = request.isAboutText || request.isLoose || changing.contains(first) && !redoing.contains(first)
            request.mayBeOf = goesOn ? .video : isOfAPage ? .page : nil
        }
        return request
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
        if read(words, afterText: false)?.kind == .compose { return true }
        guard let verb = opened(words).words.first, writing.contains(verb) || typing.contains(verb) || telling.contains(verb) else { return false }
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
        let owner = words[..<index].filter(["meu", "minha", "my"].contains), after = words[(index + 1)...]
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
        if changing.contains(first) {
            if noun(in: rest) != nil { return request(true) }
            let tail = Array(rest.dropFirst(pointed(rest)))
            // "Aumenta" alone is the volume, and "expandir tudo" is of the screen.
            if tail.isEmpty { return ofASize.contains(first) && (rest.isEmpty || ["tudo", "everything"].contains(rest[0])) ? nil : request(false) }
            if isManner(tail) || again.contains(tail) { return request(false) }
            let says = ["com", "sem", "with", "without"].contains(tail[0]) && (2...5).contains(tail.count) && !isOfTheHouse(tail)
            return redoing.contains(first) && says ? request(false) : nil
        }
        if replacing.contains(first) { return afterText ? replaced(rest) : nil }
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

    /// "Troca por um mais curto", "troca o título", "troca mar por lua".
    private static func replaced(_ rest: [String]) -> WritingRequest? {
        if noun(in: rest) != nil { return .init(kind: .remake, namesText: true) }
        guard let by = rest.firstIndex(where: ["por", "for", "with"].contains), by + 1 < rest.count, rest.count <= 9 else { return nil }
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
        if ["em", "para", "pra", "pro", "no", "in", "into", "to"].contains(first) {
            let language = rest.dropFirst().drop { articles.contains($0) }
            return language.count == 1 && language.allSatisfy(languages.contains)
        }
        if comparatives.contains(first) { return rest.count == 1 }
        return ["mais", "menos", "more", "less"].contains(first) && rest.count == 2 && manners.contains(rest[1])
    }

    static func isLanguage(_ word: String) -> Bool { languages.contains(word) }
    /// "Mais formal", "friendlier", wherever it is said in `words`.
    static func sayHow(_ words: [String]) -> Bool {
        words.contains(where: comparatives.contains)
            || zip(words, words.dropFirst()).contains { ["mais", "menos", "more", "less"].contains($0) && manners.contains($1) }
    }

    /// "Um bolo maior": something compared to another.
    static func isComparative(_ word: String) -> Bool { comparatives.contains(word) || ["mais", "menos", "more", "less", "melhor", "better"].contains(word) }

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

    // MARK: - Words

    static func isText(_ word: String) -> Bool { texts.contains(word) }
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
        "extend", "shorten", "lengthen", "improve", "fix", "correct", "translate", "summarize", "simplify", "rephrase", "polish", "replace", "swap", "change",
    ]
    private static let writing = ActionVerbs.forms(["escrever", "compor"]).union(["redija", "redige", "redigir", "componha", "compoe", "write", "compose", "draft"])
    private static let typing = ActionVerbs.forms(["digitar"]).union(["type"])
    private static let telling = ActionVerbs.send.union(ActionVerbs.forward).union(ActionVerbs.forms(["anotar", "falar"]))
        .union(["diz", "diga", "dizer", "note", "jot", "say", "tell"])
    static let making = ActionVerbs.forms(["criar", "gerar"]).union(["faz", "faca", "fazer", "make", "create", "generate"])
    private static let putting = ActionVerbs.forms(["colocar", "botar", "inserir"]).union(["poe", "ponha", "por", "put", "insert"])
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
    private static let changing = redoing.union(ofASize).union(summing)
        .union(ActionVerbs.forms(["encurtar", "alongar", "melhorar", "simplificar", "estender"]))
        .union(["corrige", "corrija", "corrigir", "traduz", "traduza", "traduzir", "shorten", "lengthen", "improve", "fix", "correct", "translate",
                "simplify", "rephrase", "polish"])
    private static let replacing = ActionVerbs.forms(["trocar", "mudar", "substituir"]).union(["replace", "swap", "change"])
    private static let leaving = ActionVerbs.forms(["deixar", "tornar"])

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
    private static let ofTheText: Set<String> = [
        "do", "da", "dos", "das", "no", "na", "pro", "ao", "desse", "dessa", "deste", "desta", "nesse", "nessa", "neste", "nesta",
    ]
    private static let versions: Set<String> = ["versao", "versoes", "version", "versions"]
    private static let places: Set<String> = [
        "nota", "notas", "bloco de notas", "documento", "doc", "arquivo", "texto", "email", "corpo do email", "mensagem", "post", "postagem", "publicacao",
        "legenda", "comentario", "editor", "note", "notes", "document", "file", "text", "text field", "text box", "body", "message", "caption", "comment",
    ]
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
        "for", "to", "in", "on", "and", "about", "from",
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
        ["ok"], ["okay"], ["now"], ["so"], ["then"], ["and"], ["me"],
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
        let asked = WritingRequest.read(words, afterText: afterText, asks: text.contains("?"), isPlace: isApplicationOrSite)
        return asked?.isOrderToWrite == true && WritingRequest.isMarkedAsText(said) ? nil : asked
    }

    /// The words without the assistant's name in front, as they were said.
    public func withoutTheCall(_ text: String) -> String {
        Addressing.stripWake(normalized: TextNormalizer.normalize(text), original: text, config: config).originalRemainder ?? text
    }
}
