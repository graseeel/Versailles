import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

// MARK: - Bench-configurable fakes (swap for real Voice/Observer when approved)

/// Observer returning a static snapshot (optionally with a synthetic image or
/// delayed re-observation).
actor BenchObserver: Observer {
    private let snapshot: AccessibilitySnapshot
    private let image: ImagePayload?
    private let reobserveDelay: Duration

    init(
        snapshot: AccessibilitySnapshot = BenchFixtures.snapshot,
        image: ImagePayload? = nil,
        reobserveDelay: Duration = .zero
    ) {
        self.snapshot = snapshot
        self.image = image
        self.reobserveDelay = reobserveDelay
    }

    func beginActiveObservation() async {}
    func endActiveObservation() async {}

    func currentObservation() async throws -> ObservationUpdate {
        ObservationUpdate(snapshot: snapshot, image: image)
    }

    func reobserve(after action: Action) async throws -> ObservationUpdate {
        if reobserveDelay > .zero {
            try await Task.sleep(for: reobserveDelay)
        }
        return ObservationUpdate(snapshot: snapshot, image: image)
    }
}

/// Gate that always allows (latency is measured around it, not decided by it).
actor BenchGate: StepGate {
    private(set) var evaluated = 0
    func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
        evaluated += 1
        return .allow
    }
}

/// Executor with a configurable per-step delay (default zero).
actor BenchExecutor: StepExecutor {
    private let stepDelay: Duration
    private(set) var executed = 0

    init(stepDelay: Duration = .zero) { self.stepDelay = stepDelay }

    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        executed += 1
        let clock = ContinuousClock()
        let start = clock.now
        if stepDelay > .zero {
            try? await Task.sleep(for: stepDelay)
        }
        return ActionExecutionResult(
            step: step,
            outcome: .success,
            duration: start.duration(to: clock.now),
            effectApplied: true
        )
    }

    func resetInterruptState() async {}
    nonisolated func stopMonitoring() {}
}

/// Voice I/O that never speaks; the bench drives transcripts directly.
actor BenchVoice: VoiceIO {
    nonisolated let events: AsyncStream<VoiceEvent>
    private let continuation: AsyncStream<VoiceEvent>.Continuation

    init() {
        let (stream, continuation) = AsyncStream.makeStream(
            of: VoiceEvent.self,
            bufferingPolicy: .bufferingNewest(64)
        )
        self.events = stream
        self.continuation = continuation
    }

    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
}

/// Overlay that drops everything (confirmation auto-approved, unused here).
actor BenchOverlay: Overlay {
    func show(state: AgentState, detail: String?) async {}
    func highlight(_ rect: Rect, style: HighlightStyle) async {}
    func showPointerIntent(at point: Point) async {}
    func requestConfirmation(_ request: ConfirmationRequest) async -> Bool { true }
    func hide() async {}
}

// MARK: - Scripted providers

/// Faithful decision fake: answers ONLY keys present in `request.questions`,
/// with normalized box coordinates in [0,1].
actor BenchDecisionProvider: DecisionProvider {
    nonisolated let id = ProviderID(rawValue: "bench-decision")
    nonisolated let kind = ProviderKind.decision
    nonisolated let displayName = "Bench Decision"
    nonisolated let capabilities: Set<Capability> = [.decisionNoul, .decisionChoice, .decisionScore, .decisionBox, .imageInput]
    nonisolated let limits = DecisionLimits(maxQuestions: 16, contextTokens: 128_000)

    private let delay: Duration
    private(set) var calls = 0

    init(delay: Duration) { self.delay = delay }

    func warmUp() async {}

    func decide(_ request: DecisionRequest) async throws -> DecisionResponse {
        calls += 1
        if delay > .zero { try await Task.sleep(for: delay) }
        var answers: [String: DecisionAnswer] = [:]
        for key in request.questions.keys {
            switch key {
            case "addressed":
                answers[key] = .noul(0.99)
            case "route":
                answers[key] = .choice(key: "local_command", scores: ["local_command": 0.9])
            case "target_box":
                answers[key] = .box(Rect(x: 0.4, y: 0.7, width: 0.12, height: 0.06), confidence: 0.9)
            default:
                answers[key] = .noul(1)
            }
        }
        return DecisionResponse(
            answers: answers,
            usage: DecisionUsage(model: "bench-decision", latency: delay)
        )
    }
}

/// Generator fake streaming one canned plan line per delay tick.
final class BenchGenerator: GeneratorProvider, @unchecked Sendable {
    let id = ProviderID(rawValue: "bench-generator")
    let kind = ProviderKind.generator
    let displayName = "Bench Generator"
    let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]

    private let delay: Duration
    private let plan: String

    init(delay: Duration, plan: String = "click @e12\ndone\n") {
        self.delay = delay
        self.plan = plan
    }

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let delay = self.delay
        let plan = self.plan
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for line in plan.split(separator: "\n", omittingEmptySubsequences: false) {
                        try await Task.sleep(for: delay)
                        continuation.yield(.textDelta(String(line) + "\n"))
                    }
                    continuation.yield(.finished(GenerationUsage(model: "bench-generator", total: delay)))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Counting decorator around the real engine for the `TurnRouter` port.
actor CountingRouter: TurnRouter {
    let inner: TurnRouterEngine
    private(set) var warmUps = 0
    private(set) var speculations = 0
    private(set) var routes = 0

    init(inner: TurnRouterEngine) { self.inner = inner }

    func warmUp() async {
        warmUps += 1
        await inner.warmUp()
    }

    func speculate(transcript: Transcript, context: RoutingContext) async {
        speculations += 1
        _ = await inner.speculate(transcript: transcript, context: context)
    }

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        routes += 1
        return try await inner.route(transcript: transcript, context: context)
    }

    func continuePlanner(transcript: Transcript, context: RoutingContext) async throws -> AsyncThrowingStream<PlannedStep, Error>? {
        try await inner.continuePlanner(transcript: transcript, context: context)
    }
}
