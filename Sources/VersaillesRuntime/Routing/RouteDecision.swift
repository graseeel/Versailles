import Foundation
import VersaillesCore
import VersaillesProviders

/// The four destinations of one addressed turn (ciclo.md §2 step 3).
public enum RouterRouteKind: String, Hashable, Codable, Sendable, CaseIterable {
    /// Instant local command closed by the FastPath.
    case local
    /// One grouped `DecisionRequest`; the answer becomes steps.
    case decision
    /// Open multi-step task via the streaming planner.
    case planner
    /// Nothing happens; the session stays idle or open.
    case ignore
}

extension FastPathRoute {
    /// Maps the FastPath destination onto the turn-router destination.
    public var turnRoute: RouterRouteKind {
        switch self {
        case .local: return .local
        case .decision: return .decision
        case .planner: return .planner
        case .ignore: return .ignore
        }
    }
}

/// Session context the router needs beyond the transcript itself.
public struct RouterSessionContext: Hashable, Sendable {
    /// Whether the follow-up session is open (ciclo.md §2 step 1).
    public var sessionOpen: Bool
    /// Canonical line of the last executed action, when any (`desfaz`, repeats).
    public var lastActionLine: String?
    /// Redacted recent history handed to the planner prompt.
    public var actionHistory: [JournalEntry]
    /// Generation of the observation snapshot, when the producer provides one.
    /// Carried into `StepProvenance.snapshotGeneration` for snapshot-derived steps.
    public var snapshotGeneration: UInt64?
    /// Frame, in global screen points, of the screen image the turn was routed
    /// against (same convention as `ScreenFrame.frameInPoints`). The decision
    /// `target_box` answer is normalized [0,1] relative to this frame; the
    /// router converts it to a global click point only when this frame is
    /// available, and otherwise never clicks (falls back to the planner).
    public var screenImageFrameInPoints: Rect?
    /// Observer metadata for `snapshot`, when the producer provides it. Its
    /// `secureElementIDs`/`hiddenValueElementIDs` sets classify secure fields
    /// for decision-evidence redaction (R6); nil means the decision builder
    /// falls back to its own policy classification of the snapshot alone.
    public var observationMetadata: ObservationMetadata?

    public init(
        sessionOpen: Bool,
        lastActionLine: String? = nil,
        actionHistory: [JournalEntry] = [],
        snapshotGeneration: UInt64? = nil,
        screenImageFrameInPoints: Rect? = nil,
        observationMetadata: ObservationMetadata? = nil
    ) {
        self.sessionOpen = sessionOpen
        self.lastActionLine = lastActionLine
        self.actionHistory = actionHistory
        self.snapshotGeneration = snapshotGeneration
        self.screenImageFrameInPoints = screenImageFrameInPoints
        self.observationMetadata = observationMetadata
    }
}

/// Tunables for the turn router.
public struct TurnRouterConfiguration: Hashable, Sendable {
    /// How long the decision provider may take before the planner fallback fires.
    public var decisionTimeout: Duration
    /// Probability threshold for the speculative "is it addressed to me?" gate
    /// (a probability default of 0.5 — not an utterance fraction; see below).
    public var addressedProbabilityThreshold: Double
    /// Legacy bound for route speculation, consulted ONLY when a caller
    /// supplies an `utteranceFraction` to `speculate(...)`. The utterance
    /// fraction is not measured in production (ciclo.md §2 step 2, B6
    /// decision, 19/12/2026): no producer fills it today, so this is not a
    /// live 75% gate — the field is kept for tests and bench.
    public var routeSpeculationFraction: Double
    /// Legacy bound for the addressed gate, consulted ONLY when a caller
    /// supplies an `utteranceFraction`. Not measured in production (see
    /// `routeSpeculationFraction`); kept for tests and bench, not a live
    /// 50% gate.
    public var addressedFraction: Double

    public init(
        decisionTimeout: Duration = .milliseconds(600),
        addressedProbabilityThreshold: Double = 0.5,
        routeSpeculationFraction: Double = 0.75,
        addressedFraction: Double = 0.5
    ) {
        self.decisionTimeout = decisionTimeout
        self.addressedProbabilityThreshold = addressedProbabilityThreshold
        self.routeSpeculationFraction = min(max(routeSpeculationFraction, 0), 1)
        self.addressedFraction = min(max(addressedFraction, 0), 1)
    }

    public static let `default` = TurnRouterConfiguration()
}

/// Per-stage timings for one routed turn (for bench/LoopLatency, ciclo §5).
public struct RoutingMetrics: Hashable, Sendable {
    /// FastPath evaluation time.
    public var fastPathDuration: Duration = .zero
    /// Decision provider call time (zero when not used).
    public var decisionDuration: Duration = .zero
    /// Planner prompt build time (zero when not used).
    public var plannerPromptDuration: Duration = .zero
    /// Time until the first planned step, when the planner ran.
    public var firstPlannedStepDuration: Duration?
    /// Whether the decision budget expired and the planner took over.
    public var decisionTimedOut: Bool = false
    /// Wall-clock total of `route(...)`.
    public var totalDuration: Duration = .zero
    /// Whether the decision fallback path was taken.
    public var usedPlannerFallback: Bool = false
    /// Whether a prepared route from speculation was reused on the final turn.
    public var reusedSpeculation: Bool = false

    public init() {}
}

/// The outcome of routing one final transcript: steps ready to run, or a
/// streaming plan the coordinator consumes, or nothing.
public enum RouteDecision: Sendable {
    /// Locally closed steps (FastPath or decision-derived).
    case steps([ActionStep], metrics: RoutingMetrics, route: RouterRouteKind)
    /// Streaming planner output; each `PlannedStep` arrives as its line closes.
    case planned(AsyncThrowingStream<PlannedStep, Error>, metrics: RoutingMetrics)
    /// Nothing to do.
    case ignored(metrics: RoutingMetrics)
    /// Could not decide: no decision provider answered in time and no
    /// generator is available (ciclo.md §2 step 3 fallback, "fala que não
    /// conseguiu decidir"). The coordinator speaks `message` and stops.
    case unableToDecide(message: String, metrics: RoutingMetrics)

    /// The route this decision took.
    public var turnRoute: RouterRouteKind {
        switch self {
        case .steps(_, _, let route): return route
        case .planned: return .planner
        case .ignored: return .ignore
        case .unableToDecide: return .ignore
        }
    }

    /// Metrics collected while routing.
    public var metrics: RoutingMetrics {
        switch self {
        case let .steps(_, metrics, _): return metrics
        case let .planned(_, metrics): return metrics
        case let .ignored(metrics): return metrics
        case let .unableToDecide(_, metrics): return metrics
        }
    }
}

/// The port the coordinator (Bontemps) calls. Proposed signature for
/// `docs/arquitetura/notas-2/bontemps.md`; the full form carries the screen
/// image and the speculation returned to the final route.
public protocol ColbertTurnRouter: Sendable {
    /// Routes one final transcript. Never executes anything.
    func route(
        transcript: Transcript,
        snapshot: AccessibilitySnapshot?,
        screenImage: ImagePayload?,
        context: RouterSessionContext,
        speculated: PreparedRoute?
    ) async throws -> RouteDecision

    /// Routes with an explicit screen-image frame (global points), the frame
    /// the decision `target_box` answer is normalized against.
    func route(
        transcript: Transcript,
        snapshot: AccessibilitySnapshot?,
        screenImage: ImagePayload?,
        screenImageFrameInPoints: Rect?,
        context: RouterSessionContext,
        speculated: PreparedRoute?
    ) async throws -> RouteDecision

    /// Speculates over a volatile partial transcript (ciclo.md §2 step 2).
    /// Cheap, synchronous, never executes; returns what is ready so far.
    /// `utteranceFraction` is optional: the fraction of the utterance is NOT
    /// measured (ciclo.md §2 step 2, B6 decision, 19/12/2026) and no
    /// producer fills it today — it exists for tests and bench. `nil` (the
    /// production path) classifies the partial directly, with no 50%/75%
    /// fraction gates.
    func speculate(
        partial: Transcript,
        snapshot: AccessibilitySnapshot?,
        screenImage: ImagePayload?,
        context: RouterSessionContext,
        utteranceFraction: Double?
    ) -> Speculation
}

public extension ColbertTurnRouter {
    /// Routes delegating to the frame-less overload. Implementations that
    /// understand `screenImageFrameInPoints` override this form; the frame
    /// also travels on `RouterSessionContext.screenImageFrameInPoints`.
    func route(
        transcript: Transcript,
        snapshot: AccessibilitySnapshot?,
        screenImage: ImagePayload?,
        screenImageFrameInPoints: Rect?,
        context: RouterSessionContext,
        speculated: PreparedRoute?
    ) async throws -> RouteDecision {
        _ = screenImageFrameInPoints
        return try await route(
            transcript: transcript,
            snapshot: snapshot,
            screenImage: screenImage,
            context: context,
            speculated: speculated
        )
    }

    /// Compatibility form used before the screen image and prepared route were explicit.
    func route(
        transcript: Transcript,
        snapshot: AccessibilitySnapshot?,
        context: RouterSessionContext
    ) async throws -> RouteDecision {
        try await route(
            transcript: transcript,
            snapshot: snapshot,
            screenImage: nil,
            context: context,
            speculated: nil
        )
    }

    /// Compatibility form used before the screen image and utterance fraction were explicit.
    func speculate(
        partial: Transcript,
        snapshot: AccessibilitySnapshot?,
        context: RouterSessionContext
    ) -> Speculation {
        speculate(
            partial: partial,
            snapshot: snapshot,
            screenImage: nil,
            context: context,
            utteranceFraction: nil
        )
    }
}

/// The verdict of one partial-transcript speculation.
public enum Speculation: Hashable, Sendable {
    /// Not enough of the utterance yet (or the fraction has not been reached).
    case pending
    /// Addressed gate on an uncertain partial: addressed probability and its
    /// verdict (no utterance fraction is measured; see `ColbertTurnRouter`).
    case addressed(probability: Double, isAddressed: Bool)
    /// The probable route, with its prepared payload.
    case probableRoute(PreparedRoute)
    /// Nothing will come of this turn (trivial fragment / not addressed).
    case ignore
}

/// A route prepared from a partial transcript, ready to fire on the final.
///
/// The payload is reusable only when the final transcript equals
/// `partialTranscript` under normalized exact equality and the
/// screen-image availability is unchanged (RT3b): payloads embed partial
/// text (typed text, decision utterance, planner prompt), so completing
/// the last partial token is NOT safe. That strict check prevents a prompt
/// or decision batch built on a fragment from silently dropping the end of
/// the user's sentence.
public struct PreparedRoute: Hashable, Sendable {
    /// Payload pre-built from the partial transcript.
    public enum Payload: Hashable, Sendable {
        /// FastPath already closed this locally (steps ready when the final matches).
        case local([Action])
        /// A decision batch is pre-built; send it and map the answer to steps.
        case decision(DecisionRequest)
        /// A planner prompt is pre-built; start generation with it on the final.
        case planner(GenerationRequest)
    }

    /// The FastPath route this payload belongs to.
    public var route: RouterRouteKind
    /// The partial transcript text used to build the payload.
    public var partialTranscript: String
    /// Whether the partial was a stop/pause command.
    public var stop: Bool
    /// Whether a screen image was embedded in the prepared payload.
    public var includesScreenImage: Bool
    /// The prepared payload itself.
    public var payload: Payload

    public init(
        route: RouterRouteKind,
        partialTranscript: String,
        stop: Bool = false,
        includesScreenImage: Bool = false,
        payload: Payload
    ) {
        self.route = route
        self.partialTranscript = partialTranscript
        self.stop = stop
        self.includesScreenImage = includesScreenImage
        self.payload = payload
    }
}
