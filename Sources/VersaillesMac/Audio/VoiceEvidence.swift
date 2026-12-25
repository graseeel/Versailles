#if canImport(Accelerate)
import Accelerate
#else
import PortableAccelerate
#endif
import Foundation
import VersaillesCore

/// Where the words of an utterance came from, as far as the microphone can tell while this Mac plays.
///
/// It never says who the person is, nor that the words are theirs alone.
enum VoiceOrigin: String, Sendable {
    /// Somebody spoke near the Mac, all the way through the words.
    case room
    /// At least a part of the words is what the Mac was playing.
    case loudspeaker
    /// An output was open, and what it played was silence.
    case silence
    /// Not enough to tell. Treated as if nobody had measured.
    case unknown

    var measured: MeasuredVoice? {
        switch self {
        case .room: .room
        case .silence: .silence
        case .loudspeaker, .unknown: nil
        }
    }
}

/// What the canceller left of the last seconds of a microphone, next to what the Mac was playing, to tell a
/// voice in the room from the loudspeaker's.
///
/// What is left being loud is not enough: when the room changes (the lid moves, a hand covers the microphone) the
/// canceller leaves the loudspeaker's voice as loud as a person's. So every stretch with words has to pass three tests:
/// - **Loud**, over what this room usually leaves of the Mac's sound.
/// - **No copy.** What is left of a loudspeaker, in a room the canceller does not know, is still the reference after
///   some milliseconds: their correlation has a peak. A voice in the room has none.
/// - **Its own rhythm.** What is left of a loudspeaker rises and falls with the reference, even distorted.
///
/// The audio stays in memory: the last ``seconds``, up to twice that before the oldest is dropped, and half a second
/// while ``keepsAudio(_:)`` says no. Any thread.
final class VoiceEvidence: @unchecked Sendable {
    struct Reading: Equatable {
        var origin: VoiceOrigin
        /// How far the weakest stretch was from the limit of the first two tests, in decibels. Nil when unknown.
        var margin: Float?
        /// The third one, at its worst: 1 is the rhythm of the reference.
        var rhythm: Float?
        /// Asked when the rest proves nobody near: whether there was anything else to hear (``PlayedSilence``).
        var quiet: PlayedSilence.Verdict?
        static let unknown = Reading(origin: .unknown)
    }

    /// Decibels over what the room usually leaves. The voice of the recording is at 18 to 20, 50 cm away.
    static let loudness: Float = 14
    /// Decibels of the correlation's peak over what chance gives: in one stretch, and the mean of about a second. Words
    /// too short for that have less to show, so more is asked of them: ``copy`` in one stretch, and this mean of all.
    static let copyInOneStretch: Float = 20
    static let copy: Float = 17
    static let copyInAShortUtterance: Float = 14
    static let rhythm: Float = 0.3
    /// What the canceller leaves of a voice in the loudspeaker may be read as words nobody said ("Yes, so" for "Next song").
    /// They rise and fall with what was played, this much or more; somebody who speaks over that voice does not.
    static let rhythmOfWhatPlayed: Float = 0.4
    /// The same for sound that comes out late, which is heard whole: 0.8 or more by itself, less under somebody's voice.
    static let rhythmOfLateSound: Float = 0.7
    /// Whether `words` that this Mac did not play are of somebody near, by how much they follow what it played. A rhythm nobody
    /// knows proves nobody, and one word has to follow it less than a sentence does.
    static func isSomebody(rhythm: Float?, knowsTheDelay: Bool, words: Int) -> Bool {
        guard let rhythm else { return false }
        return rhythm < (knowsTheDelay || words < 2 ? rhythmOfWhatPlayed : rhythmOfLateSound)
    }
    static let seconds = 20.0

    private static let block = EchoCanceller.blockSize
    private static let capacity = Int(seconds * EchoCanceller.sampleRate) / block
    private static let nanosPerBlock = Double(block) / EchoCanceller.sampleRate * 1e9
    /// Half a second, every quarter of a second.
    private static let stretch = 32
    private static let hop = 16
    /// Stretches judged together, for what one alone is too short to show.
    private static let together = 3
    /// Judged from this many blocks before the first voice to this many after the start of the last word's: 0.1 s and 0.3 s.
    private static let lead = 6
    private static let trail = 19
    /// Less than this everywhere is no word that somebody said.
    private static let quietest: Float = 1e-3
    /// What a stretch must have of a word: 0.2 s.
    private static let wordStart = 12
    /// A word takes 0.2 s at least. Half of its time has to have voice, together: from 0.1 s to 0.2 s.
    private static let shortestWord = 12
    private static let shortestVoice = 6
    private static let longestVoice = 12
    /// 3 s, and what the copy in the last blocks takes: 0.6 s.
    private static let forgottenAfter = 188
    private static let recent = 40
    /// Silence asked for before the words, 0.4 s: an echo comes up to 0.3 s after what was played.
    private static let silenceBefore = 25
    /// The same where nobody knows how late the sound comes out: 3 s.
    private static let silenceBeforeWhenLate = 188
    /// Blocks without a reference that an utterance may have, out of ten.
    private static let missingAllowed = 0.1
    /// Time that may be missing between the first block and the last one: the stamps shake with the load.
    private static let gapAllowed = 0.25e9

    private struct Block {
        /// What was left. Empty without a reference.
        var rest: [Float]
        /// It can be compared: in a room the canceller knew.
        var isKnown: Bool
        /// What the Mac played, in a room the canceller does not know yet too. Empty when it did not come.
        var left: [Float]
        var right: [Float]
        var voice: EchoCanceller.VoiceTrace
        var playsNothing: Bool
        var knowsTheDelay: Bool
        /// Nothing played right before it, and that is why there is nothing here.
        var followsSilence: Bool
        /// On the clock of the chunks sent out; nil until it goes out.
        var end: Double?

        mutating func forget() {
            rest = []
            isKnown = false
            left = []
            right = []
        }
    }

    private let lock = NSLock()
    private var blocks: [Block] = []
    /// Blocks not sent out yet, at the end.
    private var waiting = 0
    private var keeps: Bool
    /// Blocks since the audio is no longer kept.
    private var unkept = forgottenAfter
    private var nextFollowsSilence = false

    init(keepsAudio: Bool = true) { keeps = keepsAudio }

    // MARK: - From the microphone

    /// One block out of the canceller. `isKnown`: it had a reference, in a room the canceller knows.
    /// `playsNothing`: the reference was silent, and it is known to work. `knowsTheDelay`: ``EchoRoom/knowsTheDelay``.
    func add(rest: [Float], reference: (left: [Float], right: [Float])?, voice: EchoCanceller.VoiceTrace, isKnown: Bool,
             playsNothing: Bool = false, knowsTheDelay: Bool = true) {
        lock.withLock {
            let isKnown = isKnown && reference != nil
            if !keeps {
                unkept += 1
                let old = blocks.count - Self.recent
                if old > 0, unkept >= Self.forgottenAfter {
                    for index in (unkept == Self.forgottenAfter ? 0 : old - 1)..<old { blocks[index].forget() }
                }
            }
            // Half at a time: taking the first one off moves all the others.
            if blocks.count >= 2 * Self.capacity { blocks.removeFirst(blocks.count - Self.capacity) }
            blocks.append(Block(rest: reference == nil ? [] : rest, isKnown: isKnown,
                                left: reference?.left ?? [], right: reference?.right ?? [],
                                voice: voice, playsNothing: playsNothing, knowsTheDelay: knowsTheDelay,
                                followsSilence: nextFollowsSilence))
            nextFollowsSilence = false
            waiting += 1
        }
    }

    /// The Mac was silent until now: nothing is missing before the next block.
    func nothingPlayedBefore() { lock.withLock { nextFollowsSilence = true } }

    /// Whether what the Mac plays was heard within 0.3 s when the words were. True too with nothing here.
    func knowsTheDelay(ofWordsAt times: [UInt64]) -> Bool {
        guard let latest = times.max() else { return true }
        return sentOut.last { ($0.end ?? 0) - Self.nanosPerBlock <= Double(latest) }?.knowsTheDelay ?? true
    }

    /// The next `count` blocks went out, the last one ending at `end`, on the clock of `AudioChunk.hostTimeNanos`.
    func sent(_ count: Int, endingAt end: Double) {
        lock.withLock {
            let first = blocks.count - waiting, count = min(count, waiting)
            for index in 0..<max(0, count) {
                blocks[first + index].end = end - Double(count - 1 - index) * Self.nanosPerBlock
            }
            waiting -= max(0, count)
        }
    }

    /// Whether what comes now is needed. The last words are still asked for a moment after it stops being: what is here
    /// goes away some seconds later.
    func keepsAudio(_ isNeeded: Bool) {
        lock.withLock {
            guard keeps != isNeeded else { return }
            keeps = isNeeded
            unkept = 0
        }
    }

    /// How clearly the last `count` blocks are a copy of what the Mac was playing, sent out already or not.
    func copy(inLast count: Int) -> Float {
        let last = lock.withLock { Array(blocks.suffix(count + Self.past)) }
        guard last.count > count else { return 0 }
        return Self.copy(in: last, at: last.count - count ..< last.count)
    }

    func clear() {
        lock.withLock {
            blocks = []
            waiting = 0
            nextFollowsSilence = false
        }
    }

    private var sentOut: [Block] { lock.withLock { Array(blocks.prefix(blocks.count - waiting)) } }

    /// Its blocks up to the first one of the microphone that came after it; none when there is a hole between them, or
    /// when that one heard nothing yet.
    private func leading(to next: Block?) -> [Block] {
        guard let next = next?.end else { return [] }
        let start = next - Self.nanosPerBlock
        let before = sentOut.prefix { ($0.end ?? .infinity) <= start }
        guard let last = before.last?.end, start - last < Self.gapAllowed else { return [] }
        return Array(before)
    }

    // MARK: - For the words

    /// What the Mac played from `lead` seconds before the first word to `trail` after the last one, in mono at 16 kHz, and
    /// when that starts, in seconds of `Transcript.wordTimes`'s clock. Nil when a part of it did not come while the words
    /// were said, or when nobody knows whether the reference works.
    ///
    /// `needsTheLead`: nil also when something played before the words and is not here.
    func played(around times: [UInt64], lead: Double, trail: Double, needsTheLead: Bool = false,
                after before: VoiceEvidence? = nil) -> (samples: [Float], start: Double)? {
        guard times.count > 1, let earliest = times.min(), let latest = times.max() else { return nil }
        let own = sentOut, all = (before.map { $0.leading(to: own.first) } ?? []) + own
        func part(from start: Double, to end: Double) -> Range<Int>? {
            guard let first = all.firstIndex(where: { ($0.end ?? 0) > start }) else { return nil }
            let last = all[first...].firstIndex { ($0.end ?? .infinity) - Self.nanosPerBlock >= end } ?? all.count
            return first < last ? first..<last : nil
        }
        guard let words = part(from: Double(earliest), to: Double(latest)),
              let first = all[words.lowerBound].end, first - Self.nanosPerBlock <= Double(earliest) + Self.gapAllowed,
              let last = all[words.upperBound - 1].end, last >= Double(latest) - Self.gapAllowed,
              Double(all[words].count { $0.left.isEmpty }) <= Self.missingAllowed * Double(words.count),
              var wide = part(from: Double(earliest) - lead * 1e9, to: Double(latest) + trail * 1e9) else { return nil }
        if needsTheLead {
            if let silent = all[wide.lowerBound...words.lowerBound].lastIndex(where: \.followsSilence) {
                wide = silent..<wide.upperBound
            } else if let first = all[wide.lowerBound].end, first - Self.nanosPerBlock > Double(earliest) - lead * 1e9 + Self.gapAllowed {
                return nil
            }
            let missing = all[wide].count { $0.left.isEmpty && !$0.playsNothing }
            guard Double(missing) <= Self.missingAllowed * Double(wide.count) else { return nil }
        }
        guard let start = all[wide.lowerBound].end, let end = all[wide.upperBound - 1].end,
              abs(end - start - Double(wide.count - 1) * Self.nanosPerBlock) < Self.gapAllowed else { return nil }
        let silence = [Float](repeating: 0, count: Self.block)
        func samples(_ mixed: (Float, Float) -> Float) -> [Float] {
            all[wide].flatMap { $0.left.isEmpty ? silence : zip($0.left, $0.right).map(mixed) }
        }
        let left = samples { one, _ in one }, both = samples { ($0 + $1) / 2 }
        // Opposite channels cancel out in the middle.
        let samples = vDSP.rootMeanSquare(both) < 0.1 * vDSP.rootMeanSquare(left) ? left : both
        // Zeros may be of a capture nobody allowed.
        guard samples.contains(where: { $0 != 0 }) || all[wide].allSatisfy(\.playsNothing) else { return nil }
        return (samples, (start - Self.nanosPerBlock) / 1e9)
    }

    /// `seconds` from when the Mac played it to when its sound is in the words, up to 3.2: for an output that holds it back
    /// for longer than the canceller follows. `rhythm`: how much the words rise and fall with it, 1 at most. Not heard in
    /// them, it has no delay, and no rhythm either: 0. Nil when there is nothing to look in.
    ///
    /// The room does not have to be known: it tells of the first second of a sound too.
    func delay(ofWordsAt times: [UInt64], after before: VoiceEvidence? = nil) -> (seconds: Double?, rhythm: Float)? {
        guard let earliest = times.min(), let latest = times.max() else { return nil }
        let own = sentOut, all = (before.map { $0.leading(to: own.first) } ?? []) + own
        guard let first = all.firstIndex(where: { ($0.end ?? 0) > Double(earliest) }) else { return nil }
        let words = all[first...].prefix { ($0.end ?? .infinity) - Self.nanosPerBlock < Double(latest) }.prefix(Self.longestDelay)
        let size = Self.size * Self.longer, start = Self.longestDelay * Self.block
        var rest = [Float](repeating: 0, count: size), reference = rest
        for index in words.indices where !all[index].rest.isEmpty {
            let place = start + (index - first) * Self.block
            rest.replaceSubrange(place..<place + Self.block, with: all[index].rest)
        }
        for index in max(0, first - Self.longestDelay)..<words.endIndex where !all[index].left.isEmpty {
            let place = start + (index - first) * Self.block
            reference.replaceSubrange(place..<place + Self.block, with: vDSP.add(all[index].left, all[index].right))
        }
        guard rest.contains(where: { abs($0) > Self.quietest }), reference.contains(where: { $0 != 0 }), let inverse = Self.longInverse,
              let a = Self.flat(reference, longer: Self.longer), let b = Self.flat(rest, longer: Self.longer) else { return nil }
        let real = vDSP.add(vDSP.multiply(a.real, b.real), vDSP.multiply(a.imaginary, b.imaginary))
        let imaginary = vDSP.subtract(vDSP.multiply(a.real, b.imaginary), vDSP.multiply(a.imaginary, b.real))
        var outReal = [Float](repeating: 0, count: size), outImaginary = outReal
        vDSP_DFT_Execute(inverse, real, imaginary, &outReal, &outImaginary)
        let lags = 0..<start
        let power = vDSP.add(vDSP.square(outReal[lags]), vDSP.square(outImaginary[lags]))
        let peak = vDSP.indexOfMaximum(power), mean = vDSP.mean(power)
        guard mean > 0 else { return nil }
        guard 10 * log10(peak.1 / mean) >= Self.delayFound else { return (nil, 0) }
        func levels(_ samples: [Float], from place: Int) -> [Float] {
            words.indices.map { index in
                let first = place + (index - words.startIndex) * Self.block
                return log10(vDSP.meanSquare(samples[first..<first + Self.block]) + 1e-9)
            }
        }
        let heard = levels(rest, from: start), played = levels(reference, from: start - Int(peak.0))
        let swing = vDSP.add(-vDSP.mean(heard), heard), swingPlayed = vDSP.add(-vDSP.mean(played), played)
        let rhythm = vDSP.dot(swing, swingPlayed) / (vDSP.sumOfSquares(swing) * vDSP.sumOfSquares(swingPlayed) + 1e-9).squareRoot()
        return (Double(peak.0) / EchoCanceller.sampleRate, rhythm)
    }

    /// Judges the whole of the words, by when each one started and when the last one ended (`Transcript.wordTimes`). One
    /// word that may be the loudspeaker's is enough to say so: a person who says "abre" over a video that goes on with
    /// "a porta" asked for nothing.
    ///
    /// `before`: what the microphone open before this one left, for words that began in it.
    func reading(ofWordsAt times: [UInt64], after before: VoiceEvidence? = nil) -> Reading {
        guard times.count > 1, let earliest = times.min(), let latest = times.dropLast().max() else { return .unknown }
        let own = sentOut
        let all = (before.map { $0.leading(to: own.first) } ?? []) + own
        func index(at time: Double) -> Int? {
            guard let first = all.first?.end, time > first - Self.nanosPerBlock else { return nil }
            var low = 0, high = all.count
            while low < high {
                let middle = (low + high) / 2
                if (all[middle].end ?? 0) < time { low = middle + 1 } else { high = middle }
            }
            return low < all.count ? low : nil
        }
        guard let first = index(at: Double(earliest)), index(at: Double(latest)) != nil else { return .unknown }
        func isWhole(_ part: Range<Int>) -> Bool {
            guard let start = all[part.lowerBound].end, let end = all[part.upperBound - 1].end else { return false }
            return abs(end - start - Double(part.count - 1) * Self.nanosPerBlock) < Self.gapAllowed
        }
        let last = index(at: Double(times[times.count - 1])) ?? all.count
        let silenceBefore = all[min(last, all.count - 1)].knowsTheDelay ? Self.silenceBefore : Self.silenceBeforeWhenLate
        if first >= silenceBefore {
            // And a little after them: a word may have been marked early.
            let part = first - silenceBefore ..< min(last + Self.trail, all.count)
            if all[part].allSatisfy(\.playsNothing), isWhole(part) { return Reading(origin: .silence) }
        }

        // Each word by itself: a loud one does not answer for the quiet one next to it. Its voice is somewhere in its
        // time, which has the pause before it too, or the silence that a recognizer took for its start.
        let marks = Set(times.dropLast().compactMap { index(at: Double($0)) }).sorted()
            + [index(at: Double(times[times.count - 1])) ?? all.count]
        let words = marks.indices.dropLast().map { mark in
            let end = min(max(marks[mark + 1], marks[mark] + Self.shortestWord), all.count)
            return Self.voice(of: all, in: marks[mark]..<end)
        }
        let from = max(0, (words.first?.start ?? 0) - Self.lead)
        let to = min(max((words.last?.start ?? 0) + Self.trail, from + Self.stretch), all.count)
        let missing = all[from..<to].count { !$0.isKnown }
        guard Double(missing) <= Self.missingAllowed * Double(to - from), isWhole(from..<to) else { return .unknown }

        var starts = [from]
        while let last = starts.last, last + Self.stretch < to {
            starts.append(min(last + Self.hop, max(from, to - Self.stretch)))
        }
        // A pause between two words has only what was left of the music: a stretch counts for the words it has the start
        // of, and at least some of what follows it.
        let stretches = starts.map { $0..<min($0 + Self.stretch, to) }.filter { stretch in
            words.contains {
                $0.start >= stretch.lowerBound - Self.lead
                    && $0.start < stretch.upperBound - (stretch.upperBound == to ? 0 : Self.wordStart)
            }
        }
        guard !stretches.isEmpty else { return .unknown }

        let loudness = words.map(\.level) + stretches.map { Self.loudness(of: all[$0]) }
        let copies = stretches.map { Self.copy(in: all, at: $0) }
        let isShort = stretches.count < Self.together
        let highest = isShort ? Self.copy : Self.copyInOneStretch
        let mean = isShort ? Self.copyInAShortUtterance : Self.copy
        var margin = min((loudness.min() ?? 0) - Self.loudness, highest - (copies.max() ?? 0))
        var rhythm = -Float.infinity
        for first in 0..<max(1, stretches.count - Self.together + 1) {
            let some = first..<min(first + Self.together, stretches.count)
            margin = min(margin, mean - copies[some].reduce(0, +) / Float(some.count))
            rhythm = max(rhythm, Self.rhythm(of: some.lazy.map { all[stretches[$0]] }))
        }
        guard margin.isFinite, rhythm.isFinite else { return .unknown }
        return Reading(origin: margin > 0 && rhythm < Self.rhythm ? .room : .loudspeaker, margin: margin, rhythm: rhythm)
    }

    /// Of the louder half: a word has silences in it.
    private static func loudness(of blocks: ArraySlice<Block>) -> Float {
        let loudest = blocks.map(\.voice.loudness).sorted(by: >).prefix(max(1, blocks.count / 2))
        return loudest.reduce(0, +) / Float(loudest.count)
    }

    /// The loudest moment of a word, and where the first one loud enough starts.
    private static func voice(of blocks: [Block], in word: Range<Int>) -> (start: Int, level: Float) {
        let length = min(max(word.count / 2, shortestVoice), longestVoice)
        var best = (start: word.lowerBound, level: -Float.infinity)
        for start in word.lowerBound...max(word.lowerBound, word.upperBound - length) {
            let run = blocks[start..<min(start + length, word.upperBound)]
            let level = run.reduce(0) { $0 + $1.voice.loudness } / Float(max(1, run.count))
            if level > best.level { best = (best.level > loudness ? best.start : start, level) }
        }
        return best
    }

    private static func rhythm(of stretches: some Sequence<ArraySlice<Block>>) -> Float {
        var sum = EchoCanceller.VoiceTrace()
        for block in stretches.joined() {
            sum.restSwing += block.voice.restSwing
            sum.referenceSwing += block.voice.referenceSwing
            sum.commonSwing += block.voice.commonSwing
        }
        return sum.commonSwing / (sum.restSwing * sum.referenceSwing + 1).squareRoot()
    }

    // MARK: - Correlation

    private static let size = 16_384
    /// Bins of 0.98 Hz: 190 Hz to 5 kHz, the band of the detector.
    private static let band = 194..<5_120
    /// Bins to each side that the spectrum is made flat over.
    private static let smoothing = 24
    /// Reference blocks from before the stretch and from after it.
    private static let past = 20
    private static let future = 10
    /// Samples the echo may come after the reference (0 to 310 ms, about what the canceller looks for), and as many as fit
    /// of the ones it cannot: those say what chance gives.
    private static let possibleLags = 0..<5_000
    private static let impossibleLags = -2_300 ..< -300

    /// Never freed, as the shared filter that uses them.
    nonisolated(unsafe) private static let forward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .FORWARD)
    nonisolated(unsafe) private static let inverse = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size), .INVERSE)

    /// The same for ``delay(ofWordsAt:after:)``, eight times as long: 8 s.
    private static let longer = 8
    nonisolated(unsafe) private static let longForward = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size * longer), .FORWARD)
    nonisolated(unsafe) private static let longInverse = vDSP_DFT_zop_CreateSetup(nil, vDSP_Length(size * longer), .INVERSE)
    /// Blocks: 3.2 s.
    private static let longestDelay = 200
    /// Decibels over the mean of all the lags. Chance gives 10 to 12 in so many.
    private static let delayFound: Float = 17

    private struct Spectrum {
        var real: [Float]
        var imaginary: [Float]
    }

    /// How clearly what is left is the reference some milliseconds later: the peak of their correlation, in decibels
    /// over the mean of the lags that no echo has.
    private static func copy(in blocks: [Block], at stretch: Range<Int>) -> Float {
        var rest = [Float](repeating: 0, count: size)
        let samples = stretch.count * block
        var window = [Float](repeating: 0, count: samples)
        vDSP_hann_window(&window, vDSP_Length(samples), Int32(vDSP_HANN_DENORM))
        for (place, index) in stretch.enumerated() where blocks[index].isKnown {
            for sample in 0..<block {
                rest[(past + place) * block + sample] = blocks[index].rest[sample] * window[place * block + sample]
            }
        }
        guard let flatRest = flat(rest) else { return .infinity }
        var highest: Float = 0
        for channel in [\Block.left, \Block.right] {
            var reference = [Float](repeating: 0, count: size)
            for (place, index) in (stretch.lowerBound - past ..< stretch.upperBound + future).enumerated()
            where blocks.indices.contains(index) && blocks[index].isKnown {
                reference.replaceSubrange(place * block ..< (place + 1) * block, with: blocks[index][keyPath: channel])
            }
            guard let flatReference = flat(reference), let inverse else { return .infinity }
            var real = [Float](repeating: 0, count: size), imaginary = real
            for bin in band {
                let a = flatReference.real[bin], b = flatReference.imaginary[bin]
                let c = flatRest.real[bin], d = flatRest.imaginary[bin]
                real[bin] = a * c + b * d
                imaginary[bin] = a * d - b * c
            }
            // Only the positive half of the spectrum: its magnitude is the envelope of the correlation.
            var outReal = [Float](repeating: 0, count: size), outImaginary = outReal
            vDSP_DFT_Execute(inverse, real, imaginary, &outReal, &outImaginary)
            func power(_ lag: Int) -> Float {
                let index = (lag + size) % size
                return outReal[index] * outReal[index] + outImaginary[index] * outImaginary[index]
            }
            let peak = possibleLags.lazy.map(power).max() ?? 0
            let impossible = impossibleLags.lazy.map(power).reduce(0, +) / Float(impossibleLags.count)
            // A long vowel looks like itself at lags no echo has too: there, the mean of all lags is what chance gives.
            let chance = min(impossible, band.reduce(0) { $0 + real[$1] * real[$1] + imaginary[$1] * imaginary[$1] })
            // A silent reference has nothing to copy.
            if chance > 0 { highest = max(highest, peak / chance) }
        }
        return 10 * log10(max(highest, 1e-3))
    }

    /// The spectrum with every part of the band as strong as the others, so that a vowel does not hide the rest.
    private static func flat(_ samples: [Float], longer: Int = 1) -> Spectrum? {
        guard let forward = longer == 1 ? forward : longForward else { return nil }
        let size = size * longer, band = band.lowerBound * longer..<band.upperBound * longer, smoothing = smoothing * longer
        let silence = [Float](repeating: 0, count: size)
        var real = silence, imaginary = silence
        vDSP_DFT_Execute(forward, samples, silence, &real, &imaginary)
        let first = band.lowerBound - smoothing, last = band.upperBound + smoothing
        // Double: next to a loud vowel, what the treble adds is lost in a Float.
        var sums: [Double] = [0]
        sums.reserveCapacity(last - first + 1)
        for bin in first..<last { sums.append(sums[bin - first] + Double(real[bin] * real[bin] + imaginary[bin] * imaginary[bin])) }
        var out = Spectrum(real: silence, imaginary: silence)
        for bin in band {
            let mean = Float((sums[bin + smoothing + 1 - first] - sums[bin - smoothing - first]) / Double(2 * smoothing + 1))
            let scale = 1 / (mean + 1e-9).squareRoot()
            out.real[bin] = real[bin] * scale
            out.imaginary[bin] = imaginary[bin] * scale
        }
        return out
    }
}
