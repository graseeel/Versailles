import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// A request with a clear action verb whose target the grammar could not resolve goes to the planner, which
/// sees the screen. The decision model's "not for me" does not turn it into "Não entendi" (M9).
@Suite("UnresolvedTargetRouting")
struct UnresolvedTargetRoutingTests {
    private actor NotForMeDecision: DecisionProvider {
        nonisolated let id = ProviderID(rawValue: "not-for-me")
        nonisolated let kind = ProviderKind.decision
        nonisolated let displayName = "Not for me"
        nonisolated let capabilities: Set<Capability> = [.decisionNoul, .decisionChoice]
        nonisolated let limits = DecisionLimits(maxQuestions: 16, contextTokens: 128_000)
        private(set) var calls = 0

        func warmUp() async {}

        func decide(_ request: DecisionRequest) async throws -> DecisionResponse {
            calls += 1
            var answers: [String: DecisionAnswer] = [:]
            if request.questions["addressed"] != nil { answers["addressed"] = .noul(0.2) }
            if request.questions["route"] != nil {
                answers["route"] = .choice(key: "not_for_me", scores: ["not_for_me": 0.9])
            }
            return DecisionResponse(answers: answers, usage: DecisionUsage(model: "not-for-me", latency: .zero))
        }
    }

    /// Typed on purpose, as in the field log: addressed to the assistant without a wake word.
    private func typed(_ text: String) -> Transcript {
        Transcript(
            id: UUID(), text: text, isFinal: true, locale: "pt-BR", confidence: 1,
            startedAt: Date(), updatedAt: Date(), providerID: FastPathEngine.typedProviderID
        )
    }

    private func notesSnapshot() -> AccessibilitySnapshot {
        AccessibilitySnapshot(
            app: AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 7),
            elements: [], capturedAt: Date()
        )
    }

    private func textModel() -> FakeGeneratorProvider {
        FakeGeneratorProvider(events: [
            .textDelta("click @e1\ndone\n"),
            .finished(GenerationUsage(model: "fake", total: .zero)),
        ])
    }

    @Test(
        "Natural requests about an item of an app reach the planner",
        arguments: ["clica na nota Planilha na lista do Notas", "abre a nota Planilha"]
    )
    func naturalRequestsGoToThePlanner(_ text: String) async throws {
        // The premise of the field log: the grammar sets the target aside. Nothing in the snapshot is called
        // "Planilha", so the planner starts without waiting for the decision model, which says "not for me" here.
        let fast = FastPathEngine().evaluate(
            transcript: typed(text), sessionOpen: false, snapshot: notesSnapshot(), lastActionLine: nil
        )
        #expect(fast.reason == .unresolvedTarget, "reason=\(String(describing: fast.reason)) route=\(fast.route)")

        let decision = NotForMeDecision()
        let router = TurnRouterEngine(decisionProvider: decision, generator: textModel())
        let routed = try await router.route(
            transcript: typed(text),
            snapshot: notesSnapshot(),
            context: RouterSessionContext(sessionOpen: false)
        )

        guard case .planned = routed else {
            Issue.record("esperado o planejador, veio \(routed.turnRoute.rawValue)")
            return
        }
        #expect(await decision.calls == 0)
    }

    @Test("Without a text model there is nobody to hand it to, so it stays set aside")
    func withoutATextModelItStaysSetAside() async throws {
        let router = TurnRouterEngine(decisionProvider: NotForMeDecision())
        let routed = try await router.route(
            transcript: typed("abre a nota Planilha"),
            snapshot: notesSnapshot(),
            context: RouterSessionContext(sessionOpen: false)
        )
        #expect(routed.turnRoute == .ignore)
    }
}
