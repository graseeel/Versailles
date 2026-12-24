import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// Faithful decision fake: only answers keys present in `request.questions`.
private actor FaithfulDecisionProvider: DecisionProvider {
    nonisolated let id = ProviderID(rawValue: "faithful-decision")
    nonisolated let kind = ProviderKind.decision
    nonisolated let displayName = "Faithful Decision"
    nonisolated let capabilities: Set<Capability> = [.decisionNoul, .decisionChoice, .decisionBox, .imageInput]
    nonisolated let limits = DecisionLimits(maxQuestions: 16, contextTokens: 128_000)

    private let answers: [String: DecisionAnswer]
    private(set) var recorded: [DecisionRequest] = []

    init(answers: [String: DecisionAnswer]) {
        self.answers = answers
    }

    func warmUp() async {}

    func decide(_ request: DecisionRequest) async throws -> DecisionResponse {
        recorded.append(request)
        var out: [String: DecisionAnswer] = [:]
        for key in request.questions.keys {
            if let answer = answers[key] {
                out[key] = answer
            }
        }
        return DecisionResponse(
            answers: out,
            usage: DecisionUsage(model: "faithful", latency: .zero)
        )
    }

    func recordedRequests() -> [DecisionRequest] { recorded }
}

/// Controllable portable clock for `TurnRouterEngine.decisionClock`.
/// Lets timeout tests wait until the race timer is armed, assert the exact
/// budget requested, and fire it deterministically with zero wall-clock sleep.
private final class ManualDecisionClock: @unchecked Sendable {
    private struct Sleeper {
        let id: UInt64
        let deadline: Duration
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var currentTime: Duration = .zero
    private var nextID: UInt64 = 1
    private var sleepers: [Sleeper] = []
    private var cancelledBeforeInstall: Set<UInt64> = []
    private var requestedBudgets: [Duration] = []
    private var sleepArmedWaiters: [CheckedContinuation<Duration, Never>] = []

    var routerClock: RouterClock {
        RouterClock(
            now: { self.now() },
            sleep: { duration in try await self.sleep(for: duration) }
        )
    }

    func now() -> Duration {
        lock.lock()
        defer { lock.unlock() }
        return currentTime
    }

    func pendingSleeperCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return sleepers.count
    }

    func waitUntilSleeping() async -> Duration {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let first = requestedBudgets.first {
                lock.unlock()
                continuation.resume(returning: first)
            } else {
                sleepArmedWaiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func advance(by delta: Duration) {
        let due: [CheckedContinuation<Void, any Error>]
        lock.lock()
        currentTime += delta
        var remaining: [Sleeper] = []
        var ready: [CheckedContinuation<Void, any Error>] = []
        for sleeper in sleepers {
            if sleeper.deadline <= currentTime {
                ready.append(sleeper.continuation)
            } else {
                remaining.append(sleeper)
            }
        }
        sleepers = remaining
        due = ready
        lock.unlock()
        for continuation in due {
            continuation.resume()
        }
    }

    private func allocateID() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        let id = nextID
        nextID += 1
        return id
    }

    private func sleep(for duration: Duration) async throws {
        let id = allocateID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let cancelNow: Bool
                let waiters: [CheckedContinuation<Duration, Never>]
                lock.lock()
                requestedBudgets.append(duration)
                waiters = sleepArmedWaiters
                sleepArmedWaiters.removeAll()
                if cancelledBeforeInstall.remove(id) != nil {
                    cancelNow = true
                } else {
                    sleepers.append(Sleeper(id: id, deadline: currentTime + duration, continuation: continuation))
                    cancelNow = false
                }
                lock.unlock()
                for waiter in waiters {
                    waiter.resume(returning: duration)
                }
                if cancelNow {
                    continuation.resume(throwing: CancellationError())
                }
            }
        } onCancel: {
            let target: CheckedContinuation<Void, any Error>?
            lock.lock()
            if let index = sleepers.firstIndex(where: { $0.id == id }) {
                target = sleepers.remove(at: index).continuation
            } else {
                cancelledBeforeInstall.insert(id)
                target = nil
            }
            lock.unlock()
            target?.resume(throwing: CancellationError())
        }
    }
}

/// Controllable decision fake that waits on an explicit gate and returns a
/// scripted response when released (zero wall-clock sleeps).
private actor GatedDecisionProvider: DecisionProvider {
    nonisolated let id = ProviderID(rawValue: "gated-decision")
    nonisolated let kind = ProviderKind.decision
    nonisolated let displayName = "Gated Decision"
    nonisolated let capabilities: Set<Capability> = [.decisionNoul, .decisionChoice, .decisionBox, .imageInput]
    nonisolated let limits = DecisionLimits(maxQuestions: 16, contextTokens: 128_000)

    private let response: DecisionResponse
    private var entered = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    init(response: DecisionResponse) {
        self.response = response
    }

    func warmUp() async {}

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    func release() {
        released = true
        let pending = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in pending { waiter.resume() }
    }

    func decide(_ request: DecisionRequest) async throws -> DecisionResponse {
        entered = true
        let pendingEntered = enteredWaiters
        enteredWaiters.removeAll()
        for waiter in pendingEntered { waiter.resume() }

        if !released {
            await withCheckedContinuation { releaseWaiters.append($0) }
        }
        return response
    }
}

/// Stubborn decision fake that ignores Task cancellation and stays blocked
/// until the test explicitly releases it after asserting abandonment (RT2).
private actor StubbornDecisionProvider: DecisionProvider {
    nonisolated let id = ProviderID(rawValue: "stubborn-decision")
    nonisolated let kind = ProviderKind.decision
    nonisolated let displayName = "Stubborn Decision"
    nonisolated let capabilities: Set<Capability> = [.decisionNoul, .decisionChoice]
    nonisolated let limits = DecisionLimits(maxQuestions: 16, contextTokens: 128_000)

    private var entered = false
    private var finished = false
    private var released = false
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
    private var finishedWaiters: [CheckedContinuation<Void, Never>] = []

    func warmUp() async {}

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { enteredWaiters.append($0) }
    }

    /// Whether `decide` has run to completion. Read immediately after `route`
    /// returns while the provider is still gated: strictly causal proof that
    /// the router abandoned it before completion, with zero wall-clock bound.
    func hasFinished() -> Bool { finished }

    func release() {
        released = true
        let pending = releaseWaiters
        releaseWaiters.removeAll()
        for waiter in pending { waiter.resume() }
    }

    func waitUntilFinished() async {
        if finished { return }
        await withCheckedContinuation { finishedWaiters.append($0) }
    }

    func decide(_ request: DecisionRequest) async throws -> DecisionResponse {
        entered = true
        let pendingEntered = enteredWaiters
        enteredWaiters.removeAll()
        for waiter in pendingEntered { waiter.resume() }

        // Intentionally ignores Task cancellation until the test releases the gate.
        if !released {
            await withCheckedContinuation { releaseWaiters.append($0) }
        }
        finished = true
        let pendingFinished = finishedWaiters
        finishedWaiters.removeAll()
        for waiter in pendingFinished { waiter.resume() }
        return DecisionResponse(
            answers: ["route": .choice(key: "agent_task", scores: ["agent_task": 1.0])],
            usage: DecisionUsage(model: "stubborn", latency: .zero)
        )
    }
}

/// Thread-safe collector for `DecisionCallReport` callbacks in tests.
private final class DecisionReportLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [DecisionCallReport] = []

    func append(_ report: DecisionCallReport) {
        lock.lock()
        entries.append(report)
        lock.unlock()
    }

    func all() -> [DecisionCallReport] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }
}

/// Decision batch, fallback, local-only, timeout, port, and cancellation tests.
@Suite("TurnRouterDecision", .timeLimit(.minutes(5)))
struct TurnRouterDecisionTests {
    private func snapshotWithButton() -> AccessibilitySnapshot {
        RoutingFixtures.snapshot(named: "mail-compose-pt") ?? AccessibilitySnapshot(
            app: AppRef(name: "Mail", pid: 1), elements: [], capturedAt: Date()
        )
    }

    private func sampleScreenImage() -> ImagePayload {
        ImagePayload(
            data: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
            mimeType: "image/png",
            pixelWidth: 320,
            pixelHeight: 240
        )
    }

    @Test func decisionBatchAnswersBecomeStepsInOneCall() async throws {
        let snapshot = snapshotWithButton()
        let image = sampleScreenImage()
        // Faithful fake: returns `target_box` ONLY if the router actually asked for it (RT1).
        let provider = FaithfulDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
            "target_visible": .noul(0.97),
            "target_box": .box(Rect(x: 0.1, y: 0.2, width: 0.2, height: 0.1), confidence: 0.9),
        ])
        let router = TurnRouterEngine(decisionProvider: provider)
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshot,
            screenImage: image,
            screenImageFrameInPoints: Rect(x: 0, y: 0, width: 800, height: 600),
            context: RouterSessionContext(sessionOpen: true),
            speculated: nil
        )
        guard case let .steps(steps, metrics, route) = decision else {
            Issue.record("esperado steps de decisão, veio \(decision.turnRoute.rawValue)")
            return
        }
        #expect(route == .decision)
        #expect(steps.count == 1)
        if let first = steps.first {
            #expect(try first.action.line.hasPrefix("click"))
            #expect(first.origin == .planner)   // Review item E1: the model chose the target from the screen
        }
        #expect(metrics.decisionDuration >= .zero)

        let recorded = await provider.recordedRequests()
        #expect(recorded.count == 1) // one grouped call, never one per question
        let request = try #require(recorded.first)
        #expect(request.questions["addressed"] != nil)
        #expect(request.questions["route"] != nil)
        #expect(request.questions["target_box"] != nil)
        #expect(request.evidence.contains { $0.key == "utterance" && $0.value == .text("acha o botão de enviar") })
        #expect(request.evidence.contains { $0.key == "snapshot" })
        #expect(request.evidence.contains { $0.key == "screen_img" })
    }

    @Test func normalizedBoxConvertsToGlobalPointOnOffsetSecondaryDisplay() async throws {
        // Urgent: frame (-1920, 0, 1920, 1080) — center (0.5, 0.5) must
        // land at (-960, 540), never at the normalized point (0.5, 0.5).
        let provider = FaithfulDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
            "target_visible": .noul(0.97),
            "target_box": .box(Rect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), confidence: 0.9),
        ])
        let router = TurnRouterEngine(decisionProvider: provider)
        let frame = Rect(x: -1920, y: 0, width: 1920, height: 1080)
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshotWithButton(),
            screenImage: sampleScreenImage(),
            screenImageFrameInPoints: frame,
            context: RouterSessionContext(sessionOpen: true),
            speculated: nil
        )
        guard case let .steps(steps, _, route) = decision, route == .decision, steps.count == 1,
              case let .click(target, _, _) = steps[0].action, case let .point(point) = target else {
            Issue.record("esperado clique de decisão, veio \(decision.turnRoute.rawValue)")
            return
        }
        #expect(point.x == -960)
        #expect(point.y == 540)
        #expect(steps[0].provenance != nil)
    }

    @Test func normalizedBoxConvertsAt2xScale() async throws {
        // Urgent, scale 2x: 2880×1800 px frame in 1440×900 points.
        // Normalized center (0.25, 0.5) -> (360, 450) points, not pixels.
        let provider = FaithfulDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
            "target_visible": .noul(0.97),
            "target_box": .box(Rect(x: 0.2, y: 0.45, width: 0.1, height: 0.1), confidence: 0.9),
        ])
        let router = TurnRouterEngine(decisionProvider: provider)
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshotWithButton(),
            screenImage: sampleScreenImage(),
            screenImageFrameInPoints: Rect(x: 0, y: 0, width: 1440, height: 900),
            context: RouterSessionContext(sessionOpen: true),
            speculated: nil
        )
        guard case let .steps(steps, _, route) = decision, route == .decision, steps.count == 1,
              case let .click(target, _, _) = steps[0].action, case let .point(point) = target else {
            Issue.record("esperado clique de decisão, veio \(decision.turnRoute.rawValue)")
            return
        }
        #expect(point.x == 360)
        #expect(point.y == 450)
    }

    @Test func localCommandWithoutFrameNeverClicksAndFallsBackToPlanner() async throws {
        // Urgent: frame nil + located box -> planner, never a blind click.
        let provider = FaithfulDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
            "target_visible": .noul(0.97),
            "target_box": .box(Rect(x: 0.1, y: 0.2, width: 0.2, height: 0.1), confidence: 0.9),
        ])
        let generator = FakeGeneratorProvider(events: [
            .textDelta("click @e12\ndone\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = TurnRouterEngine(decisionProvider: provider, generator: generator)
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshotWithButton(),
            screenImage: sampleScreenImage(),
            screenImageFrameInPoints: nil,
            context: RouterSessionContext(sessionOpen: true),
            speculated: nil
        )
        guard case .planned = decision else {
            Issue.record("esperado planner sem frame, veio \(decision.turnRoute.rawValue)")
            return
        }
    }

    @Test func invalidNormalizedBoxFallsBackToPlanner() async throws {
        // RT1b: NaN box from a non-conforming provider -> planner, never a click.
        let provider = FaithfulDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
            "target_visible": .noul(0.97),
            "target_box": .box(Rect(x: .nan, y: 0.2, width: 0.2, height: 0.1), confidence: 0.9),
        ])
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = TurnRouterEngine(decisionProvider: provider, generator: generator)
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshotWithButton(),
            screenImage: sampleScreenImage(),
            screenImageFrameInPoints: Rect(x: 0, y: 0, width: 800, height: 600),
            context: RouterSessionContext(sessionOpen: true),
            speculated: nil
        )
        guard case .planned = decision else {
            Issue.record("esperado planner com caixa inválida, veio \(decision.turnRoute.rawValue)")
            return
        }
    }

    @Test func providerSpontaneousCancelledFallsBackInsteadOfThrowing() async throws {
        // RT2b: `.cancelled` from the provider with a live caller -> fallback.
        let provider = FakeDecisionProvider(failure: .cancelled)
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = TurnRouterEngine(decisionProvider: provider, generator: generator)
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshotWithButton(),
            context: RouterSessionContext(sessionOpen: true)
        )
        guard case .planned = decision else {
            Issue.record("esperado fallback planner, veio \(decision.turnRoute.rawValue)")
            return
        }
    }

    @Test func plannerFallbackWithoutSnapshotDoesNotClaimFallback() async throws {
        // RT6b: provider fails + generator present + snapshot nil -> flag off.
        let provider = FakeDecisionProvider(failure: .network("down"))
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = TurnRouterEngine(decisionProvider: provider, generator: generator)
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("Versailles, manda um e-mail para o time"),
            snapshot: nil,
            context: RouterSessionContext(sessionOpen: true)
        )
        guard case let .unableToDecide(_, metrics) = decision else {
            Issue.record("esperado unableToDecide, veio \(decision.turnRoute.rawValue)")
            return
        }
        #expect(!metrics.usedPlannerFallback)
    }

    @Test func plannerReceivesScreenImageOnlyWhenGeneratorSupportsImageInput() async throws {
        // image extra: planner prompt carries the screen image iff the
        // generator advertises `.imageInput`, on the final route.
        let snapshot = snapshotWithButton()
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = TurnRouterEngine(generator: generator)
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("manda um e-mail para o time"),
            snapshot: snapshot,
            screenImage: sampleScreenImage(),
            screenImageFrameInPoints: Rect(x: 0, y: 0, width: 800, height: 600),
            context: RouterSessionContext(sessionOpen: true),
            speculated: nil
        )
        guard case .planned = decision else {
            Issue.record("esperado planned, veio \(decision.turnRoute.rawValue)")
            return
        }
        let request = try #require(generator.recordedRequests().first)
        #expect(request.messages.contains { message in
            message.content.contains { part in
                if case .image = part { return true }
                return false
            }
        })

        // Text-only generator: same turn, image is withheld.
        let textOnly = FakeGeneratorProvider(
            capabilities: [.textInput, .textGeneration, .streamingOutput],
            fallbackEvents: [
                .textDelta("done\n"),
                .finished(GenerationUsage(model: "fake", total: .zero)),
            ]
        )
        let textRouter = TurnRouterEngine(generator: textOnly)
        _ = try await textRouter.route(
            transcript: RoutingFixtures.transcript("manda um e-mail para o time"),
            snapshot: snapshot,
            screenImage: sampleScreenImage(),
            screenImageFrameInPoints: Rect(x: 0, y: 0, width: 800, height: 600),
            context: RouterSessionContext(sessionOpen: true),
            speculated: nil
        )
        let textRequest = try #require(textOnly.recordedRequests().first)
        #expect(!textRequest.messages.contains { message in
            message.content.contains { part in
                if case .image = part { return true }
                return false
            }
        })
    }

    @Test func loopPortForwardsSessionOpenForFollowUps() async throws {
        // RT4b probe 1: same utterance via the port with sessionOpen routes local.
        let portRouter: any TurnRouter = TurnRouterEngine()
        let context = RoutingContext(
            snapshot: snapshotWithButton(),
            sessionOpen: true
        )
        let turnRoute = try await portRouter.route(
            transcript: RoutingFixtures.transcript("abre o Safari"),
            context: context
        )
        guard case .local = turnRoute else {
            Issue.record("esperado .local pela porta com sessão aberta, veio \(turnRoute)")
            return
        }
    }

    @Test func plannedStepsCarryContextSnapshotGeneration() async throws {
        // image extra (1): makePlanned forwards context.snapshotGeneration
        // to the parser; every planned step carries it. Absent generation
        // (nil context) stays the explicit generation-unaware marker 0 —
        // coordinator freshness validation rejects/skips it fail-closed.
        let generator = FakeGeneratorProvider(events: [
            .textDelta("click @e12\ndone\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = TurnRouterEngine(generator: generator)
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("manda um e-mail para o time"),
            snapshot: snapshotWithButton(),
            screenImage: nil,
            context: RouterSessionContext(sessionOpen: true, snapshotGeneration: 42),
            speculated: nil
        )
        guard case let .planned(stream, _) = decision else {
            Issue.record("esperado planned, veio \(decision.turnRoute.rawValue)")
            return
        }
        var generations: [UInt64] = []
        for try await step in stream {
            if case let .action(actionStep) = step {
                generations.append(actionStep.provenance?.snapshotGeneration ?? .max)
            }
        }
        #expect(generations == [42])

        // Absent generation: marker 0, never a fabricated real generation.
        let bareGenerator = FakeGeneratorProvider(events: [
            .textDelta("click @e12\ndone\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let bareRouter = TurnRouterEngine(generator: bareGenerator)
        let bareDecision = try await bareRouter.route(
            transcript: RoutingFixtures.transcript("manda um e-mail para o time"),
            snapshot: snapshotWithButton(),
            screenImage: nil,
            context: RouterSessionContext(sessionOpen: true),
            speculated: nil
        )
        guard case let .planned(bareStream, _) = bareDecision else {
            Issue.record("esperado planned sem geração, veio \(bareDecision.turnRoute.rawValue)")
            return
        }
        var bareGenerations: [UInt64] = []
        for try await step in bareStream {
            if case let .action(actionStep) = step {
                bareGenerations.append(actionStep.provenance?.snapshotGeneration ?? .max)
            }
        }
        #expect(bareGenerations == [0])
    }

    @Test func imageFilteredByCapabilityInDecisionButKeptInPlannerFallback() async throws {
        // image extra (2): a decision provider without `.imageInput` never
        // receives the screen image nor a box question; the planner fallback
        // still gets it (image-capable generator).
        let textOnlyDecision = FakeDecisionProvider(
            answers: [
                "addressed": .noul(0.99),
                "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
            ],
            capabilities: [.decisionNoul, .decisionChoice]
        )
        let generator = FakeGeneratorProvider(events: [
            .textDelta("click @e12\ndone\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = TurnRouterEngine(decisionProvider: textOnlyDecision, generator: generator)
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshotWithButton(),
            screenImage: sampleScreenImage(),
            screenImageFrameInPoints: Rect(x: 0, y: 0, width: 800, height: 600),
            context: RouterSessionContext(sessionOpen: true),
            speculated: nil
        )
        guard case .planned = decision else {
            Issue.record("esperado fallback planner, veio \(decision.turnRoute.rawValue)")
            return
        }
        let decisionRequest = try #require(await textOnlyDecision.recordedRequests().first)
        #expect(!decisionRequest.evidence.contains { $0.key == "screen_img" })
        #expect(decisionRequest.questions["target_box"] == nil)

        let plannerRequest = try #require(generator.recordedRequests().first)
        #expect(plannerRequest.messages.contains { message in
            message.content.contains { part in
                if case .image = part { return true }
                return false
            }
        })
    }

    @Test func localStepsCarrySnapshotProvenance() async throws {
        // FastPath steps derived from a snapshot carry provenance.
        let router = TurnRouterEngine()
        guard let snapshot = RoutingFixtures.snapshot(named: "notes-editor") else {
            Issue.record("fixture notes-editor ausente")
            return
        }
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("Versailles, digita Enviar"),
            snapshot: snapshot,
            screenImage: nil,
            context: RouterSessionContext(sessionOpen: true, snapshotGeneration: 7),
            speculated: nil
        )
        guard case let .steps(steps, _, route) = decision, route == .local, !steps.isEmpty else {
            Issue.record("esperado steps locais, veio \(decision.turnRoute.rawValue)")
            return
        }
        #expect(steps.allSatisfy { $0.provenance != nil })
        #expect(steps.first?.provenance?.snapshotGeneration == 7)
    }

    /// A text model puts it in other words. With none, what somebody is to be told is typed as it was said.
    @Test func whatIsToldIsTypedOnlyWithNoTextModel() async throws {
        let snapshot = RoutingFixtures.snapshot(named: "notes-editor"), context = RouterSessionContext(sessionOpen: true)
        let transcript = RoutingFixtures.transcript("Versailles, escreve pra ela que eu chego tarde")
        let alone = try await TurnRouterEngine().route(transcript: transcript, snapshot: snapshot, screenImage: nil, context: context, speculated: nil)
        if case let .steps(steps, _, _) = alone {
            #expect(steps.map(\.action) == [.typeText(text: "Eu chego tarde", into: nil)])
        } else { Issue.record("\(alone.turnRoute.rawValue)") }
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))])
        let written = try await TurnRouterEngine(generator: generator).route(transcript: transcript, snapshot: snapshot, screenImage: nil, context: context, speculated: nil)
        guard case .planned = written else { Issue.record("\(written.turnRoute.rawValue)"); return }
    }

    @Test func localCommandWithoutBoxFallsBackToPlannerNotEmptySteps() async throws {
        let snapshot = snapshotWithButton()
        // Faithful fake: no image passed -> target_box is NOT asked -> no box answer (RT1).
        let provider = FaithfulDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
        ])
        let generator = FakeGeneratorProvider(events: [
            .textDelta("click @e12\ndone\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = TurnRouterEngine(decisionProvider: provider, generator: generator)
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshot,
            context: RouterSessionContext(sessionOpen: true)
        )
        guard case let .planned(stream, _) = decision else {
            Issue.record("esperado planner quando local_command não tem target_box, veio \(decision.turnRoute.rawValue)")
            return
        }
        var actionCount = 0
        for try await step in stream {
            if case .action = step { actionCount += 1 }
        }
        #expect(actionCount == 1)

        let recorded = await provider.recordedRequests()
        #expect(recorded.first?.questions["target_box"] == nil)
    }

    @Test func addressedBelowConfiguredThresholdIgnores() async throws {
        let provider = FaithfulDecisionProvider(answers: [
            "addressed": .noul(0.65), // below 0.7 threshold, above hardcoded 0.5 (RT5)
            "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
            "target_visible": .noul(0.97),
            "target_box": .box(Rect(x: 0.1, y: 0.2, width: 0.2, height: 0.1), confidence: 0.9),
        ])
        let router = TurnRouterEngine(
            configuration: TurnRouterConfiguration(addressedProbabilityThreshold: 0.7),
            decisionProvider: provider
        )
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshotWithButton(),
            screenImage: sampleScreenImage(),
            context: RouterSessionContext(sessionOpen: true),
            speculated: nil
        )
        #expect(decision.turnRoute == .ignore)
    }

    @Test func decisionTimeoutFallsBackToPlanner() async throws {
        let snapshot = snapshotWithButton()
        // Provider latency is 400x the 5 ms budget (was 50 ms = 10x). The
        // fake sleeps cancellably, so widening costs nothing when the
        // timeout works — the race gate cancels it at ~5 ms — but it keeps
        // slow/loaded CI schedulers from ever letting the provider win
        // merely because the timer task started late. A router that ignored
        // `decisionTimeout` would wait the full 2 s and fail
        // `decisionTimedOut` below.
        let slow = FakeDecisionProvider(
            answers: ["route": .choice(key: "local_command", scores: [:])],
            latency: .seconds(2)
        )
        let generator = FakeGeneratorProvider(events: [
            .textDelta("click @e12\n"),
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = TurnRouterEngine(
            configuration: TurnRouterConfiguration(decisionTimeout: .milliseconds(5)),
            decisionProvider: slow,
            generator: generator
        )
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshot,
            context: RouterSessionContext(sessionOpen: true)
        )
        guard case let .planned(stream, metrics) = decision else {
            Issue.record("esperado fallback planner, veio \(decision.turnRoute.rawValue)")
            return
        }
        #expect(metrics.decisionTimedOut)
        #expect(metrics.usedPlannerFallback)
        var kinds: [String] = []
        for try await step in stream {
            switch step {
            case .action: kinds.append("action")
            case let .control(control):
                if case .done = control { kinds.append("done") } else { kinds.append("ask") }
            case .answering: break
            case .lineError: kinds.append("error")
            }
        }
        #expect(kinds == ["action", "done"])
    }

    @Test func defaultDecisionTimeoutIsOneSecond() {
        // Raised from 600 ms so real Jev screenshot calls (max 825 ms
        // observed historically, p95 ~459 ms) do not prematurely fall back.
        #expect(TurnRouterConfiguration.default.decisionTimeout == .milliseconds(1000))
    }

    /// Fake clock: nothing answers, and the text model takes over when the wait of that provider ends.
    @Test(.timeLimit(.minutes(5)), arguments: [
        ("https://api.typesafe.ai/v1", 1000), ("https://api.quebragalho.dev/v1", 2500),
        ("https://opencode.ai/inference/systemone/v1", 2500), ("gemini", 2500),
    ])
    func theDecisionWaitDependsOnWhoAnswers(address: String, milliseconds: Int) async throws {
        let transport = StubTransport { _ in
            try await Task.sleep(for: .seconds(60))
            throw VersaillesError.timeout
        }
        let provider: any DecisionProvider = address == "gemini"
            ? GeminiDecisionProvider(configuration: .init(apiKey: Secret("fake-key-for-tests")), transport: transport)
            : JevDecisionProvider(configuration: .init(
                baseURL: try #require(URL(string: address)), apiKey: Secret("fake-key-for-tests")), transport: transport)
        let clock = ManualDecisionClock()
        var router = TurnRouterEngine(decisionProvider: provider, generator: FakeGeneratorProvider(events: [
            .textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero)),
        ]))
        router.decisionClock = clock.routerClock
        let engine = router
        let snapshot = snapshotWithButton()
        let turn = Task {
            try await engine.route(transcript: RoutingFixtures.transcript("acha o botão de enviar"), snapshot: snapshot,
                                   context: RouterSessionContext(sessionOpen: true))
        }
        #expect(await clock.waitUntilSleeping() == .milliseconds(milliseconds))
        clock.advance(by: .milliseconds(milliseconds - 1))
        #expect(clock.pendingSleeperCount() == 1)
        clock.advance(by: .milliseconds(1))
        guard case let .planned(_, metrics) = try await turn.value else {
            Issue.record("expected the text model")
            return
        }
        #expect(metrics.decisionTimedOut)
        #expect(metrics.decisionDuration == .milliseconds(milliseconds))
    }

    @Test(.timeLimit(.minutes(5)))
    func defaultDecisionTimeoutAllowsSlowImageDecisionAboveLegacy600ms() async throws {
        // Zero-network, injectable-clock proof that a screenshot decision taking
        // 825 ms (above the legacy 600 ms cap, inside the new 1000 ms budget)
        // succeeds without falling back to the planner.
        let manualClock = ManualDecisionClock()
        let gated = GatedDecisionProvider(response: DecisionResponse(
            answers: [
                "addressed": .noul(0.99),
                "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
                "target_visible": .noul(0.97),
                // On "Enviar": with a text model, only a known element is clicked.
                "target_box": .box(Rect(x: 0, y: 0, width: 0.006, height: 0.01), confidence: 0.9),
            ],
            usage: DecisionUsage(model: "gated", latency: .zero)
        ))
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        var router = TurnRouterEngine(
            configuration: .default,
            decisionProvider: gated,
            generator: generator
        )
        router.decisionClock = manualClock.routerClock

        let snapshot = snapshotWithButton()
        let image = sampleScreenImage()
        let routeTask = Task {
            try await router.route(
                transcript: RoutingFixtures.transcript("acha o botão de enviar"),
                snapshot: snapshot,
                screenImage: image,
                screenImageFrameInPoints: Rect(x: 0, y: 0, width: 1280, height: 800),
                context: RouterSessionContext(sessionOpen: true),
                speculated: nil
            )
        }

        await gated.waitUntilEntered()
        let requestedBudget = await manualClock.waitUntilSleeping()
        #expect(requestedBudget == .milliseconds(1000))

        // Advance past the old 600 ms budget and up to the historical max (825 ms).
        manualClock.advance(by: .milliseconds(825))
        #expect(manualClock.pendingSleeperCount() == 1)
        await gated.release()

        let decision = try await routeTask.value
        guard case let .steps(steps, metrics, route) = decision else {
            Issue.record("esperado steps de decisão aos 825 ms, veio \(decision.turnRoute.rawValue)")
            return
        }
        #expect(route == .decision)
        #expect(steps.count == 1)
        #expect(metrics.decisionDuration == .milliseconds(825))
        #expect(!metrics.decisionTimedOut)
        #expect(!metrics.usedPlannerFallback)
    }

    @Test(.timeLimit(.minutes(5)))
    func defaultDecisionTimeoutExpiresAtExactlyOneSecondWithInjectedClock() async throws {
        // Zero-network, injectable-clock proof that the default budget stays
        // armed at 999 ms and abandons a stubborn provider at exactly 1000 ms.
        let manualClock = ManualDecisionClock()
        let stubborn = StubbornDecisionProvider()
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        var router = TurnRouterEngine(
            configuration: .default,
            decisionProvider: stubborn,
            generator: generator
        )
        router.decisionClock = manualClock.routerClock

        let snapshot = snapshotWithButton()
        let routeTask = Task {
            try await router.route(
                transcript: RoutingFixtures.transcript("acha o botão de enviar"),
                snapshot: snapshot,
                context: RouterSessionContext(sessionOpen: true)
            )
        }

        await stubborn.waitUntilEntered()
        let requestedBudget = await manualClock.waitUntilSleeping()
        #expect(requestedBudget == .milliseconds(1000))

        manualClock.advance(by: .milliseconds(999))
        #expect(manualClock.pendingSleeperCount() == 1)
        #expect(!(await stubborn.hasFinished()))

        manualClock.advance(by: .milliseconds(1))
        let decision: RouteDecision
        do {
            decision = try await routeTask.value
        } catch {
            await stubborn.release()
            await stubborn.waitUntilFinished()
            throw error
        }
        let providerFinishedAtReturn = await stubborn.hasFinished()
        await stubborn.release()
        await stubborn.waitUntilFinished()

        guard case let .planned(_, metrics) = decision else {
            Issue.record("esperado fallback planner aos 1000 ms, veio \(decision.turnRoute.rawValue)")
            return
        }
        #expect(!providerFinishedAtReturn)
        #expect(metrics.decisionDuration == .milliseconds(1000))
        #expect(metrics.decisionTimedOut)
        #expect(metrics.usedPlannerFallback)
    }

    @Test(.timeLimit(.minutes(5)))
    func decisionTimeoutAbandonsStubbornProviderThatIgnoresCancellation() async throws {
        // RT2: driven entirely by an injected clock and an explicit gate on the
        // stubborn provider, with zero wall-clock sleeps or ratio bounds:
        //   1. the provider actually entered `decide` and stays blocked ignoring
        //      cancellation until the test releases it after `route` returns;
        //   2. the timeout timer requested the exact configured budget (50 ms);
        //   3. advancing the injected clock by 50 ms makes `route` return while
        //      `hasFinished() == false`, with `decisionDuration == 50 ms`,
        //      `decisionTimedOut == true`, and `usedPlannerFallback == true`.
        let budget = Duration.milliseconds(50)
        let manualClock = ManualDecisionClock()
        let stubborn = StubbornDecisionProvider()
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        var router = TurnRouterEngine(
            configuration: TurnRouterConfiguration(decisionTimeout: budget),
            decisionProvider: stubborn,
            generator: generator
        )
        router.decisionClock = manualClock.routerClock

        let snapshot = snapshotWithButton()
        let routeTask = Task {
            try await router.route(
                transcript: RoutingFixtures.transcript("acha o botão de enviar"),
                snapshot: snapshot,
                context: RouterSessionContext(sessionOpen: true)
            )
        }

        await stubborn.waitUntilEntered()
        let requestedBudget = await manualClock.waitUntilSleeping()
        #expect(requestedBudget == budget)
        #expect(!(await stubborn.hasFinished()))

        manualClock.advance(by: budget)

        let decision: RouteDecision
        do {
            decision = try await routeTask.value
        } catch {
            await stubborn.release()
            await stubborn.waitUntilFinished()
            throw error
        }

        // Event order, read immediately on return while the gate is still closed.
        let providerFinishedAtReturn = await stubborn.hasFinished()
        await stubborn.release()
        await stubborn.waitUntilFinished()

        guard case let .planned(_, metrics) = decision else {
            Issue.record("esperado fallback planner, veio \(decision.turnRoute.rawValue)")
            return
        }
        #expect(!providerFinishedAtReturn, "route só retornou depois que o provedor teimoso terminou — o timeout não abandonou a corrida")
        #expect(metrics.decisionDuration == budget)
        #expect(metrics.decisionTimedOut)
        #expect(metrics.usedPlannerFallback)
    }

    @Test func decisionFailureWithoutGeneratorCannotDecide() async throws {
        let failing = FakeDecisionProvider(failure: .network("down"))
        let router = TurnRouterEngine(decisionProvider: failing)
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshotWithButton(),
            context: RouterSessionContext(sessionOpen: true)
        )
        guard case let .unableToDecide(message, metrics) = decision else {
            Issue.record("esperado unableToDecide, veio \(decision.turnRoute.rawValue)")
            return
        }
        #expect(!message.isEmpty)
        // RT6: ended in unableToDecide, did NOT fall back to planner and did NOT time out.
        #expect(!metrics.usedPlannerFallback)
        #expect(!metrics.decisionTimedOut)
    }

    @Test func missingDecisionProviderDoesNotReportTimeoutOrFallback() async throws {
        // RT6: absent provider is not a timeout and without generator is not planner fallback.
        let router = TurnRouterEngine()
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshotWithButton(),
            context: RouterSessionContext(sessionOpen: true)
        )
        guard case let .unableToDecide(_, metrics) = decision else {
            Issue.record("esperado unableToDecide, veio \(decision.turnRoute.rawValue)")
            return
        }
        #expect(!metrics.decisionTimedOut)
        #expect(!metrics.usedPlannerFallback)
    }

    @Test func localOnlyModeDegradesPlannerAndDecisionToUnable() async throws {
        let router = TurnRouterEngine() // no providers at all
        let snapshot = snapshotWithButton()

        let plannerTurn = try await router.route(
            transcript: RoutingFixtures.transcript("organiza minha caixa de entrada"),
            snapshot: snapshot,
            context: RouterSessionContext(sessionOpen: true)
        )
        #expect(plannerTurn.turnRoute == .ignore)
        if case .steps = plannerTurn { Issue.record("modo só-local executou planner") }

        let decisionTurn = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshot,
            context: RouterSessionContext(sessionOpen: true)
        )
        #expect(decisionTurn.turnRoute == .ignore)
        if case let .steps(_, _, route) = decisionTurn, route == .local {
            Issue.record("modo só-local promoveu decisão a local")
        }
    }

    @Test func plannerRouteStreamsSteps() async throws {
        let snapshot = snapshotWithButton()
        let generator = FakeGeneratorProvider(events: [
            .textDelta("click @e12\ntype \"oi\" @e9\ndone\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = TurnRouterEngine(generator: generator)
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("manda um e-mail para o time"),
            snapshot: snapshot,
            context: RouterSessionContext(sessionOpen: true)
        )
        guard case let .planned(stream, metrics) = decision else {
            Issue.record("esperado planned, veio \(decision.turnRoute.rawValue)")
            return
        }
        #expect(metrics.plannerPromptDuration >= .zero)
        var actions = 0
        var sawDone = false
        for try await step in stream {
            switch step {
            case .action(let step):
                actions += 1
                #expect(step.origin == .planner)
            case let .control(control):
                if case .done = control { sawDone = true }
            case .answering: break
            case .lineError(let error):
                Issue.record("linha inválida: \(error.reason)")
            }
        }
        #expect(actions == 2)
        #expect(sawDone)
        #expect(generator.recordedRequests().count == 1)
    }

    @Test func loopPortForwardsScreenImageAndAsksTargetBox() async throws {
        // RT1 via the loop's TurnRouter port. Context without
        // `screenImageFrameInPoints`: the located box cannot become a global
        // click, so the route falls back to the planner (never a blind
        // normalized click) — but the port still forwards the image and asks
        // `target_box` in the same single grouped call.
        let provider = FaithfulDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
            "target_visible": .noul(0.97),
            "target_box": .box(Rect(x: 0.2, y: 0.3, width: 0.2, height: 0.1), confidence: 0.85),
        ])
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let portRouter: any TurnRouter = TurnRouterEngine(decisionProvider: provider, generator: generator)
        let context = RoutingContext(
            snapshot: snapshotWithButton(),
            screenImage: sampleScreenImage()
        )
        let turnRoute = try await portRouter.route(
            transcript: RoutingFixtures.transcript("Versailles, acha o botão de enviar"),
            context: context
        )
        guard case .planner = turnRoute else {
            Issue.record("esperado .planner pela porta sem frame, veio \(turnRoute)")
            return
        }
        let recorded = await provider.recordedRequests()
        #expect(recorded.first?.questions["target_box"] != nil)
        #expect(recorded.first?.evidence.contains { $0.key == "screen_img" } == true)
    }

    @Test func loopPortWithContextFrameClicksGlobalPoint() async throws {
        // End-to-end: RoutingContext.screenImageFrameInPoints (offset secondary
        // display) flows through the port; the normalized box center becomes
        // the global click point. Box center (0.5, 0.5) on frame
        // (-1920, 0, 1920, 1080) -> (-960, 540).
        let provider = FaithfulDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
            "target_visible": .noul(0.97),
            "target_box": .box(Rect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), confidence: 0.9),
        ])
        let portRouter: any TurnRouter = TurnRouterEngine(decisionProvider: provider)
        let context = RoutingContext(
            snapshot: snapshotWithButton(),
            screenImage: sampleScreenImage(),
            sessionOpen: true,
            screenImageFrameInPoints: Rect(x: -1920, y: 0, width: 1920, height: 1080)
        )
        let turnRoute = try await portRouter.route(
            transcript: RoutingFixtures.transcript("Versailles, acha o botão de enviar"),
            context: context
        )
        guard case let .decision(steps, _) = turnRoute, steps.count == 1,
              case let .click(target, _, _) = steps[0].action, case let .point(point) = target else {
            Issue.record("esperado .decision com clique global pela porta, veio \(turnRoute)")
            return
        }
        #expect(point.x == -960)
        #expect(point.y == 540)
        let recorded = await provider.recordedRequests()
        #expect(recorded.first?.questions["target_box"] != nil)
        #expect(recorded.first?.evidence.contains { $0.key == "screen_img" } == true)
    }

    @Test func decisionCallReportLogsImageMetadataAndRedactsContent() async throws {
        let log = DecisionReportLog()
        let manualClock = ManualDecisionClock()
        let image = ImagePayload(
            data: Data(repeating: 0xAB, count: 1234),
            mimeType: "image/jpeg",
            pixelWidth: 768,
            pixelHeight: 480
        )
        let gated = GatedDecisionProvider(response: DecisionResponse(
            answers: [
                "addressed": .noul(0.99),
                "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
                "target_visible": .noul(0.97),
                "target_box": .box(Rect(x: 0.4, y: 0.4, width: 0.2, height: 0.2), confidence: 0.9),
            ],
            usage: DecisionUsage(model: "jev-1.16.0", latency: .zero)
        ))
        var router = TurnRouterEngine(configuration: .default, decisionProvider: gated)
        router.decisionClock = manualClock.routerClock
        router.onDecisionCall = { log.append($0) }

        let utterance = "acha o botão SEGREDO_PEDIDO"
        let snapshot = snapshotWithButton()
        let routeTask = Task {
            try await router.route(
                transcript: RoutingFixtures.transcript(utterance),
                snapshot: snapshot,
                screenImage: image,
                screenImageFrameInPoints: Rect(x: 0, y: 0, width: 768, height: 480),
                context: RouterSessionContext(sessionOpen: true),
                speculated: nil
            )
        }
        await gated.waitUntilEntered()
        _ = await manualClock.waitUntilSleeping()
        manualClock.advance(by: .milliseconds(261))
        await gated.release()
        _ = try await routeTask.value

        let reports = log.all()
        #expect(reports.count == 1)
        let report = try #require(reports.first)
        #expect(report.hasImage)
        #expect(report.imageBytes == 1234)
        #expect(report.imageWidth == 768)
        #expect(report.imageHeight == 480)
        #expect(report.duration == .milliseconds(261))
        #expect(report.outcome == .ok)
        let line = report.logLine
        #expect(line.contains("ms=261"))
        #expect(line.contains("hasImage=true"))
        #expect(line.contains("imageBytes=1234"))
        #expect(line.contains("imageSize=768x480"))
        #expect(line.contains("outcome=ok"))
        #expect(!line.contains("SEGREDO_PEDIDO"))
        #expect(!line.contains(snapshot.app.name))
    }

    @Test func decisionCallReportLogsWithoutImageTimeoutAndFailureWithoutLeakingText() async throws {
        // 1. No image, ok
        let okLog = DecisionReportLog()
        let okProvider = FakeDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "agent_task", scores: ["agent_task": 0.9]),
        ])
        var okRouter = TurnRouterEngine(configuration: .default, decisionProvider: okProvider)
        okRouter.onDecisionCall = { okLog.append($0) }
        _ = try await okRouter.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshotWithButton(),
            context: RouterSessionContext(sessionOpen: true)
        )
        let okReport = try #require(okLog.all().first)
        #expect(!okReport.hasImage)
        #expect(okReport.imageBytes == 0)
        #expect(okReport.logLine.contains("hasImage=false"))
        #expect(okReport.logLine.contains("imageBytes=0"))
        #expect(okReport.logLine.contains("imageSize=none"))
        #expect(okReport.logLine.contains("outcome=ok"))

        // 2. Timeout
        let timeoutLog = DecisionReportLog()
        let manualClock = ManualDecisionClock()
        let stubborn = StubbornDecisionProvider()
        var timeoutRouter = TurnRouterEngine(configuration: .default, decisionProvider: stubborn)
        timeoutRouter.decisionClock = manualClock.routerClock
        timeoutRouter.onDecisionCall = { timeoutLog.append($0) }
        let snapshot = snapshotWithButton()
        let timeoutTask = Task {
            try await timeoutRouter.route(
                transcript: RoutingFixtures.transcript("acha o botão de enviar"),
                snapshot: snapshot,
                context: RouterSessionContext(sessionOpen: true)
            )
        }
        await stubborn.waitUntilEntered()
        _ = await manualClock.waitUntilSleeping()
        manualClock.advance(by: .milliseconds(1000))
        _ = try await timeoutTask.value
        await stubborn.release()
        await stubborn.waitUntilFinished()

        let timeoutReport = try #require(timeoutLog.all().first)
        #expect(timeoutReport.outcome == .timedOut)
        #expect(timeoutReport.logLine.contains("ms=1000"))
        #expect(timeoutReport.logLine.contains("outcome=timeout"))

        // 3. Error (server message never appears in logLine)
        let failLog = DecisionReportLog()
        let failing = FakeDecisionProvider(failure: .network("CORPO_SECRETO_DO_SERVIDOR"))
        var failRouter = TurnRouterEngine(configuration: .default, decisionProvider: failing)
        failRouter.onDecisionCall = { failLog.append($0) }
        _ = try await failRouter.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshot,
            context: RouterSessionContext(sessionOpen: true)
        )
        let failReport = try #require(failLog.all().first)
        #expect(failReport.outcome == .failed("network"))
        #expect(failReport.logLine.contains("outcome=error-network"))
        #expect(!failReport.logLine.contains("CORPO_SECRETO_DO_SERVIDOR"))
    }

    @Test func routeCancellationPropagatesToDecision() async throws {
        // Margin is relative, not absolute: the provider (10 s, cancellable
        // sleep) and the decision budget (60 s) dwarf the ~20 ms after
        // which the caller cancels, so even a heavily oversleeping CI
        // scheduler still cancels *during* the provider call. (Was
        // 200 ms/5 s: a runner that overslept the 20 ms pause past 200 ms
        // would let the provider finish and flake this test.) On the happy
        // path both sleeps are cancelled at ~20 ms, so this costs nothing.
        let slow = FakeDecisionProvider(
            answers: ["route": .choice(key: "agent_task", scores: [:])],
            latency: .seconds(10)
        )
        let router = TurnRouterEngine(
            configuration: TurnRouterConfiguration(decisionTimeout: .seconds(60)),
            decisionProvider: slow
        )
        let task = Task {
            try await router.route(
                transcript: RoutingFixtures.transcript("acha o botão de enviar"),
                snapshot: snapshotWithButton(),
                context: RouterSessionContext(sessionOpen: true)
            )
        }
        try await Task.sleep(for: .milliseconds(20))
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("cancelamento não propagou")
        } catch {
            #expect(error is CancellationError || (error as? VersaillesError) == .cancelled)
        }
    }
}
