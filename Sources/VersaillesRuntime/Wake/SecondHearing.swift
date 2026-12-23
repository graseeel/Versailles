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
