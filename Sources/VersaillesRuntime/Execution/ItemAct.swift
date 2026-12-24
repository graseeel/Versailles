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
        case .act?: worth = "confirmar"
        // Said in any talk, or the question itself heard back: as when somebody asks, not enough alone in an open microphone.
        case .verb?: worth = "confirmar?"
        case let .item(.of(name))? where isCalled(name): worth = "confirmar?"
        // The one of the question or the one in front: nobody can tell, and the question stays.
        case .item(.this)?: worth = "ok"
        case .item?, nil: return nil
        }
        return (isAsked ? worth : "ok") + (ConfirmationMatcher.asks(text) ? "?" : "")
    }

    /// The same act on another item: what "não, o da Débora" and "no, the second one" ask for.
    func another(in text: String, isOpen: Bool) -> ItemRequest? {
        let words = text.split(maxSplits: 1) { !$0.isLetter }
        guard words.count == 2, ["nao", "no"].contains(TextNormalizer.normalize(String(words[0]))) else { return nil }
        let rest = String(words[1])
        var other = request
        switch (request.saidBack(in: rest), ItemAnswer.read(rest, for: request.action, isOpen: isOpen)) {
        case let (.item(which)?, _), let (_, .which(which)?): other.which = which
        case let (_, .loosely(which)?) where !isOpen: other.which = which
        default: return nil
        }
        return other
    }

    private func isCalled(_ name: [String]) -> Bool {
        guard let item else { return false }
        return name.allSatisfy { item.opening.contains($0) || item.handle.contains($0) } || ItemButtonFinder.sounds(name, like: item)
    }
}

extension ItemAct {
    /// The act on `button`, as in a menu or when the button was asked for by its name: said back it approves nothing by itself, and it
    /// is no request about the item in front either.
    init?(of button: ScreenElement) {
        guard let reading = ItemButtonWords.reading(of: button) else { return nil }
        self.init(request: ItemRequest(action: reading.action, undoes: reading.says == .undoes), item: nil, isAsked: false)
    }
}
