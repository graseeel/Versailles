import Foundation
import VersaillesCore

/// Which words stand when the same sentence was heard by two recognizers: the one that listens for the name, always there,
/// and the one the person chose, which reads the same sound again when the first wrote nothing to do at once.
///
/// Pure: the same rules judge both, and one sentence is one request.
public enum SecondHearing {
    public enum Source: String, Hashable, Sendable { case first, second }

    public struct Choice: Hashable, Sendable {
        /// What was asked, without the name; nil when the words that stand ask nothing.
        public var request: String?
        public var source: Source

        public init(request: String?, source: Source) {
            self.request = request
            self.source = source
        }
    }

    /// `calledByName`: the first recognizer heard the name open the sentence; if not, it was said in the open window.
    /// `second`: nil when it was not heard again, or not in time. `actsAtOnce` and `isRequest` are asked of the words without
    /// the name: whether the grammar does them now, and whether they are for the assistant.
    public static func choose(
        first: String, second: String?, calledByName: Bool, names: WakePhraseDetector,
        actsAtOnce: (String) -> Bool, isRequest: (String) -> Bool
    ) -> Choice {
        let known = Choice(request: firstRequest(in: first, calledByName: calledByName, names: names), source: .first)
        if let request = known.request, actsAtOnce(request) { return known }
        // Rewritten since, the name is only certain if the second one hears it too.
        let nameStands = names.wordsAfterTheName(in: first) != nil || names.onlyMentionsTheName(first) || known.request != nil
        guard let second, let request = request(in: second, calledByName: calledByName, mayMissTheName: nameStands, names: names),
              isRequest(request) else { return known }
        // Written first as talk about the name ("O Versalhes aí fica muito legal"), it takes more than a mark in another place
        // to make it a call: what is left has to be a clear order, as after a form of the name that could be something else, or
        // done at once.
        if known.request == nil, names.evaluate(first, isFinal: true) == .noMatch, !CalledByName.isClearOrder(request), !actsAtOnce(request) { return known }
        return Choice(request: request, source: .second)
    }

    /// What becomes of a call that the sound of the name made, once the second recognizer read it too.
    public enum BySound: Hashable, Sendable {
        /// What was known stands: the first words, or the name alone.
        case kept
        /// The second one wrote the name.
        case byName(phrase: String, request: String)
        /// It wrote something else for the name, and this after it.
        case bySound(String)
        /// Nothing is asked.
        case nothing
    }

    /// The words of the second one come first. The name written in them makes it a call by name; without it, what follows their
    /// first words is asked, by the same rule as the first one's (`NameInTheSound.request`).
    ///
    /// What the first one wrote as asked (`known`) stands when the second one wrote it too (`isWrittenToo`) and found no request
    /// there. With the name written by the second one, those words have to call after it as well: "Versailles abre às nove" is
    /// talk, whatever the first one wrote for the name.
    public static func chooseByTheSound(
        first known: String?, second text: String, score: Float, wordTimes: [UInt64]? = nil, voiceBegan: UInt64? = nil, names: WakePhraseDetector,
        actsAtOnce: (String) -> Bool
    ) -> BySound {
        if case .match(let phrase, let request) = names.evaluate(text, isFinal: true) {
            return request.map { .byName(phrase: phrase, request: $0) } ?? .kept
        }
        let isTheSame = known.map { isWrittenToo($0, in: text, actsAtOnce: actsAtOnce) } == true
        // Written there, and only talked about.
        if let rest = names.wordsAfterTheName(in: text) {
            guard isTheSame, let known, let end = text.range(of: rest, options: .backwards)?.lowerBound,
                  case .match(_, _?) = names.evaluate(text[..<end] + known, isFinal: true) else { return .nothing }
            return .kept
        }
        if names.onlyMentionsTheName(text) { return .nothing }
        if let request = NameInTheSound.request(in: text, score: score, wordTimes: wordTimes, voiceBegan: voiceBegan, actsAtOnce: actsAtOnce) {
            return .bySound(request)
        }
        return isTheSame || known == nil && NameInTheSound.mayBeTheNameAlone(text) ? .kept : .nothing
    }

    /// Whether `text` is `request` as another recognizer wrote it: the same words, or nearly the same sounds of one that is done
    /// at once or has a few words, which two recognizers do not miss in the same way. Of a long sentence they write nearly the same
    /// whatever it says, and "Versailles passa por uma grande reforma" asks nothing.
    private static func isWrittenToo(_ request: String, in text: String, actsAtOnce: (String) -> Bool) -> Bool {
        let asked = WakeText.tokens(in: request).map(\.normalized)
        if WakeText.tokens(in: text).map(\.normalized) == asked { return true }
        return (asked.count <= fewWords || actsAtOnce(request)) && NameInTheSound.sounds(text, like: request)
    }

    private static let fewWords = 3

    /// Whether somebody called and what they asked was written wrong by both: the start of the sentence is surely the name, and
    /// neither text says something else. Nothing is done with the words. The request is asked for again.
    public static func isACallMisheard(first: String, second: String, score: Float, names: WakePhraseDetector) -> Bool {
        mayBeACallMisheard(first, score: score, names: names) && mayBeACallMisheard(second, score: score, names: names)
    }

    /// The same by one of the two: no more words than those of a request that recognizers miss in different ways (`isWrittenToo`),
    /// and they tell nothing of the name, deny nothing and call nobody else.
    public static func mayBeACallMisheard(_ text: String, score: Float, names: WakePhraseDetector) -> Bool {
        guard score >= NameInTheSound.limitForTheNameAlone else { return false }
        let asked = names.wordsAfterTheName(in: text) ?? text
        return WakeText.tokens(in: asked).count <= fewWords && CalledByName.reading(of: asked, paused: false) != .about
            && !denies(asked) && !NameInTheSound.isForSomebodyElse(text)
    }

    /// What the recognizer that listens for the name wrote as asked.
    public static func firstRequest(in text: String, calledByName: Bool, names: WakePhraseDetector) -> String? {
        if case .match(_, let request) = names.evaluate(text, isFinal: true) { return request }
        return calledByName || names.onlyMentionsTheName(text) ? nil : words(text)
    }

    /// The same of the second one, which may write the name otherwise ("Versace, abre o Safari") or not at all.
    static func request(in text: String, calledByName: Bool, mayMissTheName: Bool, names: WakePhraseDetector) -> String? {
        if case .match(_, let request) = names.evaluate(text, isFinal: true) { return request }
        // The name as the subject of a sentence.
        if names.wordsAfterTheName(in: text) != nil || names.onlyMentionsTheName(text) { return nil }
        guard calledByName else { return words(text) }
        guard mayMissTheName else { return nil }
        // The name was said, so what is here must open as a request does right after it, or be an order by the detector's own rule.
        // What tells of the name never is, though the grammar could do its words: "Versalhes escreve mais um capítulo da sua história".
        func opens(_ words: String) -> Bool {
            switch CalledByName.reading(of: words, paused: false) {
            case .request: true
            case .about: false
            case .unclear: names.isAnOrder(words)
            }
        }
        let tokens = WakeText.tokens(in: text)
        guard let first = tokens.first else { return nil }
        if tokens.count > 1, names.soundsLikeAName(first.normalized) {
            let rest = String(text[tokens[1].range.lowerBound...])
            return opens(rest) ? words(rest) : nil
        }
        return opens(text) ? words(text) : nil
    }

    // MARK: The chosen recognizer first

    /// What the grammar makes of the words of a request the person called for.
    public struct Grammar: Sendable {
        private let fastPath: FastPathEngine
        private let locale: String
        private let line: String?

        /// `line`: what the request before left to go on with (`RecentRequest`).
        public init(_ fastPath: FastPathEngine, locale: String, line: String? = nil) {
            self.fastPath = fastPath
            self.locale = locale
            self.line = line
        }

        func decision(_ text: String) -> FastPathDecision {
            fastPath.evaluate(transcript: transcript(text), sessionOpen: true, snapshot: nil, lastActionLine: line)
        }

        /// A media place ("vai pro meio") is done at once too, where there is a player: only the session sees it.
        func doesAtOnce(_ text: String) -> Bool { decision(text).isDoneAtOnce || fastPath.playerRequest(transcript(text)) != nil }

        private func transcript(_ text: String) -> Transcript {
            let now = Date()
            return Transcript(id: UUID(), text: text, isFinal: true, locale: locale, startedAt: now, updatedAt: now,
                              providerID: "apple-speech", origin: .shortcut)
        }
    }

    /// The other way round, for the words of a request's own microphone: the recognizer the person chose is the first, and
    /// the second is one held to the person's language. Whether the first words stand without waiting for the others: they
    /// are done at once, or they answer a question, which no other recognizer does for them.
    public static func standsAlone(_ first: String, grammar: Grammar) -> Bool {
        grammar.doesAtOnce(first) || ConfirmationMatcher.isAnswer(first)
    }

    /// Whether the second words stand in the place of first ones that are not done at once. They must be done at once
    /// themselves, and:
    /// - they stop, confirm and refuse nothing;
    /// - they do not leave out a "não" the first one heard;
    /// - they are the first words misheard, and no other request (`FastPathDecision.mayStand`).
    public static func rescues(_ second: String, from first: String, grammar: Grammar, isAnotherLanguage: (String) -> Bool) -> Bool {
        let decision = grammar.decision(second)
        return grammar.doesAtOnce(second) && !decision.stop && !ConfirmationMatcher.isAnswer(second)
            && (!denies(first) || denies(second))
            && decision.mayStand(for: first, saying: second, isAnotherLanguage: isAnotherLanguage)
    }

    private static func denies(_ text: String) -> Bool { WakeText.tokens(in: text).contains { DeniedOrder.isDenial($0.normalized) } }

    private static func words(_ text: String) -> String? {
        WakeText.tokens(in: text).isEmpty ? nil : text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension WakePhraseDetector {
    /// Where the name is known to have been said: a word that starts like it and is about as long.
    func soundsLikeAName(_ word: String) -> Bool {
        phrases.contains { phrase in
            guard let name = phrase.words.last, name.count >= WakeSettings.minimumNameLetters else { return false }
            return wordMatches(word, name) || word.count >= 4 && word.prefix(2) == name.prefix(2)
                && !CalledByName.opensWithAnOrder(word)
        }
    }
}
