import VersaillesCore

/// What a question about an item asks to do, to know it when it is said back: "pode repostar", "dá RT" or "yes, retweet it" to
/// "Repostar o post de Davi Rocha?". It is a yes, worth what a yes in other words is worth from the same person. It is no new
/// request, which would be about whatever item is in front.
struct ItemAct: Hashable, Sendable {
    let request: ItemRequest
    /// Nil when the question is about a button and nobody knows of which item.
    let item: ItemButtonFinder.Item?
    /// The question says the act and the item. One that says something else, as a price, is not answered by the act alone.
    let isAsked: Bool

    /// The words, among those that answer any question (`ConfirmationMatcher`), that `text` is worth as an answer to this one. Nil
    /// when it says something else, or names another item.
    func answer(in text: String) -> String? {
        let worth: String
        switch request.saidBack(in: text) {
        // "Pode responder" and "pode seguir" are said to somebody else in the room as often.
        case .act? where [.comment, .follow].contains(request.action): worth = "confirmar?"
        case .act?: worth = "confirmar"
        // Said in any talk, or the question itself heard back: as when somebody asks, not enough alone in an open microphone.
        case .verb?: worth = "confirmar?"
        case let .item(.of(name))? where item?.isCalled(name) == true: worth = "confirmar?"
        // The one of the question or the one in front: nobody can tell, and the question stays.
        case .item(.this)?: worth = "ok"
        case .item?, nil: return nil
        }
        return (isAsked ? worth : "ok") + (ConfirmationMatcher.asks(text) ? "?" : "")
    }

    /// The same act on another item: what "não, o da Débora" and "no, the second one" ask for. `isLoose`: "não, Débora" has no mark of an
    /// owner, and is somebody's name only when one of the items is hers.
    func another(in text: String, isOpen: Bool) -> (request: ItemRequest, isLoose: Bool)? {
        let words = text.split(maxSplits: 1) { !$0.isLetter }
        guard words.count == 2, ["nao", "no"].contains(TextNormalizer.normalize(String(words[0]))) else { return nil }
        let rest = String(words[1])
        var other = request
        switch (request.saidBack(in: rest), ItemAnswer.read(rest, for: request.action, isOpen: isOpen)) {
        case let (.item(which)?, _), let (_, .which(which)?): other.which = which
        case let (_, .loosely(which)?) where !isOpen && !SmallTalk.isTalk(rest):
            other.which = which
            return (other, true)
        default: return nil
        }
        return (other, false)
    }

    /// Whether `text` is a no to this question and nothing else: "não, obrigado", "não reposta", "don't retweet it", "no, another one". A no
    /// that chooses another item may say it in the same words ("não, o segundo"), so `another` is looked for before.
    func isRefused(by text: String) -> Bool {
        if RequestRefusal.isRefusal(text) { return true }
        let said = text.split { !$0.isLetter && !$0.isNumber }, words = said.map { ItemButtonWords.words(String($0)).joined() }
        guard let no = Self.negations.first(where: { words.count > $0.count && words.starts(with: $0) }) else { return false }
        let left = words.dropFirst(no.count).filter { !["o", "a", "um", "uma", "the", "post", "one"].contains($0) }
        if left.count == 1, ["outro", "outra", "other", "another"].contains(left[0]) { return true }
        let rest = String(text[said[no.count].startIndex...])
        switch request.saidBack(in: rest) {
        case .act?, .verb?, .item(.this)?: return true
        case let .item(.of(name))?: return item?.isCalled(name) == true
        case .item?: return false
        // "Não, esse": nobody can tell which one that is.
        case nil: return ItemAnswer.read(rest, for: request.action, isOpen: false) == .loosely(.this)
        }
    }

    /// Whether `text`, said after the assistant's name, corrects the question: a no that names another item, or that only refuses. "Não, o
    /// jogo acabou" is talk, and so is "Versailles não é da França".
    func isCorrected(by text: String) -> Bool {
        let first = text.split(maxSplits: 2, whereSeparator: \.isWhitespace).prefix(2).map { $0.lowercased() }
        if first == ["não", "é"] { return false }
        return another(in: text, isOpen: true) != nil || isRefused(by: text)
    }

    private static let negations: [[String]] = [["nao"], ["no"], ["don", "t"], ["dont"], ["do", "not"], ["not"]]
}

extension ItemAct {
    /// The act on `button`, as in a menu or when the button was asked for by its name: said back it approves nothing by itself, and it
    /// is no request about the item in front either.
    init?(of button: ScreenElement) {
        guard let reading = ItemButtonWords.reading(of: button) else { return nil }
        self.init(request: ItemRequest(action: reading.action, undoes: reading.says == .undoes), item: nil, isAsked: false)
    }
}
