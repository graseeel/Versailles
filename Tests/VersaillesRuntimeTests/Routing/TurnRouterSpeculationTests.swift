import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// Speculation over volatile partials (ciclo.md §2 step 2): the ~50%
/// addressed gate, the ~75% probable route, reuse on compatible final,
/// discard on mismatch, and immediate stop speculation (RT3, RT8).
@Suite("TurnRouterSpeculation")
struct TurnRouterSpeculationTests {
    private func snapshot() -> AccessibilitySnapshot {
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

    @Test func speculationHitsLocalRoute() {
        let router = TurnRouterEngine()
        let partial = RoutingFixtures.transcript("abre o termi", final: false)
        let result = router.speculate(
            partial: partial,
            snapshot: snapshot(),
            context: RouterSessionContext(sessionOpen: true)
        )
        switch result {
        case let .probableRoute(prepared):
            guard case .local = prepared.payload else {
                Issue.record("esperava payload .local, veio \(prepared.payload)")
                return
            }
            #expect(prepared.route == .local)
            #expect(!prepared.stop)
        case .pending, .addressed, .ignore:
            Issue.record("esperava rota local provável, veio \(result)")
        }
    }

    @Test func speculationPreparesDecisionBatchWithScreenImage() {
        // Image-capable provider: the batch carries the image + box question
        //.
        let provider = FakeDecisionProvider(
            answers: [:],
            capabilities: [.decisionNoul, .decisionChoice, .decisionBox, .imageInput]
        )
        let router = TurnRouterEngine(decisionProvider: provider)
        let partial = RoutingFixtures.transcript("acha o botão de env", final: false)
        let result = router.speculate(
            partial: partial,
            snapshot: snapshot(),
            screenImage: sampleScreenImage(),
            context: RouterSessionContext(sessionOpen: true),
            utteranceFraction: 0.75
        )
        guard case let .probableRoute(prepared) = result,
              case let .decision(request) = prepared.payload else {
            Issue.record("esperava lote de decisão pré-montado, veio \(result)")
            return
        }
        #expect(prepared.includesScreenImage)
        #expect(request.questions["route"] != nil)
        #expect(request.questions["target_box"] != nil)
        #expect(request.evidence.contains { $0.key == "utterance" })
        #expect(request.evidence.contains { $0.key == "screen_img" })
    }

    @Test func speculationPreparesPlannerPrompt() {
        let router = TurnRouterEngine()
        let partial = RoutingFixtures.transcript("organiza minha caixa de ent", final: false)
        let result = router.speculate(
            partial: partial,
            snapshot: snapshot(),
            context: RouterSessionContext(sessionOpen: true)
        )
        guard case let .probableRoute(prepared) = result,
              case let .planner(request) = prepared.payload else {
            Issue.record("esperava prompt de planejador pré-montado, veio \(result)")
            return
        }
        #expect(!request.messages.isEmpty)
        #expect(request.messages.first?.role == .system)
    }

    @Test func speculationRespectsConfiguredFractions() {
        let router = TurnRouterEngine(
            configuration: TurnRouterConfiguration(
                routeSpeculationFraction: 0.8,
                addressedFraction: 0.4
            )
        )
        let partial = RoutingFixtures.transcript("abre o terminal", final: false)
        let ctx = RouterSessionContext(sessionOpen: true)

        let early = router.speculate(
            partial: partial, snapshot: snapshot(), screenImage: nil, context: ctx, utteranceFraction: 0.3
        )
        #expect(early == .pending)

        let mid = router.speculate(
            partial: partial, snapshot: snapshot(), screenImage: nil, context: ctx, utteranceFraction: 0.5
        )
        guard case let .addressed(_, isAddressed) = mid else {
            Issue.record("esperava .addressed entre 40% e 80%, veio \(mid)")
            return
        }
        #expect(isAddressed)

        let late = router.speculate(
            partial: partial, snapshot: snapshot(), screenImage: nil, context: ctx, utteranceFraction: 0.8
        )
        guard case .probableRoute = late else {
            Issue.record("esperava .probableRoute em 80%, veio \(late)")
            return
        }
    }

    @Test func speculationOfStopIsImmediateProbableRoute() {
        // RT8: stop must speculate as .probableRoute(.local([]), stop: true) even at early fraction.
        let router = TurnRouterEngine()
        let result = router.speculate(
            partial: RoutingFixtures.transcript("para", final: false),
            snapshot: snapshot(),
            screenImage: nil,
            context: RouterSessionContext(sessionOpen: false),
            utteranceFraction: 0.1
        )
        guard case let .probableRoute(prepared) = result else {
            Issue.record("parada deve especular rota imediata, veio \(result)")
            return
        }
        #expect(prepared.route == .local)
        #expect(prepared.stop)
        #expect(prepared.payload == .local([]))
    }

    @Test func identicalSpeculationIsReusedAndIncompatibleIsDiscarded() async throws {
        // RT3b: only an identical normalized final reuses the speculative payload.
        let router = TurnRouterEngine()
        let ctx = RouterSessionContext(sessionOpen: true)
        let specResult = router.speculate(
            partial: RoutingFixtures.transcript("abre o terminal", final: false),
            snapshot: snapshot(),
            screenImage: nil,
            context: ctx,
            utteranceFraction: 0.75
        )
        guard case let .probableRoute(prepared) = specResult else {
            Issue.record("esperava PreparedRoute, veio \(specResult)")
            return
        }
        let expectedAction = try #require(Action(line: "open \"Terminal\""))
        #expect(prepared.payload == .local([expectedAction]))

        // Identical final (RT3b case "idêntico") -> reused!
        let reused = try await router.route(
            transcript: RoutingFixtures.transcript("abre o terminal"),
            snapshot: snapshot(),
            screenImage: nil,
            context: ctx,
            speculated: prepared
        )
        #expect(reused.metrics.reusedSpeculation)
        if case let .steps(steps, _, route) = reused {
            #expect(route == .local)
            #expect(steps.map(\.action) == [expectedAction])
        } else {
            Issue.record("esperava steps locais reaproveitados")
        }

        // Incompatible final -> discarded and recomputed!
        let discarded = try await router.route(
            transcript: RoutingFixtures.transcript("abre o safari"),
            snapshot: snapshot(),
            screenImage: nil,
            context: ctx,
            speculated: prepared
        )
        #expect(!discarded.metrics.reusedSpeculation)
        let safariAction = try #require(Action(line: "open \"Safari\""))
        if case let .steps(steps, _, route) = discarded {
            #expect(route == .local)
            #expect(steps.map(\.action) == [safariAction])
        } else {
            Issue.record("esperava steps locais recomputados")
        }
    }

    @Test func lastTokenCompletionNeverReusesPartialPayloadLocal() async throws {
        // RT3b probe 4: "digita hello wor" must never type the truncated text.
        let router = TurnRouterEngine()
        let ctx = RouterSessionContext(sessionOpen: true)
        let specResult = router.speculate(
            partial: RoutingFixtures.transcript("Versailles, digita hello wor", final: false),
            snapshot: snapshot(),
            screenImage: nil,
            context: ctx,
            utteranceFraction: 0.9
        )
        guard case let .probableRoute(prepared) = specResult,
              case let .local(actions) = prepared.payload else {
            Issue.record("esperava payload local especulado, veio \(specResult)")
            return
        }
        let partialText = actions.compactMap { try? $0.line }.joined(separator: "\n")
        #expect(partialText.contains("hello wor"))

        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("Versailles, digita hello world"),
            snapshot: snapshot(),
            screenImage: nil,
            context: ctx,
            speculated: prepared
        )
        #expect(!decision.metrics.reusedSpeculation)
        if case let .steps(steps, _, route) = decision {
            #expect(route == .local)
            let lines = steps.map { (try? $0.action.line) ?? "<invalid>" }
            // 0% leakage: the truncated "hello wor" (quoted) never executes.
            #expect(lines.allSatisfy { !$0.contains("hello wor\"") })
            #expect(lines.contains { $0.contains("hello world") })
        } else {
            Issue.record("esperava steps locais recomputados, veio \(decision.turnRoute.rawValue)")
        }
    }

    @Test func lastTokenCompletionNeverReusesPartialPayloadPlanner() async throws {
        // RT3b probe 2: the generator must see the final text, never "de entra".
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
        let router = TurnRouterEngine(generator: generator)
        let ctx = RouterSessionContext(sessionOpen: true)
        let specResult = router.speculate(
            partial: RoutingFixtures.transcript("organiza minha caixa de entra", final: false),
            snapshot: snapshot(),
            screenImage: nil,
            context: ctx,
            utteranceFraction: 0.9
        )
        guard case let .probableRoute(prepared) = specResult,
              case let .planner(request) = prepared.payload else {
            Issue.record("esperava prompt de planejador especulado, veio \(specResult)")
            return
        }
        let partialPrompt = request.messages.flatMap(\.content).compactMap { part -> String? in
            if case let .text(text) = part { return text }
            return nil
        }.joined(separator: "\n")
        #expect(partialPrompt.contains("de entra"))

        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("organiza minha caixa de entrada"),
            snapshot: snapshot(),
            screenImage: nil,
            context: ctx,
            speculated: prepared
        )
        #expect(!decision.metrics.reusedSpeculation)
        guard case .planned = decision else {
            Issue.record("esperava rota planejador, veio \(decision.turnRoute.rawValue)")
            return
        }
        let sent = generator.recordedRequests().last
        let sentPrompt = sent?.messages.flatMap(\.content).compactMap { part -> String? in
            if case let .text(text) = part { return text }
            return nil
        }.joined(separator: "\n") ?? ""
        #expect(sentPrompt.contains("entrada"))
        #expect(!sentPrompt.contains("de entra\n"))
    }

    @Test func lastTokenCompletionNeverReusesPartialPayloadDecision() async throws {
        // RT3b probe 3: the decision evidence must carry the final utterance.
        let provider = FakeDecisionProvider(
            answers: [
                "addressed": .noul(0.99),
                "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
                "target_visible": .noul(0.97),
                "target_box": .box(Rect(x: 0.1, y: 0.2, width: 0.2, height: 0.1), confidence: 0.9),
            ],
            capabilities: [.decisionNoul, .decisionChoice, .decisionBox, .imageInput]
        )
        let router = TurnRouterEngine(decisionProvider: provider)
        let image = sampleScreenImage()
        let frame = Rect(x: 0, y: 0, width: 800, height: 600)
        let ctx = RouterSessionContext(sessionOpen: true, screenImageFrameInPoints: frame)
        let specResult = router.speculate(
            partial: RoutingFixtures.transcript("Versailles, acha o botão de envi", final: false),
            snapshot: snapshot(),
            screenImage: image,
            context: ctx,
            utteranceFraction: 0.9
        )
        guard case let .probableRoute(prepared) = specResult else {
            Issue.record("esperava PreparedRoute de decisão, veio \(specResult)")
            return
        }

        let decision = try await router.route(
            transcript: RoutingFixtures.transcript("Versailles, acha o botão de enviar"),
            snapshot: snapshot(),
            screenImage: image,
            screenImageFrameInPoints: frame,
            context: ctx,
            speculated: prepared
        )
        #expect(!decision.metrics.reusedSpeculation)
        let recorded = await provider.recordedRequests()
        let utterance = recorded.last?.evidence.first { $0.key == "utterance" }?.value
        #expect(utterance == .text("Versailles, acha o botão de enviar"))
    }

    @Test func identicalDecisionSpeculationReusesBatchAndDiscardsOnImageMismatch() async throws {
        let image = sampleScreenImage()
        let provider = FakeDecisionProvider(
            answers: [
                "addressed": .noul(0.99),
                "route": .choice(key: "local_command", scores: ["local_command": 0.9]),
                "target_visible": .noul(0.97),
                "target_box": .box(Rect(x: 0.1, y: 0.2, width: 0.2, height: 0.1), confidence: 0.9),
            ],
            capabilities: [.decisionNoul, .decisionChoice, .decisionBox, .imageInput]
        )
        let router = TurnRouterEngine(decisionProvider: provider)
        let ctx = RouterSessionContext(
            sessionOpen: true,
            screenImageFrameInPoints: Rect(x: 0, y: 0, width: 800, height: 600)
        )
        let specResult = router.speculate(
            partial: RoutingFixtures.transcript("acha o botão de enviar", final: false),
            snapshot: snapshot(),
            screenImage: image,
            context: ctx,
            utteranceFraction: 0.9
        )
        guard case let .probableRoute(prepared) = specResult else {
            Issue.record("esperava PreparedRoute de decisão, veio \(specResult)")
            return
        }

        let reused = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshot(),
            screenImage: image,
            context: ctx,
            speculated: prepared
        )
        #expect(reused.metrics.reusedSpeculation)

        // Screen-image availability changed -> MUST discard prepared batch.
        let discarded = try await router.route(
            transcript: RoutingFixtures.transcript("acha o botão de enviar"),
            snapshot: snapshot(),
            screenImage: nil,
            context: ctx,
            speculated: prepared
        )
        #expect(!discarded.metrics.reusedSpeculation)
    }

    @Test func speculationAddressedGateAndDiscard() throws {
        let router = TurnRouterEngine()
        // Parallel conversation partial: neither wake word nor session command.
        let sideTalk = router.speculate(
            partial: RoutingFixtures.transcript("ele disse para abrir o mail ontem", final: false),
            snapshot: snapshot(),
            context: RouterSessionContext(sessionOpen: false)
        )
        #expect(sideTalk == .ignore)

        // Wake word without command yet: addressed gate or pending, never a route.
        let wakeOnly = router.speculate(
            partial: RoutingFixtures.transcript("Versailles,", final: false),
            snapshot: snapshot(),
            context: RouterSessionContext(sessionOpen: false)
        )
        switch wakeOnly {
        case .pending, .addressed, .ignore:
            break
        case .probableRoute:
            Issue.record("wake word pura não deve produzir rota provável: \(wakeOnly)")
        }
    }
}
