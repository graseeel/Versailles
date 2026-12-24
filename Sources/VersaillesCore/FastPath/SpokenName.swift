import Foundation

/// The assistant's own name as people say it, where that is far from how it is written. It is read by its sound, piece by
/// piece: "v", a vowel, "r", maybe a vowel, "s", and then one of two endings.
///
/// - "ver-SIGH", in French and in English, with no "l" and no "s" at the end. A recognizer that does not know the name
///   writes "Versai", "Varasai", "Vereci", "There's I" or "First eye". Many say it so in Portuguese: "Versay", "Rsay", "Vê sai".
/// - "ver-SA-lhes", in Portuguese, when the first or the last sound is heard as its neighbor: "Berçalhes", "Dersalles", "Versage".
///
/// "Versão", "versa", "verso", "várias", "verse" and "version" begin alike and end in neither. A first sound other than "v"
/// is taken only with the Portuguese ending: "Bercy", "Barsi" and "Warsi" are people and places. In two or three words, only
/// what recognizers wrote for real voices: "bars I go to" and "theirs I close" have the sound too. What people do say before
/// an order is not here, however close it sounds: "First I open the door", "For sales, call Ana", "Vê se sai".
public enum SpokenName {
    /// How it is written. What is here is about this name and no other: a phrase with another name has its own sounds.
    public static let written = "versailles"

    public enum Likeness: Hashable, Sendable {
        /// The whole sound, in letters that make no word: it is the name.
        case whole
        /// What could be something else: it is the name before a clear order.
        case loose
        /// Ends in "I", and a verb right after it may be what "I" does: "There's I close last".
        case subject
        /// Ends in a thing, and the order may be about it: "First eye, close it slowly".
        case thing
    }

    /// Whether one word, normalized, is the name as it is said.
    public static func likeness(of word: String) -> Likeness? {
        if let ending = ending(of: word, onset: "v") {
            if diphthongs.contains(ending) || isPortuguese(ending) { return .whole }
            return ["i", "y", "ie", "ey", "ei", "age", "ages", "agem", "ares"].contains(ending) || isClipped(ending) ? .loose : nil
        }
        if word.hasPrefix("be"), let ending = ending(of: word, onset: "b") {
            return isPortuguese(ending) ? .whole : isClipped(ending) ? .loose : nil
        }
        if let onset = ["d", "m"].first(where: { word.hasPrefix($0 + "e") }), let ending = ending(of: word, onset: onset) {
            return isPortuguese(ending) || isClipped(ending) ? .loose : nil
        }
        // Only a consonant was left of the first syllable, which makes no word: "Rsay", "Msay".
        guard let first = word.first, ["m", "r", "v"].contains(first), word.dropFirst().first == "s" else { return nil }
        let ending = String(word.dropFirst(2))
        return diphthongs.contains(ending) || isPortuguese(ending) ? .loose : nil
    }

    /// Whether one word, normalized, is the Portuguese name with only its "l" lost: "versais".
    static func isClippedName(_ word: String) -> Bool { ending(of: word, onset: "v").map(isClipped) == true }

    /// Whether two or three words in a row, normalized, are the name as recognizers split it: "there's I", "ver sai".
    public static func likeness(ofSplit words: [String]) -> Likeness? {
        guard words.count > 1, let last = words.last, let endings = split[words.dropLast().joined(separator: " ").filter { $0 != "'" }] else { return nil }
        return endings[last]
    }

    /// Whether `words`, all that was heard so far, may still become one of those.
    public static func maySplit(_ words: [String]) -> Bool {
        let heard = words.joined(separator: " ").filter { $0 != "'" }
        return split.keys.contains { $0 == heard || $0.hasPrefix(heard + " ") } || heard == "there"
    }

    /// The last word says "ai". "Vê sai" and "ver sai" with no pause are no sentence; "vê se sai" is, and "first I" too.
    private static let split: [String: [String: Likeness]] = [
        "theres": ["i": .subject], "there is": ["i": .subject],
        "vers": verse, "verse": verse, "first": ["eye": .thing, "sigh": .thing],
        "ver": ["sai": .loose, "sigh": .loose], "ve": ["sai": .loose], "v": ["sai": .loose],
    ]
    private static let verse: [String: Likeness] = [
        "i": .subject, "eye": .thing, "side": .thing, "sight": .thing, "sign": .thing, "si": .thing,
    ]

    /// "-alhes", "-alles", "-iles", "-ildes": an open vowel, an "l" of some kind, and the plural.
    private static func isPortuguese(_ ending: String) -> Bool {
        guard let vowel = ending.first, ["a", "i"].contains(vowel), ending.hasSuffix("es") else { return false }
        return ["l", "ll", "lh", "ld", "il", "ill"].contains(String(ending.dropFirst().dropLast(2)))
    }

    /// The same with the "l" lost.
    private static func isClipped(_ ending: String) -> Bool { ["ais", "ides", "ide", "eides"].contains(ending) }

    private static let diphthongs: Set<String> = ["ai", "aie", "ay", "aye", "igh", "ighe", "eye", "ail", "aille"]
    private static let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]

    /// What follows the onset, a vowel, "r", maybe a vowel, and "s" in `word`; nil when it does not begin so.
    private static func ending(of word: String, onset: String) -> String? {
        guard word.hasPrefix(onset) else { return nil }
        var rest = word.dropFirst(onset.count)
        func take(_ letters: Set<Character>, upTo most: Int) -> Int {
            let taken = rest.prefix(while: letters.contains).prefix(most).count
            rest = rest.dropFirst(taken)
            return taken
        }
        guard take(vowels, upTo: 2) > 0, take(["r"], upTo: 2) > 0 else { return nil }
        let isOpen = take(vowels, upTo: 2) > 0
        if take(["s", "z"], upTo: 2) == 0 {
            // "Vereci": a "c" is this sound before these; "Vercy" is a place. Before an "a" it was a "ç", as in "Berçalhes".
            guard rest.first == "c", let next = rest.dropFirst().first,
                  isOpen && ["e", "i", "y"].contains(next) || next == "a" && isPortuguese(String(rest.dropFirst())) else { return nil }
            rest = rest.dropFirst()
        }
        return String(rest)
    }
}
