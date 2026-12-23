import Foundation

/// Where one spoken request ends and the next order begins: "pesquisa gatos | e clica no primeiro". An order is a
/// joining word, a comma or a full stop, then an imperative and something on the screen to act on; anything less stays
/// in what is searched ("Romeu e Julieta", "como abrir e fechar arquivo", "bolo, abre e fecha").
public enum NextOrder {
    /// The request before the next order, and the orders from their first verb on, both as written. Nil when the
    /// request has no second order.
    public static func split(_ text: String) -> (head: String, orders: String)? {
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        let alignment = OriginalAlignment(words: words, original: text)
        guard let found = start(in: words, breaks: alignment.clauseStarts()) else { return nil }
        let trimmed = CharacterSet(charactersIn: " ,;.!?").union(.whitespacesAndNewlines)
        guard let head = alignment.originalText(wordRange: 0..<found.joiner),
              let orders = alignment.originalText(wordRange: found.verb..<words.count) else { return nil }
        return (head.trimmingCharacters(in: trimmed), orders.trimmingCharacters(in: trimmed))
    }

    /// Where the first order after the start begins: what comes before ends at `joiner` (a joining word, or the verb
    /// itself after punctuation), and the order's verb is at `verb`. `breaks`: the words written after a comma or a stop.
    static func start(in words: [String], breaks: Set<Int> = []) -> (joiner: Int, verb: Int)? {
        for index in words.indices.dropFirst() where joiners.contains(words[index]) || breaks.contains(index) {
            var verb = index
            while verb < words.count, joiners.contains(words[verb]) || ["agora", "now"].contains(words[verb]) { verb += 1 }
            guard verb < words.count, verb > index || breaks.contains(index) else { continue }
            // The order ends where the next punctuation is: "clica no primeiro, me manda o link".
            let end = breaks.filter { $0 > verb }.min() ?? words.count
            if isOrder(words[verb..<end]) { return (index, verb) }
        }
        return nil
    }

    /// What is asked of the Mac after a first part of the request, as written from its verb on: "toca Queen | e abre o Notas",
    /// "play Queen, | then skip 30 seconds". Unlike `split`, any order counts, on the screen or not. `isFirstPart` says whether
    /// the words before a joining word or a stop are that part already: "abre o YouTube e toca Queen" has nothing after it, and
    /// "toca Simon e Garfunkel" is a name. So is a single word after "e", verb or not ("toca Vai e Volta"), but for the few that
    /// are said of what plays.
    public static func after(_ text: String, firstPart isFirstPart: (String) -> Bool) -> String? {
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        let alignment = OriginalAlignment(words: words, original: text)
        let breaks = alignment.clauseStarts()
        func written(_ range: Range<Int>) -> String { alignment.originalText(wordRange: range) ?? words[range].joined(separator: " ") }
        for index in words.indices.dropFirst() where joiners.contains(words[index]) || breaks.contains(index) {
            guard let verb = words[index...].firstIndex(where: { !joiners.contains($0) && !softeners.contains($0) }) else { return nil }
            if verb == words.count - 1, !saidOfWhatPlays.contains(words[verb]), words[index..<verb].allSatisfy({ ["e", "and"].contains($0) }) { continue }
            let order = written(verb..<words.count)
            if isAnyOrder(Array(words[verb...]), order), isFirstPart(written(0..<index)) { return order }
        }
        return nil
    }

    private static let saidOfWhatPlays: Set<String> = ["pausa", "pause", "repete", "repita", "repeat", "minimiza", "minimize"]

    /// The verb of an order, or whatever the grammar does by itself. Not "dá o play": what comes before
    /// it is still being asked for.
    private static func isAnyOrder(_ words: [String], _ written: String) -> Bool {
        let now = Date(timeIntervalSince1970: 0)
        let decision = FastPathEngine().evaluate(
            transcript: Transcript(id: UUID(), text: written, isFinal: true, locale: "", startedAt: now, updatedAt: now,
                                   providerID: FastPathEngine.typedProviderID),
            sessionOpen: true, snapshot: nil, lastActionLine: nil)
        if case let .media(command)? = decision.intent, command == .play || command == .playPause { return false }
        // "Para" is "stop" or "to": the grammar knows which.
        return decision.intent != nil || !decision.actions.isEmpty
            || words[0] != "para" && CalledByName.imperatives.contains(words[0])
    }

    /// Whether the words from a verb on act on something on the screen. Infinitives are not orders.
    private static func isOrder(_ words: ArraySlice<String>) -> Bool {
        guard let verb = words.first else { return false }
        let rest = Array(words.dropFirst())
        var object = rest[...]
        while let first = object.first, fillers.contains(first), rest.count - object.count < 3 { object = object.dropFirst() }

        // "clica no primeiro", "open the second video", "toca o primeiro da lista".
        if choosing.contains(verb), let first = object.first, isOrdinal(first) {
            var after = object.dropFirst()
            if let noun = after.first, itemNouns.contains(noun) { after = after.dropFirst() }
            return endsThere(after)
        }
        // "clica no link", "aperta o play", "click the button".
        if pointing.contains(verb), let first = object.first, controlNouns.contains(first) { return true }
        // "clica em Entrar", "click on sign in": only the click verbs, and only with their preposition.
        if ["clica", "clique"].contains(verb), rest.count > 1, ["em", "no", "na"].contains(rest[0]) { return true }
        if verb == "click", rest.count > 1, rest[0] == "on" { return true }
        // "toca o vídeo".
        if playing.contains(verb), let first = object.first, mediaNouns.contains(first) { return endsThere(object.dropFirst()) }
        // "dá o play".
        if verb == "da", object.first == "play" { return true }
        // "rola pra baixo", "scroll down", "desce a página".
        if ["rola", "role", "scroll", "desce", "sobe"].contains(verb) {
            var after = rest[...]
            while let first = after.first, ["a", "the", "pra", "para", "mais", "um", "pouco"].contains(first) { after = after.dropFirst() }
            guard let target = after.first else { return false }
            return ["pagina", "tela", "page"].contains(target)
                || ["rola", "role", "scroll"].contains(verb) && ["baixo", "cima", "down", "up"].contains(target)
        }
        // "coloca em tela cheia", "put it in full screen".
        if fullScreenVerbs.contains(verb) {
            let near = " " + rest.prefix(6).joined(separator: " ") + " "
            return [" tela cheia ", " tela inteira ", " full screen ", " fullscreen "].contains(where: near.contains)
        }
        // "pausa o vídeo".
        if ["pausa", "pause"].contains(verb), let first = object.first, mediaNouns.contains(first) { return true }
        // "abre uma nova aba", "close the tab".
        if ["abre", "abra", "fecha", "feche", "open", "close"].contains(verb) {
            let after = rest.drop { ["a", "o", "uma", "um", "essa", "esta", "nova", "novo", "the", "this", "new"].contains($0) }
            return after.first.map(tabNouns.contains) == true && endsThere(after.dropFirst())
        }
        return false
    }

    /// Nothing follows, or what follows only says which or softens: "… da lista", "… que aparecer", "… e …".
    private static func endsThere(_ words: ArraySlice<String>) -> Bool {
        words.first.map { joiners.contains($0) || tails.contains($0) } ?? true
    }

    private static func isOrdinal(_ word: String) -> Bool {
        if ordinals.contains(word) { return true }
        guard word.first?.isNumber == true else { return false }
        return ["º", "ª", "o", "a", "st", "nd", "rd", "th"].contains(String(word.dropFirst()))
    }

    /// What may stand between the joining word and the verb: "e em seguida abre", "and after that open", "e me avisa".
    private static let softeners: Set<String> = [
        "agora", "now", "em", "seguida", "logo", "tambem", "after", "that", "also", "me", "por", "favor", "please", "pode",
    ]
    private static let joiners: Set<String> = ["e", "depois", "ai", "entao", "and", "then"]
    private static let choosing: Set<String> = [
        "clica", "clique", "abre", "abra", "toca", "toque", "entra", "entre", "seleciona", "selecione", "escolhe",
        "escolha", "aperta", "aperte", "assiste", "assista", "click", "open", "play", "select", "choose", "tap",
        "press", "watch", "pick",
    ]
    private static let pointing: Set<String> = [
        "clica", "clique", "aperta", "aperte", "seleciona", "selecione", "click", "press", "tap", "select",
    ]
    private static let playing: Set<String> = ["toca", "toque", "play", "assiste", "assista", "watch"]
    private static let fullScreenVerbs: Set<String> = [
        "coloca", "coloque", "poe", "ponha", "bota", "bote", "deixa", "deixe", "put", "make", "go",
    ]
    private static let fillers: Set<String> = ["no", "na", "em", "o", "a", "ao", "num", "on", "the", "to"]
    private static let ordinals: Set<String> = [
        "primeiro", "primeira", "segundo", "segunda", "terceiro", "terceira", "quarto", "quarta", "quinto", "quinta",
        "ultimo", "ultima", "first", "second", "third", "fourth", "fifth", "last",
    ]
    /// "1" is "the third one" after the numbers are normalized.
    private static let itemNouns: Set<String> = [
        "resultado", "video", "link", "item", "foto", "imagem", "canal", "musica", "produto", "artigo", "anuncio",
        "site", "post", "result", "one", "1", "song", "article", "product", "channel", "photo", "picture", "image",
    ]
    private static let controlNouns: Set<String> = ["link", "botao", "video", "resultado", "play", "button", "result"]
    private static let mediaNouns: Set<String> = ["video", "musica", "clipe", "song"]
    private static let tabNouns: Set<String> = ["aba", "guia", "janela", "tab", "window"]
    private static let tails: Set<String> = [
        "por", "pra", "para", "que", "da", "das", "do", "dos", "agora", "now", "please", "on", "in", "of", "from", "for",
    ]
}
