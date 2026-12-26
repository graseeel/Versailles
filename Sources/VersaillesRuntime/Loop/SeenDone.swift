import Foundation
import VersaillesCore

/// A request whose every part was seen done. The model often ends an answer with the last step and no `done`, and the round after it
/// is asked only to hear that word, with the text already in its place and the result already on the display.
///
/// The parts before the last are the openings the local grammar reads in the words. The last one is judged on the screen: a text said
/// word by word, read back in the one place there was for it; a sum, whose result came up; the press on what was named, as `AskedHere` knows it; one scroll
/// to the end. A part that is not understood, or not seen, leaves the end to the model, as before: a request ended too early is
/// worse than one more round.
struct SeenDone {
    enum Last: Equatable {
        /// The words to be written, in order, with their signs.
        case text([Substring])
        /// The result, in the ways a display may write it.
        case sum(Set<String>)
        /// Or a scroll.
        case press
    }

    /// What is opened before the last part.
    let openings: [Action]
    let last: Last
    /// The last part, as it was said.
    private let rest: Transcript

    init?(_ request: Transcript, reading: (Transcript) -> FastPathDecision) {
        var rest = request, openings: [Action] = [], read = reading(rest)
        while let left = read.remainder {
            // A title to write as well, or an item to make first, has its own way (`DirectWriting`).
            guard read.directWriteTitle == nil, !read.actions.isEmpty, left.count < rest.text.count, read.actions.allSatisfy({
                switch $0 {
                case .openApplication, .openURL: true
                default: false
                }
            }) else { return nil }
            openings += read.actions
            rest.text = SessionCoordinator.droppingLeadingConnector(left)
            read = reading(rest)
        }
        guard !read.stop, read.clarification == nil, read.textPlacement == nil else { return nil }
        if case let .typeText(text, nil)? = read.actions.first, read.actions.count == 1 {
            last = .text(Self.written(text))
        } else if let results = Self.results(of: rest) {
            last = .sum(results)
        } else {
            // Alone, it was already held against the screen it was said on.
            guard !openings.isEmpty else { return nil }
            last = .press
        }
        (self.openings, self.rest) = (openings, rest)
    }

    /// What the loop saw of the request.
    struct Seen {
        /// The request's own local steps that worked, in order.
        var local: [Action]
        var worked: [RepeatedStepGuard.Worked]
        /// The field the last step's text was read back in.
        var written: ScreenElement?
        /// The application the request opened by itself.
        var opened: AppRef?
        var before: AccessibilitySnapshot?
        var now: AccessibilitySnapshot?
    }

    func isDone(_ seen: Seen) -> Bool {
        guard let act = seen.worked.last, let before = seen.before, let now = seen.now, isTheLast(act, on: before),
              before.app.pid == now.app.pid, hasOpened(seen, on: before),
              // What the screen says, and not its picture: a cursor that blinks changes that one.
              ContinuousScreenChange.fingerprint(before) != ContinuousScreenChange.fingerprint(now),
              !now.truncated, !now.elements.contains(where: DialogText.isDialog), !WaitingAnswers.isLoading(now, since: before)
        else { return false }
        switch last {
        case .text: return seen.written.map(ExistingTextProtection.isMultiline) == true && Self.hasOnePlace(now)
        case let .sum(results): return Self.displays(of: results, on: now) > Self.displays(of: results, on: before)
        case .press:
            if case .scroll = act.action { return OnePressRequest.isDone(rest.text, by: act, on: before, leaving: now) }
            return pressed(on: before)?.isDone(by: act, on: before, leaving: now) == true
        }
    }

    /// Whether the request may end with `act`, about to run on `screen`: nothing is asked ahead of seeing it.
    func mayBeTheLast(_ act: RepeatedStepGuard.Worked, on screen: AccessibilitySnapshot) -> Bool {
        if case .text = last, !Self.hasOnePlace(screen) { return false }
        return isTheLast(act, on: screen)
    }

    /// Whether `act`, chosen by the model on `screen`, is what the last part asks for.
    private func isTheLast(_ act: RepeatedStepGuard.Worked, on screen: AccessibilitySnapshot) -> Bool {
        guard act.byModel else { return false }
        switch (last, act.action) {
        case let (.text(wanted), .typeText(text, _)), let (.text(wanted), .setValue(_, text)): return !wanted.isEmpty && Self.written(text) == wanted
        // What only brings the calculator to the front shows the result of another day.
        case (.sum, _): return Self.closesASum(act.action, on: screen)
        case (.text, _): return false
        case (.press, .scroll): return OnePressRequest.end(of: rest.text) != nil
        case (.press, _): return pressed(on: screen)?.isIt(act, on: screen) == true
        }
    }

    /// Each opening of the words was done, in its order, and the last thing opened is what `screen` shows.
    private func hasOpened(_ seen: Seen, on screen: AccessibilitySnapshot) -> Bool {
        var done = (seen.local + seen.worked.filter(\.byModel).map(\.action))[...]
        for opening in openings {
            guard let at = done.firstIndex(of: opening) else { return false }
            done = done[(at + 1)...]
        }
        switch openings.last {
        case let .openApplication(name)? where seen.local.last != openings.last: return Self.words(name) == Self.words(screen.app.name)
        case .openApplication?: return seen.opened?.pid == screen.app.pid
        case let .openURL(url)?: return KnownApplications.isBrowser(screen.app.bundleID) && Self.isPage(url, on: screen)
        default: return true
        }
    }

    /// Only the address that was asked, as a browser writes it. One that led to another may still be on its way.
    private static func isPage(_ url: URL, on screen: AccessibilitySnapshot) -> Bool {
        guard let page = screen.pageFingerprint, var asked = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = asked.host else { return false }
        if asked.path.isEmpty { asked.path = "/" }
        return [host, "www." + host].contains { name in
            asked.host = name
            return asked.url.map(PageAddress.fingerprint) == page
        }
    }

    /// The words do not say in which of two fields. A document has one text, and maybe its title; on a page the other field may be the one meant.
    /// The field that was read back is known by its kind: an id is of one reading, and it was read in another.
    private static func hasOnePlace(_ screen: AccessibilitySnapshot) -> Bool {
        let fields = screen.elements.filter { FieldFinder.isTextField($0) && !FieldFinder.isSearch($0) }
        return fields.filter(ExistingTextProtection.isMultiline).count == 1 && fields.count <= (KnownApplications.isBrowser(screen.app.bundleID) ? 1 : 2)
    }

    /// "=", Return, or the key of the calculator that says so.
    private static func closesASum(_ action: Action, on screen: AccessibilitySnapshot) -> Bool {
        switch action {
        case let .typeText(text, _): return text.last == "=" || text.last?.isNewline == true
        case let .press(combo): return ["return", "enter", "="].contains(combo.key)
        case let .click(.element(id), _, _), let .performElementAction(id, _):
            guard let key = screen.elements.first(where: { $0.id == id }) else { return false }
            return [key.label, key.title].contains { ["=", "igual", "igual a", "equals"].contains($0?.lowercased()) }
        default: return false
        }
    }

    /// What is on `screen` and watched or listened to is over when it plays, and not when it is pressed.
    private func pressed(on screen: AccessibilitySnapshot) -> AskedHere? {
        AskedHere(rest, on: screen).flatMap { $0.isOn(screen) && !$0.isToWatch ? $0 : nil }
    }

    // MARK: - Words and numbers

    private static func words(_ text: String) -> [String] { TextNormalizer.words(TextNormalizer.normalize(text)) }

    /// "-5" is not "5", nor "C++" "C": only case, accents and the mark after a word are of no account.
    private static func written(_ text: String) -> [Substring] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split(whereSeparator: \.isWhitespace).compactMap { word in
            word.lastIndex { !".,;:!?…".contains($0) }.map { word[...$0] }
        }
    }

    /// "Faz 12 vezes 8". Nil for no sum, for a question, whose answer is to be told, for an amount of something, and for a result a display would cut.
    private static func results(of request: Transcript) -> Set<String>? {
        // "…, quanto dá?": the reader of sums takes the end off, and does not say that it asked.
        guard !request.text.contains("?"), Set(words(request.text)).isDisjoint(with: ["quanto", "how", "what", "whats"]) else { return nil }
        let verb = request.text.prefix { !$0.isWhitespace }
        let sum = ["faz", "faca", "fazer", "do"].contains(TextNormalizer.normalize(String(verb))) ? String(request.text.dropFirst(verb.count)) : request.text
        guard let answer = SpokenArithmetic.answer(sum, locale: request.locale), !answer.isQuestion, answer.value.unit == nil else { return nil }
        let result = answer.value
        let parts = "\(abs(result.value))".split(separator: ".").map(String.init)
        guard let whole = parts.first, parts.count == 1 || parts[1].count <= 6 else { return nil }
        let written = [("", "."), ("", ","), (".", ","), (",", ".")].map { group, point in
            whole.enumerated().map { ($0.offset > 0 && (whole.count - $0.offset) % 3 == 0 ? group : "") + String($0.element) }.joined()
                + (parts.count == 1 ? "" : point + parts[1])
        }
        return Set(result.value < 0 ? written.flatMap { ["-" + $0, "−" + $0] } : written)
    }

    /// How many texts of the screen have one of these as their only number: the display of a calculator, and never its keys.
    private static func displays(of results: Set<String>, on screen: AccessibilitySnapshot) -> Int {
        screen.elements.filter { element in
            guard [.staticText, .textField, .textArea].contains(element.role), let text = element.value ?? element.label ?? element.title else { return false }
            let numbers = text.split(whereSeparator: \.isWhitespace).filter { $0.contains(where: \.isNumber) }
            // Some displays write marks that are not seen around the number.
            return numbers.count == 1 && results.contains(numbers[0].filter { $0.isNumber || ".,-−".contains($0) })
        }.count
    }
}

/// The request as the local grammar reads it by the words alone, with no screen.
protocol RequestReading {
    func seenDone(_ request: Transcript) -> SeenDone?
}

extension TurnRouterEngine: RequestReading {
    func seenDone(_ request: Transcript) -> SeenDone? {
        SeenDone(request) { fastPath.evaluate(transcript: $0, sessionOpen: true, snapshot: nil, lastActionLine: nil) }
    }
}

/// The router of the app of each system: without this the loop would never find the reading.
extension InvokedRouter: RequestReading {
    func seenDone(_ request: Transcript) -> SeenDone? { engine.seenDone(request) }
}
