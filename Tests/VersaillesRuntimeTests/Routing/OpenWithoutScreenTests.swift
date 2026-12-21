import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// Opening a site or an app never depends on reading the window in front: with no snapshot (a window the
/// accessibility tree does not expose), "abre o YouTube" still opens the site, and no model is asked.
@Suite("Opening without reading the screen")
struct OpenWithoutScreenTests {
    private func typed(_ text: String) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                          providerID: FastPathEngine.typedProviderID)
    }

    private func router(_ decider: FakeDecisionProvider, _ writer: FakeGeneratorProvider) -> TurnRouterEngine {
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app"),
        ])
        return TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog), decisionProvider: decider, generator: writer)
    }

    @Test(arguments: ["abre o YouTube", "abre as notas"])
    func aSiteOrAnAppOpensWithNoSnapshot(text: String) async throws {
        let decider = FakeDecisionProvider(answers: [:])
        let writer = FakeGeneratorProvider(events: [])
        let decision = try await router(decider, writer).route(
            transcript: typed(text), snapshot: nil, screenImage: nil,
            context: RouterSessionContext(sessionOpen: true), speculated: nil
        )
        guard case let .steps(steps, _, route) = decision else {
            Issue.record("\(text): expected local steps, got \(decision)")
            return
        }
        #expect(route == .local)
        #expect(steps.count == 1)
        #expect(steps.allSatisfy { step in
            switch step.action {
            case .openURL, .openApplication: true
            default: false
            }
        })
        #expect(await decider.recordedRequests().isEmpty)
        #expect(writer.recordedRequests().isEmpty)
    }
}
