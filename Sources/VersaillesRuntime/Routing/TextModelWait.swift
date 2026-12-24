import Foundation
import VersaillesCore
import VersaillesProviders

/// How long the planner waits for the text model before telling the person why it stopped.
///
/// Before this, the only bound was the 90 s turn limit and the transport's 60 s idle timeout, which a
/// server keeps alive with SSE comments (`: heartbeat`) while it has nothing to say: the pill stayed on
/// "thinking" with no end. Measured on 20/12/2026 through QuebraGalho: `mistral-5-flash` sent only heartbeats
/// for 29 s and then an upstream error; `muse-ember-1.1` wrote its first line in 1.9 s (reasoning "low")
/// to 6.8 s (default reasoning). `firstText` leaves twice the slowest good answer measured.
///
/// The first try of a call that earns a new one (`TextModelRetry`) waits less, `firstTextBeforeNewTry`: a call that
/// wrote nothing by then is the service's slow call, not a long answer, and the new try (on the next text model, or
/// a new connection) answers sooner than the late one would (voice test, 21/12/2026: two calls to the same model
/// waited the whole 15 s with nothing written, while its 8 answers that came wrote their first text in 1.3–5.7 s).
/// The new try keeps `firstText`. Nothing is spent twice: the late call is cancelled before the new try starts.
public struct TextModelWaitLimits: Hashable, Sendable {
    /// From the request to the first piece of text.
    public var firstText: Duration
    /// Between two pieces of text once the answer started.
    public var betweenText: Duration
    /// `firstText` for a first try, after which one new try follows; never longer than `firstText`.
    public var firstTextBeforeNewTry: Duration
    /// From the request to the end of the first line, for words that may be for somebody else (`GoingOn.perhaps`): nobody waits for that
    /// answer, and a late one cuts into a talk.
    public var firstLineInDoubt: Duration = .seconds(3)
    /// Whether the first line, and not only its beginning, is due by `firstText`.
    var owesTheFirstLine = false

    public init(firstText: Duration = .seconds(15), betweenText: Duration = .seconds(10),
                firstTextBeforeNewTry: Duration = .seconds(8)) {
        self.firstText = firstText
        self.betweenText = betweenText
        self.firstTextBeforeNewTry = firstTextBeforeNewTry
    }

    public static let `default` = TextModelWaitLimits()

    /// The limits for one call: a first try waits `firstTextBeforeNewTry` at most for its first text, the new try
    /// the whole `firstText`.
    public func forAttempt(newTry: Bool) -> TextModelWaitLimits {
        guard !newTry else { return self }
        var limits = self
        limits.firstText = min(firstText, firstTextBeforeNewTry)
        return limits
    }

    /// The limits for the call that says whether words in doubt are for the assistant. No new try follows it.
    var inDoubt: TextModelWaitLimits {
        var limits = forAttempt(newTry: false)
        limits.firstText = min(limits.firstText, firstLineInDoubt)
        limits.owesTheFirstLine = true
        return limits
    }
}

/// The text model did not write in time; the turn ends with this reason on the pill.
public struct TextModelTimedOut: Error, Hashable, Sendable, CustomStringConvertible {
    public enum Phase: String, Hashable, Sendable {
        /// Nothing was written within `firstText`.
        case firstText
        /// The answer started, then stopped for longer than `betweenText`.
        case stalled
    }

    public let phase: Phase
    public let limit: Duration
    /// The generator's display name (QuebraGalho, OpenAI…), never a key or a URL.
    public let providerName: String

    public init(phase: Phase, limit: Duration, providerName: String) {
        self.phase = phase
        self.limit = limit
        self.providerName = providerName
    }

    public var description: String {
        "TextModelTimedOut(\(phase.rawValue), limit: \(limit), provider: \(providerName))"
    }
}

/// How one planner call went, for the log: ids, times and an outcome tag; never the prompt or the answer.
public struct TextModelCallReport: Hashable, Sendable {
    public enum Outcome: Hashable, Sendable {
        case finished
        case timedOut(TextModelTimedOut.Phase)
        case failed(String)
        case cancelled
    }

    public var providerID: String
    /// The model the server reported, when the answer finished.
    public var model: String?
    /// The planning round: 0 for the first call of a turn, then 1, 2… for each continuation.
    public var round: Int
    public var timeToFirstText: Duration?
    public var total: Duration
    public var textCharacters: Int
    public var outcome: Outcome
    /// The reasoning effort the call carried; nil when none was sent, or when the call ended before
    /// the provider reported it (the log then says `effort=?`).
    public var reasoningEffort: String?
    /// Prompt tokens the provider served from its cache; nil when the answer did not say (`cached=?`).
    public var cachedInputTokens: Int? = nil
    /// Tokens the answer cost to write, thinking included, so a call where the model thought first shows as a
    /// count far above what `chars` needs; nil when the answer did not say (`out=?`).
    public var outputTokens: Int? = nil

    /// One log line: `planner call provider=… model=… round=… first-text-ms=… total-ms=… chars=… outcome=… effort=…
    /// cached=… out=…`.
    public var logLine: String {
        let first = timeToFirstText.map { String(Self.milliseconds($0)) } ?? "none"
        let outcomeTag: String = switch outcome {
        case .finished: "finished"
        case let .timedOut(phase): "timeout-\(phase.rawValue)"
        case let .failed(kind): "failed-\(kind)"
        case .cancelled: "cancelled"
        }
        return "planner call provider=\(providerID) model=\(model ?? "?") round=\(round) "
            + "first-text-ms=\(first) total-ms=\(Self.milliseconds(total)) chars=\(textCharacters) outcome=\(outcomeTag) "
            + "effort=\(reasoningEffort ?? (outcome == .finished ? "none" : "?"))"
            + " cached=\(cachedInputTokens.map(String.init) ?? "?")"
            + " out=\(outputTokens.map(String.init) ?? "?")"
    }

    static func milliseconds(_ duration: Duration) -> Int64 {
        let parts = duration.components
        return parts.seconds * 1_000 + parts.attoseconds / 1_000_000_000_000_000
    }

    /// A short tag for an error: its kind and HTTP status, never its message (which can quote a server).
    public static func kind(of error: Error) -> String {
        if error is DirectTextCut { return "cut" }
        guard let error = error as? VersaillesError else { return "other" }
        return switch error {
        case let .http(status, _): "http-\(status)"
        case .network: "network"
        case .timeout: "transport-timeout"
        case .cancelled: "cancelled"
        case .decoding: "decoding"
        case .invalidInput: "invalid-input"
        case .providerUnavailable: "unavailable"
        case .unsupported: "unsupported"
        case .missingCapability: "missing-capability"
        case .permissionDenied: "permission"
        case .system: "system"
        case .elementNotFound: "element"
        }
    }
}

/// What the watchdog reads time from and sleeps on. The real one is the continuous clock; a test hands in its
/// own, so a limit passes when the test says so and not when a loaded machine happens to get there (the same
/// idea as `InvocationPanelController`'s `watchdogSleep`). Internal: `TextModelWaitLimits` is the public side.
struct TextModelWaitClock: Sendable {
    var now: @Sendable () -> ContinuousClock.Instant
    /// Returns at `deadline`, or throws `CancellationError` when the task is cancelled first.
    var sleep: @Sendable (ContinuousClock.Instant) async throws -> Void
    /// The same for something the eye follows, which the system may not put off. Nil: `sleep`.
    var sleepOnTime: (@Sendable (ContinuousClock.Instant) async throws -> Void)? = nil

    static let continuous = TextModelWaitClock(
        now: { ContinuousClock.now },
        sleep: { try await Task.sleep(until: $0, clock: .continuous) },
        sleepOnTime: { try await Task.sleep(until: $0, tolerance: .milliseconds(2), clock: .continuous) }
    )
}

/// Puts `TextModelWaitLimits` on a generation stream: past a limit the stream fails with
/// `TextModelTimedOut` and the request below is cancelled (its HTTP connection with it).
enum TextModelWait {
    /// Longest the watchdog sleeps before it reads the deadline again.
    static let recheck: Duration = .milliseconds(250)

    static func guarding(
        _ upstream: AsyncThrowingStream<GenerationEvent, Error>,
        limits: TextModelWaitLimits,
        providerID: String,
        providerName: String,
        round: Int,
        report: (@Sendable (TextModelCallReport) -> Void)?,
        clock: TextModelWaitClock = .continuous
    ) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { continuation in
            let progress = Progress(startedAt: clock.now())
            let task = Task {
                var outcome: TextModelCallReport.Outcome = .finished
                do {
                    try await withThrowingTaskGroup(of: Void.self) { group in
                        group.addTask {
                            for try await event in upstream {
                                guard await progress.record(event, at: clock.now()) else { return }
                                continuation.yield(event)
                            }
                            await progress.finish()
                        }
                        group.addTask {
                            // The deadline is read again at least every `recheck`: the first piece of text
                            // can bring it closer (`betweenText` may be shorter than what was left of
                            // `firstText`). Only while a call is open; nothing runs between calls.
                            while let deadline = await progress.nextDeadline(limits) {
                                let wake = min(deadline, clock.now().advanced(by: recheck))
                                // Cancelled once the answer ended: leave quietly, so the group's outcome is
                                // never this child's CancellationError (SE-0304 leaves that case unstated).
                                do { try await clock.sleep(wake) } catch { return }
                                if let phase = await progress.expireIfDue(limits, now: clock.now()) {
                                    throw TextModelTimedOut(
                                        phase: phase,
                                        limit: phase == .firstText ? limits.firstText : limits.betweenText,
                                        providerName: providerName
                                    )
                                }
                            }
                        }
                        // The first child to end decides: the answer finished (or failed), or a limit passed.
                        try await group.next()
                        group.cancelAll()
                    }
                    if Task.isCancelled { outcome = .cancelled }
                    continuation.finish()
                } catch let timedOut as TextModelTimedOut {
                    outcome = .timedOut(timedOut.phase)
                    continuation.finish(throwing: timedOut)
                } catch {
                    var cancelled = Task.isCancelled || error is CancellationError
                    if case .cancelled? = error as? VersaillesError { cancelled = true }
                    outcome = cancelled ? .cancelled : .failed(TextModelCallReport.kind(of: error))
                    continuation.finish(throwing: error)
                }
                if let report {
                    let summary = await progress.summary(at: clock.now())
                    // The plan parser closes the request as soon as the answer's end arrives: that is a
                    // finished answer, not a cancelled one.
                    if outcome == .cancelled, summary.completed { outcome = .finished }
                    report(TextModelCallReport(
                        providerID: providerID, model: summary.model, round: round,
                        timeToFirstText: summary.firstText, total: summary.elapsed,
                        textCharacters: summary.characters, outcome: outcome, reasoningEffort: summary.effort,
                        cachedInputTokens: summary.cached, outputTokens: summary.output
                    ))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// What the stream has seen so far; one place both children read, so a late piece of text and an
    /// expiring limit are decided in one order.
    private actor Progress {
        let startedAt: ContinuousClock.Instant
        private var lastText: ContinuousClock.Instant?
        private var firstText: Duration?
        private var characters = 0
        private var wroteALine = false
        private var model: String?
        private var reasoningEffort: String?
        private var cachedInputTokens: Int?
        private var outputTokens: Int?
        private var finished = false
        private var completed = false
        private var expired = false

        init(startedAt: ContinuousClock.Instant) {
            self.startedAt = startedAt
        }

        /// Records an event; false once a limit has passed (the event is then dropped).
        func record(_ event: GenerationEvent, at now: ContinuousClock.Instant) -> Bool {
            guard !expired else { return false }
            switch event {
            case let .textDelta(text) where !text.isEmpty:
                if firstText == nil { firstText = startedAt.duration(to: now) }
                lastText = now
                characters += text.count
                // Longer than the word that turns them down, it is a step or an answer, however long its line takes.
                wroteALine = wroteALine || text.contains(where: \.isNewline) || characters > PlannerPromptBuilder.notForItLine.count + 2
            case let .finished(usage):
                model = usage.model
                reasoningEffort = usage.reasoningEffort
                cachedInputTokens = usage.cachedInputTokens
                outputTokens = usage.outputTokens
                completed = true
            case .textDelta:
                break
            }
            return true
        }

        func finish() {
            finished = true
        }

        /// When the current limit passes; nil once the answer finished or a limit already passed.
        func nextDeadline(_ limits: TextModelWaitLimits) -> ContinuousClock.Instant? {
            guard !finished, !expired else { return nil }
            if let lastText, wroteALine || !limits.owesTheFirstLine { return lastText.advanced(by: limits.betweenText) }
            return startedAt.advanced(by: limits.firstText)
        }

        func expireIfDue(_ limits: TextModelWaitLimits, now: ContinuousClock.Instant) -> TextModelTimedOut.Phase? {
            guard let deadline = nextDeadline(limits), now >= deadline else { return nil }
            expired = true
            return lastText == nil ? .firstText : .stalled
        }

        func summary(at now: ContinuousClock.Instant) -> (model: String?, firstText: Duration?, elapsed: Duration, characters: Int, completed: Bool, effort: String?, cached: Int?, output: Int?) {
            (model, firstText, startedAt.duration(to: now), characters, completed, reasoningEffort, cachedInputTokens, outputTokens)
        }
    }
}
