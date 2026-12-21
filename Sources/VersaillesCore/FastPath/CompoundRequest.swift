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

    /// The local first steps and the rest of a compound request that starts with an app opening.
    ///
    /// The split is tried only at a step boundary: before a joining word ("e", "depois", "and", "then") or
    /// after a token that ends with a comma or a semicolon. The first prefix that the grammar closes as one
    /// application opening wins; a prefix that only sounds like an app (a question to the person) never does.
    ///
    /// After the opening, each following clause that is one of the instant "new item" shortcuts (a new note,
    /// window or tab: `newItemShortcut(for:)`) joins the local steps, in order, so "abre o Notas, cria uma
    /// nova nota e escreve …" runs the opening and Cmd+N without a model. The first clause that is anything
    /// else starts the remainder; nothing after it is ever made local. The remainder is nil when every clause
    /// closed locally.
    static func leadingLocalSteps(
        words: [String],
        original: String?,
        parse: (_ normalizedPrefix: String, _ originalPrefix: String?) -> CommandMatch
    ) -> (actions: [Action], remainder: String?)? {
        guard let verb = words.first, ["abre", "abra", "abrir", "open"].contains(verb), words.count >= 4 else {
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
                  actions.count == 1, case .openApplication = actions[0] else { continue }
            var localActions = actions
            var restStart = skippingConnectors(from: end, in: words)
            guard restStart < words.count else { return nil }
            // Instant shortcuts right after the opening, in the order they were asked.
            while restStart < words.count {
                let clauseEnd = nextBoundary(after: restStart, words: words, alignment: alignment)
                let clause = words[restStart..<clauseEnd].joined(separator: " ")
                guard let combo = newItemShortcut(for: clause) else { break }
                localActions.append(.press(combo))
                restStart = skippingConnectors(from: clauseEnd, in: words)
            }
            guard restStart < words.count else { return (localActions, nil) }
            // "entra no <site> e coloca X", "pesquisa X no <site>": the site and its search page open locally, in
            // the app just opened; choosing what to play is left to the model.
            if let site = SearchSites.request(words: words, from: restStart, alignment: alignment) {
                return (localActions + [site.action], site.remainder)
            }
            let remainder = alignment.originalText(wordRange: restStart..<words.count)
                ?? words[restStart...].joined(separator: " ")
            let trimmed = remainder.trimmingCharacters(in: CharacterSet(charactersIn: " ,;").union(.whitespacesAndNewlines))
            guard !trimmed.isEmpty else { return (localActions, nil) }
            return (localActions, trimmed)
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
    private static func isBoundary(at index: Int, words: [String], alignment: OriginalAlignment) -> Bool {
        connectors.contains(words[index]) || alignment.tokenEndsClause(atWord: index - 1)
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

    // MARK: - New item shortcuts

    /// Normalized phrases for a new note or window (Cmd+N) and a new tab (Cmd+T).
    ///
    /// Only these run as a local step of a compound request: each creates an empty item in the application
    /// in front and changes nothing that exists. The live-speech list is the same.
    static let newItemPhrases: [String: String] = [
        "cria nova nota": "n", "crie nova nota": "n", "cria uma nova nota": "n", "crie uma nova nota": "n",
        "criar uma nova nota": "n", "faz uma nova nota": "n", "faca uma nova nota": "n", "nova nota": "n",
        "uma nova nota": "n", "create new note": "n", "create a new note": "n", "new note": "n",
        "cria nova janela": "n", "crie nova janela": "n", "cria uma nova janela": "n", "crie uma nova janela": "n",
        "create new window": "n", "create a new window": "n",
        "abre uma nova aba": "t", "abra uma nova aba": "t", "abre uma aba nova": "t", "abra uma aba nova": "t",
        "nova aba": "t", "open a new tab": "t", "new tab": "t",
    ]

    /// The shortcut for one normalized clause that only creates a new note, window or tab; nil otherwise.
    static func newItemShortcut(for normalizedClause: String) -> KeyCombo? {
        guard let key = newItemPhrases[normalizedClause] else { return nil }
        return try? KeyCombo(key: key, modifiers: [.command])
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

    /// What to write, in the person's own words, when `remainder` only asks for new text; nil otherwise.
    ///
    /// The whole remainder is returned (verb included), so the text model reads the request as said.
    public static func instruction(fromRemainder remainder: String?) -> String? {
        guard let remainder else { return nil }
        let words = TextNormalizer.words(TextNormalizer.normalize(remainder))
        guard let verb = words.first, writeVerbs.contains(verb), words.count >= 2 else { return nil }
        guard !words.dropFirst().contains(where: followUpWords.contains) else { return nil }
        let trimmed = remainder.trimmingCharacters(in: CharacterSet(charactersIn: " ,;.").union(.whitespacesAndNewlines))
        return trimmed.isEmpty ? nil : trimmed
    }
}
