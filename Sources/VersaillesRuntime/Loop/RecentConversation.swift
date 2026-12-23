import Foundation
import VersaillesCore

/// What was just said and what came of it, so that the next request may lean on it: "e menos 200?" after a sum, "e em
/// Londres?" after the time, "e quantos habitantes tem?" after an answer.
///
/// Only in memory: never written to disk, to the log (which gets a count) or to a failure report. It holds the last few
/// exchanges and ends `window` after the last one, or when the screen is locked or the call by voice is turned off
/// (`forget`). An exchange that shows a secret, or that happened on a page that gives orders to the agent, is not kept, and
/// takes the others with it: what comes next must not go on from something older.
///
/// It is not the line of `RecentRequest`, which ends with the open window and after 10 s, and repeats an action: this one
/// never makes anything be done.
public final class RecentConversation: Sendable {
    public static let window: Duration = .seconds(120)
    /// With no name, how long after an answer a short question is still about it.
    static let questionWindow: Duration = .seconds(20)
    /// With no name, how long after an exchange "valeu" and "muito bom" are still said to the assistant.
    static let courtesyWindow: Duration = .seconds(15)
    static let kept = 3

    /// What this Mac can go on from by itself.
    enum Thread: Hashable, Sendable {
        /// The exact value, not the rounded one that was shown.
        case sum(SpokenAmount)
        /// `heardIn`: the language the names of places are looked up in.
        case clock(ClockQuestion, heardIn: String)
    }

    struct Exchange: Hashable, Sendable {
        enum Outcome: Hashable, Sendable {
            case answered(String)
            /// The question the assistant asked back.
            case asked(String)
            /// The steps done, in few words.
            case did([String])
            case notDone
        }

        var said: String
        var outcome: Outcome
        var thread: Thread?

        var isAnswer: Bool { if case .answered = outcome { true } else { false } }
        /// A question that was searched for is still what the next one goes on with, and "there" is not the search page.
        var isAboutAnAnswer: Bool {
            guard case let .did(steps) = outcome else { return isAnswer }
            return steps.count == 1 && steps[0].hasPrefix("open-url ") && StandaloneQuestion.searchWords(said).isQuestion
        }
    }

    private struct Kept {
        var exchanges: [Exchange] = []
        var at: ContinuousClock.Instant?
        /// How many times small talk was answered, for the next reply to be another.
        var replies = 0
        /// How many times all of it was forgotten.
        var forgotten = 0
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var kept = Kept()
        func with<Value>(_ body: (inout Kept) -> Value) -> Value { lock.withLock { body(&kept) } }
    }
    private let box = Box()
    /// Answers "e em Londres?"; its clock and places are replaced in tests.
    let clock: SpokenClock

    public convenience init() { self.init(clock: SpokenClock()) }
    init(clock: SpokenClock) { self.clock = clock }

    /// Oldest first; empty once the time passed.
    func exchanges(now: ContinuousClock.Instant = .now) -> [Exchange] {
        box.with { kept in
            guard Self.isRecent(kept.at, now, Self.window) else {
                kept = Kept(replies: kept.replies, forgotten: kept.forgotten)
                return []
            }
            return kept.exchanges
        }
    }

    /// `begun`: `timesForgotten` when the request began. One that was still running when the screen was locked is not kept
    /// either.
    func note(_ exchange: Exchange, at now: ContinuousClock.Instant, begun: Int? = nil) {
        guard !Self.isSensitive(exchange) else { return forget() }
        box.with { kept in
            if let begun, begun != kept.forgotten { return }
            if !Self.isRecent(kept.at, now, Self.window) { kept = Kept(replies: kept.replies, forgotten: kept.forgotten) }
            kept.exchanges = (kept.exchanges + [exchange]).suffix(Self.kept)
            kept.at = now
        }
    }

    public func forget() { box.with { $0 = Kept(replies: $0.replies, forgotten: $0.forgotten + 1) } }
    var timesForgotten: Int { box.with { $0.forgotten } }

    /// Small talk is no exchange: "menos 200", after "muito bom", still goes on with the sum.
    func reply(to talk: SmallTalk) -> String {
        talk.reply(box.with { kept in
            defer { kept.replies &+= 1 }
            return kept.replies
        })
    }

    // MARK: - Going on, with no model

    /// What this Mac answers to words that only go on with the last exchange; nil when they do not, or not for sure.
    func answer(_ request: String, locale: String, now: ContinuousClock.Instant) async -> (text: String, thread: Thread)? {
        switch exchanges(now: now).last?.thread {
        case let .sum(value):
            guard let result = SpokenArithmetic.goOn(request, from: value, locale: locale) else { return nil }
            return (result.text, .sum(result.value))
        case let .clock(question, language):
            guard let next = question.goOn(request), let told = await clock.answer(next, locale: language) else { return nil }
            return (told, .clock(next, heardIn: language))
        case nil:
            return nil
        }
    }

    /// Whether `answer` may have something to say: no draft of the model is worth paying for then.
    func mayAnswer(_ request: String, locale: String, now: ContinuousClock.Instant) -> Bool {
        switch exchanges(now: now).last?.thread {
        case let .sum(value): SpokenArithmetic.goOn(request, from: value, locale: locale) != nil
        case let .clock(question, language): question.goOn(request).map { clock.places.isKnown($0, language: language) } ?? false
        case nil: false
        }
    }

    /// What `said` leaves to go on from, now that `answer` was given to it.
    func thread(of said: String, answered answer: String, locale: String, wakeWords: Set<String>) -> Thread? {
        if let sum = SpokenArithmetic.answer(said, locale: locale), sum.text == answer { return .sum(sum.value) }
        if let question = ClockQuestion.read(said, wakeWords: wakeWords) { return .clock(question, heardIn: question.language(heard: locale)) }
        return nil
    }

    // MARK: - With no name, in a silent room

    /// Whether words heard with no name go on with the last exchange. A sum and a place pass for being only that; any other
    /// short question, only right after an answer, and when nothing in it is about somebody or something of the room.
    ///
    /// False: they look like it and are for somebody there ("e no trabalho?", after the time). Nil: this has nothing to say,
    /// and they are judged as any others.
    public func goesOn(_ request: String, locale: String, now: ContinuousClock.Instant = .now) -> Bool? {
        guard let last = exchanges(now: now).last else { return nil }
        func isWithin(_ window: Duration) -> Bool { box.with { Self.isRecent($0.at, now, window) } }
        // Said to it, and only for a moment after it did or said something. A greeting needs its name: anybody may come in.
        if let talk = SmallTalk.read(request)?.kind {
            if talk.isCourtesy, isWithin(Self.courtesyWindow) { return true }
            if talk.isAboutIt, isWithin(Self.questionWindow) { return true }
        }
        if isWithin(Self.questionWindow), SmallTalk.asksToTalk(request) { return true }
        if mayAnswer(request, locale: locale, now: now) { return !SpokenArithmetic.isOffered(request) }
        if case let .clock(question, _)? = last.thread, let place = question.goOn(request)?.place, StandaloneQuestion.isAroundHere(place) { return false }
        guard last.isAnswer, isWithin(Self.questionWindow),
              StandaloneQuestion.goesOnWithAnAnswer(request, needsQuestionWord: last.thread != nil) else { return nil }
        return true
    }

    // MARK: - What is not kept

    private static func isSensitive(_ exchange: Exchange) -> Bool {
        let told: [String] = switch exchange.outcome {
        case let .answered(text), let .asked(text): [text]
        case let .did(steps): steps
        case .notDone: []
        }
        // Naming a password or a document is enough, whatever is asked about it, and in the answer as much as in the request.
        let documents: Set<String> = ["rg", "cnh", "cnpj", "passaporte", "passport"]
        for text in [exchange.said] + told {
            let words = Set(TextNormalizer.words(TextNormalizer.normalize(text)))
            if WithheldRequestData.isNamed(in: words) || !words.isDisjoint(with: documents) { return true }
        }
        let redactor = PrivacyRedactor()
        return ([exchange.said] + told).contains {
            redactor.redactText($0).report.replacements > 0 || AnswerText.withoutPasswords($0) != $0
                || $0.contains(AnswerText.hidden) || $0.contains("<redacted:")
        }
    }

    private static func isRecent(_ at: ContinuousClock.Instant?, _ now: ContinuousClock.Instant, _ window: Duration) -> Bool {
        guard let elapsed = at?.duration(to: now) else { return false }
        return elapsed >= .zero && elapsed <= window
    }
}
