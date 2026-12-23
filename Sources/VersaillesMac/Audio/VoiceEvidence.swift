import Accelerate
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
    /// Blocks without a reference that an utterance may have, out of ten.
    private static let missingAllowed = 0.1
    /// Time that may be missing between the first block and the last one: the stamps shake with the load.
    private static let gapAllowed = 0.25e9

    private struct Block {
        /// What was left, and what the Mac played. Empty when it cannot be compared.
        var rest: [Float]
        var left: [Float]
        var right: [Float]
        var voice: EchoCanceller.VoiceTrace
        var playsNothing: Bool
        /// On the clock of the chunks sent out; nil until it goes out.
        var end: Double?
        var isKnown: Bool { !rest.isEmpty }

        mutating func forget() {
            rest = []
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

    init(keepsAudio: Bool = true) { keeps = keepsAudio }

    // MARK: - From the microphone

    /// One block out of the canceller. `isKnown`: it had a reference, in a room the canceller knows.
    /// `playsNothing`: the reference was silent, and it is known to work.
    func add(rest: [Float], reference: (left: [Float], right: [Float])?, voice: EchoCanceller.VoiceTrace, isKnown: Bool,
             playsNothing: Bool = false) {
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
            blocks.append(Block(rest: isKnown ? rest : [], left: isKnown ? reference?.left ?? [] : [],
                                right: isKnown ? reference?.right ?? [] : [], voice: voice,
                                playsNothing: playsNothing))
            waiting += 1
        }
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
        if first >= Self.silenceBefore {
            // And a little after them: a word may have been marked early.
            let last = index(at: Double(times[times.count - 1])) ?? all.count
            let part = first - Self.silenceBefore ..< min(last + Self.trail, all.count)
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
    private static func flat(_ samples: [Float]) -> Spectrum? {
        guard let forward else { return nil }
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
