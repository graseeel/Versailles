import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// With a text model connected, the router closes a clear ordinal and a search in the page's own field on the
/// screen, before the decision model or the planner is called. Anything less than clear still goes to them.
@Suite("Ordinal and search in the router with a text model")
struct OrdinalRouterWiringTests {
    private func jev() -> FakeDecisionProvider {
        FakeDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "agent_task", scores: ["agent_task": 0.9]),
        ])
    }

    private func generator() -> FakeGeneratorProvider {
        FakeGeneratorProvider(events: [
            .textDelta("press escape\n"),
            .finished(GenerationUsage(model: "fake", inputTokens: 0, outputTokens: 1, total: .zero)),
        ])
    }

    private func route(
        _ router: TurnRouterEngine, _ text: String, _ snapshot: AccessibilitySnapshot, generation: UInt64 = 4
    ) async throws -> RouteDecision {
        var context = RouterSessionContext(sessionOpen: true)
        context.snapshotGeneration = generation
        return try await router.route(
            transcript: OrdinalFixtures.transcript(text), snapshot: snapshot, screenImage: nil,
            context: context, speculated: nil
        )
    }

    /// The route the fast path picks before the wiring: the test is about these two branches only.
    @Test func theRequestsReachTheDecisionAndPlannerBranches() {
        let engine = FastPathEngine()
        let snapshot = OrdinalFixtures.resultList()
        let ordinal = engine.evaluate(
            transcript: OrdinalFixtures.transcript("clica no segundo resultado"), sessionOpen: true,
            snapshot: snapshot, lastActionLine: nil
        )
        #expect(ordinal.route == .decision)
        let search = engine.evaluate(
            transcript: OrdinalFixtures.transcript("pesquisa receita de bolo"), sessionOpen: true,
            snapshot: snapshot, lastActionLine: nil
        )
        #expect(search.route == .planner)
        #expect(search.actions.isEmpty)
    }

    @Test func aClearOrdinalIsClickedLocallyWithoutCallingAnyModel() async throws {
        let decider = jev()
        let writer = generator()
        let router = TurnRouterEngine(decisionProvider: decider, generator: writer)
        let decision = try await route(router, "clica no segundo resultado", OrdinalFixtures.resultList(), generation: 7)
        guard case let .steps(steps, _, route) = decision else {
            Issue.record("expected local steps, got \(decision)")
            return
        }
        #expect(route == .local)
        #expect(steps.map(\.action) == [.click(target: .element(OrdinalFixtures.id("r2")), button: .left, count: 1)])
        #expect(steps.first?.origin == .planner, "picked by place: the gate checks it against the request")
        #expect(steps.first?.provenance?.snapshotGeneration == 7)
        #expect(await decider.recordedRequests().isEmpty)
        #expect(writer.recordedRequests().isEmpty)
    }

    @Test func aSearchWithoutASiteIsTypedLocallyWithoutThePlanner() async throws {
        let decider = jev()
        let writer = generator()
        let router = TurnRouterEngine(decisionProvider: decider, generator: writer)
        let decision = try await route(router, "pesquisa receita de bolo", OrdinalFixtures.inAnApp(OrdinalFixtures.resultList()))
        guard case let .steps(steps, _, route) = decision else {
            Issue.record("expected local steps, got \(decision)")
            return
        }
        #expect(route == .local)
        #expect(steps.first?.action == .typeText(text: "receita de bolo", into: .element(OrdinalFixtures.id("s1"))))
        #expect(steps.count == 2)
        #expect(steps.allSatisfy { $0.origin == .fastPath })
        #expect(await decider.recordedRequests().isEmpty)
        #expect(writer.recordedRequests().isEmpty)
    }

    @Test func anAmbiguousOrdinalStillGoesToTheDecisionModel() async throws {
        let decider = jev()
        let router = TurnRouterEngine(decisionProvider: decider, generator: generator())
        let decision = try await route(router, "clica no primeiro resultado", OrdinalFixtures.resultList(adFirst: true))
        if case let .steps(steps, _, .local) = decision {
            #expect(!steps.contains { $0.action == .click(target: .element(OrdinalFixtures.id("r1")), button: .left, count: 1) },
                    "an advertisement above the first result is never guessed past locally")
        }
        #expect(await decider.recordedRequests().count >= 1)
    }

    @Test func aSearchFieldThatHoldsTextStillGoesToThePlanner() async throws {
        let writer = generator()
        let router = TurnRouterEngine(decisionProvider: jev(), generator: writer)
        let field = OrdinalFixtures.element("s2", .textField, nil, x: 300, y: 140, width: 400,
                                            placeholder: "Pesquisar receitas", value: "bolo de milho")
        let decision = try await route(router, "pesquisa receita de bolo", OrdinalFixtures.inAnApp(OrdinalFixtures.page([field])))
        if case .steps(_, _, .local) = decision {
            Issue.record("a field with old words is left to the planner, got \(decision)")
        }
        if case let .planned(stream, _) = decision {
            for try await _ in stream {}
        }
        #expect(writer.recordedRequests().count == 1)
    }
}
