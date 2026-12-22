import Foundation
import VersaillesCore
import VersaillesProviders

/// Internal switch for starting the planner while a stable partial is still being spoken.
///
/// On by default since the measurements in `docs/pesquisa/instantaneo.md`; `VERSAILLES_PLANNER_SPECULATION=0`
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

/// Internal clock seam for deterministic planner-speculation tests.
struct SpeculationClock: Sendable {
    var sleep: @Sendable (Duration) async throws -> Void

    static let continuous: SpeculationClock = {
        let clock = ContinuousClock()
        return SpeculationClock(sleep: { try await clock.sleep(for: $0) })
    }()
}

/// A planner answer already in flight for a partial transcript.
///
/// Its steps are parsed as they stream but never executed here: the stream is handed to the loop only after
/// the final transcript matched the partial exactly and the screen is still the one the prompt was built from.
/// A draft that is not taken is cancelled, which cancels the HTTP request.
public final class SpeculativePlannerStream: @unchecked Sendable, Hashable {
    public let request: GenerationRequest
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
        self.request = request
        self.partialText = partialText
        self.historyCount = historyCount
        self.snapshot = snapshot
        self.snapshotGeneration = snapshotGeneration
        // The relay is ours, so a discarded draft can be ended even though nobody iterates the parsed stream.
        let (relayStream, relay) = AsyncThrowingStream<GenerationEvent, Error>.makeStream(bufferingPolicy: .unbounded)
        self.relay = relay
        forwarder = Task {
            do {
                for try await event in events {
                    if Task.isCancelled { break }
                    relay.yield(event)
                }
                relay.finish()
            } catch {
                relay.finish(throwing: error)
            }
        }
        stream = parser.parse(relayStream, snapshot: snapshot, snapshotGeneration: snapshotGeneration ?? 0)
    }

    deinit {
        cancel()
    }

    public static func == (lhs: SpeculativePlannerStream, rhs: SpeculativePlannerStream) -> Bool {
        lhs === rhs
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }

    var isCancelled: Bool {
        lock.withLock { state == .cancelled }
    }

    /// Whether the final took the draft as its plan.
    var isTaken: Bool {
        lock.withLock { state == .taken }
    }

    func matches(snapshot: AccessibilitySnapshot?, generation: UInt64?, historyCount: Int) -> Bool {
        guard let snapshot, historyCount == self.historyCount else { return false }
        if let snapshotGeneration, let generation, snapshotGeneration > 0, generation > 0,
           snapshotGeneration != generation {
            return false
        }
        return Self.sameObservation(self.snapshot, snapshot)
    }

    /// The parsed steps, once; nil after a previous take or a cancel.
    func take() -> AsyncThrowingStream<PlannedStep, Error>? {
        lock.withLock {
            guard state == .open else { return nil }
            state = .taken
            return stream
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
    }
}

/// What happened to a planner draft, for the log: counts and reasons, never the words.
public enum PlannerSpeculationEvent: Hashable, Sendable {
    /// A paid draft started. `draft` counts the drafts of this turn, from 1.
    case started(draft: Int, characters: Int)
    /// The final took the draft as its plan.
    case reused
    /// A draft that had started was thrown away before any use.
    case discarded(Reason)

    public enum Reason: String, Hashable, Sendable {
        /// The words changed before the final.
        case changed
        /// The final, or a turn that came before it, said something else.
        case final
        /// The screen or the journal changed since the draft started.
        case screen
        /// The request is no longer one the planner answers whole from this screen, or the final took another route.
        case route
    }

    /// One log line: `speculation started draft=1 chars=42`, `speculation reused`,
    /// `speculation discarded reason=changed`.
    public var logLine: String {
        switch self {
        case let .started(draft, characters): "speculation started draft=\(draft) chars=\(characters)"
        case .reused: "speculation reused"
        case let .discarded(reason): "speculation discarded reason=\(reason.rawValue)"
        }
    }
}

/// Owns the single latest draft for the utterance being spoken.
///
/// - A draft starts only once the partial has stayed the same for `debounce`; a changed partial cancels the wait
///   and the previous HTTP stream before a new one starts.
/// - A partial whose normalized text equals the draft's keeps the draft (Parakeet repeats a partial when it
///   turns stable; restarting would pay the model twice for the same words).
/// - At most `maximumDraftsPerUtterance` calls start per turn, so a long dictation cannot multiply cost. Only the
///   final routing (`candidate`) opens a new turn: a partial that stops being draftable for a moment does not.
actor SpeculativePlannerCoordinator {
    /// How long a partial must stay unchanged before it is worth a model call (orchestrator, 20/12/2026: about
    /// 300 ms; it was 190 ms).
    static let debounce: Duration = .milliseconds(300)
    /// Paid drafts per turn (orchestrator, 20/12/2026; it was 4).
    static let maximumDraftsPerUtterance = 2

    private var revision = UUID()
    private var startTask: Task<Void, Never>?
    private var draft: SpeculativePlannerStream?
    private var pendingText: String?
    private var draftsThisUtterance = 0
    private var report: (@Sendable (PlannerSpeculationEvent) -> Void)?

    /// Drafts started since the coordinator was created (tests and diagnostics).
    private(set) var startedDrafts = 0

    func update(
        prepared: PreparedRoute,
        report: (@Sendable (PlannerSpeculationEvent) -> Void)? = nil,
        clock: SpeculationClock = .continuous,
        maySend: @escaping @Sendable () async -> Bool = { true },
        makeStream: @escaping @Sendable (GenerationRequest, String) -> SpeculativePlannerStream?
    ) {
        self.report = report
        guard case let .planner(request) = prepared.payload else {
            discardDraft(.route)
            return
        }
        let text = Self.normalized(prepared.partialTranscript)
        guard !text.isEmpty else {
            discardDraft(.changed)
            return
        }
        if text == pendingText, startTask != nil || draft?.isCancelled == false {
            return
        }
        discardDraft(.changed)
        guard draftsThisUtterance < Self.maximumDraftsPerUtterance else { return }
        pendingText = text
        let revision = revision
        startTask = Task {
            try? await clock.sleep(Self.debounce)
            // Another application in front by now: its picture stays here, and a plan for this screen has no use.
            guard !Task.isCancelled, await maySend(), !Task.isCancelled else { return }
            self.start(request: request, text: text, revision: revision, makeStream: makeStream)
        }
    }

    /// The draft as a prepared route when it answers exactly this final; otherwise the draft is cancelled and
    /// the caller's prepared route comes back unchanged.
    func candidate(
        matching prepared: PreparedRoute?,
        snapshot: AccessibilitySnapshot?,
        generation: UInt64?,
        historyCount: Int,
        report: (@Sendable (PlannerSpeculationEvent) -> Void)? = nil
    ) -> PreparedRoute? {
        self.report = report
        guard let prepared, let draft, !draft.isCancelled,
              draft.partialText == Self.normalized(prepared.partialTranscript) else {
            endUtterance(.final)
            return prepared
        }
        guard draft.matches(snapshot: snapshot, generation: generation, historyCount: historyCount) else {
            endUtterance(.screen)
            return prepared
        }
        self.draft = nil
        endUtterance(.final)
        return PreparedRoute(
            route: .planner,
            partialTranscript: prepared.partialTranscript,
            includesScreenImage: prepared.includesScreenImage,
            payload: .speculativePlanner(draft)
        )
    }

    /// The partial is not one to draft (another route, a compound request): the draft goes, the turn's count stays.
    func cancel(report: (@Sendable (PlannerSpeculationEvent) -> Void)? = nil) {
        self.report = report
        discardDraft(.route)
    }

    private func start(
        request: GenerationRequest,
        text: String,
        revision: UUID,
        makeStream: @Sendable (GenerationRequest, String) -> SpeculativePlannerStream?
    ) {
        guard self.revision == revision, pendingText == text, draft == nil else { return }
        startTask = nil
        guard let stream = makeStream(request, text) else { return }
        draftsThisUtterance += 1
        startedDrafts += 1
        draft = stream
        report?(.started(draft: draftsThisUtterance, characters: text.count))
    }

    /// Drops the waiting start and the draft; a draft that had started is logged as discarded for `reason`.
    private func discardDraft(_ reason: PlannerSpeculationEvent.Reason) {
        revision = UUID()
        startTask?.cancel()
        startTask = nil
        if let draft, draft.cancel() { report?(.discarded(reason)) }
        draft = nil
        pendingText = nil
    }

    private func endUtterance(_ reason: PlannerSpeculationEvent.Reason) {
        discardDraft(reason)
        draftsThisUtterance = 0
    }

    static func normalized(_ text: String) -> String {
        TextNormalizer.normalize(text)
    }
}
