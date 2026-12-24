import Foundation

/// What a person says to "Which one: …?": "o do Caio", "o segundo", "o de baixo", "esse", "Caio's", "the top one". It says
/// which of the items asked about, and never what to do.
///
/// The whole of what was said has to be the answer: "o segundo tempo começou" and "o do Caio eu já vi" are talk.
public enum ItemAnswer: Hashable, Sendable {
    /// Whose it is, its number among those asked about, or the one the mouse is on.
    case which(ItemRequest.Which)
    /// The same, by a name with no mark of an owner ("Caio", "a luz") or by "esse" alone: words of any talk, too.
    case loosely(ItemRequest.Which)
    /// None of them: the request is taken back.
    case refusal

    public static let top = ItemAnswer.which(.place(.top)), middle = ItemAnswer.which(.place(.middle)), bottom = ItemAnswer.which(.place(.bottom))

    /// `isOpen`: heard by a microphone left open, with no key held and no name said. There, a question is for somebody else,
    /// and a bare "não" may be too.
    public static func read(_ text: String, for action: ItemRequest.Action, isOpen: Bool) -> ItemAnswer? {
        if isOpen, text.contains("?") { return nil }
        let said = LiveSpeechTokens(writtenForPost: text)
        var words = said.words[...]
        guard !words.isEmpty, words.count <= 12 else { return nil }
        // "É o do Caio" answers; "e o Caio" goes on with a talk.
        if words.count > 1, words.first == "e", said.text[said.tokens[0].range].lowercased() == "é" { words.removeFirst() }
        if let lead = leadIns.first(where: { words.count > $0.count && words.starts(with: $0) }) { words.removeFirst(lead.count) }
        if let courtesy = courtesies.first(where: { words.count > $0.count && Array(words.suffix($0.count)) == $0 }) { words.removeLast(courtesy.count) }
        if isPointed(words, for: action) { return words.count == 1 ? .loosely(.this) : .which(.this) }

        let whole = words
        while words.count > 1, whole.count - words.count < 2, let first = words.first, articles.contains(first) { words.removeFirst() }
        if let position = position(words, after: whole.count == words.count ? nil : whole.first, for: action) { return .which(.position(position)) }
        // "O post do Caio", "the one by Caio".
        if let used = thing(words, for: action), used < words.count { words.removeFirst(used) }
        if let place = place(words) { return .which(.place(place)) }
        // "O que fala do foguete", "o da foto do gato", "the one about the rocket".
        if let told = told(words, after: whole.count == words.count ? nil : whole.first, for: action) { return .which(told) }
        // After the places: "no segundo" is no refusal in English.
        let isNone = noneOfThem.contains(said.words)
        if isNone || (isOpen ? RequestRefusal.dropsRequest(text) : RequestRefusal.isRefusal(text)) { return .refusal }
        return owner(words, for: action)
    }

    /// "Esse", "esse aqui", "nesse post", "this one". "Isso" and "that" alone agree with somebody as often as they point.
    private static func isPointed(_ words: ArraySlice<String>, for action: ItemRequest.Action) -> Bool {
        guard let first = words.first else { return false }
        let rest = words.dropFirst()
        if rest.isEmpty { return pointing.contains(first) }
        guard pointing.contains(first) || ["esta", "nesta", "that"].contains(first) else { return false }
        return rest.count == 1 && ["aqui", "ai", "here"].contains(rest.first) && first != "esta" || thing(rest, for: action) == rest.count
    }

    /// "Segundo", "second one", "último post", "número 2".
    private static func position(_ words: ArraySlice<String>, after article: String?, for action: ItemRequest.Action) -> Int? {
        guard let first = words.first else { return nil }
        let rest = words.dropFirst()
        if ["numero", "number"].contains(first), rest.count == 1, let number = rest.first { return numbers[number] ?? Int(number).flatMap { (1...9).contains($0) ? $0 : nil } }
        guard let position = ItemRequest.ordinals[first] else { return nil }
        guard rest.isEmpty else { return thing(rest, for: action) == rest.count ? position : nil }
        // "Na segunda" and "quinta" are days of the week.
        return weekdays.contains(first) && article != "a" ? nil : position
    }

    private static func place(_ words: ArraySlice<String>) -> ItemRequest.Place? {
        var words = words
        if words.count > 1, let last = words.last, last == "post" || one.contains(last) { words.removeLast() }
        return ItemRequest.Place(words)
    }

    /// What is in it, with a word that says so: "que fala do foguete" and "da foto do gato". Whose it is says `owner`.
    private static func told(_ words: ArraySlice<String>, after article: String?, for action: ItemRequest.Action) -> ItemRequest.Which? {
        guard let first = words.first, article != nil || first == "que" || first == "that" else { return nil }
        let opens = ["que", "that", "which", "sobre", "about", "com", "with"].contains(first)
        guard case let .about(what)? = ItemRequest.qualifier(words, for: action), opens || ["da", "do", "de"].contains(first) else { return nil }
        return .about(what)
    }

    /// "Do Caio", "by Caio", "Caio's post", "Caio Prado". Whether somebody by that name is there is for who has the screen.
    private static func owner(_ words: ArraySlice<String>, for action: ItemRequest.Action) -> ItemAnswer? {
        var name = words, isMarked = false
        if let mark = words.firstIndex(of: "s"), mark > words.startIndex {
            let rest = words[(mark + 1)...]
            guard rest.isEmpty || thing(rest, for: action) == rest.count else { return nil }
            name = words[..<mark]
            isMarked = true
        } else {
            if let first = name.first, name.count > 1, ["do", "da", "de", "dos", "das", "by", "from"].contains(first) {
                name.removeFirst()
                isMarked = true
            }
            if name.count > 1, let last = name.last, one.contains(last) { name.removeLast() }
        }
        guard ItemRequest.isAName(name) else { return nil }
        let own = name.filter { !ItemRequest.linking.contains($0) }
        guard !own.isEmpty else { return nil }
        return isMarked ? .which(.of(own)) : .loosely(.of(own))
    }

    /// How many words name an item with nothing of its own: "post", "one".
    private static func thing(_ words: ArraySlice<String>, for action: ItemRequest.Action) -> Int? {
        words.first.map(one.contains) == true ? 1 : ItemRequest.noun(words, for: action)?.1
    }

    /// "The top one" is normalized with a number.
    private static let one: Set<String> = ["one", "1"]

    private static let noneOfThem: Set<[String]> = [
        ["nenhum"], ["nenhuma"], ["nenhum", "deles"], ["nenhuma", "delas"], ["nenhum", "desses"], ["nenhuma", "dessas"], ["none"], ["none", "of", "them"],
        ["none", "of", "those"], ["neither"], ["neither", "of", "them"],
    ]
    private static let leadIns: [[String]] = [["pode", "ser"], ["quero"], ["eu", "quero"], ["ah"], ["it", "s"], ["i", "want"], ["i", "mean"],
        ["era"], ["queria"], ["eu", "queria"], ["quis", "dizer"], ["eu", "quis", "dizer"], ["esse", "nao"], ["essa", "nao"], ["i", "meant"], ["not", "that", "1"]]
    private static let courtesies: [[String]] = [["por", "favor"], ["pfv"], ["please"]]
    private static let articles: Set<String> = ["o", "a", "no", "na", "ao", "the", "on", "to"]
    private static let pointing: Set<String> = ["esse", "essa", "este", "nesse", "nessa", "neste", "desse", "dessa", "deste", "this"]
    private static let weekdays: Set<String> = ["segunda", "quarta", "quinta"]
    private static let numbers: [String: Int] = ["um": 1, "one": 1, "dois": 2, "two": 2, "tres": 3, "three": 3]
}
