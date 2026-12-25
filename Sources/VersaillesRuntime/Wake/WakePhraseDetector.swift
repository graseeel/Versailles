import Foundation
import VersaillesCore

/// One word of a transcript: its place in the original text and its comparison form.
struct WakeToken: Hashable, Sendable {
    /// Lowercased, accents removed.
    var normalized: String
    var range: Range<String.Index>
}

/// Text helpers shared by the settings and the detector.
enum WakeText {
    /// The words of `text`: runs of letters and digits, keeping an apostrophe between letters.
    static func tokens(in text: String) -> [WakeToken] {
        var tokens: [WakeToken] = []
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex, !isWordCharacter(text[index]) {
                index = text.index(after: index)
            }
            guard index < text.endIndex else { break }
            let start = index
            while index < text.endIndex {
                let character = text[index]
                if isWordCharacter(character) {
                    index = text.index(after: index)
                } else if character == "'" || character == "\u{2019}",
                          text.index(after: index) < text.endIndex,
                          text[text.index(after: index)].isLetter {
                    index = text.index(after: index)
                } else {
                    break
                }
            }
            tokens.append(WakeToken(normalized: normalize(String(text[start..<index])), range: start..<index))
        }
        return tokens
    }

    private static func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    /// Lowercase without accents ("Versalhes" → "versalhes", "Olá" → "ola").
    static func normalize(_ word: String) -> String {
        let decomposed = word.lowercased().decomposedStringWithCanonicalMapping
        var scalars = String.UnicodeScalarView()
        for scalar in decomposed.unicodeScalars where scalar.properties.canonicalCombiningClass == .notReordered {
            scalars.append(scalar)
        }
        return String(scalars).replacingOccurrences(of: "\u{2019}", with: "'")
    }

    /// A rough sound skeleton: digraphs folded, soft and hard "c" told apart, silent "h"
    /// dropped, vowels after the first letter dropped and repeated consonants collapsed.
    /// "versailles", "versalhes" and "versales" all give "vrsls".
    static func soundKey(_ normalized: String) -> String {
        let letters = Array(normalized.filter(\.isLetter))
        guard !letters.isEmpty else { return "" }
        var folded: [Character] = []
        var index = 0
        while index < letters.count {
            let letter = letters[index]
            let next: Character? = index + 1 < letters.count ? letters[index + 1] : nil
            switch (letter, next) {
            case ("p", "h"): folded.append("f"); index += 2; continue
            case ("l", "h"): folded.append("l"); index += 2; continue
            case ("n", "h"): folded.append("n"); index += 2; continue
            case ("c", "h"), ("s", "h"): folded.append("x"); index += 2; continue
            case ("q", "u"): folded.append("k"); index += 2; continue
            case ("c", "k"): folded.append("k"); index += 2; continue
            case ("c", let following?) where "eiy".contains(following): folded.append("s")
            case ("c", _), ("q", _): folded.append("k")
            case ("z", _): folded.append("s")
            case ("w", _): folded.append("v")
            case ("y", _): folded.append("i")
            case ("h", _): break
            default: folded.append(letter)
            }
            index += 1
        }
        guard let first = folded.first else { return "" }
        var key = String(first)
        for letter in folded.dropFirst() where !"aeiou".contains(letter) {
            if key.last != letter { key.append(letter) }
        }
        return key
    }

    /// Which sound a word starts with, so names never match words that start differently.
    static func initialSoundClass(_ normalized: String) -> Character? {
        guard let first = soundKey(normalized).first else { return nil }
        switch first {
        case "b", "v": return "v"
        case "k", "g": return "k"
        case "s", "x", "j": return "s"
        case "a", "e", "i", "o", "u": return "a"
        default: return first
        }
    }

    /// Optimal string alignment distance (edits, with adjacent swaps counting once).
    static func editDistance(_ lhs: String, _ rhs: String) -> Int {
        let a = Array(lhs), b = Array(rhs)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previousPrevious = [Int](repeating: 0, count: b.count + 1)
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                var value = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] {
                    value = min(value, previousPrevious[j - 2] + 1)
                }
                current[j] = value
            }
            (previousPrevious, previous, current) = (previous, current, previousPrevious)
        }
        return previous[b.count]
    }
}

/// The small words of speech the check needs to know, by language: fillers that may come
/// before the name, and words that, right after the name, show it is being talked about
/// rather than called. Grammar, not wake phrases: the phrases always come from ``WakeSettings``.
public struct WakeLexicon: Hashable, Sendable {
    /// Words that may come before the name without making it a mention ("ok", "um", "então").
    public var leadIns: Set<String>
    /// How many filler words may come before the phrase.
    public var maximumLeadIns: Int
    /// Words that may come between the name and the name said again ("Versailles… oi Versailles"). Only greetings: "e" and
    /// "é" would make a call of "Versailles é Versailles".
    public var greetings: Set<String>

    public init(leadIns: Set<String>, maximumLeadIns: Int = 2, greetings: Set<String> = []) {
        self.leadIns = Set(leadIns.map(WakeText.normalize))
        self.maximumLeadIns = maximumLeadIns
        self.greetings = Set(greetings.map(WakeText.normalize))
    }

    /// Portuguese and English together: the recognizer follows the system language, but people
    /// mix the two.
    public static let standard = WakeLexicon(
        leadIns: [
            // pt
            "oi", "olá", "ei", "ô", "ok", "okay", "então", "bom", "tá", "ah", "eh", "hum", "hm",
            "é", "alô", "e", "aí",
            // en
            "hey", "hi", "hello", "ok", "okay", "um", "uh", "so", "well", "oh", "yo", "alright",
            "and", "please",
        ],
        greetings: ["oi", "olá", "ei", "alô", "ok", "okay", "hey", "hi", "hello"]
    )
}

/// What the wake check found in a transcript.
public enum WakeDetection: Hashable, Sendable {
    /// The text starts by calling the app. `request` is the rest of the speech, if any
    /// ("Versailles, abre o YouTube" → "abre o YouTube").
    case match(phrase: String, request: String?)
    /// Not decided yet: the text so far could still become a call (a filler, the first word of a
    /// phrase, a word cut short). Only for partial text.
    case pending
    /// The text does not call the app: it starts with something else or only mentions it.
    case noMatch
}

/// Finds a wake phrase at the start of what the recognizer heard.
///
/// Rules:
/// - **Direct call only.** The phrase must open the utterance, after at most
///   ``WakeLexicon/maximumLeadIns`` fillers. A name in the middle ("o time do Versailles")
///   never wakes, and neither does the name as the subject of a sentence ("Versailles é lindo", "Versailles
///   recebeu…", "Versailles, a antiga residência…"): what follows it must open a request (`CalledByName`).
/// - **Said again.** The name in a row, with or without a greeting between, is one call.
/// - **Recognizer mistakes.** Words of at least ``WakeSettings/minimumNameLetters`` letters
///   match by sound and spelling distance, bounded by ``WakeSensitivity``, and a name the
///   recognizer split in two ("Ver sailles") is tried joined. Short words ("oi", "hey") must
///   match exactly (accents ignored).
/// - **The name as it is said.** "Versailles" is also known by the sound it has in French and in English (`SpokenName`):
///   "Versai" is the name. A form that could be something else ("Vereci", "There's I") calls only before a clear order, and
///   one that ends in "I" only when the order comes after a pause.
public struct WakePhraseDetector: Sendable {
    struct CompiledPhrase: Sendable {
        var original: String
        var words: [String]
    }

    public let sensitivity: WakeSensitivity
    public let lexicon: WakeLexicon
    let phrases: [CompiledPhrase]
    /// Whether the words after the name are an order that was only written wrong ("abriu notas", with an app called so); nil
    /// when nobody can tell which apps there are. A comma opens them when there was a pause after the name.
    private let isOrder: (@Sendable (String) -> Bool)?

    public init(
        phrases: [String], sensitivity: WakeSensitivity = .balanced, lexicon: WakeLexicon = .standard,
        isOrder: (@Sendable (String) -> Bool)? = nil
    ) {
        self.isOrder = isOrder
        self.sensitivity = sensitivity
        self.lexicon = lexicon
        // Longest first, so "Oi Versailles" wins over "Versailles" on "Oi Versailles, …".
        self.phrases = phrases
            .map { CompiledPhrase(original: $0, words: WakeText.tokens(in: $0).map(\.normalized)) }
            .filter { !$0.words.isEmpty }
            .enumerated()
            .sorted { ($0.element.words.count, -$0.offset) > ($1.element.words.count, -$1.offset) }
            .map(\.element)
    }

    public init(settings: WakeSettings, lexicon: WakeLexicon = .standard, isOrder: (@Sendable (String) -> Bool)? = nil) {
        self.init(phrases: settings.phrases, sensitivity: settings.sensitivity, lexicon: lexicon, isOrder: isOrder)
    }

    /// Checks a transcript. With `isFinal` false the text may still grow, so an undecided
    /// start answers ``WakeDetection/pending``; with `isFinal` true it answers a match or not.
    /// `overSound`: this Mac plays sound and nobody measured whose voice it is.
    public func evaluate(_ text: String, isFinal: Bool, overSound: Bool = false) -> WakeDetection {
        guard !phrases.isEmpty else { return .noMatch }
        let tokens = WakeText.tokens(in: text)
        guard !tokens.isEmpty else { return isFinal ? .noMatch : .pending }

        var couldStillMatch = false
        var start = 0
        while true {
            for phrase in phrases {
                switch matchPhrase(phrase, in: tokens, text: text, at: start, isFinal: isFinal) {
                case .loose(let end, let likeness):
                    switch looseReading(after: end, as: likeness, in: tokens, text: text, isFinal: isFinal) {
                    case .request: return .match(phrase: phrase.original, request: request(after: end, in: tokens, text: text))
                    case .unclear: couldStillMatch = true
                    case .about: break
                    }
                case .matched(let first):
                    let end = endOfRepeatedName(after: first, in: tokens, text: text, isFinal: isFinal)
                    let request = request(after: end, in: tokens, text: text)
                    var reading = reading(of: request, tokens: tokens, phraseEnd: end, text: text)
                    // "Versailles dois mais dois": all of it is a question that this Mac answers.
                    if reading == .unclear, isFinal, let request, NameInTheSound.isAnsweredHere(request) { reading = .request }
                    // "Versailles, acabou o café, abre o site do mercado": the name written right, a comma, and an order further on.
                    if reading != .request, isFinal, !overSound, let request, tokens[start..<end].last?.normalized == phrase.words.last,
                       Self.isPaused(text[tokens[end - 1].range.upperBound..<tokens[end].range.lowerBound]), LongerSentence.asksAfterARemark(request) { reading = .request }
                    // "Versailles, agora em inglês": there may be a text to change, and with none the request ends in silence.
                    if reading != .request, isFinal, !overSound, let request,
                       CalledByName.saysOnlyHow(request, paused: Self.isPaused(text[tokens[end - 1].range.upperBound..<tokens[end].range.lowerBound])) { reading = .request }
                    if reading != .request, let request, let isOrder {
                        let isPaused = Self.isPaused(text[tokens[end - 1].range.upperBound..<tokens[end].range.lowerBound])
                        if isOrder(isPaused ? ", " + request : request) { reading = .request } else if !isFinal, tokens.count - end <= Self.wordsOfAnOrder { reading = .unclear }
                    }
                    switch reading {
                    case .request:
                        return .match(phrase: phrase.original, request: request)
                    case .about:
                        // The last word of a partial may still grow, and the one after it may turn it into a question.
                        if !isFinal, tokens.count - end < 2 { couldStillMatch = true }
                    case .unclear:
                        couldStillMatch = true
                    }
                case .incomplete:
                    couldStillMatch = true
                case .failed:
                    break
                }
            }
            // Try again after one more filler word.
            guard start < tokens.count, start < lexicon.maximumLeadIns,
                  lexicon.leadIns.contains(tokens[start].normalized) else { break }
            start += 1
            if start == tokens.count {
                couldStillMatch = true
                break
            }
        }
        return couldStillMatch && !isFinal ? .pending : .noMatch
    }

    /// Whether `words`, said right after the name with no pause, are an order though they do not open as one.
    func isAnOrder(_ words: String) -> Bool { isOrder?(words) == true }

    /// "Abriu o" may still be "abriu o Notas": how many words after the name are waited for before it counts as a mention.
    private static let wordsOfAnOrder = 3

    /// The words after a wake phrase that opens `text`, whatever they are; nil without one, or with nothing after it. For
    /// an answer to a question on the screen, which is no request ("Versailles, sim").
    public func wordsAfterTheName(in text: String) -> String? {
        let tokens = WakeText.tokens(in: text)
        for start in 0...lexicon.maximumLeadIns where start < tokens.count {
            if let words = words(afterPhraseAt: start, in: tokens, text: text) { return words }
            guard calls(tokens[start], in: text) else { break }
        }
        return nil
    }

    /// The same for the last wake phrase in `text`, when it opens what was said: a recognizer that goes on for a whole
    /// request keeps in one text everything said since it began. The name opens it at the start, after the end of a
    /// sentence, or after a silence (`pauses`: how many words had been said before each one). In the middle of a sentence
    /// ("eu falei que o Versailles pode") somebody only talks about it.
    func wordsAfterTheLastName(in text: String, pauses: Set<Int> = []) -> String? {
        let tokens = WakeText.tokens(in: text)
        for name in tokens.indices.reversed() {
            guard let words = words(afterPhraseAt: name, in: tokens, text: text) else { continue }
            var start = name
            while true {
                if start == 0 || pauses.contains(start) { return words }
                let before = text[tokens[start - 1].range.upperBound..<tokens[start].range.lowerBound]
                if before.contains(where: { ".!?…\n".contains($0) }) { return words }
                guard name - start < lexicon.maximumLeadIns, calls(tokens[start - 1], in: text) else { return nil }
                start -= 1
            }
        }
        return nil
    }

    /// A filler that may come before the name in an answer. "Ô Versailles" calls it; "o Versailles" is the article.
    private func calls(_ token: WakeToken, in text: String) -> Bool {
        lexicon.leadIns.contains(token.normalized) && text[token.range].lowercased() != "o"
    }

    private func words(afterPhraseAt start: Int, in tokens: [WakeToken], text: String) -> String? {
        for phrase in phrases {
            if case let .matched(first) = matchPhrase(phrase, in: tokens, text: text, at: start, isFinal: true) {
                let end = endOfRepeatedName(after: first, in: tokens, text: text, isFinal: true)
                return request(after: end, in: tokens, text: text)
            }
        }
        return nil
    }

    /// Strips a wake phrase from the start of `text`, if one is there, and returns the rest.
    /// Used in the open window, where the name is optional.
    public func removingLeadingPhrase(from text: String) -> String {
        if case .match(_, let request) = evaluate(text, isFinal: true) {
            return request ?? ""
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Matching

    private enum PhraseMatch {
        /// Matched; the index after the last token used.
        case matched(end: Int)
        /// Matched by a form that could be something else: it is a call only before a clear order.
        case loose(end: Int, as: SpokenName.Likeness)
        /// The text ran out (or ends in a cut word) before the phrase was complete.
        case incomplete
        case failed
    }

    private func matchPhrase(_ phrase: CompiledPhrase, in tokens: [WakeToken], text: String, at start: Int, isFinal: Bool) -> PhraseMatch {
        var position = start, loose: SpokenName.Likeness?
        for word in phrase.words {
            guard position < tokens.count else { return .incomplete }
            let candidate = tokens[position].normalized
            if wordMatches(candidate, word) {
                position += 1
                continue
            }
            // A name split in two by the recognizer ("ver sailles").
            if isNameWord(word), position + 1 < tokens.count,
               wordMatches(candidate + tokens[position + 1].normalized, word) {
                position += 2
                continue
            }
            // The name as it is said: "Versai", "Vereci", "there's I".
            if word == SpokenName.written, sensitivity != .strict {
                if let likeness = SpokenName.likeness(of: candidate) {
                    if likeness != .whole { loose = likeness }
                    position += 1
                    continue
                }
                if let (count, likeness) = splitName(in: tokens[position...], text: text) {
                    loose = likeness
                    position += count
                    continue
                }
                if !isFinal, SpokenName.maySplit(tokens[position...].map(\.normalized)) { return .incomplete }
            }
            // The last word heard may be cut short in a partial ("versa…").
            if !isFinal, position == tokens.count - 1, couldGrowInto(candidate, word) {
                return .incomplete
            }
            return .failed
        }
        return loose.map { .loose(end: position, as: $0) } ?? .matched(end: position)
    }

    /// The name in two or three words, said with no pause: "There's. I open the door" is somebody's sentence.
    private func splitName(in tokens: ArraySlice<WakeToken>, text: String) -> (count: Int, likeness: SpokenName.Likeness)? {
        for count in [2, 3] where tokens.count >= count {
            let words = tokens.prefix(count)
            guard let likeness = SpokenName.likeness(ofSplit: words.map(\.normalized)) else { continue }
            let isWhole = zip(words, words.dropFirst()).allSatisfy { !Self.isPaused(text[$0.range.upperBound..<$1.range.lowerBound]) }
            return isWhole ? (count, likeness) : nil
        }
        return nil
    }

    /// Whether what follows a loose form is a clear order. The words of a partial may still become one.
    private func looseReading(after end: Int, as likeness: SpokenName.Likeness, in tokens: [WakeToken], text: String, isFinal: Bool) -> CalledByName.Reading {
        guard let request = request(after: end, in: tokens, text: text) else { return isFinal ? .about : .unclear }
        let isPaused = Self.isPaused(text[tokens[end - 1].range.upperBound..<tokens[end].range.lowerBound])
        // One word of a partial may be the first of anything: "next" song, "next" year.
        if isFinal || tokens.count - end > 1 {
            if CalledByName.isClearOrder(request, after: likeness, paused: isPaused) { return .request }
            // The mark that makes it an order may come only with the final.
            if !isFinal, !isPaused, CalledByName.isClearOrder(request, after: likeness, paused: true) { return .unclear }
        }
        return !isFinal && tokens.count - end <= Self.wordsOfAnOrder ? .unclear : .about
    }

    /// Somebody who got no answer calls again: "Versailles, Versailles", "Versailles… oi Versailles". Returns where the last
    /// of the names said in a row ends; what follows it is the request.
    private func endOfRepeatedName(after first: Int, in tokens: [WakeToken], text: String, isFinal: Bool) -> Int {
        var end = first
        while end < tokens.count {
            let starts = lexicon.greetings.contains(tokens[end].normalized) ? [end, end + 1] : [end]
            var next = end
            for start in starts {
                for phrase in phrases {
                    if case .matched(let last) = matchPhrase(phrase, in: tokens, text: text, at: start, isFinal: isFinal) { next = max(next, last) }
                }
            }
            guard next > end else { break }
            end = next
        }
        return end
    }

    private func isNameWord(_ word: String) -> Bool {
        word.count >= WakeSettings.minimumNameLetters
    }

    private func couldGrowInto(_ candidate: String, _ word: String) -> Bool {
        guard !candidate.isEmpty, candidate.count < word.count else { return false }
        if word.hasPrefix(candidate) { return true }
        let candidateKey = WakeText.soundKey(candidate)
        return candidateKey.count >= 2 && WakeText.soundKey(word).hasPrefix(candidateKey)
    }

    /// Whether a heard word is the phrase word, within the sensitivity.
    func wordMatches(_ candidate: String, _ word: String) -> Bool {
        if candidate == word { return true }
        // A possessive ("Versailles's") is a mention, never a call.
        if candidate.contains("'"), !word.contains("'") { return false }
        guard isNameWord(word), sensitivity != .strict, candidate.count >= 3 else { return false }

        let lengthDifference = abs(candidate.count - word.count)
        guard lengthDifference <= max(2, word.count / 3) else { return false }
        guard WakeText.initialSoundClass(candidate) == WakeText.initialSoundClass(word) else { return false }

        let distance = WakeText.editDistance(candidate, word)
        let candidateKey = WakeText.soundKey(candidate)
        let wordKey = WakeText.soundKey(word)
        let keyDistance = WakeText.editDistance(candidateKey, wordKey)

        switch sensitivity {
        case .strict:
            return false
        case .balanced:
            if keyDistance == 0 { return distance <= max(1, word.count / 3) }
            if keyDistance == 1, word.count >= 5, wordKey.count >= 3 { return distance <= 2 }
            return false
        case .lenient:
            if keyDistance == 0 { return distance <= max(2, word.count / 3 + 1) }
            if keyDistance == 1, word.count >= 5 { return distance <= max(2, word.count / 3) }
            return false
        }
    }

    // MARK: Mention and request

    /// Whether what follows the name is said to the app or about the name. The name alone calls.
    private func reading(of request: String?, tokens: [WakeToken], phraseEnd: Int, text: String) -> CalledByName.Reading {
        guard let request, phraseEnd < tokens.count else { return .request }
        let previous = tokens[phraseEnd - 1].range.upperBound
        let next = tokens[phraseEnd]
        let gap = text[previous..<next.range.lowerBound]
        return CalledByName.reading(of: request, paused: Self.isPaused(gap))
    }

    private static func isPaused(_ gap: Substring) -> Bool { gap.contains { ",:;.!?—–-".contains($0) } }

    /// Whether `text` opens with the name and only talks about it ("Versailles é lindo"). For the open window, where a
    /// request needs no name but a sentence about it is still none.
    public func onlyMentionsTheName(_ text: String) -> Bool {
        let tokens = WakeText.tokens(in: text)
        guard evaluate(text, isFinal: true) == .noMatch else { return false }
        return phrases.contains { phrase in
            if case .matched = matchPhrase(phrase, in: tokens, text: text, at: 0, isFinal: true) { return true }
            return false
        }
    }

    private func request(after end: Int, in tokens: [WakeToken], text: String) -> String? {
        guard end < tokens.count else { return nil }
        let rest = text[tokens[end].range.lowerBound...]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return rest.isEmpty ? nil : rest
    }
}
