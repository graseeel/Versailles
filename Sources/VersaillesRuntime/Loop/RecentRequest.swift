import Foundation
import VersaillesCore

/// The last request a few words may go on with ("mais 10", "de novo"), across the requests of the open window and of a
/// conversation. One for the whole app: each request may have a session of its own.
///
/// Only in memory, never written anywhere. It ends with `window`, when something else is done, and when the window or the
/// conversation closes (`forget`).
public final class RecentRequest: Sendable {
    /// 10 s from the end of the action, as decided by the owner for the scroll: enough to look at what it did and ask for
    /// more, and too short for "de novo" said to somebody else later. Each request that goes on starts it again.
    public static let window: Duration = .seconds(10)
    /// What words accepted inside `window` (`accepts`) have to reach the session that runs them.
    static let handOver: Duration = .seconds(2)

    /// Where a click on the bar put the media, and every position the bar may still show from before it.
    struct Seek {
        var to: Int
        var before: [Int]
    }

    private struct Kept {
        var line: String
        var at: ContinuousClock.Instant
        var seek: Seek?
        var isMedia: Bool
        var heldUntil: ContinuousClock.Instant?
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: Kept?
        func with<Value>(_ body: (inout Kept?) -> Value) -> Value { lock.withLock { body(&kept) } }
    }
    private let box = Box()

    private final class QuestionBox: @unchecked Sendable {
        private let lock = NSLock()
        private var kept: (question: ItemQuestion, at: ContinuousClock.Instant, forgotten: Int)?
        func with<Value>(_ body: (inout (question: ItemQuestion, at: ContinuousClock.Instant, forgotten: Int)?) -> Value) -> Value {
            lock.withLock { body(&kept) }
        }
    }
    private let asked = QuestionBox()
    /// What was said and answered before, for the requests that lean on it. It outlives the line: `forget` leaves it.
    public let conversation: RecentConversation

    public init(conversation: RecentConversation = RecentConversation()) { self.conversation = conversation }

    /// The line to go on with (`FollowUpRequest`), nil when there is none or its time passed.
    public func line(now: ContinuousClock.Instant = .now) -> String? {
        box.with { kept in
            guard let kept, !kept.line.isEmpty, Self.isRecent(kept.at, now, Self.window) || kept.heldUntil.map({ now <= $0 }) == true
            else { return nil }
            return kept.line
        }
    }

    /// Whether `judge` takes the words of an open microphone, given the line to go on with. The words it takes find the same
    /// line when their request runs, even if `window` ends on the way there.
    public func accepts(now: ContinuousClock.Instant = .now, _ judge: (_ line: String?) -> Bool) -> Bool {
        let line = line(now: now)
        guard judge(line) else { return false }
        if line != nil { box.with { $0?.heldUntil = now + Self.handOver } }
        return true
    }

    /// Whether the last request, inside `window`, was about the media ("pausa o vídeo", "pula 10 segundos"): a place said
    /// alone after it ("vai pro começo") is of the media too.
    func wasMedia(now: ContinuousClock.Instant) -> Bool {
        box.with { $0.map { $0.isMedia && Self.isRecent($0.at, now, Self.window) } ?? false }
    }

    /// `line`: what was just done, nil when it is not to be repeated.
    func note(_ line: String?, seek: Seek? = nil, isMedia: Bool = false, at now: ContinuousClock.Instant) {
        box.with { kept in
            var seek = seek
            if let last = kept?.seek, let at = kept?.at, Self.isRecent(at, now, Self.window) { seek?.before += last.before + [last.to] }
            let line = line.flatMap { FollowUpRequest.isKept($0) ? $0 : nil }
            kept = line == nil && seek == nil && !isMedia ? nil : Kept(line: line ?? "", at: now, seek: seek, isMedia: isMedia)
        }
    }

    /// The person closed the conversation: nothing goes on.
    public func forget() {
        forgetLine()
        asked.with { $0 = nil }
    }

    /// The open window ran out by itself. A question keeps its own time: it may still be answered with the shortcut.
    public func forgetLine() { box.with { $0 = nil } }

    // MARK: - Which one?

    func ask(_ question: ItemQuestion?, at now: ContinuousClock.Instant) {
        let forgotten = conversation.timesForgotten
        asked.with { $0 = question.map { ($0, now, forgotten) } }
    }

    /// The question still waiting for its answer. Locking the screen ends it, as it ends the conversation.
    public func question(now: ContinuousClock.Instant = .now) -> ItemQuestion? { question(now: now, within: ItemQuestion.lifetime) }

    /// Whether `words`, said after the name, answer it (`ItemQuestion.isAnswered(byName:)`).
    public func isAnswered(byName words: String, now: ContinuousClock.Instant = .now) -> Bool { question(now: now)?.isAnswered(byName: words) == true }

    /// The same, for the request that may answer it: there is no question after that. `wasOpen`: its words were taken by the
    /// open microphone, or after the name, a moment ago.
    func takeQuestion(now: ContinuousClock.Instant, wasOpen: Bool) -> ItemQuestion? {
        defer { asked.with { $0 = nil } }
        return question(now: now, within: ItemQuestion.lifetime + (wasOpen ? Self.handOver : .zero))
    }

    private func question(now: ContinuousClock.Instant, within time: Duration) -> ItemQuestion? {
        let forgotten = conversation.timesForgotten
        return asked.with { kept in
            guard let last = kept else { return nil }
            guard last.forgotten == forgotten, Self.isRecent(last.at, now, time) else {
                if last.forgotten != forgotten || !Self.isRecent(last.at, now, ItemQuestion.lifetime + Self.handOver) { kept = nil }
                return nil
            }
            return last.question
        }
    }

    /// Whether a bar read now may still show the position from before a seek.
    func hasSeek(now: ContinuousClock.Instant) -> Bool {
        box.with { $0.map { $0.seek != nil && Self.isRecent($0.at, now, Self.window + Self.handOver) } ?? false }
    }

    /// Where the media is, given that the bar says `reading`: a bar that still shows a position from before the last seek is
    /// late, and the media is where that seek put it, plus what it `played` since. Any other reading is right.
    func mediaPosition(reading: Int, playing: Bool?, now: ContinuousClock.Instant) -> Int {
        box.with { kept in
            guard let kept, let seek = kept.seek, Self.isRecent(kept.at, now, Self.window + Self.handOver) else { return reading }
            let elapsed = Int(kept.at.duration(to: now) / .seconds(1))
            let latest = seek.to + (playing == false ? 0 : elapsed)
            if (seek.to - Self.doubt ... latest + Self.doubt).contains(reading) { return reading }
            guard seek.before.contains(where: { abs($0 - reading) <= Self.doubt }) else { return reading }
            return seek.to + (playing == true ? elapsed : 0)
        }
    }

    /// Seconds.
    private static let doubt = 2

    private static func isRecent(_ at: ContinuousClock.Instant, _ now: ContinuousClock.Instant, _ window: Duration) -> Bool {
        let elapsed = at.duration(to: now)
        return elapsed >= .zero && elapsed <= window
    }
}
