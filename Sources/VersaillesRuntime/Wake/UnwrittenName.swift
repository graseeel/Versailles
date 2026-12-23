import Foundation
import VersaillesCore

/// A call whose name the recognizer that listens for it wrote as something else: "Nessa abre o Safari" was "Versailles, abre
/// o Safari". The words alone do not tell it from talk, so another recognizer reads the same sound, and only the name written
/// there makes it a call.
///
/// Few sentences are worth that: without its first words, what is left has to be done at once, and the whole must not be an
/// order already ("cria uma nova aba"), unless those first words sound like the name.
public enum UnwrittenName {
    /// The name was heard as one to three words.
    private static let opening = 1...3
    /// What is done at once is short; a longer sentence is talk.
    static let mostWords = 12

    /// Whoever does it, in talk: "ele abre", "me lembra". The name is not heard as these.
    private static let people: Set<String> = ["ele", "ela", "eles", "elas", "eu", "me", "he", "she"]

    /// Whether `text`, as far as it was said, may still be worth it: the listening goes on to the end of the sentence. Its last
    /// word may be cut ("Nais fec"), so it never decides against by itself; and after a verb that asks for something, the rest
    /// is waited for.
    public static func mayBeIn(partial text: String, names: WakePhraseDetector) -> Bool {
        let tokens = WakeText.tokens(in: text), words = tokens.map(\.normalized)
        guard words.count > 1, words.count <= mostWords, !people.contains(words[0]) else { return false }
        let soundsLikeIt = opening.contains { $0 <= tokens.count && isNear(tokens[..<$0], names) }
        if soundsLikeIt, words.count <= opening.upperBound { return true }
        // An order already: it will not be worth it. "Ver" is one, and the start of the name too.
        guard soundsLikeIt || names.phrases.contains(where: { $0.words.last?.hasPrefix(words[0]) == true })
            || !CalledByName.opensWithAnOrder(text) else { return false }
        // "The sail", of "The sails, full screen": the name itself may be what is cut.
        if words.count == 2 { return true }
        return opening.contains { count in
            guard count < words.count else { return false }
            let word = words[count], rest = String(text[tokens[count].range.lowerBound...])
            return words.count == count + 1 && CalledByName.mayBecomeAnOrder(word) || CalledByName.isVerbOfAnOrder(word)
                // With no verb it is short, and clear by its third word: "uma nova aba".
                || words.count <= count + 3 && CalledByName.opensWithoutVerb(word)
                || CalledByName.isClearOrder(rest) || CalledByName.isClearOrder(rest + "?")
        }
    }

    /// Whether the voice that began at `start` only got louder after its first syllable, with no pause: nobody else.
    static func isTheSameVoice(_ rise: WakeRise, since start: ContinuousClock.Instant) -> Bool {
        rise.kind != .afterPause && rise.since - start < .seconds(1)
    }

    /// A sentence heard in two parts, the second one from a moment before the first ended: what both have is said once.
    static func joined(_ before: String?, _ text: String) -> String {
        guard let before else { return text }
        let first = WakeText.tokens(in: before), second = WakeText.tokens(in: text)
        guard !second.isEmpty else { return before }
        let twice = (0...min(first.count, second.count)).last { count in
            zip(first.suffix(count), second.prefix(count)).allSatisfy { $0.normalized == $1.normalized }
        } ?? 0
        guard twice < first.count else { return text }
        return before[..<first[first.count - twice - 1].range.upperBound] + " " + text
    }

    /// Whether the whole sentence is worth reading again. `actsAtOnce`: whether the grammar does these words now.
    public static func isWorthReading(_ text: String, names: WakePhraseDetector, actsAtOnce: (String) -> Bool) -> Bool {
        let tokens = WakeText.tokens(in: text)
        guard tokens.count > 1, tokens.count <= mostWords else { return false }
        let openings = opening.filter { $0 < tokens.count && actsAtOnce(String(text[tokens[$0].range.lowerBound...])) }
        guard !openings.isEmpty else { return false }
        return openings.contains { isNear(tokens[..<$0], names) } || !(CalledByName.opensWithAnOrder(text) || actsAtOnce(text))
    }

    /// The call in what the second recognizer wrote: the name, and a request after it.
    public static func call(in text: String, names: WakePhraseDetector) -> (phrase: String, request: String)? {
        guard case .match(let phrase, let request?) = names.evaluate(text, isFinal: true) else { return nil }
        return (phrase, request)
    }

    private static func isNear(_ tokens: ArraySlice<WakeToken>, _ names: WakePhraseDetector) -> Bool {
        names.phrases.contains { phrase in
            phrase.words.last.map { $0.count >= WakeSettings.minimumNameLetters && SoundOfAName.isNear(tokens.map(\.normalized), to: $0) } == true
        }
    }
}

/// Whether another sentence may be read for a name, so that a television in the room does not keep the model in memory:
/// after three in a row with no name, the next one waits a minute, and twice as long after each one more.
public struct UnwrittenNameBrake: Sendable {
    static let free = 3
    static let rest: Duration = .seconds(60)
    /// Nothing worth reading for this long: whatever went on is over.
    static let forgets: Duration = .seconds(600)

    private var misses = 0
    private var last: ContinuousClock.Instant?

    public init() {}

    public func mayRead(at now: ContinuousClock.Instant) -> Bool {
        guard let last, misses >= Self.free else { return true }
        return now - last >= min(Self.forgets, Self.rest * (1 << min(misses - Self.free, 10)))
    }

    public mutating func read(foundName: Bool, at now: ContinuousClock.Instant) {
        if foundName || last.map({ now - $0 >= Self.forgets }) == true { misses = 0 }
        if !foundName { misses += 1 }
        last = now
    }
}
