import Foundation

/// How a word sounds, roughly, to someone who reads Portuguese or English: letters that are often the same sound become
/// one. Only to find what is worth asking the model about; it never decides alone.
struct SoundKey: Equatable, Sendable {
    /// Bytes, not characters: every unsure stretch is compared with the whole list.
    let sounds: [UInt8]
    /// Vowels, which change most from one speaker to another, weigh half.
    let weight: Double

    private static let groups: [(from: [UInt8], to: [UInt8])] = [
        ("sch", "x"), ("sh", "x"), ("ch", "x"), ("ph", "f"), ("th", "t"), ("ck", "k"), ("qu", "k"), ("lh", "li"), ("nh", "ni"),
        ("ce", "se"), ("ci", "si"), ("cy", "si"), ("ge", "je"), ("gi", "ji"), ("ee", "i"), ("oo", "u"), ("ou", "u"),
        ("c", "k"), ("q", "k"), ("z", "s"), ("y", "i"), ("w", "u"), ("h", ""),
    ].map { (Array($0.0.utf8), Array($0.1.utf8)) }

    init(_ text: String) { self.init(words: Self.words(text)) }

    init(words: [String]) {
        let letters = words.flatMap(\.utf8)
        var sounds: [UInt8] = [], at = 0
        while at < letters.count {
            let group = Self.groups.first { letters[at...].starts(with: $0.from) }
            for sound in group?.to ?? [letters[at]] where sounds.last != sound { sounds.append(sound) }
            at += group?.from.count ?? 1
        }
        // "tube", "clube": a last E is written more often than said.
        if sounds.count > 3, sounds.last == UInt8(ascii: "e") { sounds.removeLast() }
        self.sounds = sounds
        weight = sounds.reduce(0) { $0 + Self.weight($1) }
    }

    /// Lowercase words without accents or punctuation.
    static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// 1 for the same sounds, 0 for nothing in common.
    func similarity(to other: SoundKey) -> Double {
        guard !sounds.isEmpty, !other.sounds.isEmpty else { return 0 }
        var row = [0.0]
        row.reserveCapacity(other.sounds.count + 1)
        for sound in other.sounds { row.append(row[row.count - 1] + Self.weight(sound)) }
        for mine in sounds {
            let weight = Self.weight(mine)
            var diagonal = row[0]
            row[0] += weight
            for (j, theirs) in other.sounds.enumerated() {
                let cost = min(row[j + 1] + weight, row[j] + Self.weight(theirs), diagonal + Self.swap(mine, theirs))
                diagonal = row[j + 1]
                row[j + 1] = cost
            }
        }
        return max(0, 1 - row[other.sounds.count] / max(weight, other.weight))
    }

    private static func isVowel(_ sound: UInt8) -> Bool {
        switch sound {
        case UInt8(ascii: "a"), UInt8(ascii: "e"), UInt8(ascii: "i"), UInt8(ascii: "o"), UInt8(ascii: "u"): true
        default: false
        }
    }

    private static func weight(_ sound: UInt8) -> Double { isVowel(sound) ? 0.5 : 1 }

    private static func swap(_ a: UInt8, _ b: UInt8) -> Double {
        if a == b { return 0 }
        if isVowel(a) && isVowel(b) { return 0.5 }
        func pair(_ x: Unicode.Scalar, _ y: Unicode.Scalar) -> Bool {
            (a == UInt8(ascii: x) && b == UInt8(ascii: y)) || (a == UInt8(ascii: y) && b == UInt8(ascii: x))
        }
        // One letter, two sounds: the G of "GitHub" and the G of "gente".
        if pair("g", "j") { return 0.25 }
        let isNear = pair("b", "p") || pair("d", "t") || pair("g", "k") || pair("f", "v") || pair("s", "x") || pair("j", "x")
            || pair("m", "n") || pair("l", "u") || pair("l", "r") || pair("d", "j")
        return isNear ? 0.5 : 1
    }
}

#if canImport(CoreML)
/// `PersonalWords` as the model needs them: how each one sounds and the pieces that write it.
struct ParakeetWordList: Sendable {
    struct Entry: Sendable {
        let words: [String]
        let key: SoundKey
        /// As the person wrote it, which is what goes to the text, and in small letters, which is how the model writes
        /// a name it does not know.
        let spellings: [[Int]]
        /// How much a stretch has to sound like it to be worth asking. A short word has less to compare: "som" is
        /// already close to "Zoom".
        let leastSimilarity: Double
    }

    let entries: [Entry]

    init(_ list: PersonalWords, tokenizer: ParakeetTokenizer) {
        guard !list.isEmpty else { entries = []; return }
        let ids = tokenizer.idsByPiece()
        entries = list.words.compactMap { word in
            guard let written = ParakeetTokenizer.spell(word, ids: ids) else { return nil }
            let small = ParakeetTokenizer.spell(word.lowercased(), ids: ids)
            let key = SoundKey(word)
            return Entry(words: SoundKey.words(word), key: key,
                         spellings: [written] + (small.map { $0 == written ? [] : [$0] } ?? []),
                         leastSimilarity: 0.6 + 0.2 * max(0, 4 - key.weight))
        }
    }

    /// Whether one of the words is already there, whole.
    func isIn(_ heard: [String]) -> Bool {
        entries.contains { entry in
            !entry.words.isEmpty && heard.count >= entry.words.count
                && (0...(heard.count - entry.words.count)).contains { heard[$0..<($0 + entry.words.count)].elementsEqual(entry.words) }
        }
    }
}

/// Puts the person's words where the model heard something else.
///
/// The model takes no list of words, so it is asked afterwards. Where it was unsure of what it wrote and that sounds like
/// a word of the list, the word is scored over the same stretch of audio, already encoded: how likely would the model
/// have been to write it there? It goes in only when that is close to what was written.
/// The limits come from `bench/WordsBench`: no word that was not said, at the price of leaving some mistakes alone.
enum ParakeetWordFixer {
    /// A decision of the reading: at `frame`, with `written` pieces before it, and its log-probability.
    struct Step: Equatable, Sendable {
        let frame: Int
        let written: Int
        let log: Float
    }

    /// The model is sure of a word it knows ("Discorda": -0.01), and then nobody asks it again.
    static let doubt: Float = -0.25
    /// How much less likely the word may be than what was written, when they sound 70% the same…
    static let greatestLoss: Float = 5
    /// …and what each further 100% allows.
    static let lossPerSimilarity: Float = 20
    /// Two words of the list this close for one stretch: nobody knows which, so neither.
    static let tie: Float = 2
    static let longestStretch = 3
    /// After this many calls to the model, at about 0.4 ms each on an M1, no other word is asked about: a sentence full
    /// of doubts must not cost without end. A lower limit leaves long names without the answer about their rivals.
    static let mostCalls = 32
    /// Past the last piece, how many frames a longer word may still need.
    static let framesAfterTheEnd = 10

    /// - Parameters:
    ///   - endsHere: false when the audio goes on in another window, where the last word may too.
    ///   - score: log-probability of writing these pieces, after the first `written` of the reading, in those frames;
    ///     it may give up below the floor and answer -infinity.
    ///   - calls: how many times the model was called for it so far.
    static func fix(
        _ tokens: [ParakeetTimedToken], steps: [Step], frameCount: Int, endsHere: Bool, list: ParakeetWordList,
        piece: (Int) -> String?,
        score: (_ ids: [Int], _ written: Int, _ frames: Range<Int>, _ floor: Float) throws -> Float,
        calls: () -> Int = { 0 }
    ) rethrows -> [ParakeetTimedToken] {
        guard !list.entries.isEmpty, !tokens.isEmpty else { return tokens }
        var words: [Range<Int>] = []
        for index in tokens.indices {
            let text = piece(tokens[index].id) ?? ""
            if words.isEmpty || text.hasPrefix(" ") || text.hasPrefix("\u{2581}") { words.append(index..<index + 1) } else {
                words[words.count - 1] = words[words.count - 1].lowerBound..<index + 1
            }
        }
        if !endsHere { words.removeLast() }

        struct Question { let span: Range<Int>; let mark: [Int]; let frames: Range<Int>; let was: Float; let entry: Int; let bonus: Float }
        var questions: [Question] = []
        for first in words.indices {
            for last in first..<min(words.count, first + longestStretch) {
                var span = words[first].lowerBound..<words[last].upperBound
                // A comma or a full stop after the word stays, and counts the same for both.
                while span.count > 1, SoundKey.words(piece(tokens[span.upperBound - 1].id) ?? "").isEmpty {
                    span = span.lowerBound..<span.upperBound - 1
                }
                let mark = span.upperBound..<words[last].upperBound
                let begin = steps.first { $0.written == span.lowerBound }?.frame ?? 0
                let end = mark.upperBound < tokens.count ? tokens[mark.upperBound].frame
                    : min(frameCount, tokens[mark.upperBound - 1].frame + framesAfterTheEnd)
                guard begin < end, sum(steps, span, before: mark.isEmpty ? end : tokens[mark.lowerBound].frame) < doubt else { continue }
                let was = sum(steps, span.lowerBound..<mark.upperBound, before: end)
                let heard = tokens[span].compactMap { piece($0.id) }.joined().replacingOccurrences(of: "\u{2581}", with: " ")
                let heardWords = SoundKey.words(heard), key = SoundKey(words: heardWords)
                guard key.sounds.count > 1, !list.isIn(heardWords) else { continue }
                for (index, entry) in list.entries.enumerated() {
                    let similarity = entry.key.similarity(to: key)
                    guard similarity >= entry.leastSimilarity else { continue }
                    questions.append(Question(span: span, mark: tokens[mark].map(\.id), frames: begin..<end, was: was, entry: index,
                                              bonus: lossPerSimilarity * Float(similarity - 0.7)))
                }
            }
        }

        // The most alike first: once one fits, most of the others over the same audio cannot win or tie, and are not asked.
        struct Candidate { let span: Range<Int>; let entry: Int; let value: Float }
        var candidates: [Candidate] = [], unheard: [Question] = []
        for question in questions.sorted(by: { $0.bonus > $1.bonus }) {
            var least = -greatestLoss - tie
            for other in candidates where other.span.overlaps(question.span) { least = max(least, other.value - tie) }
            var best = question.was - question.bonus + least
            // No text is likelier than certain.
            guard best < 0 else { continue }
            guard calls() < mostCalls else {
                unheard.append(question)
                continue
            }
            var fits = false
            for ids in list.entries[question.entry].spellings {
                let value = try score(ids + question.mark, question.span.lowerBound, question.frames, best)
                if value > best { (best, fits) = (value, true) }
            }
            if fits { candidates.append(Candidate(span: question.span, entry: question.entry, value: best - question.was + question.bonus)) }
        }

        var chosen: [Candidate] = [], taken: [Range<Int>] = []
        for candidate in candidates.sorted(by: { $0.value > $1.value }) where candidate.value > -greatestLoss {
            guard !taken.contains(where: candidate.span.overlaps) else { continue }
            taken.append(candidate.span)
            let isTied = candidates.contains {
                $0.entry != candidate.entry && $0.span.overlaps(candidate.span) && $0.value > candidate.value - tie
            } || unheard.contains {
                $0.entry != candidate.entry && $0.span.overlaps(candidate.span) && $0.bonus - $0.was > candidate.value - tie
            }
            if !isTied { chosen.append(candidate) }
        }
        var result = tokens
        for candidate in chosen.sorted(by: { $0.span.lowerBound > $1.span.lowerBound }) {
            let old = tokens[candidate.span], ids = list.entries[candidate.entry].spellings[0]
            let first = old.first?.frame ?? 0, last = old.last?.frame ?? first
            let probability = old.reduce(0) { $0 + $1.probability } / Float(old.count)
            result.replaceSubrange(candidate.span, with: ids.enumerated().map {
                ParakeetTimedToken(id: $1, frame: first + (last - first) * $0 / ids.count, probability: probability)
            })
        }
        return result
    }
}

private extension ParakeetWordFixer {
    /// What the reading of these pieces added up to, with the wait after them.
    static func sum(_ steps: [Step], _ span: Range<Int>, before end: Int) -> Float {
        steps.reduce(0) { span.contains($1.written) || ($1.written == span.upperBound && $1.frame < end) ? $0 + $1.log : $0 }
    }
}

/// One text the model might have written after a point of the reading, and what it says at each frame after it.
/// Words that begin alike share their first branches.
final class ParakeetBranch<State> {
    /// The scores the model gives at one frame.
    struct Answer {
        let durationBin: Int
        let blank: Float
        let log: (Int) -> Float
    }

    let state: State
    private var answers: [Int: Answer] = [:]
    private var next: [Int: ParakeetBranch] = [:]

    init(_ state: State) { self.state = state }

    /// The best log-probability of writing exactly `ids` in these frames, walking them the way the model does, with its
    /// own durations: at each step it writes the next piece or waits. Walks at or below `floor` are dropped.
    func score(
        _ ids: [Int], frames: Range<Int>, floor: Float, durations: [Int],
        ask: (_ frame: Int, _ state: State) throws -> Answer, extend: (_ state: State, _ id: Int) throws -> State
    ) throws -> Float {
        var branches = [self]
        var best = Array(repeating: Array(repeating: -Float.infinity, count: ids.count + 1),
                         count: frames.count + (durations.max() ?? 0) + 1)
        best[0][0] = 0
        for t in 0..<frames.count {
            try Task.checkCancellation()
            for written in 0...ids.count where best[t][written] > floor {
                if written == branches.count {
                    let last = branches[written - 1], id = ids[written - 1]
                    let branch = try last.next[id] ?? ParakeetBranch(extend(last.state, id))
                    last.next[id] = branch
                    branches.append(branch)
                }
                let branch = branches[written], frame = frames.lowerBound + t
                let answer = try branch.answers[frame] ?? ask(frame, branch.state)
                branch.answers[frame] = answer
                let duration = durations.indices.contains(answer.durationBin) ? durations[answer.durationBin] : 1
                let waited = t + max(1, duration)
                best[waited][written] = max(best[waited][written], best[t][written] + answer.blank)
                if written < ids.count {
                    best[t + duration][written + 1] = max(best[t + duration][written + 1], best[t][written] + answer.log(ids[written]))
                }
            }
        }
        let end = best[frames.count...].map { $0[ids.count] }.max() ?? -.infinity
        return end > floor ? end : -.infinity
    }
}
#endif
