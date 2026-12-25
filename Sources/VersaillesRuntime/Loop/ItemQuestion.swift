import Foundation
import VersaillesCore

/// "Which one: the one by Débora Lima or the one by Davi Rocha?", and the request it was asked about, for a short answer to
/// go on with it.
///
/// Only in memory, for `lifetime`, and for one answer: whatever is asked next takes it away, understood or not
/// (`RecentRequest.takeQuestion`). The answer only says which item. The words of the request are the ones said before, and who
/// counts as having asked is the less trusted of who asked and who answers.
public struct ItemQuestion: Sendable {
    public static let lifetime: Duration = .seconds(30)

    enum Pick: Hashable, Sendable {
        case item(ItemButtonFinder.Item)
        /// "Esse": the one the mouse is on when the screen is read again.
        case pointed
    }

    enum Reply: Hashable, Sendable {
        case picks(Pick)
        /// "Não, o que fala do jogo", and more than one of the others does: which of these is still to be asked.
        case doubts([ItemButtonFinder.Item])
        case refuses
    }

    let request: ItemRequest
    /// The whole request, as it was said.
    let said: String
    /// Who may have asked, for the safety gate.
    let speaker: RequestSpeaker
    /// Those the question named, in the order of the screen.
    let items: [ItemButtonFinder.Item]
    /// Nothing was asked: the act was done on this one, and "não, o de baixo" takes it back and does it on another of `items`.
    var done: ItemButtonFinder.Item?
    /// It was so before anybody asked: there is nothing to take back from it.
    var wasAlreadySo = false
    /// What a correction takes the act back from: only what was done here, and never what the person had done.
    var wrong: ItemButtonFinder.Item? { wasAlreadySo ? nil : done }
    private let app: String?
    private let title: String?
    private let page: UInt64?

    /// Nil when there is nothing to choose from.
    init?(
        _ request: ItemRequest, said: String, by speaker: RequestSpeaker, items: [ItemButtonFinder.Item], on screen: AccessibilitySnapshot, ofAll: Bool = false
    ) {
        guard items.count > 1 else { return nil }
        self.request = request
        self.said = said
        self.speaker = speaker
        self.items = ofAll ? items : Self.named(items)
        app = screen.app.bundleID
        title = screen.windowTitle.map(Self.withoutCounts)
        page = screen.pageFingerprint
    }

    /// Right after `done` was liked or saved, for whoever says that it was another one. What other people read is asked about before, and a
    /// follow says whom.
    init?(
        correcting request: ItemRequest, done: ItemButtonFinder.Item, wasAlreadySo: Bool = false, said: String, by speaker: RequestSpeaker, on screen: AccessibilitySnapshot
    ) {
        guard [.like, .save].contains(request.action) else { return nil }
        let items = ItemButtonFinder(screen).inSight(for: request.action)
        guard let own = items.first(where: { $0.holder != nil && $0.button.id == done.button.id }) else { return nil }
        self.init(request, said: said, by: speaker, items: items, on: screen, ofAll: true)
        self.done = own
        self.wasAlreadySo = wasAlreadySo
    }

    /// The ones the question names, in the order the person sees them: "o segundo" is then the second said and the second shown.
    static func named(_ items: [ItemButtonFinder.Item]) -> [ItemButtonFinder.Item] {
        let few = Array(items.prefix(3))
        guard few.allSatisfy({ $0.frame != nil }) else { return few }
        return few.enumerated().sorted { one, other in
            guard let first = one.element.frame, let second = other.element.frame else { return one.offset < other.offset }
            return abs(first.minY - second.minY) > 12 ? first.minY < second.minY : first.minX < second.minX
        }.map(\.element)
    }

    /// Whether `text` answers it. `isOpen`: heard by the open microphone, with no name (`ItemAnswer`).
    ///
    /// Talk answers nothing, whatever the authors are called, and "para" stops or pauses as it always does.
    func reply(to text: String, isOpen: Bool) -> Reply? {
        guard !SmallTalk.isTalk(text), !StopPhrases.isBarePause(normalized: TextNormalizer.normalize(text), config: .default) else { return nil }
        if let done {
            let others = corrected(to: text, from: done, isOpen: isOpen)
            return others.count > 1 ? .doubts(others) : others.first.map { .picks(.item($0)) }
        }
        guard let answer = ItemAnswer.read(text, for: request.action, isOpen: isOpen) else { return nil }
        // Side by side, none is above another.
        let tops = items.compactMap { $0.frame?.minY }
        let isAColumn = tops.count == items.count && zip(tops, tops.dropFirst()).allSatisfy { $1 - $0 > 12 }
        let chosen: ItemButtonFinder.Item?
        switch answer {
        case .refusal: return .refuses
        case .which(.this), .loosely(.this): return .picks(.pointed)
        case let .which(.about(words)):
            let own = items.filter { item in words.allSatisfy(item.words.contains) }
            chosen = own.count == 1 ? own[0] : nil
        case let .which(.of(name)): chosen = one(called: name, isLoose: false)
        case let .loosely(.of(name)): chosen = one(called: name, isLoose: isOpen)
        case .which(.place(.other)), .loosely: chosen = nil
        case let .which(.position(position)):
            chosen = position == ItemRequest.last ? items.last : items.indices.contains(position - 1) ? items[position - 1] : nil
        case .which(.place(.top)): chosen = isAColumn ? items.first : nil
        case .which(.place(.middle)): chosen = isAColumn && items.count == 3 ? items[1] : nil
        case .which(.place(.bottom)): chosen = isAColumn ? items.last : nil
        }
        return chosen.map { .picks(.item($0)) }
    }

    /// "Não, o de baixo", "no, Davi's": the other one, or all those it may be. Below and above are of the one just done, which is what the
    /// person looks at and says no to. Without the "não" it is a request of its own, or talk.
    private func corrected(to text: String, from done: ItemButtonFinder.Item, isOpen: Bool) -> [ItemButtonFinder.Item] {
        guard let (other, isLoose) = ItemAct(request: request, item: done, isAsked: false).another(in: text, isOpen: isOpen),
              let place = items.firstIndex(of: done) else { return [] }
        let left = items.filter { $0 != done }
        let fitting: [ItemButtonFinder.Item] = switch other.which {
        case .this: []
        case .place(.top): Array(items[..<place].suffix(1))
        case .place(.bottom): Array(items[(place + 1)...].prefix(1))
        case .place(.middle): items.count == 3 ? [items[1]] : []
        // "Não, o outro" is said of anything in the room: only one other is certainly of these.
        case .place(.other): isOpen && left.count > 1 ? [] : left
        case .position(ItemRequest.last): Array(items.suffix(1))
        case let .position(position): items.indices.contains(position - 1) ? [items[position - 1]] : []
        case let .of(name): those(called: name, among: left, isLoose: isLoose)
        case let .about(words): left.filter { item in words.allSatisfy(item.words.contains) }
        }
        return fitting.filter { $0 != done }
    }

    private func one(called name: [String], isLoose: Bool) -> ItemButtonFinder.Item? {
        let theirs = those(called: name, among: items, isLoose: isLoose)
        return theirs.count == 1 ? theirs[0] : nil
    }

    /// Those by `name`; when nobody has it, those whose name sounds the same, by the rule of a whole request ("David" for
    /// "Davi"). `isLoose`: only the first name or all of it, since any other word of a name is also a word of a talk.
    private func those(called name: [String], among items: [ItemButtonFinder.Item], isLoose: Bool) -> [ItemButtonFinder.Item] {
        let named = items.filter { Self.hasAName($0, in: request) }.filter { item in
            guard isLoose else { return true }
            let own = ItemButtonWords.words(item.name).filter { !["o", "a", "os", "as", "do", "da", "de", "dos", "das", "the", "of"].contains($0) }
            guard name.count == 1, let first = own.first else { return name.count == own.count }
            var called = item
            called.opening = [first]
            return ItemButtonFinder.sounds(name, like: called)
        }
        let theirs = named.filter { item in name.allSatisfy { item.opening.contains($0) || item.handle.contains($0) } }
        return theirs.isEmpty ? named.filter { ItemButtonFinder.sounds(name, like: $0) } : theirs
    }

    /// With no author, what opens a post is its text. A product and an email are called by theirs.
    private static func hasAName(_ item: ItemButtonFinder.Item, in request: ItemRequest) -> Bool {
        item.isPerson || [.product, .email].contains(request.thing)
    }

    /// Whether `item` is called what `request` says, and does not only have the word in its text.
    static func names(_ item: ItemButtonFinder.Item, in request: ItemRequest) -> Bool {
        request.which.name.map { hasAName(item, in: request) && item.isCalled($0) } == true
    }

    /// Whether words heard by the open microphone, with no name, answer it.
    public func isAnswered(by text: String) -> Bool { reply(to: text, isOpen: true) != nil }

    /// Whether words said after the name answer it. A comma opens them when there was a pause after it. With none, "Versailles não…",
    /// "Versailles de cima…" and "Versailles este ano…" go on about the name.
    func isAnswered(byName words: String) -> Bool {
        guard reply(to: words, isOpen: false) != nil else { return false }
        if words.hasPrefix(",") { return true }
        if case .loosely? = ItemAnswer.read(words, for: request.action, isOpen: false) { return false }
        return CalledByName.reading(of: words, paused: false) != .about
    }

    /// Whether `screen` is still the page of the question.
    func isAbout(_ screen: AccessibilitySnapshot) -> Bool {
        guard screen.app.bundleID == app else { return false }
        if let page, let now = screen.pageFingerprint { return page == now }
        return screen.windowTitle.map(Self.withoutCounts) == title
    }

    /// The one of the question the mouse is on, on a new reading.
    func pointed(at pointer: Point?, on screen: AccessibilitySnapshot) -> ItemButtonFinder.Item? {
        guard let pointer else { return nil }
        let finder = ItemButtonFinder(screen)
        let under = items.filter { finder.still($0, for: request.action)?.frame?.contains(pointer) == true }
        return under.count == 1 ? under[0] : nil
    }

    /// "(3) Início" and "(4) Início" are the same page.
    private static func withoutCounts(_ title: String) -> String { title.filter { !$0.isNumber } }
}

/// What was said to an `ItemQuestion`.
struct ItemAnswered: Sendable {
    let question: ItemQuestion
    let reply: ItemQuestion.Reply
    /// As it was heard: a request like any other when the page is no longer the one asked about.
    let heard: Transcript
    /// The assistant's name came before it, so it is for nobody else in the room.
    var isNamed = false

    /// The request asked about, as said by who answered. Who counts for the safety gate is `speaker(_:)`.
    var transcript: Transcript {
        if case .refuses = reply { return heard }
        var asked = heard
        asked.text = question.said
        return asked
    }

    /// `answering`: who may have said the answer. A name alone or "esse", in an open microphone, may have been said to anybody:
    /// what other people will see is then asked about, whatever was chosen in Ajustes. The assistant's name before it changes nothing of that.
    func speaker(_ answering: RequestSpeaker) -> RequestSpeaker {
        let asked = answering.lessTrusted(question.speaker)
        guard heard.origin == .openMicrophone, case .loosely? = ItemAnswer.read(heard.text, for: question.request.action, isOpen: false) else { return asked }
        return asked.lessTrusted(.overheard)
    }
}
