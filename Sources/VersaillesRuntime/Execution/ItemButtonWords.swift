import Foundation
import VersaillesCore

/// What a button of an item does, by the words on it, in Portuguese and English: "488 curtidas. Curtir", "Salvar post",
/// "Seguir @ana", "Unlike". A label that says something else, or the opposite ("Não gostei"), is none of these.
enum ItemButtonWords {
    enum Says: Hashable {
        /// Pressing it does the action.
        case offers
        /// It names the thing and not what the press does ("Gostei", "Star"): only its state tells.
        case names
        /// Pressing it takes the action back: it is done already.
        case undoes
        /// Pressing it does the action and charges for it ("Subscribe · $4.99/month"), which nobody asked for (`PaidFollow`).
        case charges
        /// "Subscribe" and "Subscribed" for whoever asked to follow, on a page where another button says "Follow" (`onlyFollows`): something
        /// else, often paid with no price on it. A label is never read as these by itself.
        case mayCharge, subscribed
    }

    struct Reading: Hashable {
        var action: ItemRequest.Action
        var says: Says
    }

    static func reading(of element: ScreenElement) -> Reading? {
        let parts = Self.parts(of: element)
        guard !parts.contains(where: isTheOpposite) else { return nil }
        let reading = parts.lazy.compactMap(reading(of:)).first
        // What charges may come long after the verb, or after a mark, where the rest of a label is somebody's name.
        if reading.map({ $0.action == .follow && $0.says == .offers }) != false, parts.contains(where: opensByFollowing), PaidFollow.charges(element) {
            return Reading(action: .follow, says: .charges)
        }
        // "Reply: Thanks!" is an answer ready to go: it sends its own words, and opens nothing.
        if reading?.action == .comment, !parts.allSatisfy({ Self.reading(of: $0)?.action == .comment }) || element.value?.contains(where: \.isLetter) == true {
            return nil
        }
        return reading
    }

    /// The same button as `action`, in a menu or in the dialog it opened.
    static func does(_ action: ItemRequest.Action, undoing: Bool, _ element: ScreenElement) -> Bool {
        guard let reading = reading(of: element), reading.action == action, reading.says != .charges else { return false }
        return undoing ? reading.says == .undoes : reading.says != .undoes
    }

    /// Whether a button follows, or tells that it is done, with a verb that says nothing else: "Seguir @ana", "Following". With "Subscribe"
    /// and "Inscrever-se" some pages say the same, and others sell.
    static func onlyFollows(_ element: ScreenElement) -> Bool {
        guard let reading = reading(of: element), reading.action == .follow, reading.says != .charges else { return false }
        return parts(of: element).filter { Self.reading(of: $0)?.action == .follow }.allSatisfy { words in
            following.contains { words.starts(with: $0) }
        }
    }

    /// Whether the words after the verb say where to and not whom: "Follow us on…", "Seguir no…" lead to another site.
    static func followsElsewhere(_ element: ScreenElement) -> Bool { named(by: element).first.map(places.contains) == true }

    /// A button that sends what was written in the field beside it.
    static func publishes(_ element: ScreenElement) -> Bool {
        let own = [element.label, element.title].compactMap { $0 }.filter { !$0.isEmpty }
        return own.flatMap(parts(of:)).contains { publishing.contains($0.joined(separator: " ")) }
    }

    /// The words after the action, when the button names whose it is ("Seguir @ana").
    static func named(by element: ScreenElement) -> [String] {
        let own = [element.label, element.title].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        for part in parts(of: own) {
            for phrase in (offers[.follow] ?? []) + (undoes[.follow] ?? []) where part.count > phrase.count && part.starts(with: phrase) {
                return Array(part.dropFirst(phrase.count))
            }
        }
        return []
    }

    // MARK: - Reading a label

    /// The names of a button in their parts, or its help when it has none.
    private static func parts(of element: ScreenElement) -> [[String]] {
        let own = [element.label, element.title].compactMap { $0 }.filter { !$0.isEmpty }
        return (own.isEmpty ? [element.help].compactMap { $0 } : own).flatMap(parts(of:))
    }

    /// The label in its parts, normalized, without the ones that only count: "10 Respostas. Responder" is "responder".
    static func parts(of label: String) -> [[String]] {
        var parts: [String] = [""]
        let characters = Array(label)
        for (index, character) in characters.enumerated() {
            let next = index + 1 < characters.count ? characters[index + 1] : " "
            // The dot of "1.234" and the comma of "1,2 mil" end nothing.
            if ";·•|:()\n".contains(character) || ".,".contains(character) && next.isWhitespace { parts.append("") } else {
                parts[parts.count - 1].append(character)
            }
        }
        // An account may be called by a number: "Seguindo @360".
        let all = parts.map(words).filter { !$0.isEmpty }, isNamed = label.contains("@")
        return all.enumerated().compactMap { index, words in
            guard !isNamed, ["seguindo", "following"].contains(words[0]) else { return withoutCount(words) }
            // "Seguindo 1.234", "Following (56)": how many they follow, as in "1.234 seguindo". "Following 50 Cent" is somebody.
            let isCount = words.count > 1 ? withoutCount(Array(words.dropFirst())) == nil
                : [index - 1, index + 1].contains { all.indices.contains($0) && isNumber(all[$0]) }
            return isCount ? nil : words
        }
    }

    private static func isNumber(_ words: [String]) -> Bool {
        words[0].first?.isNumber == true && words.allSatisfy { $0.first?.isNumber == true || units.contains($0) }
    }
    private static let units: Set<String> = ["mil", "mi", "k", "m", "bi", "milhoes"]

    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil).lowercased()
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func withoutCount(_ words: [String]) -> [String]? {
        guard words[0].first?.isNumber == true else { return words }
        let rest = words.drop { $0.first?.isNumber == true || units.contains($0) }
        guard let first = rest.first, !counted.contains(first) else { return nil }
        return Array(rest)
    }

    static let counted: Set<String> = [
        "curtida", "curtidas", "gosto", "gostos", "like", "likes", "resposta", "respostas", "reply", "replies", "comentario", "comentarios",
        "comment", "comments", "repost", "reposts", "retweet", "retweets", "salvo", "salvos", "item", "itens", "bookmark", "bookmarks", "save", "saves",
        "star", "stars", "estrela", "estrelas", "seguidor", "seguidores", "follower", "followers", "seguindo", "following", "inscrito", "inscritos", "subscriber", "subscribers",
        "compartilhamento", "compartilhamentos", "share", "shares", "visualizacao", "visualizacoes", "view", "views", "pessoas", "people", "favorito", "favoritos",
    ]

    private static func isTheOpposite(_ words: [String]) -> Bool {
        let joined = words.joined(separator: " ")
        return words.contains("dislike") || ["nao gostei", "nao curti", "nao gosto", "nao recomendar", "not interested", "nao tenho interesse"].contains { joined.contains($0) }
    }

    private static func reading(of words: [String]) -> Reading? {
        for action in ItemRequest.Action.allCases {
            if undoes[action]?.contains(where: { opens(words, with: $0, for: action) }) == true { return Reading(action: action, says: .undoes) }
        }
        for action in ItemRequest.Action.allCases {
            if names[action]?.contains(where: { opens(words, with: $0, for: action) }) == true { return Reading(action: action, says: .names) }
            if offers[action]?.contains(where: { opens(words, with: $0, for: action) }) == true { return Reading(action: action, says: .offers) }
            if whole[action]?.contains(where: { words.starts(with: $0) }) == true { return Reading(action: action, says: .offers) }
        }
        return nil
    }

    /// Whether `words` are `phrase` and at most what it is done to. "Salvar post" is one; "Salvar alterações" is a form's.
    private static func opens(_ words: [String], with phrase: [String], for action: ItemRequest.Action) -> Bool {
        guard words.starts(with: phrase) else { return false }
        let rest = words.dropFirst(phrase.count)
        if action == .follow {
            // "Seguir @ana", "Subscribe to Ana". "Seguir para o pagamento" goes on with a purchase.
            return rest.count <= 6 && rest.first.map { !["para", "com", "comprando", "adiante", "lendo", "without", "sem"].contains($0) } ?? true
        }
        return rest.allSatisfy(objects.contains)
    }

    /// Whether `words` begin as a button that follows somebody, however long they go on. "Seguir para o pagamento" and "Seguir com a
    /// compra" go on with something else; "Seguir com Pix" does not.
    private static func opensByFollowing(_ words: [String]) -> Bool {
        guard let phrase = offers[.follow]?.first(where: { words.starts(with: $0) }) else { return false }
        guard phrase == ["seguir"], let next = words.dropFirst().first else { return true }
        return !["para", "comprando", "adiante", "lendo"].contains(next) && (next != "com" || SubscriptionButton.isAWayToPay(words.joined(separator: " ")))
    }

    private static let objects: Set<String> = [
        "o", "a", "este", "esta", "esse", "essa", "the", "this", "post", "postagem", "publicacao", "tweet", "video", "foto", "imagem", "item", "produto",
        "artigo", "noticia", "receita", "photo", "picture", "image", "product", "article", "recipe", "comentario", "comment", "ao", "to", "para", "pra", "depois",
        "mais", "tarde", "ler", "ver", "for", "later", "de", "of", "repositorio", "repository",
    ]

    private static func phrases(_ all: String...) -> [[String]] { all.map { $0.split(separator: " ").map(String.init) } }

    private static let offers: [ItemRequest.Action: [[String]]] = [
        .like: phrases("curtir", "curta", "curte", "like", "dar like"),
        .save: phrases("salvar", "salve", "guardar", "save", "bookmark", "favoritar", "favorite", "star", "sem estrela",
                       "not starred"),
        .repost: phrases("repostar", "repost", "retweetar", "retuitar", "retweet", "republicar", "reblog"),
        .comment: phrases("responder", "comentar", "comentario", "reply", "comment"),
        .follow: phrases("seguir", "follow", "inscrever se", "inscreva se", "inscrever", "subscribe"),
    ]

    /// Words that take anything after them: whose item it is, or how many others did the same.
    private static let whole: [ItemRequest.Action: [[String]]] = [
        .like: phrases("like this", "marcar este video como gostei", "marque este video como gostei",
                       "marcar este comentario como gostei", "marque este comentario como gostei"),
        .save: phrases("adicionar aos favoritos", "adicionar aos itens salvos", "adicionar aos salvos", "adicionar a lista de desejos",
                       "salvar nos favoritos", "add to favorites", "add to favourites", "add to bookmarks", "add to saved", "add to wishlist",
                       "add to wish list", "marcar com estrela", "adicionar estrela", "add star"),
        .comment: phrases("escrever um comentario", "escrever comentario", "adicionar um comentario", "adicionar comentario", "add a comment", "add comment",
                          "leave a comment", "write a comment"),
    ]

    private static let names: [ItemRequest.Action: [[String]]] = [
        .like: phrases("gostei", "gosto", "amei", "love"),
        .save: phrases("favorito", "favoritos", "estrela"),
    ]

    private static let undoes: [ItemRequest.Action: [[String]]] = [
        .like: phrases("curtiu", "voce curtiu", "curtido", "curtida", "descurtir", "liked", "unlike", "remover curtida", "remover a curtida", "desfazer curtida",
                       "remover gostei", "remover like", "remove like", "undo like"),
        .save: phrases("salvo", "saved", "bookmarked", "favoritado", "favorited", "starred", "com estrela", "unsave", "unbookmark", "unstar", "desfavoritar",
                       "remover dos itens salvos", "remover de itens salvos", "remover dos salvos", "remover dos favoritos", "remover da lista de desejos",
                       "remover item salvo", "remover estrela", "remove from saved", "remove from saved items", "remove from bookmarks", "remove bookmark",
                       "remove from favorites", "remove from favourites", "remove from wishlist", "remove star"),
        .repost: phrases("repostado", "repostou", "reposted", "retweeted", "desfazer repost", "desfazer retweet", "undo repost", "undo retweet", "remover repost",
                         "remove repost"),
        .follow: phrases("seguindo", "following", "deixar de seguir", "parar de seguir", "unfollow", "inscrito", "inscrita", "subscribed", "cancelar inscricao",
                         "cancelar a inscricao", "unsubscribe"),
    ]

    private static let following = phrases("seguir", "follow", "seguindo", "following", "deixar de seguir", "parar de seguir", "unfollow")
    private static let places: Set<String> = ["no", "na", "nos", "nas", "em", "on", "in", "via", "by", "por", "pelo", "pela", "us", "our"]

    private static let publishing: Set<String> = [
        "responder", "comentar", "publicar", "postar", "enviar", "reply", "comment", "post", "send", "publish", "publicar comentario", "enviar comentario",
        "post comment", "publicar resposta", "enviar resposta", "post reply",
    ]
}
