import Foundation
import VersaillesCore
import VersaillesProviders

/// Internal switch for starting the planner where the person pauses, before the final.
///
/// On by default, so the wait after the person stops is shorter; `VERSAILLES_PLANNER_SPECULATION=0`
/// (environment or user default) turns it off.
public enum PlannerSpeculationSettings: Sendable {
    public static let environmentKey = "VERSAILLES_PLANNER_SPECULATION"
    public static let enabledByDefault = true

    public static func isEnabled(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults? = .standard
    ) -> Bool {
        if let raw = environment[environmentKey] {
            return parse(raw) ?? enabledByDefault
        }
        switch defaults?.object(forKey: environmentKey) {
        case let flag as Bool: return flag
        case let text as String: return parse(text) ?? enabledByDefault
        default: return enabledByDefault
        }
    }

    private static func parse(_ raw: String) -> Bool? {
        switch raw.trimmingCharacters(in: .whitespaces).lowercased() {
        case "1", "true", "yes", "on": true
        case "0", "false", "no", "off": false
        default: nil
        }
    }
}

/// A planner answer already in flight for a partial transcript.
///
/// Its steps are parsed as they stream but never executed here: the stream is handed to the loop only after the
/// final said the same words, with the same history, in the same app and window (`matches`). It is then a plan made
/// for a slightly earlier screen: its steps carry that screen's generation, and the loop addresses each one to the
/// screen as it is, or cuts it (`PlannerRoundPolicy.draftCarriedOver`).
/// A draft that is not taken is cancelled, which cancels the HTTP request.
final class SpeculativePlannerStream: @unchecked Sendable {
    let request: GenerationRequest
    /// The partial as it was heard, for `SpokenWords.same`.
    let partialText: String
    /// How many steps the journal held when the draft started; a step done since then voids the draft.
    let historyCount: Int
    private let snapshot: AccessibilitySnapshot
    private let snapshotGeneration: UInt64?
    private let stream: AsyncThrowingStream<PlannedStep, Error>
    private let relay: AsyncThrowingStream<GenerationEvent, Error>.Continuation
    private let forwarder: Task<Void, Never>
    private let lock = NSLock()
    private var state: State = .open
    private let startedAt: ContinuousClock.Instant
    private let firstText: FirstTextMark
    private let failure: FailureMark

    private enum State { case open, taken, cancelled }

    init(
        request: GenerationRequest,
        partialText: String,
        historyCount: Int,
        events: AsyncThrowingStream<GenerationEvent, Error>,
        parser: StreamingPlanParser,
        snapshot: AccessibilitySnapshot,
        snapshotGeneration: UInt64?
    ) {
        startedAt = .now
        self.request = request
        self.partialText = partialText
        self.historyCount = historyCount
        self.snapshot = snapshot
        self.snapshotGeneration = snapshotGeneration
        // The relay is ours, so a discarded draft can be ended even though nobody iterates the parsed stream.
        let (relayStream, relay) = AsyncThrowingStream<GenerationEvent, Error>.makeStream(bufferingPolicy: .unbounded)
        self.relay = relay
        let firstText = FirstTextMark()
        self.firstText = firstText
        let failure = FailureMark()
        self.failure = failure
        let forwarder = Task {
            do {
                for try await event in events {
                    if Task.isCancelled { break }
                    if case let .textDelta(text) = event, !text.isEmpty { firstText.record(.now) }
                    relay.yield(event)
                }
                if firstText.instant == nil { failure.record() }
                relay.finish()
            } catch {
                failure.record()
                relay.finish(throwing: error)
            }
        }
        self.forwarder = forwarder
        // A turn that took the draft and then stopped reading it (Escape, a cut step) ends the request too.
        relay.onTermination = { _ in forwarder.cancel() }
        stream = parser.parse(relayStream, snapshot: snapshot, snapshotGeneration: snapshotGeneration ?? 0)
    }

    deinit {
        cancel()
    }

    /// Whether the model was shown a picture of the screen.
    var hasImage: Bool { !TurnRouterEngine.images(in: request).isEmpty }

    /// Whether the call already ended badly: refused, cut, or over without a word. Its error is old news by the time the
    /// person finishes; the turn asks again.
    var hasFailed: Bool { failure.isSet }

    var isCancelled: Bool {
        lock.withLock { state == .cancelled }
    }

    /// Whether the plan may be used on `snapshot`: the same history, and either the very screen it was planned on or
    /// a later capture of the same app and window. What else changed there (a clock, a video, the image) does not
    /// matter here: each step is checked against the new screen before it runs.
    ///
    /// Another page, or a dialog that opened or closed, is another screen (`DraftScreen`); in doubt, too.
    ///
    /// Without a generation on both sides the steps cannot be checked one by one, and without a window title nothing
    /// says it is still the same window: the screen must then be identical.
    func matches(snapshot: AccessibilitySnapshot?, generation: UInt64?, historyCount: Int) -> Bool {
        guard let snapshot, historyCount == self.historyCount else { return false }
        guard let planned = snapshotGeneration, let generation, planned > 0, planned < generation,
              snapshot.windowTitle?.isEmpty == false else {
            return Self.sameObservation(self.snapshot, snapshot)
        }
        return DraftScreen.isStillInFront(self.snapshot, now: snapshot)
    }

    /// How much sooner the first text comes than from a call started now: the time since the draft started, and never
    /// more than the model took to write its first text (the rest of the wait was the person still talking).
    var headStart: Duration {
        let sinceStart = startedAt.duration(to: .now)
        guard let first = firstText.instant else { return sinceStart }
        return min(sinceStart, startedAt.duration(to: first))
    }

    /// The parsed steps for this final on this screen, once; nil after a previous take or a cancel.
    ///
    /// The answer ends early, without `done`, at the first thing that only held for what the model saw; the loop then
    /// plans the rest again, from the screen in front and with the words of the final. `onCut` says what it was:
    /// - `cannot`, a question, `done` before any step, or an unreadable line, when the screen changed since;
    /// - an answer about the screen, when it changed since; one about a fact holds on any screen;
    /// - a text to write whose words the final wrote another way, when it cannot be told how it goes (`DictatedText`);
    /// - a call refused before its first step: `hasFailed`, learned only after the turn took the draft. A late one is
    ///   thrown as it is, since the loop has its own new try for it (`TextModelRetry`).
    func take(
        for final: String, on snapshot: AccessibilitySnapshot?, onCut: @escaping @Sendable (String) -> Void = { _ in }
    ) -> AsyncThrowingStream<PlannedStep, Error>? {
        let taken = lock.withLock {
            guard state == .open else { return false }
            state = .taken
            return true
        }
        guard taken else { return nil }
        let screenChanged = snapshot.map { !Self.sameObservation(self.snapshot, $0) } ?? true
        let (steps, continuation) = AsyncThrowingStream<PlannedStep, Error>.makeStream(bufferingPolicy: .unbounded)
        let reading = Task { [stream, partialText] in
            var acted = false
            do {
                for try await step in stream {
                    switch step {
                    case .action(var action):
                        guard let settled = Self.settled(action.action, partial: partialText, final: final) else {
                            onCut("text")
                            continuation.finish()
                            return
                        }
                        action.action = settled
                        acted = true
                        continuation.yield(.action(action))
                    case .named(var named):
                        if let text = named.text {
                            guard case let .typeText(said, _)? = Self.settled(.typeText(text: text, into: nil), partial: partialText, final: final) else {
                                onCut("text")
                                continuation.finish()
                                return
                            }
                            named.text = said
                        }
                        acted = true
                        continuation.yield(.named(named))
                    case .control(.done) where acted || !screenChanged:
                        continuation.yield(step)
                    case let .answering(answer) where !answer.readsScreen, let .control(.answer(answer)) where !answer.readsScreen:
                        continuation.yield(step)
                    case .control, .lineError, .answering:
                        guard !screenChanged else {
                            onCut("answer")
                            continuation.finish()
                            return
                        }
                        continuation.yield(step)
                    }
                }
                continuation.finish()
            } catch where !acted && !TextModelRetry.isLate(error) && !Self.isCancellation(error) {
                onCut("failed")
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in reading.cancel() }
        return steps
    }

    private static func isCancellation(_ error: any Error) -> Bool {
        if case VersaillesError.cancelled = error { return true }
        return error is CancellationError || Task.isCancelled
    }

    /// The action with the text it writes as the final has it; nil when that cannot be told.
    private static func settled(_ action: Action, partial: String, final: String) -> Action? {
        let text: String
        switch action {
        case let .typeText(typed, _): text = typed
        case let .setValue(_, value): text = value
        default: return action
        }
        switch DictatedText.settle(text, partial: partial, final: final) {
        case .asDrafted: return action
        case .unsettled: return nil
        case let .asFinal(said):
            switch action {
            case let .typeText(_, target): return .typeText(text: said, into: target)
            case let .setValue(element, _): return .setValue(element, value: said)
            default: return action
            }
        }
    }

    /// Ends a draft that was not taken: the generator's stream is cancelled, and with it the HTTP request.
    /// Returns whether this call ended it (false when it was already taken or cancelled).
    @discardableResult
    func cancel() -> Bool {
        let shouldCancel = lock.withLock {
            guard state == .open else { return false }
            state = .cancelled
            return true
        }
        guard shouldCancel else { return false }
        forwarder.cancel()
        relay.finish(throwing: CancellationError())
        return true
    }

    private static func sameObservation(_ lhs: AccessibilitySnapshot, _ rhs: AccessibilitySnapshot) -> Bool {
        lhs.app == rhs.app
            && lhs.windowTitle == rhs.windowTitle
            && lhs.elements == rhs.elements
            && lhs.truncated == rhs.truncated
            && lhs.focusedElement == rhs.focusedElement
            && !lhs.isAnotherPage(than: rhs)
    }
}

/// When the model wrote its first text, set once by the task that forwards the answer.
private final class FirstTextMark: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: ContinuousClock.Instant?

    var instant: ContinuousClock.Instant? { lock.withLock { stored } }

    func record(_ instant: ContinuousClock.Instant) {
        lock.withLock { if stored == nil { stored = instant } }
    }
}

/// That the call ended badly, set by the task that forwards the answer.
private final class FailureMark: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = false

    var isSet: Bool { lock.withLock { stored } }

    func record() { lock.withLock { stored = true } }
}

/// What happened to a planner draft, for the log: counts and reasons, never the words.
public enum PlannerSpeculationEvent: Hashable, Sendable {
    /// A paid draft started. `draft` counts the drafts of this speech, from 1.
    case started(draft: Int, characters: Int)
    /// The final took the draft as its plan, which brought its first text this much sooner.
    case reused(saved: Duration)
    /// A draft that had started was thrown away before any use.
    case discarded(Reason)
    /// A draft in use ended early, and the rest was planned again: its `answer` was about an earlier screen, or the
    /// `text` it writes was said another way in the end.
    case cut(String)
    /// A spoken turn was routed and no draft had started for it. At most once per turn.
    case skipped(Obstacle)

    /// Why no draft started while the person spoke: what the last partial met.
    public enum Obstacle: String, Hashable, Sendable {
        /// The screen had not been read (or only Versailles itself was in front).
        case noScreen = "no-screen"
        /// The request closes without the planner, or starts with a step that does.
        case localRoute = "local-route"
        /// Nothing the grammar reads as a request yet.
        case noise
        /// A password manager in front, or the focus in a secure field.
        case secureField = "secure-field"
        /// The recognizer marked no pause before the end.
        case noPause = "no-pause"
        /// The drafts of this speech were already spent.
        case limit
    }

    public enum Reason: String, Hashable, Sendable {
        /// The words changed before the final.
        case changed
        /// The final, or a turn that came before it, said something else.
        case final
        /// Another app, window or page is in front, or the journal changed since the draft started.
        case screen
        /// The request is no longer one the planner answers whole from this screen, or the final took another route.
        case route
        /// Its call had already failed when the person finished.
        case failed
        /// The person took the speech back: the pill was closed, or turned into the typing field.
        case cancelled
    }

    /// One log line: `speculation started draft=1 chars=42`, `speculation reused saved-ms=940`,
    /// `speculation discarded reason=changed`, `speculation skipped reason=no-screen`.
    public var logLine: String {
        switch self {
        case let .started(draft, characters): "speculation started draft=\(draft) chars=\(characters)"
        case let .reused(saved): "speculation reused saved-ms=\(TextModelCallReport.milliseconds(saved))"
        case let .discarded(reason): "speculation discarded reason=\(reason.rawValue)"
        case let .cut(what): "speculation cut \(what)"
        case let .skipped(obstacle): "speculation skipped reason=\(obstacle.rawValue)"
        }
    }
}

/// Owns the single latest draft for the words being said.
///
/// - A draft starts only where the recognizer says the person paused (`Transcript.endsSegment`), at once. Words that
///   change after it cancel it, and its HTTP stream, whether marked or not.
/// - A partial with the draft's words keeps it (Parakeet repeats a partial when it turns stable; restarting would pay
///   the model twice for the same words).
/// - At most `maximumDraftsPerSpeech` calls start per speech, however many of its clauses run before the key comes up.
actor SpeculativePlannerCoordinator {
    /// Paid drafts per speech.
    static let maximumDraftsPerSpeech = 2

    private var revision = UUID()
    private var startTask: Task<Void, Never>?
    private var draft: SpeculativePlannerStream?
    private var pendingWords: String?
    private var speech: UUID?
    private var draftsThisSpeech = 0
    private var draftsThisTurn = 0
    /// Why the latest partial started no draft; nil when the turn had no partial.
    private var obstacle: PlannerSpeculationEvent.Obstacle?
    /// The final already accounted for: a turn that is decided twice is logged once.
    private var lastFinal: UUID?
    private var report: (@Sendable (PlannerSpeculationEvent) -> Void)?

    /// Words said with no pause after them yet.
    func hear(_ spoken: String, report: (@Sendable (PlannerSpeculationEvent) -> Void)? = nil) {
        self.report = report
        if isPending(spoken) { return }
        obstacle = .noPause
        discardDraft(.changed)
    }

    /// Words worth a draft, with a pause after them. `makeStream` pays for the call; `maySend` is asked right before it.
    func update(
        text spoken: String,
        speech: UUID? = nil,
        report: (@Sendable (PlannerSpeculationEvent) -> Void)? = nil,
        maySend: @escaping @Sendable () async -> Bool = { true },
        makeStream: @escaping @Sendable (String) -> SpeculativePlannerStream?
    ) {
        self.report = report
        if speech != self.speech {
            self.speech = speech
            draftsThisSpeech = 0
        }
        if isPending(spoken) { return }
        discardDraft(.changed)
        guard draftsThisSpeech < Self.maximumDraftsPerSpeech else {
            obstacle = .limit
            return
        }
        obstacle = .noPause
        pendingWords = spoken
        let revision = revision
        startTask = Task {
            // Another application in front by now: its picture stays here, and a plan for this screen has no use.
            guard await maySend(), !Task.isCancelled else { return }
            self.start(spoken, revision: revision, makeStream: makeStream)
        }
    }

    /// The draft, when it answers exactly this final on this screen; otherwise it is cancelled. Ends the turn, not the
    /// speech.
    ///
    /// `prepared` is what the loop kept from the last partial: without it the loop itself found the final to be
    /// another request (or the answer to a question), and no draft applies. `needsImage`: a call made now would
    /// carry a picture of the screen. Which picture does not matter (it is a second or two old either way), but a
    /// plan made with none is not the same plan. `asksAlike`: whether the draft's request is the one the rules give
    /// these final words (thinking, picture).
    func claim(
        for final: Transcript,
        prepared: PreparedRoute?,
        snapshot: AccessibilitySnapshot?,
        needsImage: Bool = false,
        generation: UInt64?,
        historyCount: Int,
        report: (@Sendable (PlannerSpeculationEvent) -> Void)? = nil,
        asksAlike: @Sendable (GenerationRequest) -> Bool = { _ in true }
    ) -> SpeculativePlannerStream? {
        self.report = report
        if draftsThisTurn == 0, final.origin != .typed, lastFinal != final.id {
            report?(.skipped(obstacle ?? .noPause))
        }
        lastFinal = final.id
        guard prepared != nil, final.mentionedApplications.isEmpty, let draft, !draft.isCancelled,
              SpokenWords.same(draft.partialText, final.text) else {
            endTurn(.final)
            return nil
        }
        guard !draft.hasFailed else {
            endTurn(.failed)
            return nil
        }
        guard draft.matches(snapshot: snapshot, generation: generation, historyCount: historyCount),
              !needsImage || draft.hasImage, asksAlike(draft.request) else {
            endTurn(.screen)
            return nil
        }
        self.draft = nil
        endTurn(.final)
        return draft
    }

    /// The words are not ones to draft: the draft goes.
    func hold(for obstacle: PlannerSpeculationEvent.Obstacle,
              report: (@Sendable (PlannerSpeculationEvent) -> Void)? = nil) {
        self.report = report
        self.obstacle = obstacle
        discardDraft(.route)
    }

    /// The person gave the words up: the call ends now.
    func abandon(report: (@Sendable (PlannerSpeculationEvent) -> Void)? = nil) {
        self.report = report
        endTurn(.cancelled)
    }

    /// Whether these words already have a draft, or one about to start.
    private func isPending(_ spoken: String) -> Bool {
        guard let pendingWords, pendingWords == spoken || SpokenWords.same(pendingWords, spoken) else { return false }
        return startTask != nil || draft?.isCancelled == false
    }

    private func start(_ spoken: String, revision: UUID, makeStream: @Sendable (String) -> SpeculativePlannerStream?) {
        guard self.revision == revision, draft == nil else { return }
        startTask = nil
        guard let stream = makeStream(spoken) else { return }
        draftsThisSpeech += 1
        draftsThisTurn += 1
        draft = stream
        report?(.started(draft: draftsThisSpeech, characters: TextNormalizer.normalize(spoken).count))
    }

    /// Drops the start and the draft; a draft that had started is logged as discarded for `reason`.
    private func discardDraft(_ reason: PlannerSpeculationEvent.Reason) {
        revision = UUID()
        startTask?.cancel()
        startTask = nil
        if let draft, draft.cancel() { report?(.discarded(reason)) }
        draft = nil
        pendingWords = nil
    }

    private func endTurn(_ reason: PlannerSpeculationEvent.Reason) {
        discardDraft(reason)
        draftsThisTurn = 0
        obstacle = nil
        // Nobody says where a speech ends: here.
        if speech == nil { draftsThisSpeech = 0 }
    }
}
