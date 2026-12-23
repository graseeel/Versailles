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
        // to make it a call: what is left has to be a clear order, as after a form of the name that could be something else.
        if known.request == nil, names.evaluate(first, isFinal: true) == .noMatch, !CalledByName.isClearOrder(request) { return known }
        return Choice(request: request, source: .second)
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
        // The name was said, so what is here must open as a request does right after it.
        func opens(_ words: String) -> Bool { CalledByName.reading(of: words, paused: false) == .request }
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

    private static func denies(_ text: String) -> Bool {
        WakeText.tokens(in: text).contains {
            ["nao", "nunca", "nem", "sem", "not", "never", "without", "dont"].contains($0.normalized) || $0.normalized.hasSuffix("n't")
        }
    }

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
