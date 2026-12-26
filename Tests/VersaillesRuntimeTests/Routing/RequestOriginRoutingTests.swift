import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// The origin of the words reaches the router with the transcript: a request made with the shortcut is planned, the
/// same words overheard by an open microphone cost no call at all.
@Suite("Request origin in the router")
struct RequestOriginRoutingTests {
    private func spoken(_ text: String, _ origin: RequestOrigin, final: Bool = true) -> Transcript {
        Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR", startedAt: Date(), updatedAt: Date(),
                   providerID: "apple", origin: origin)
    }

    private func snapshot(_ name: String = "mail-compose-pt") -> AccessibilitySnapshot? {
        RoutingFixtures.snapshot(named: name)
    }

    private func planner() -> FakeGeneratorProvider {
        FakeGeneratorProvider(events: [
            .textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
    }

    @Test("called with the shortcut: planned", arguments: [
        "Abro os notas no meu Mac", "o volume tá muito alto", "the volume is way too loud",
    ])
    func calledIsPlanned(_ text: String) async throws {
        let routed = try await TurnRouterEngine(fastPath: FastPathEngine(system: .mac), generator: planner()).route(
            transcript: spoken(text, .shortcut), snapshot: snapshot(), context: RouterSessionContext(sessionOpen: true)
        )
        guard case .planned = routed else { Issue.record("\(routed.turnRoute)"); return }
    }

    @Test("overheard, or only noise: no call", arguments: [
        ("o volume tá muito alto", RequestOrigin.openMicrophone), ("the volume is way too loud", .openMicrophone),
        ("hum", .shortcut), ("tá bom", .shortcut),
    ])
    func ignoredWithoutACall(_ text: String, _ origin: RequestOrigin) async throws {
        let generator = planner()
        let routed = try await TurnRouterEngine(fastPath: FastPathEngine(system: .mac), generator: generator).route(
            transcript: spoken(text, origin), snapshot: snapshot(), context: RouterSessionContext(sessionOpen: true)
        )
        #expect(routed.turnRoute == .ignore)
        #expect(generator.recordedRequests().isEmpty)
    }

    @Test("the decision model is not asked whether a deliberate request is for the assistant", arguments: RequestOrigin.allCases)
    func decisionQuestions(_ origin: RequestOrigin) throws {
        let request = DecisionBatchBuilder().makeRequest(
            transcript: spoken("clica no ok", origin), snapshot: snapshot(), fastPathReason: .multipleMatches,
            needsAddressedCheck: true, needsTargetBox: false
        )
        let route = try #require(request.questions[DecisionBatchBuilder.QuestionKey.route])
        guard case let .choice(options, _) = route.kind else { Issue.record("\(route)"); return }
        let overheard = origin == .openMicrophone
        #expect((request.questions[DecisionBatchBuilder.QuestionKey.addressed] != nil) == overheard)
        #expect(options.contains { $0.key == DecisionBatchBuilder.RouteOption.notForMe } == overheard)
        #expect(route.instructions.contains("not_for_me") == overheard)
        #expect(options.count == (overheard ? 3 : 2))
    }

    /// The final of these words goes to the planner, so the held partial is prepared for it. Noise is not, and neither
    /// is what a microphone nobody called on overhears.
    @Test("a held partial is read as its final will be", arguments: [
        ("o volume tá muito alto", RequestOrigin.shortcut, true), ("o volume tá muito alto", .openMicrophone, false),
        ("hum", .shortcut, false), ("ok", .shortcut, false), ("tá bom", .shortcut, false), ("abre o", .shortcut, false),
    ])
    func heldPartials(text: String, origin: RequestOrigin, prepares: Bool) async {
        let prepared = await TurnRouterEngine(fastPath: FastPathEngine(system: .mac), generator: planner(), plannerSpeculationEnabled: false).speculate(
            transcript: spoken(text, origin, final: false),
            context: RoutingContext(snapshot: snapshot(), sessionOpen: true)
        )
        #expect((prepared?.route == .planner) == prepares)
        #expect((prepared != nil) == prepares)
    }

    @Test("the session hands the origin to the router as it came")
    func theSessionKeepsTheOrigin() async {
        let router = FakeTurnRouter { _, _ in .ignore }
        let harness = LoopTestHarness(router: router)
        await harness.coordinator.runTurn(transcript: spoken("o volume tá muito alto", .shortcut))
        // The session's own microphone, with nothing marking what it hears.
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("o volume tá muito alto", isFinal: true))
        #expect(await router.routedTranscripts.map(\.origin) == [.shortcut, .openMicrophone])
    }
}
