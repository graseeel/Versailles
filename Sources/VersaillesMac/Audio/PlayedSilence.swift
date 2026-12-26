#if canImport(Accelerate)
import Accelerate
#else
import PortableAccelerate
#endif
import Foundation

/// When this Mac was playing nothing that anybody could hear, as far as it is known for certain.
///
/// An open output is not a sound: a page left open in a browser may open it for some seconds every minute and play
/// nothing, and an app may keep it open long after the pause. Two things are certain, and this keeps the last seconds of
/// both, on the clock of `Transcript.wordTimes`:
/// - **What the capture heard** (``SystemAudioReference``), when its zeros are silence and not a refusal.
/// - **No other app had an output open.** The capture only starts some tenths after an output opens, so this is all that is
///   known of the words said before that.
///
/// The rest is doubt, and doubt counts as sound: a person taken for a video is asked once more, but a video taken for a
/// person gives orders. Told by what already runs; nothing is read or started for it. Any thread.
final class PlayedSilence: @unchecked Sendable {
    enum Verdict: Equatable {
        /// Nobody could hear this Mac while the words were said. `loudest`: RMS of the loudest 16 ms taken for silence.
        /// `gap`: seconds from the first doubtful instant to the last one, when they were too few to matter.
        case silence(loudest: Float, gap: Double)
        /// Why it cannot be said, for the log.
        case doubt(String)
    }

    struct Reading: Equatable {
        var verdict: Verdict
        /// For how long an output had been open when the words ended; infinite when it opened before anybody looked.
        var openFor: Double
        /// The capture heard something in the last ``lately`` seconds.
        var heardLately: Bool
        /// The capture heard something since that output opened.
        var heardSince: Bool
    }

    /// RMS of 16 ms, in the louder channel, that still counts as silence: -80 dBFS. A loudspeaker that plays full scale at
    /// 90 dB would play this at 10, under the noise of any room. Speech at -60 dBFS, already too low to follow, is over it
    /// from the first syllable to the last, with no hole longer than 0.4 s, and at -70 it still is, with holes of 0.6 s. The
    /// noise of 16-bit audio is 16 dB below it.
    static let limit: Float = 1e-4
    /// Sound still matters this long before the words, for an output that holds it back (2 s with AirPlay), and this long
    /// after them, for a word marked early: the times of ``VoiceEvidence``.
    static let before = 3.0
    static let after = 0.3
    /// The most a sound may last, from its first instant to its last, not to make the words the loudspeaker's: an alert, or
    /// the moment between an output that opens and the start of the capture. A video with pauses lasts longer.
    static let brief = 1.0
    /// And the part of the voice of the words it may cover: one word in the middle of somebody's sentence, never a word by
    /// itself.
    static let part = 1.0 / 3
    /// The most of the time of a word that is its voice, which is somewhere in it: the time of "sim" may have the pause before
    /// it and the silence after it, and a page that says only that would seem to cover little of it.
    static let longestVoice = 0.5
    /// Before the first audio of a capture that finds silence nobody knows that there was a sound at all. It may cover half of
    /// the voice: words that a page said in so little would be more than half.
    static let opening = (length: 0.6, part: 0.5)
    /// Silence asked for after it, more than the longest hole inside a phrase: before that nobody knows whether it ended.
    static let ended = 0.4
    static let lately = 10.0

    private static let kept = 30.0
    private static let block = EchoCanceller.blockSize
    /// The stamps of the capture shake.
    private static let seam = 0.05
    /// The system says when an output opens a moment after it did.
    private static let toldWithin = 0.1
    /// Between two looks that found every output closed, or two microphones, a sound that nobody noticed was a brief one. The
    /// filter looks once a second.
    private static let unwatched = 1.1

    private struct Heard {
        var start: Double
        var end: Double
        var loudest: Float
        var isQuiet: Bool { loudest <= PlayedSilence.limit }
    }
    private struct Closed {
        var start: Double
        /// The last look that found it so.
        var seen: Double
        /// The system would have said if it had changed since then.
        var isWatched: Bool
        var isOver = false
        func end(at now: Double) -> Double { isWatched && !isOver ? max(seen, now) : seen }
    }

    private let lock = NSLock()
    private var heard: [Heard] = []
    /// What a capture gave before it was known whether its zeros are silence.
    private var unproven: [Heard] = []
    private var isProven = false
    private var closed: [Closed] = []
    /// The last sound, while the output has been watched.
    private var lastHeard = -Double.infinity
    private var comesOutInside = false

    // MARK: - From the capture

    /// Another capture starts, and nobody knows yet whether it may hear.
    func captureBegan() {
        lock.withLock {
            isProven = false
            unproven = []
        }
    }

    /// The zeros of this capture are silence. Those that came before this was known too.
    func zerosAreSilence() { lock.withLock { prove() } }

    /// What this Mac played from `start` to `end`. A refused capture gives only zeros, so any sound proves the rest.
    func captured(_ loudest: Float, from start: Double, to end: Double) {
        let piece = Heard(start: start, end: end, loudest: loudest)
        lock.withLock {
            if loudest != 0 { prove() }
            if !piece.isQuiet { lastHeard = max(lastHeard, end) }
            if isProven { Self.add(piece, to: &heard) } else { Self.add(piece, to: &unproven) }
        }
    }

    private func prove() {
        guard !isProven else { return }
        isProven = true
        for piece in unproven { Self.add(piece, to: &heard) }
        unproven = []
    }

    private static func add(_ piece: Heard, to pieces: inout [Heard]) {
        if let last = pieces.last, last.isQuiet == piece.isQuiet, abs(piece.start - last.end) <= seam {
            pieces[pieces.count - 1].end = max(last.end, piece.end)
            pieces[pieces.count - 1].loudest = max(last.loudest, piece.loudest)
        } else {
            pieces.append(piece)
            pieces.removeAll { $0.end < piece.end - kept }
        }
    }

    /// RMS of the loudest block, in whichever channel has it. What is not a number is no silence.
    static func loudest(_ audio: PlayedAudio) -> Float {
        let frames = audio.frames
        var loudest: Float = 0
        for channel in [audio.left, audio.right] {
            for first in stride(from: 0, to: frames, by: block) {
                var level: Float = 0
                channel.withUnsafeBufferPointer { vDSP_rmsqv($0.baseAddress! + first, 1, &level, vDSP_Length(min(block, frames - first))) }
                guard level.isFinite else { return .infinity }
                loudest = max(loudest, level)
            }
        }
        return loudest
    }

    // MARK: - From the system

    /// No other app has an output open. `isWatched`: the system says when that changes.
    func allClosed(at now: Double, isWatched: Bool) {
        lock.withLock {
            if let last = closed.last, !last.isOver, now - last.end(at: now) <= Self.unwatched {
                closed[closed.count - 1].seen = max(last.seen, now)
                closed[closed.count - 1].isWatched = isWatched
            } else {
                closed.append(Closed(start: now, seen: now, isWatched: isWatched))
                closed.removeAll { $0.end(at: now) < now - Self.kept }
            }
        }
    }

    /// Another app has an output open, or nobody can tell.
    func opened(at now: Double) {
        lock.withLock {
            guard let last = closed.last, !last.isOver else { return }
            if last.isWatched { closed[closed.count - 1].seen = max(last.seen, now - Self.toldWithin) }
            closed[closed.count - 1].isOver = true
        }
    }

    /// The system is no longer asked to say when an output opens.
    func leftUnwatched(at now: Double) {
        lock.withLock {
            lastHeard = -.infinity
            guard let last = closed.last, last.isWatched, !last.isOver else { return }
            closed[closed.count - 1].seen = last.end(at: now)
            closed[closed.count - 1].isWatched = false
        }
    }

    /// The sound comes out of the loudspeaker inside the Mac, where nothing holds it back.
    func comesOutInside(_ isInside: Bool) { lock.withLock { comesOutInside = isInside } }

    // MARK: - For the words

    /// Whether anything of this Mac could be heard while words were said. `marks`: when each one started, in order, and then
    /// when the last one ended. Nil when no capture heard silence since they began: that every output looked closed is not
    /// enough by itself, for only the one of the system is looked at.
    func reading(ofWordsAt marks: [Double], now: Double) -> Reading? {
        let (heard, closed, lastHeard, isInside) = lock.withLock { (self.heard, self.closed, self.lastHeard, comesOutInside) }
        let quiet = heard.filter(\.isQuiet)
        guard let first = marks.first, let last = marks.last, last > first, quiet.contains(where: { $0.end > first })
        else { return nil }

        // Where both tell, the capture counts: an app may play on another device than the one that is looked at.
        var silent = quiet.map { ($0.start, $0.end) }
        for stretch in closed {
            var start = stretch.start
            let end = stretch.end(at: now)
            for piece in heard where piece.end > start && piece.start < end {
                if piece.start > start { silent.append((start, piece.start)) }
                start = piece.end
            }
            if start < end { silent.append((start, end)) }
        }
        silent.sort { $0.0 < $1.0 }

        /// The first doubtful instant and the last one.
        func doubt(from start: Double, to end: Double) -> (start: Double, end: Double)? {
            var sure = start, found: (start: Double, end: Double)?
            for part in silent where part.1 > sure {
                guard part.0 < end else { break }
                if part.0 - sure > Self.seam { found = (found?.start ?? sure, part.0) }
                sure = part.1
            }
            if end - sure > Self.seam { found = (found?.start ?? sure, end) }
            return found
        }

        // What played before a moment with every output closed is over, and inside the Mac it is not on its way either.
        let over = isInside ? closed.last { $0.start <= first - Self.after }?.start : nil
        let known = max(heard.last?.end ?? 0, closed.last?.end(at: now) ?? 0), since = max(first - Self.before, over ?? -.infinity)
        let loudest = quiet.filter { $0.end > since }.map(\.loudest).max() ?? 0
        var verdict = Verdict.silence(loudest: loudest, gap: 0)
        if known < last - Self.seam {
            verdict = .doubt("late")
        } else if doubt(from: since, to: min(last + Self.after, known)) != nil,
                  let gap = doubt(from: since, to: min(last + Self.after + Self.brief, known)) {
            let length = gap.end - gap.start
            // It may be heard for a while after it was played.
            let heardUntil = gap.end + (isInside ? Self.after : Self.before)
            var voice = 0.0, covered = 0.0
            for (start, end) in zip(marks, marks.dropFirst()) {
                voice += min(end - start, Self.longestVoice)
                covered += min(max(0, min(heardUntil, end) - max(gap.start, start)), Self.longestVoice)
            }
            let wasHeard = heard.contains { !$0.isQuiet && $0.end > gap.start && $0.start < gap.end }
            let part = wasHeard || length > Self.opening.length ? Self.part : Self.opening.part
            let isBrief = length <= Self.brief && known - gap.end >= Self.ended && min(length, covered) <= part * voice
            verdict = isBrief ? .silence(loudest: loudest, gap: length) : .doubt(String(format: "%.2f s", length))
        }
        let opened = closed.last { $0.start <= last }?.end(at: now) ?? -.infinity
        return Reading(verdict: verdict, openFor: max(0, last - opened), heardLately: lastHeard > last - Self.lately,
                       heardSince: lastHeard > opened)
    }
}
