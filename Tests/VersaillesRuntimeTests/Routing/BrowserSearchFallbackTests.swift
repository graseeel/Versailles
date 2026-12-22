import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// A plain web search with a window in front that cannot be read opens in the browser instead of ending in
/// "Não consegui ler a janela em frente". Nothing is typed anywhere.
@Suite("Web search when the screen cannot be read")
struct BrowserSearchFallbackTests {
    private func route(_ text: String, snapshot: AccessibilitySnapshot?) async throws -> RouteDecision {
        let router = TurnRouterEngine(
            decisionProvider: FakeDecisionProvider(answers: [
                "addressed": .noul(0.99),
                "route": .choice(key: "agent_task", scores: ["agent_task": 0.9]),
            ]),
            generator: FakeGeneratorProvider(events: [
                .textDelta("press escape\n"),
                .finished(GenerationUsage(model: "fake", inputTokens: 0, outputTokens: 1, total: .zero)),
            ])
        )
        return try await router.route(
            transcript: OrdinalFixtures.transcript(text), snapshot: snapshot, screenImage: nil,
            context: RouterSessionContext(sessionOpen: true), speculated: nil
        )
    }

    private func emptySnapshot() -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: AppRef(bundleID: "com.example.opaque", name: "Opaque", pid: 7),
                              elements: [], capturedAt: Date())
    }

    @Test(arguments: [nil, true] as [Bool?])
    func aSearchWithNoReadableWindowOpensInTheBrowser(emptyTree: Bool?) async throws {
        let decision = try await route("pesquisa lançamento do Skydive da OpenAI",
                                       snapshot: emptyTree == nil ? nil : emptySnapshot())
        guard case let .steps(steps, _, route) = decision else {
            Issue.record("expected a local step, got \(decision)")
            return
        }
        #expect(route == .local)
        #expect(steps.count == 1)
        guard case let .openURL(url) = steps[0].action else {
            Issue.record("expected open-url, got \(steps[0].action)")
            return
        }
        #expect(url.absoluteString == "https://www.google.com/search?q=lan%C3%A7amento%20do%20Skydive%20da%20OpenAI"
            || url.absoluteString.hasPrefix("https://www.google.com/search?q="))
        #expect(steps[0].rationale == SearchSites.browserSearchRationale)
        #expect(steps[0].origin == .fastPath)
    }

    @Test func theReplyForThePillIsSaidInTheSystemLanguage() {
        #expect(SpokenMessages.searchedInBrowser(preferredLanguages: ["pt-BR"]) == "Pesquisei no navegador")
        #expect(SpokenMessages.searchedInBrowser(preferredLanguages: ["en-US"]) == "Searched in the browser")
    }

    @Test(arguments: ["clica no botão azul", "pesquisa receita e depois abre o primeiro", "pesquisa"])
    func anythingThatIsNotAClearSearchKeepsTheOldAnswer(_ text: String) async throws {
        let decision = try await route(text, snapshot: nil)
        if case let .steps(steps, _, _) = decision, steps.first?.rationale == SearchSites.browserSearchRationale {
            Issue.record("\(text) must not open a browser search")
        }
    }

    @Test func anAppWithASearchFieldKeepsItsOwnSearch() async throws {
        let decision = try await route("pesquisa receita de bolo", snapshot: OrdinalFixtures.inAnApp(OrdinalFixtures.resultList()))
        if case let .steps(steps, _, _) = decision, steps.first?.rationale == SearchSites.browserSearchRationale {
            Issue.record("a readable window keeps its own search")
        }
    }
}
