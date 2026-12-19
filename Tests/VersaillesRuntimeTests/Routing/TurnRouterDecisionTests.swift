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

/// Stubborn decision fake that ignores Task cancellation (RT2).
private actor StubbornDecisionProvider: DecisionProvider {
    nonisolated let id = ProviderID(rawValue: "stubborn-decision")
    nonisolated let kind = ProviderKind.decision
    nonisolated let displayName = "Stubborn Decision"
    nonisolated let capabilities: Set<Capability> = [.decisionNoul, .decisionChoice]
    nonisolated let limits = DecisionLimits(maxQuestions: 16, contextTokens: 128_000)

    private let totalDuration: Duration

    init(totalDuration: Duration) {
        self.totalDuration = totalDuration
    }

    func warmUp() async {}

    func decide(_ request: DecisionRequest) async throws -> DecisionResponse {
        let deadline = ContinuousClock.now.advanced(by: totalDuration)
        // Intentionally swallows cancellation, simulating a non-cooperative provider.
        while ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        return DecisionResponse(
            answers: ["route": .choice(key: "agent_task", scores: ["agent_task": 1.0])],
            usage: DecisionUsage(model: "stubborn", latency: totalDuration)
        )
    }
}

/// Decision batch, fallback, local-only, timeout, port, and cancellation tests.
@Suite("TurnRouterDecision")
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
            #expect(first.origin == .fastPath)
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
        // Urgent Le Brun: frame (-1920, 0, 1920, 1080) — center (0.5, 0.5) must
        // land at (-960, 540), never at the normalized point (0.5, 0.5).
        let provider = FaithfulDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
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
        // Urgent Le Brun, scale 2x: 2880×1800 px frame in 1440×900 points.
        // Normalized center (0.25, 0.5) -> (360, 450) points, not pixels.
        let provider = FaithfulDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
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
        // Urgent Le Brun: frame nil + located box -> planner, never a blind click.
        let provider = FaithfulDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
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
        // Le Brun extra: planner prompt carries the screen image iff the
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
        // Le Brun extra (1): makePlanned forwards context.snapshotGeneration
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
        // Le Brun extra (2): a decision provider without `.imageInput` never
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
        // Le Vau: FastPath steps derived from a snapshot carry provenance.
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
        let slow = FakeDecisionProvider(
            answers: ["route": .choice(key: "local_command", scores: [:])],
            latency: .milliseconds(50)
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
            case .lineError: kinds.append("error")
            }
        }
        #expect(kinds == ["action", "done"])
    }

    @Test func decisionTimeoutAbandonsStubbornProviderThatIgnoresCancellation() async throws {
        // RT2: 50 ms budget abandons the stubborn provider (which would run
        // 2 s ignoring cancellation) and falls back. The ceiling is generous
        // because the measured window also covers the planner-prompt build on
        // the fallback path (~100 ms in debug); the strict race check is
        // `metrics.decisionDuration`/`decisionTimedOut` below.
        let stubborn = StubbornDecisionProvider(totalDuration: .seconds(2))
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = TurnRouterEngine(
            configuration: TurnRouterConfiguration(decisionTimeout: .milliseconds(50)),
            decisionProvider: stubborn,
            generator: generator
        )
        // Warm up one-time lazy costs (regex/normalizer caches, fixture
        // parsing) on a throwaway engine so the measured call reflects the
        // decision race itself, not first-call initialization in debug.
        let warmUp = TurnRouterEngine(decisionProvider: FakeDecisionProvider(
            answers: ["addressed": .noul(0.0)]
        ))
        _ = try? await warmUp.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshotWithButton(),
            context: RouterSessionContext(sessionOpen: true)
        )
        let started = ContinuousClock.now
        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshotWithButton(),
            context: RouterSessionContext(sessionOpen: true)
        )
        let elapsed = started.duration(to: ContinuousClock.now)
        guard case let .planned(_, metrics) = decision else {
            Issue.record("esperado fallback planner, veio \(decision.turnRoute.rawValue)")
            return
        }
        #expect(elapsed < .milliseconds(250), "timeout real falhou: retornou em \(elapsed) decisionDuration=\(metrics.decisionDuration) fastPath=\(metrics.fastPathDuration) plannerPrompt=\(metrics.plannerPromptDuration) total=\(metrics.totalDuration)")
        #expect(metrics.decisionDuration < .milliseconds(150), "race esperada ~50 ms, veio \(metrics.decisionDuration)")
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
            case .lineError(let error):
                Issue.record("linha inválida: \(error.reason)")
            }
        }
        #expect(actions == 2)
        #expect(sawDone)
        #expect(generator.recordedRequests().count == 1)
    }

    @Test func loopPortForwardsScreenImageAndAsksTargetBox() async throws {
        // RT1 via Bontemps's TurnRouter port. Context without
        // `screenImageFrameInPoints`: the located box cannot become a global
        // click, so the route falls back to the planner (never a blind
        // normalized click) — but the port still forwards the image and asks
        // `target_box` in the same single grouped call.
        let provider = FaithfulDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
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

    @Test func routeCancellationPropagatesToDecision() async throws {
        let slow = FakeDecisionProvider(
            answers: ["route": .choice(key: "agent_task", scores: [:])],
            latency: .milliseconds(200)
        )
        let router = TurnRouterEngine(
            configuration: TurnRouterConfiguration(decisionTimeout: .seconds(5)),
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
