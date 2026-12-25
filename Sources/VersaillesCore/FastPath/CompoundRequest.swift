import Foundation

/// Local pieces of requests that are bigger than one instant command.
///
/// - A compound request that starts by opening an app ("abre o Notas, cria uma nova nota e escreve…") is split:
///   the opening and the instant "new item" shortcuts run locally and at once, and the rest goes to the model
///   with the screen they leave. The rest is never dropped.
/// - A request that names a site of the table (`SearchSites`) is read there: "entra no <site> e pesquisa X" or
///   "pesquisa X no <site>" is one `open-url` to its search page, with the text in the person's own words.
///   The URL goes through the same safety checks as any other `open-url`.
enum CompoundRequest {
    /// Words that join the steps of a compound request.
    static let connectors: Set<String> = ["e", "and", "depois", "entao", "then", "ai"]

    /// The local first steps and the rest of a compound request that starts with an app opening, or with a site's
    /// address (only the opening is local then).
    ///
    /// The split is tried only at a step boundary: before a joining word ("e", "depois", "and", "then") or
    /// after a token that ends with a comma or a semicolon. The first prefix that the grammar closes as one
    /// application opening wins; a prefix that only sounds like an app (a question to the person) never does.
    ///
    /// After the opening, each following clause that only asks for a new item (`NewItemRequest`: a note, a
    /// document, a window, a tab…) joins the local steps, in order, so "abre o Notas, cria uma nota e escreve …"
    /// runs the opening and Cmd+N without a model. The first clause that is anything else starts the remainder;
    /// nothing after it is ever made local. The remainder is nil when every clause closed locally.
    ///
    /// A new item with a title ("cria uma nota com o título Compras") is local only when nothing but writing
    /// follows it: the title is returned separately in `directWriteTitle` and also handed on in the remainder
    /// ("escreve uma lista com o título Compras", or only "com o título Compras") for context. Before anything
    /// else, the clause stays in the remainder whole, and nothing of it is lost.
    ///
    /// A tab (`.tab`, Cmd+T) never takes a title or direct writing: it stays local only when nothing follows it.
    static func leadingLocalSteps(
        words: [String],
        original: String?,
        parse: (_ normalizedPrefix: String, _ originalPrefix: String?) -> CommandMatch
    ) -> (actions: [Action], itemKinds: [NewItemKind?], remainder: String?, directWriteTitle: String?)? {
        // "volta pro X e …" splits like "abre X e …": the parse of the first part must still be one opening.
        let openingVerbs = ["abre", "abra", "abrir", "open", "volta", "volte", "vai", "va", "muda", "troca",
                            "switch", "go"]
        guard let verb = words.first, openingVerbs.contains(verb), words.count >= 4 else {
            return nil
        }
        let alignment = OriginalAlignment(words: words, original: original)
        // At most the verb, an article and a four-word app name before the first boundary.
        let lastPrefixEnd = min(words.count - 1, 6)
        guard lastPrefixEnd >= 2 else { return nil }
        for end in 2...lastPrefixEnd {
            guard isBoundary(at: end, words: words, alignment: alignment) else { continue }
            let prefix = words[..<end].joined(separator: " ")
            guard case let .local(actions) = parse(prefix, alignment.originalText(wordRange: 0..<end)),
                  actions.count == 1 else { continue }
            if case .openURL = actions[0] {
                // A site and then something on it: the address opens, the rest is the model's. A search of the site
                // table keeps its own reading; and no new item is made with the browser's shortcuts.
                let restStart = skippingConnectors(from: end, in: words)
                guard restStart < words.count, SearchSites.request(words: words, original: original) == nil,
                      let rest = alignment.originalText(wordRange: restStart..<words.count) else { return nil }
                return (actions, [nil], rest, nil)
            }
            guard case .openApplication = actions[0] else { continue }
            var localActions = actions
            var itemKinds: [NewItemKind?] = [nil]
            var restStart = skippingConnectors(from: end, in: words)
            guard restStart < words.count else { return nil }
            // Instant shortcuts right after the opening, in the order they were asked.
            while restStart < words.count {
                let clauseEnd = nextBoundary(after: restStart, words: words, alignment: alignment)
                guard let item = NewItemRequest.match(words[restStart..<clauseEnd]), let combo = item.shortcut else { break }
                let next = skippingConnectors(from: clauseEnd, in: words)
                // Tabs (Cmd+T) never receive a title or direct writing.
                if item.kind == .tab, next < words.count {
                    if item.title != nil { break }
                    let rest = alignment.originalText(wordRange: next..<words.count)
                        ?? words[next...].joined(separator: " ")
                    if DirectWriteRequest.instruction(fromRemainder: rest) != nil { break }
                }
                if let title = item.title {
                    guard let built = titledRemainder(title: title, english: item.titleInEnglish, restStart: next,
                                                      words: words, alignment: alignment) else { break }
                    return (localActions + [.press(combo)], itemKinds + [item.kind], built.remainder, built.title)
                }
                localActions.append(.press(combo))
                itemKinds.append(item.kind)
                restStart = next
            }
            guard restStart < words.count else { return (localActions, itemKinds, nil, nil) }
            // "entra no <site> e coloca X", "pesquisa X no <site>": the site and its search page open locally, in
            // the app just opened; choosing what to play is left to the model.
            if let site = SearchSites.request(words: words, from: restStart, alignment: alignment) {
                return (localActions + [site.action], itemKinds + [nil], site.remainder, nil)
            }
            let remainder = alignment.originalText(wordRange: restStart..<words.count)
                ?? words[restStart...].joined(separator: " ")
            let trimmed = remainder.trimmingCharacters(in: CharacterSet(charactersIn: " ,;").union(.whitespacesAndNewlines))
            guard !trimmed.isEmpty else { return (localActions, itemKinds, nil, nil) }
            return (localActions, itemKinds, trimmed, nil)
        }
        return nil
    }

    /// Two commands that close locally together: opening or going back to an app, and a command the system's keys
    /// do whatever is on screen ("volta para o Notas e pausa a música", in either order). Nothing else may be said.
    static func openingAndSystemKey(
        words: [String],
        original: String?,
        parse: (_ normalized: String, _ original: String?) -> CommandMatch
    ) -> (opening: Action, intent: ScreenIntent)? {
        guard words.count >= 3 else { return nil }
        let alignment = OriginalAlignment(words: words, original: original)
        func opening(_ range: Range<Int>) -> Action? {
            let openingVerbs = ["abre", "abra", "abrir", "open", "volta", "volte", "vai", "va", "muda", "troca",
                                "switch", "go"]
            guard !range.isEmpty, openingVerbs.contains(words[range.lowerBound]),
                  case let .local(actions) = parse(words[range].joined(separator: " "),
                                                   alignment.originalText(wordRange: range)),
                  actions.count == 1 else { return nil }
            switch actions[0] {
            case .openApplication, .activate: return actions[0]
            default: return nil
            }
        }
        func command(_ range: Range<Int>) -> ScreenIntent? {
            guard let intent = MediaCommands.intent(words: Array(words[range])), intent.needsNoScreen else { return nil }
            return intent
        }
        for index in words.indices where words[index] == "e" || words[index] == "and" {
            var after = index + 1
            while after < words.count, ["depois", "then", "tambem", "also"].contains(words[after]) { after += 1 }
            guard index > 0, after < words.count else { continue }
            if let open = opening(0..<index), let intent = command(after..<words.count) { return (open, intent) }
            if let intent = command(0..<index), let open = opening(after..<words.count) { return (open, intent) }
        }
        return nil
    }

    /// A request that starts with a new item with a title, for the app in front: "cria uma nota chamada Tarefas
    /// para mim". Read as the same clause after an opening ("abre o Notas e cria uma nota chamada …"): the
    /// shortcut runs locally and at once, and the title is written straight into the new item
    /// (`directWriteTitle`), whole to the end of its clause, polite-looking words included. Only writing may
    /// follow the clause ("… e escreve uma lista"); before anything else, and for a tab, which never takes a
    /// title, it is nil and the request goes to the planner as before.
    ///
    /// Field test, 21/12/2026: with Notes in front, "cria uma nota chamada Tarefas para mim" went to the model
    /// (five calls), which typed the title without "para mim".
    static func titledNewItem(
        words: [String], original: String?,
        maker: (_ name: String, _ kind: NewItemKind) -> FastPathApplication? = { _, _ in nil }
    ) -> (action: Action, kind: NewItemKind, remainder: String, directWriteTitle: String)? {
        guard !words.isEmpty else { return nil }
        let alignment = OriginalAlignment(words: words, original: original)
        let clauseEnd = itemClauseEnd(after: 0, words: words, alignment: alignment)
        guard let item = NewItemRequest.match(words[0..<clauseEnd]), let title = item.title, item.kind != .tab,
              // A place after the title is not of it (`newItemThenRest`).
              placeEnding(title, of: item.kind, in: words, maker: maker) == nil,
              let combo = item.shortcut else { return nil }
        guard let built = titledRemainder(
            title: title, english: item.titleInEnglish, restStart: skippingConnectors(from: clauseEnd, in: words),
            words: words, alignment: alignment
        ) else { return nil }
        return (.press(combo), item.kind, built.remainder, built.title)
    }

    /// Words that place a request in an app: "no TextEdit, …", "… no TextEdit", "in TextEdit, …".
    static let locatives: Set<String> = ["no", "na", "nos", "nas", "em", "in", "on"]
    /// Words between one of those and the name of the place: "nas minhas notas", "in my notes".
    static let placeDeterminers: Set<String> = ["o", "a", "os", "as", "the", "meu", "minha", "meus", "minhas", "my"]

    /// A request that asks for a new item and then something in it, with the app said as a place instead of
    /// opened: "no TextEdit, cria um documento novo e escreve …", "cria um documento novo no TextEdit e escreve
    /// …", or, for the app in front, "cria um documento novo e escreve …" (M8, retest 05:26: the first
    /// went whole to the model, which typed the text at the end of the document already open).
    ///
    /// The app named as a place opens locally (it comes to the front), then the new item's shortcut runs, as
    /// after "abre o <app>, cria …" (`leadingLocalSteps`); the rest goes on in the person's words, and when it
    /// only writes, the text is written straight into the new item. With no app named, the new item is made
    /// in the app in front only when the rest only writes, as for a new item with a title. A tab never takes
    /// writing. Nil when the request is not this.
    ///
    /// `maker`: the application a name says, when it makes that kind of item. Only such a one ends a title: in "uma nota
    /// chamada Novidades no Word" the last words are of the title, since that application makes no notes.
    static func newItemThenRest(
        words: [String],
        original: String?,
        system: HostSystem = .current,
        maker: (_ name: String, _ kind: NewItemKind) -> FastPathApplication? = { _, _ in nil },
        parse: (_ normalizedPrefix: String, _ originalPrefix: String?) -> CommandMatch
    ) -> (actions: [Action], itemKinds: [NewItemKind?], remainder: String?, directWriteTitle: String?)? {
        guard words.count >= 3 else { return nil }
        let alignment = OriginalAlignment(words: words, original: original)
        func opening(_ range: Range<Int>) -> Action? {
            guard !range.isEmpty, range.count <= 4 else { return nil }
            let name = words[range].joined(separator: " ")
            if let kind = ItemApplications.kind(keptIn: name, on: system), let app = maker(name, kind) { return .openApplication(name: app.displayName) }
            let originalName = alignment.originalText(wordRange: range)
            guard case let .local(actions) = parse("abre " + name, originalName.map { "abre " + $0 }),
                  actions.count == 1, case .openApplication = actions[0] else { return nil }
            return actions[0]
        }

        var open: Action?
        var start = 0
        // "no TextEdit, cria …": the place, up to the first boundary.
        if locatives.contains(words[0]) {
            // Spoken without a comma ("no TextEdit cria …"), the place ends where a creating or opening verb starts.
            for end in 2...min(words.count - 1, 5) where isBoundary(at: end, words: words, alignment: alignment)
                || NewItemRequest.creatingVerbs.contains(words[end]) || NewItemRequest.openingVerbs.contains(words[end]) {
                var nameStart = 1
                if placeDeterminers.contains(words[nameStart]), end > 2 { nameStart += 1 }
                if let action = opening(nameStart..<end) {
                    open = action
                    start = skippingConnectors(from: end, in: words)
                    break
                }
            }
            guard open != nil else { return nil }
        }
        guard start < words.count else { return nil }

        let clauseEnd = itemClauseEnd(after: start, words: words, alignment: alignment)
        var item = NewItemRequest.match(words[start..<clauseEnd])
        // "cria um documento novo no TextEdit", "… no TextEdit com o título Ideias": the place closes the clause, or comes
        // before the title.
        if item == nil, open == nil {
            for index in (start + 2)..<max(start + 2, clauseEnd) where locatives.contains(words[index]) {
                var nameStart = index + 1
                if nameStart < clauseEnd, placeDeterminers.contains(words[nameStart]) { nameStart += 1 }
                let titled = nameStart < clauseEnd ? NewItemRequest.title(in: words, within: (nameStart + 1)..<max(nameStart + 1, clauseEnd)) : nil
                guard var candidate = NewItemRequest.match(words[start..<index]), candidate.title == nil,
                      let action = opening(nameStart..<max(nameStart, titled?.start ?? clauseEnd)) else { continue }
                if let titled { (candidate.title, candidate.titleInEnglish) = (titled.title, titled.english) }
                item = candidate
                open = action
                break
            }
        }
        // "… com o título Ideias nas notas": the place after the title.
        if let titled = item, let title = titled.title, open == nil, let place = placeEnding(title, of: titled.kind, in: words, maker: maker) {
            item?.title = title.lowerBound..<place.start
            open = .openApplication(name: place.application.displayName)
        }
        guard let item, item.kind != .tab, let combo = item.shortcut else { return nil }

        var actions: [Action] = open.map { [$0] } ?? []
        var kinds: [NewItemKind?] = open == nil ? [] : [nil]
        actions.append(.press(combo))
        kinds.append(item.kind)
        let restStart = skippingConnectors(from: clauseEnd, in: words)

        if let title = item.title {
            guard let built = titledRemainder(title: title, english: item.titleInEnglish, restStart: restStart,
                                              words: words, alignment: alignment) else { return nil }
            return (actions, kinds, built.remainder, built.title)
        }
        guard restStart < words.count else {
            // Nothing after the new item: only worth a path of its own when an app was named.
            return open == nil ? nil : (actions, kinds, nil, nil)
        }
        let rest = alignment.originalText(wordRange: restStart..<words.count)
            ?? words[restStart...].joined(separator: " ")
        let trimmed = rest.trimmingCharacters(in: CharacterSet(charactersIn: " ,;").union(.whitespacesAndNewlines))
        guard !trimmed.isEmpty else { return open == nil ? nil : (actions, kinds, nil, nil) }
        if open == nil, DirectWriteRequest.instruction(fromRemainder: trimmed) == nil { return nil }
        return (actions, kinds, trimmed, nil)
    }

    /// "Cria uma nota com um poema sobre o mar", "create a note called Sea with a poem about it": the same request with the
    /// writing said as a step, "cria uma nota e escreve um poema sobre o mar", which the rest of this grammar reads. Nil when
    /// the item comes with no text to be written, or with one that has to be read somewhere first ("um resumo desta página").
    static func sayingTheWriting(words: [String], original: String?) -> (words: [String], original: String?)? {
        guard words.count >= 6, let first = words.first,
              NewItemRequest.creatingVerbs.contains(first) || NewItemRequest.openingVerbs.contains(first) || locatives.contains(first) else { return nil }
        for index in 2..<(words.count - 2) where ["com", "with", "e", "and"].contains(words[index]) {
            let text = Array(words[(index + 1)...]), head = words[..<index]
            guard WrittenComposition.isComposition(text.joined(separator: " ")),
                  let kind = NewItemRequest.requestedKind(in: head.joined(separator: " ")), ItemApplications.pagesOfText.contains(kind),
                  WritingRequest.read(["escreve"] + text, afterText: false)?.isWhole == true else { continue }
            let step = ["with", "and"].contains(words[index]) ? ["and", "write"] : ["e", "escreve"]
            let alignment = OriginalAlignment(words: words, original: original)
            let said = [alignment.originalText(wordRange: 0..<index), alignment.originalText(wordRange: (index + 1)..<words.count)].compactMap { $0 }
            return (head + step + text, said.count == 2 ? said.joined(separator: " " + step.joined(separator: " ") + " ") : nil)
        }
        return nil
    }

    /// The local first step and the rest of a compound request that starts with an app opening, when the
    /// rest is not itself an instant shortcut (kept for callers that only want the opening).
    static func leadingOpen(
        words: [String],
        original: String?,
        parse: (_ normalizedPrefix: String, _ originalPrefix: String?) -> CommandMatch
    ) -> (action: Action, remainder: String)? {
        guard let split = leadingLocalSteps(words: words, original: original, parse: parse),
              split.actions.count == 1, let remainder = split.remainder else { return nil }
        return (split.actions[0], remainder)
    }

    /// Whether a step may end before word `index`: a joining word there, or a comma or semicolon just before.
    /// A joining word that is only part of a token ("e" in "e-mail" or "foo-e") joins nothing.
    private static func isBoundary(at index: Int, words: [String], alignment: OriginalAlignment) -> Bool {
        let insideToken = alignment.sharesToken(atWord: index, withWord: index - 1)
            || alignment.sharesToken(atWord: index, withWord: index + 1)
        return (connectors.contains(words[index]) && !insideToken)
            || alignment.tokenEndsClause(atWord: index - 1)
    }

    /// The remainder and cleaned title after a new item with a title: the writing that follows, then the title
    /// in the person's own words behind a fixed introducer. Nil when the title cannot be cut from the original,
    /// is empty after trimming quotes/punctuation, or when anything but writing follows.
    private static func titledRemainder(
        title: Range<Int>, english: Bool, restStart: Int, words: [String], alignment: OriginalAlignment
    ) -> (remainder: String, title: String)? {
        guard let titleText = alignment.originalText(wordRange: title),
              let cleanedTitle = DirectWriteRequest.cleanTitle(titleText) else { return nil }
        let titlePhrase = (english ? DirectWriteRequest.englishTitleIntroducer : DirectWriteRequest.titleIntroducer)
            + " " + titleText
        guard restStart < words.count else {
            guard let remainder = DirectWriteRequest.instruction(fromRemainder: titlePhrase) else { return nil }
            return (remainder, cleanedTitle)
        }
        guard let rest = alignment.originalText(wordRange: restStart..<words.count),
              DirectWriteRequest.instruction(fromRemainder: rest) != nil else { return nil }
        let trimmed = rest.trimmingCharacters(in: CharacterSet(charactersIn: " ,;.").union(.whitespacesAndNewlines))
        guard let remainder = DirectWriteRequest.instruction(fromRemainder: trimmed + " " + titlePhrase) else { return nil }
        return (remainder, cleanedTitle)
    }

    /// The words at the end of a title that say the application it goes in, and where they start: "Ideias | nas notas".
    private static func placeEnding(
        _ title: Range<Int>, of kind: NewItemKind, in words: [String], maker: (_ name: String, _ kind: NewItemKind) -> FastPathApplication?
    ) -> (start: Int, application: FastPathApplication)? {
        for start in title.dropFirst() where locatives.contains(words[start]) {
            var name = words[(start + 1)..<title.upperBound]
            if name.count > 1, let first = name.first, placeDeterminers.contains(first) { name = name.dropFirst() }
            guard !name.isEmpty, name.count <= 4, let application = maker(name.joined(separator: " "), kind) else { continue }
            return (start, application)
        }
        return nil
    }

    /// The end of the clause that starts at `start`, with the "e" of a title inside it: "Pão e leite" is one title, and "e
    /// escreve uma lista" another step. What follows is a step when it opens with an order or asks for a text.
    private static func itemClauseEnd(after start: Int, words: [String], alignment: OriginalAlignment) -> Int {
        var end = nextBoundary(after: start, words: words, alignment: alignment)
        while end + 1 < words.count, ["e", "and"].contains(words[end]), !alignment.tokenEndsClause(atWord: end - 1),
              NewItemRequest.match(words[start..<end])?.title != nil, !opensAStep(words[(end + 1)...]) {
            end = nextBoundary(after: end, words: words, alignment: alignment)
        }
        return end
    }

    private static func opensAStep(_ words: ArraySlice<String>) -> Bool {
        guard let first = words.first else { return true }
        let isAnOrder = CalledByName.imperatives.contains(first) || DirectWriteRequest.writeVerbs.contains(first) || connectors.contains(first)
            || DirectWriteRequest.followUpWords.contains(first) || HeardOrder.isInfinitive(first)
        return isAnOrder || WrittenComposition.isComposition(words.joined(separator: " "))
    }

    /// The end (exclusive) of the clause that starts at `start`: the next boundary, or the end of the request.
    private static func nextBoundary(after start: Int, words: [String], alignment: OriginalAlignment) -> Int {
        var index = start + 1
        while index < words.count {
            if isBoundary(at: index, words: words, alignment: alignment) { return index }
            index += 1
        }
        return words.count
    }

    private static func skippingConnectors(from start: Int, in words: [String]) -> Int {
        var index = start
        while index < words.count, connectors.contains(words[index]) { index += 1 }
        return index
    }
}

/// Maps normalized words back to the person's own tokens, so text handed on keeps its accents and case.
///
/// Each whitespace token of the original is normalized on its own. When the counts do not add up (a number
/// written in words that the normalizer folds into digits, for example), the alignment gives up and callers
/// fall back to the normalized words.
struct OriginalAlignment {
    private var tokens: [String] = []
    /// For each normalized word, the index of the original token it came from.
    private var tokenOfWord: [Int] = []

    init(words: [String], original: String?) {
        guard let original else { return }
        let tokens = original.split(whereSeparator: \.isWhitespace).map(String.init)
        var tokenOfWord: [Int] = []
        for (index, token) in tokens.enumerated() {
            let count = TextNormalizer.words(TextNormalizer.normalize(token)).count
            tokenOfWord.append(contentsOf: Array(repeating: index, count: count))
        }
        // Lead-ins the engine dropped ("por favor", "pode") sit at the front of the original.
        guard tokenOfWord.count >= words.count else { return }
        let dropped = tokenOfWord.count - words.count
        let aligned = Array(tokenOfWord.dropFirst(dropped))
        // The normalized words must match the original's, word for word, apart from a rewritten verb.
        let originalWords = tokens.flatMap { TextNormalizer.words(TextNormalizer.normalize($0)) }
        let tail = Array(originalWords.dropFirst(dropped))
        guard tail.count == words.count, zip(tail, words).dropFirst().allSatisfy({ $0 == $1 }) else { return }
        self.tokens = tokens
        self.tokenOfWord = aligned
    }

    /// Whether the original token holding word `index` ends a clause (a comma or a semicolon after it).
    func tokenEndsClause(atWord index: Int) -> Bool {
        guard tokenOfWord.indices.contains(index) else { return false }
        let token = tokens[tokenOfWord[index]]
        // Only the last word of that token can end the clause.
        if index + 1 < tokenOfWord.count, tokenOfWord[index + 1] == tokenOfWord[index] { return false }
        return token.hasSuffix(",") || token.hasSuffix(";")
    }

    /// The words that follow a comma, a semicolon or the end of a sentence.
    func clauseStarts() -> Set<Int> {
        Set(tokenOfWord.indices.dropFirst().filter { index in
            tokenOfWord[index] != tokenOfWord[index - 1] && tokens[tokenOfWord[index - 1]].last.map(",;.!?".contains) == true
        })
    }

    /// Whether words `index` and `other` come from the same original token ("e-mail" gives "e" and "mail").
    func sharesToken(atWord index: Int, withWord other: Int) -> Bool {
        guard tokenOfWord.indices.contains(index), tokenOfWord.indices.contains(other) else { return false }
        return tokenOfWord[index] == tokenOfWord[other]
    }

    /// The original tokens that hold the given words, or nil without an alignment or when a token is shared.
    func originalText(wordRange: Range<Int>) -> String? {
        guard !wordRange.isEmpty, wordRange.lowerBound >= 0, wordRange.upperBound <= tokenOfWord.count else {
            return nil
        }
        let first = tokenOfWord[wordRange.lowerBound]
        let last = tokenOfWord[wordRange.upperBound - 1]
        // A token split across the boundary cannot be cut cleanly.
        if wordRange.lowerBound > 0, tokenOfWord[wordRange.lowerBound - 1] == first { return nil }
        if wordRange.upperBound < tokenOfWord.count, tokenOfWord[wordRange.upperBound] == last { return nil }
        return tokens[first...last].joined(separator: " ")
    }
}

/// The rest of a compound request when it only asks for new text to be written: "escreve uma lista de
/// compras", "anota as ideias da reunião", "write a short poem".
///
/// Such a rest needs a text model for the words, not for the screen: once the request's own local steps
/// have created an empty note, the text can be written straight into it. Anything that does more than
/// write (send, save, close, open, click, a second step) is not this, and stays with the planner.
public enum DirectWriteRequest {
    /// Verbs that ask for text to be composed (not dictated word by word, which `digita` already does).
    static let writeVerbs: Set<String> = [
        "escreve", "escreva", "escrever", "escreva-me", "preenche", "preencha", "preencher",
        "anota", "anote", "anotar", "redige", "redija", "write", "fill", "jot", "draft", "compose",
    ]

    /// Words that mean another step follows the writing.
    static let followUpWords: Set<String> = [
        "depois", "then", "entao", "envia", "envie", "enviar", "manda", "mande", "mandar", "salva", "salve",
        "salvar", "fecha", "feche", "fechar", "compartilha", "compartilhe", "imprime", "imprima", "apaga",
        "apague", "abre", "abra", "clica", "clique", "aperta", "aperte", "send", "save", "close", "share",
        "print", "delete", "open", "click", "press", "submit",
    ]

    /// Words that give the title of what is written: the title runs from after them to the end of the request.
    /// Only unmistakable ones: "chamada" or "called" in "escreve um email para a pessoa chamada Ana" name no title.
    static let titleIntroducers: [[String]] = [
        ["com", "o", "titulo"], ["com", "titulo"], ["intitulada"], ["intitulado"],
        ["with", "the", "title"], ["with", "title"], ["titled"],
    ]

    /// How a title said with the new item ("cria uma nota chamada Compras") is handed on in the remainder.
    static let titleIntroducer = "com o título"
    static let englishTitleIntroducer = "with the title"

    /// What to write, in the person's own words, when `remainder` only asks for new text; nil otherwise.
    ///
    /// The whole remainder is returned (verb included), so the text model reads the request as said. A title at
    /// its end ("escreve uma lista com o título Compras") is part of the writing; a remainder that is only a title
    /// ("com o título Compras") asks for the title alone. The words of another step anywhere, the title's
    /// included, leave the rest to the planner: the title runs to the end, so in "… com o título Proposta e envia
    /// para a Ana" the sending would be typed as part of the title and never done.
    public static func instruction(fromRemainder remainder: String?) -> String? {
        guard let remainder else { return nil }
        let words = TextNormalizer.words(TextNormalizer.normalize(remainder))
        let trimmed = remainder.trimmingCharacters(in: CharacterSet(charactersIn: " ,;.").union(.whitespacesAndNewlines))
        guard !trimmed.isEmpty, !words.dropFirst().contains(where: followUpWords.contains) else { return nil }
        let title = firstTitleIntroducer(in: words)
        if let title, title.start == 0 {
            return title.count < words.count ? trimmed : nil
        }
        let text = words[..<(title?.start ?? words.count)]
        guard let verb = text.first, writeVerbs.contains(verb), text.count >= 2 || title != nil else { return nil }
        return trimmed
    }

    /// Cleans a title captured from a new-item clause: trims surrounding quotes and punctuation and capitalizes
    /// the first letter. Returns nil when nothing remains.
    public static func cleanTitle(_ raw: String) -> String? {
        let edges = CharacterSet(charactersIn: " .,;:\"'“”‘’«»").union(.whitespacesAndNewlines)
        let said = raw.trimmingCharacters(in: edges)
        guard let first = said.first else { return nil }
        return first.uppercased() + said.dropFirst()
    }

    /// Whether `instruction` is only a title introducer with no writing body (for example `"com o título Ideias"`).
    public static func isTitleOnly(_ instruction: String) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(instruction))
        guard let introducer = firstTitleIntroducer(in: words) else { return false }
        return introducer.start == 0 && introducer.count < words.count
    }

    /// Deprecated heuristic kept only for explicit callers; titles in direct writing now come exclusively from
    /// `FastPathDecision.directWriteTitle` (attached to the new item, never cut from the middle of a writing
    /// instruction).
    public static func titled(_ instruction: String) -> (title: String?, request: String?) {
        let words = TextNormalizer.words(TextNormalizer.normalize(instruction))
        guard let introducer = firstTitleIntroducer(in: words) else { return (nil, instruction) }
        let alignment = OriginalAlignment(words: words, original: instruction)
        let titleWords = (introducer.start + introducer.count)..<words.count
        guard !titleWords.isEmpty,
              let raw = alignment.originalText(wordRange: titleWords),
              let title = cleanTitle(raw) else { return (nil, instruction) }
        guard introducer.start >= 2 else { return (title, nil) }
        guard let request = alignment.originalText(wordRange: 0..<introducer.start) else { return (nil, instruction) }
        return (title, request.trimmingCharacters(in: CharacterSet(charactersIn: " ,;").union(.whitespacesAndNewlines)))
    }

    /// Where the first title introducer starts, and how many words it has.
    private static func firstTitleIntroducer(in words: [String]) -> (start: Int, count: Int)? {
        for start in words.indices {
            if let phrase = titleIntroducers.first(where: { NewItemRequest.words(words, at: start, are: $0) }) {
                return (start, phrase.count)
            }
        }
        return nil
    }
}
