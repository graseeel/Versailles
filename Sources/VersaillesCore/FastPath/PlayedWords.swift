import Foundation

/// A word and when it began, in seconds on any clock both sides share. A recognizer that gives one time for several words
/// gives each of them all of it.
public struct SpokenWord: Hashable, Sendable {
    public var text: String
    public var at: ClosedRange<Double>

    public init(_ text: String, at: ClosedRange<Double>) {
        self.text = text
        self.at = at
    }

    public init(_ text: String, at: Double) { self.init(text, at: at...at) }

    /// The words of `text`, by when each one began and when the last one ended (`Transcript.wordTimes`).
    public static func words(of text: String, times: [Double]) -> [SpokenWord] {
        guard let first = times.min(), let last = times.max() else { return [] }
        let words = text.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0.contains { $0.isLetter || $0.isNumber } }
        guard times.count == words.count + 1 else { return words.map { SpokenWord($0, at: first...last) } }
        return zip(words, times).map { SpokenWord($0, at: $1) }
    }
}

/// Whether words the microphone heard are the ones this Mac was playing at that moment.
///
/// It compares what was said, not how loud: a piano has no words, so whatever is heard over it is somebody's. The other
/// way around, one word in common is enough not to know: a person who says "abre" over a video that goes on with "a
/// porta" asked for nothing.
public enum PlayedWords {
    public enum Origin: String, Hashable, Sendable {
        /// None of them was played: somebody near this Mac said them.
        case room
        /// Some of them were.
        case partly
        /// Most of them were: the rest was misheard.
        case loudspeaker
    }

    public struct Comparison: Hashable, Sendable {
        public var origin: Origin
        /// Words of the request that were looked for.
        public var compared: Int
        /// One word was heard, and it is proof by itself: long, and like nothing that was played. A short one ("ok", "yeah",
        /// "não") is what a recognizer makes up, or writes in another way.
        public var isOneClearWord = false
    }

    /// Seconds a played word may have started before and after the heard one. The echo is up to 0.3 s late, and each reading
    /// misses by some tenths.
    public static let before = 0.7
    /// The same for sound that may come out much later than it was played: AirPlay takes about 2 s.
    public static let beforeWhenLate = 3.0
    public static let after = 0.5
    /// How far apart two words may sound and still be the same one, misheard (`Sound.distance`).
    static let alike = 0.25
    /// One word alone is clear from this many letters on, and farther than this from every word played, at any moment.
    static let lettersOfAClearWord = 5
    static let farFromAll = 0.35

    /// Nil when nothing was heard to compare.
    public static func compare(_ heard: [SpokenWord], played: [SpokenWord], before: Double = before) -> Comparison? {
        let heard = split(heard), played = split(played)
        var content = heard.indices.filter { !small.contains(heard[$0].text) }
        if content.isEmpty { content = Array(heard.indices) }
        guard !content.isEmpty else { return nil }
        let found = content.count { index in
            let word = heard[index]
            // "You Tube" on one side is "YouTube" on the other.
            let joined = index + 1 < heard.count ? word.text + heard[index + 1].text : nil
            return played.indices.contains { other in
                guard (word.at.lowerBound - before...word.at.upperBound + after).overlaps(played[other].at) else { return false }
                let candidate = played[other].text
                if isAlike(word.text, candidate) || joined == candidate { return true }
                return other + 1 < played.count && isAlike(word.text, candidate + played[other + 1].text)
            }
        }
        return Comparison(origin: found == 0 ? .room : found * 2 > content.count ? .loudspeaker : .partly, compared: content.count,
                          isOneClearWord: heard.count == 1 && isClear(heard[0].text, over: played.map(\.text)))
    }

    private static func isClear(_ word: String, over played: [String]) -> Bool {
        guard word.count >= lettersOfAClearWord, !word.contains(where: \.isNumber) else { return false }
        let sound = Sound.key(word)
        return (played + zip(played, played.dropFirst()).map { $0 + $1 }).allSatisfy { Sound.distance(sound, Sound.key($0)) > farFromAll }
    }

    static func isAlike(_ one: String, _ other: String) -> Bool {
        if one == other { return true }
        // "10" and "15" are two numbers, not one misheard.
        guard !one.contains(where: \.isNumber), !other.contains(where: \.isNumber) else { return false }
        guard min(one.count, other.count) >= 3 else { return false }
        return Sound.distance(Sound.key(one), Sound.key(other)) <= alike
    }

    /// Normalized, number words as numbers: "vinte e cinco" is one word, as "25" is.
    private static func split(_ words: [SpokenWord]) -> [SpokenWord] {
        let words = words.flatMap { word in
            TextNormalizer.words(TextNormalizer.normalize(word.text)).map { SpokenWord($0, at: word.at) }
        }
        var joined: [SpokenWord] = [], index = 0
        while index < words.count {
            var word = words[index]
            index += 1
            if let tens = Int(word.text), (20...90).contains(tens), tens.isMultiple(of: 10) {
                let unit = index < words.count && ["e", "and"].contains(words[index].text) ? index + 1 : index
                if unit < words.count, let ones = Int(words[unit].text), (1...9).contains(ones) {
                    let ends = [word.at, words[unit].at]
                    word = SpokenWord(String(tens + ones), at: ends.map(\.lowerBound).min()!...ends.map(\.upperBound).max()!)
                    index = unit + 1
                }
            }
            joined.append(word)
        }
        return joined
    }

    /// Words any sentence has: having them in common says nothing.
    private static let small: Set<String> = [
        "o", "a", "os", "as", "um", "uma", "uns", "umas", "de", "do", "da", "dos", "das", "em", "no", "na", "nos", "nas", "num", "numa",
        "ao", "aos", "pra", "pro", "pras", "pros", "para", "por", "pelo", "pela", "com", "e", "ou", "que", "se", "eu", "me",
        "the", "an", "of", "in", "on", "at", "to", "for", "and", "or", "that", "it", "is", "with", "by", "i",
    ]
}
