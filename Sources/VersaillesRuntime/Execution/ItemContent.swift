import Foundation

/// What an item says, to know it again on a later reading: every word of it, numbers too, but for what changes by itself, the
/// time since it was posted and the counts of its bar. "Dia 12" and "Dia 13" are two posts.
struct ItemContent: Hashable, Sendable {
    /// Each text in it, in the order of the screen.
    private var texts: [[String]] = []
    private var label: [String] = []

    init() {}

    init(label own: String?, texts: [String]) {
        var isTimed = false
        for text in texts {
            let words = ItemButtonWords.words(text)
            // The first one is the time of the post; "3 dias" after it may be the post.
            if !isTimed, Self.isTime(words) { isTimed = true } else if !words.isEmpty, !Self.withoutCounts(words).isEmpty { self.texts.append(words) }
        }
        label = Self.withoutCounts(Self.withoutTime(own ?? ""))
    }

    /// The same but for what the page itself writes in an item, as "Mostrar mais" or a picture that has loaded since.
    func isLoosely(_ other: ItemContent) -> Bool {
        func own(_ content: ItemContent) -> [[String]] { content.texts.filter { !Self.ofThePage.contains($0.joined(separator: " ")) } }
        return label == other.label && own(self) == own(other)
    }

    /// Whether this is `before` after its button was pressed. Its words are still there, but for the numbers, for those of the `button`,
    /// which a row may say too, and for the few the page writes again, whatever it has added: the field of a reply, "Você repostou",
    /// "Curtido por você e outras pessoas".
    func goesOn(from before: ItemContent, pressing button: Set<String>) -> Bool {
        let all = Self.said(before.texts.joined() + before.label), own = all.subtracting(button)
        let then = own.isEmpty ? all : own
        return then.subtracting(Self.said(texts.joined() + label)).count * 4 <= then.count
    }

    /// Whether a whole text of `before` is still there, and says more than its `name`. Of a post of few words, what the page takes back may
    /// be most of them: "Nenhum comentário ainda".
    func keepsAText(of before: ItemContent, besides name: [String]) -> Bool {
        before.texts.contains { Self.said($0).subtracting(name).count > 2 && texts.contains($0) }
    }

    private static func said(_ words: [String]) -> Set<String> { Set(words.filter { $0.contains(where: \.isLetter) }) }

    // MARK: - What changes by itself

    /// The time comes right after the "@" of the author, or between two marks.
    private static func withoutTime(_ label: String) -> [String] {
        if let at = label.firstIndex(of: "@") {
            let after = label[at...], end = after.firstIndex(where: \.isWhitespace) ?? label.endIndex
            let rest = ItemButtonWords.words(String(label[end...]))
            let time = [4, 3, 2, 1].first { rest.count >= $0 && isTime(Array(rest.prefix($0))) } ?? 0
            return ItemButtonWords.words(String(label[..<end])) + rest.dropFirst(time)
        }
        var parts = label.split { ",·•\n".contains($0) }.map { ItemButtonWords.words(String($0)) }
        if let time = parts.firstIndex(where: isTime) { parts.remove(at: time) }
        return parts.flatMap { $0 }
    }

    /// "2 h", "2h", "há 5 minutos", "3 days ago", "agora".
    private static func isTime(_ words: [String]) -> Bool {
        if [["agora"], ["agora", "mesmo"], ["now"], ["just", "now"]].contains(words) { return true }
        var rest = words[...]
        if rest.first == "ha" { rest.removeFirst() }
        if let last = rest.last, ["atras", "ago"].contains(last) { rest.removeLast() }
        guard let number = rest.first?.prefix(while: \.isNumber), !number.isEmpty else { return false }
        return units.contains(String(rest.joined().dropFirst(number.count)))
    }

    /// Without the counts at the end: "10 respostas, 6 reposts, 1,2 mil curtidas".
    private static func withoutCounts(_ words: [String]) -> [String] {
        var words = words
        while let last = words.last, ItemButtonWords.counted.contains(last) {
            var rest = words
            while let word = rest.last, ItemButtonWords.counted.contains(word) { rest.removeLast() }
            if let unit = rest.last, ["mil", "mi", "k", "m", "bi", "milhoes"].contains(unit) { rest.removeLast() }
            guard rest.last?.first?.isNumber == true else { break }
            while rest.last?.first?.isNumber == true { rest.removeLast() }
            words = rest
        }
        return words
    }

    private static let units: Set<String> = [
        "s", "seg", "segundo", "segundos", "sec", "secs", "second", "seconds", "m", "min", "mins", "minuto", "minutos", "minute", "minutes",
        "h", "hr", "hrs", "hora", "horas", "hour", "hours", "d", "dia", "dias", "day", "days", "sem", "semana", "semanas", "w", "week", "weeks",
    ]
    private static let ofThePage: Set<String> = [
        "ver mais", "mostrar mais", "mais", "ver traducao", "mostrar traducao", "traduzir", "traduzir post", "editado", "seguir", "seguindo", "promovido",
        "imagem", "foto", "show more", "see more", "read more", "more", "translate", "translate post", "see translation", "edited", "follow", "following",
        "promoted", "image", "photo",
    ]
}
