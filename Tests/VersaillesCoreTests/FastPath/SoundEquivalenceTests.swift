import Foundation
import Testing
@testable import VersaillesCore

/// The sounds of a word and how far two are, worked out the fast way, against the plain way they are defined.
struct SoundEquivalenceTests {
    /// Each pair of letters looked for in turn, by Foundation, whether it is there or not.
    private static func plainKey(_ word: String) -> [Character] {
        var text = word
        for (written, sound) in [("lh", "L"), ("nh", "N"), ("ch", "X"), ("sh", "X"), ("ph", "f"), ("ck", "k"), ("qu", "k"), ("gu", "g"),
                                 ("ce", "se"), ("ci", "si"), ("oo", "u"), ("ee", "i"), ("ea", "i"), ("ow", "ou")] {
            text = text.replacingOccurrences(of: written, with: sound)
        }
        var key: [Character] = []
        for letter in text {
            let sound: Character? = switch letter {
            case "h": nil
            case "c", "q": "k"
            case "z": "s"
            case "x": "X"
            case "y": "i"
            case "w": "u"
            default: letter
            }
            if let sound, key.last != sound { key.append(sound) }
        }
        if key.count > 2, key.last == "e" { key[key.count - 1] = "i" }
        if key.count > 2, key.last == "o" { key[key.count - 1] = "u" }
        return key
    }

    private static let vowels: Set<Character> = ["a", "e", "i", "o", "u"]
    private static let families: [(sounds: Set<Character>, cost: Double)] = [
        (["l", "L", "r"], 0.3), (["m", "n", "N"], 0.3), (["p", "b"], 0.3), (["t", "d"], 0.3), (["k", "g"], 0.3), (["f", "v"], 0.3),
        (["s", "X", "j"], 0.3), (["e", "i"], 0.3), (["o", "u"], 0.3), (["l", "L", "r", "m", "n", "N"], 0.6), (["p", "b", "m", "f", "v"], 0.7),
        (["a", "e", "i", "o", "u"], 0.7),
    ]

    private static func plainDistance(_ heard: [Character], _ verb: [Character]) -> Double {
        guard !heard.isEmpty, !verb.isEmpty else { return 1 }
        func gap(_ sound: Character) -> Double { vowels.contains(sound) ? 0.6 : 1 }
        func substitution(_ one: Character, _ other: Character) -> Double {
            one == other ? 0 : families.first { $0.sounds.contains(one) && $0.sounds.contains(other) }?.cost ?? 1
        }
        var row = [0.0]
        for (index, sound) in verb.enumerated() { row.append(row[index] + (index == 0 ? 0.5 : gap(sound))) }
        for one in heard {
            var next = [row[0] + gap(one)]
            for (index, other) in verb.enumerated() {
                next.append(min(row[index] + substitution(one, other), row[index + 1] + gap(one), next[index] + gap(other)))
            }
            row = next
        }
        return row[verb.count] / Double(max(heard.count, verb.count))
    }

    /// Words made of the letters the rules look at, some with a letter of another alphabet or an accent on its own. The same ones each time.
    private static func words(_ count: Int) -> [String] {
        var state: UInt64 = 88_172_645_463_325_252
        func next(_ limit: Int) -> Int {
            state ^= state << 13
            state ^= state >> 7
            state ^= state << 17
            return Int(state % UInt64(limit))
        }
        let letters = Array("lnchspkqugeioawzxyrbtdfvjm "), others = Array("çéãñß日её😀е̣") + ["e\u{301}", "c\u{327}", "\r\n"]
        return (0..<count).map { number in
            var word = (0..<next(9)).map { _ in letters[next(letters.count)] }
            if number % 5 == 0 { word.insert(others[next(others.count)], at: next(word.count + 1)) }
            return String(word)
        }
    }

    @Test func everyWordHasTheSoundsItHad() {
        let said = ["olhe", "role", "pulo", "queijo", "guitarra", "cheesecake", "showdown", "cooee", "cce", "ccqu", "ooo", "eea", "phow", "", "e", "o", "lhlh", "nhch"]
        for word in said + Self.words(20_000) {
            #expect(Sound.key(word) == Self.plainKey(word), "\(word.unicodeScalars.map { String($0.value, radix: 16) })")
        }
    }

    @Test func everyTwoWordsAreAsFarAsTheyWere() {
        let keys = Self.words(4_000).map(Self.plainKey)
        for (one, other) in zip(keys, keys.dropFirst()) {
            #expect(Sound.distance(one, other) == Self.plainDistance(one, other), "\(one) \(other)")
        }
    }

    /// Each sound beside each other one, those the rules make in capitals too: one letter in the wrong family would show here.
    @Test func everyTwoSoundsAreAsFarAsTheyWere() {
        let sounds = Array("abcdefghijklmnopqrstuvwxyzLNX 0é日")
        for one in sounds {
            for other in sounds {
                #expect(Sound.distance([one, "t"], [other, "t"]) == Self.plainDistance([one, "t"], [other, "t"]), "\(one) \(other)")
            }
        }
    }
}
