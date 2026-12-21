import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// A text model that must never be asked in these tests.
private struct ForbiddenGenerator: GeneratorProvider {
    let id = ProviderID(rawValue: "forbidden")
    let kind = ProviderKind.generator
    let displayName = "Forbidden"
    let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.textDelta("done\n"))
            continuation.yield(.finished(GenerationUsage(model: "forbidden", total: .zero)))
            continuation.finish()
        }
    }
}

@Suite("JevOnly: through the real router")
struct JevOnlyRoutingTests {
    private static let request = "Abre o Ardia e pesquisa no YouTube lo-fi e clica no primeiro vídeo"

    private func catalog() -> [InstalledApp] {
        [InstalledApp(displayName: "Ardia", bundleID: "dev.test.ardia", path: "/Applications/Ardia.app")]
    }

    private func engine(
        jev: FakeDecisionProvider, generator: (any GeneratorProvider)? = nil, jevOnly: Bool
    ) -> TurnRouterEngine {
        let fastPath = FastPathEngine(appResolver: InstalledAppsCatalog(initialApps: catalog()))
        return TurnRouterEngine(
            fastPath: fastPath, decisionProvider: jev, generator: generator,
            jevOnly: jevOnly ? JevOnlyPlanner(decision: jev, fastPath: fastPath) : nil
        )
    }

    private func collect(_ stream: AsyncThrowingStream<PlannedStep, Error>) async throws -> [PlannedStep] {
        var steps: [PlannedStep] = []
        for try await step in stream { steps.append(step) }
        return steps
    }

    private func plannedSteps(_ decision: RouteDecision) async throws -> [PlannedStep] {
        guard case let .planned(stream, _) = decision else {
            Issue.record("expected a planned stream, got \(decision.turnRoute.rawValue): \(decision)")
            return []
        }
        return try await collect(stream)
    }

    @Test func theCompoundRequestOpensTheAppThenStepsTheRestWithOneJevCallPerScreenStep() async throws {
        let jev = JevOnlyFixtures.jev(picks: "lofi hip hop radio")
        let router = engine(jev: jev, jevOnly: true)
        let transcript = JevOnlyFixtures.transcript(Self.request)

        // Round 0 (`route`): the local opening, and no "needs a text model" ending.
        let first = try await plannedSteps(router.route(
            transcript: transcript, snapshot: JevOnlyFixtures.resultsPage(), screenImage: nil,
            context: RouterSessionContext(sessionOpen: true), speculated: nil
        ))
        #expect(JevOnlyFixtures.steps(first).count == 1)
        #expect(JevOnlyFixtures.steps(first).first?.action == .openApplication(name: "Ardia"))
        #expect(JevOnlyFixtures.controls(first).isEmpty, "the rest is not declared impossible")

        // Round 1 (`continuePlanner`, new screen): the search is local, no Jev call.
        let context = RoutingContext(snapshot: JevOnlyFixtures.resultsPage(), iteration: 1, sessionOpen: true, snapshotGeneration: 3)
        let second = try await collect(try #require(try await router.continuePlanner(transcript: transcript, context: context)))
        guard case let .openURL(url)? = JevOnlyFixtures.steps(second).first?.action else {
            Issue.record("expected the YouTube search, got \(second)")
            return
        }
        #expect(url.host == "www.youtube.com")
        #expect(await jev.recordedRequests().isEmpty)

        // Round 2: the results page is there, with an ad over the list; one grouped call picks the first video,
        // then done.
        let resultsWithAd = RoutingContext(
            snapshot: JevOnlyFixtures.resultsPage(adAbove: true), iteration: 2, sessionOpen: true, snapshotGeneration: 4
        )
        let third = try await collect(try #require(try await router.continuePlanner(transcript: transcript, context: resultsWithAd)))
        guard case let .click(target, _, _)? = JevOnlyFixtures.steps(third).first?.action, case let .element(id) = target else {
            Issue.record("expected a click, got \(third)")
            return
        }
        #expect(id.rawValue == "e10")
        #expect(JevOnlyFixtures.controls(third) == [.done])
        #expect(await jev.recordedRequests().count == 1)
    }

    @Test func withTheSwitchOffTheBehaviorIsExactlyTheOldOne() async throws {
        let jev = JevOnlyFixtures.jev(picks: "lofi hip hop radio")
        let router = engine(jev: jev, jevOnly: false)
        let transcript = JevOnlyFixtures.transcript(Self.request)
        let first = try await plannedSteps(router.route(
            transcript: transcript, snapshot: JevOnlyFixtures.resultsPage(), screenImage: nil,
            context: RouterSessionContext(sessionOpen: true), speculated: nil
        ))
        guard case let .control(.cannot(reason))? = first.last else {
            Issue.record("the old ending must stay, got \(first)")
            return
        }
        #expect(reason.contains("modelo de texto") || reason.contains("text model"))
        let context = RoutingContext(snapshot: JevOnlyFixtures.resultsPage(), iteration: 1, sessionOpen: true)
        let next = try await collect(try #require(try await router.continuePlanner(transcript: transcript, context: context)))
        guard case .control(.cannot)? = next.first else {
            Issue.record("expected the old explanation, got \(next)")
            return
        }
        #expect(await jev.recordedRequests().isEmpty)
    }

    @Test func aConnectedTextModelIsNeverBypassed() async throws {
        let jev = JevOnlyFixtures.jev(picks: "lofi hip hop radio")
        let router = engine(jev: jev, generator: ForbiddenGenerator(), jevOnly: true)
        let transcript = JevOnlyFixtures.transcript(Self.request)
        let context = RoutingContext(snapshot: JevOnlyFixtures.resultsPage(), iteration: 1, sessionOpen: true)
        let stream = try #require(try await router.continuePlanner(transcript: transcript, context: context))
        _ = try await collect(stream)
        #expect(await jev.recordedRequests().isEmpty, "with a text model the old path runs, the Jev-only loop stays out")
    }

    @Test func aRequestWithNoLocalFirstStepIsSteppedFromTheScreenInFront() async throws {
        let jev = JevOnlyFixtures.jev(picks: "Lofi Girl")
        let router = engine(jev: jev, jevOnly: true)
        let decision = try await router.route(
            transcript: JevOnlyFixtures.transcript("seleciona o vídeo da Lofi Girl"), snapshot: JevOnlyFixtures.resultsPage(),
            screenImage: nil, context: RouterSessionContext(sessionOpen: true, snapshotGeneration: 5), speculated: nil
        )
        // FastPath may send this to the decision batch or to the planner; either way a Jev-only router
        // must end in a step, never in "needs a text model".
        switch decision {
        case let .planned(stream, _):
            let steps = try await collect(stream)
            #expect(!JevOnlyFixtures.steps(steps).isEmpty)
        case let .steps(steps, _, _):
            #expect(!steps.isEmpty)
        default:
            Issue.record("unexpected decision \(decision)")
        }
    }
}
