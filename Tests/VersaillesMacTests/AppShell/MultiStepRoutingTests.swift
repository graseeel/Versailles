import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// The app's router with only the decision model connected (the onboarding default) opens the
/// app of a compound request and explains what the rest needs, instead of "nenhum gerador disponível".
@Suite("Multi-step routing in the app")
struct MultiStepRoutingTests {
    private let browser = AccessibilitySnapshot(
        app: AppRef(bundleID: "dev.test.ardia", name: "Ardia", pid: 4_242),
        elements: [ScreenElement(id: ElementID(rawValue: "e1"), role: .textField, rawRole: "AXTextField",
                                 label: "Endereço", isFocused: true)],
        capturedAt: Date(),
        focusedElement: ElementID(rawValue: "e1")
    )

    private func typed(_ text: String) -> Transcript {
        Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                   startedAt: Date(), updatedAt: Date(), providerID: FastPathEngine.typedProviderID)
    }

    private func services() async -> RoutingServices {
        let apps = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Ardia", bundleID: "dev.test.ardia", path: "/Applications/Ardia.app"),
        ])
        let services = RoutingServices(registry: ProviderRegistry(), applications: apps)
        await services.registry.register(FakeDecisionProvider(answers: [
            "addressed": .noul(0.99),
            "route": .choice(key: "agent_task", scores: ["agent_task": 0.9]),
        ]), priority: 1)
        return services
    }

    @Test func theAppPlansWithTheNextTextModelWhenTheFirstRefusesItsKey() async throws {
        let services = await services()
        let stale = FakeGeneratorProvider(id: ProviderID(rawValue: "anthropic"), failure: .http(status: 401, bodyPreview: ""))
        let quebraGalho = FakeGeneratorProvider(id: ProviderID(rawValue: "quebragalho"), fallbackEvents: [
            .textDelta("press cmd+l\n"),
            .finished(GenerationUsage(model: "fake", inputTokens: 0, outputTokens: 1, total: .zero)),
        ])
        await services.registry.register(stale, priority: 95)
        await services.registry.register(quebraGalho, priority: 85)
        // The router the app builds, with limits no loaded machine reaches: both fake models answer at once.
        var engine = try #require(await services.makeRouter() as? InvokedRouter).engine
        engine.textModelWait = TextModelWaitLimits(firstText: .seconds(60), betweenText: .seconds(60),
                                                   firstTextBeforeNewTry: .seconds(60))
        let router = InvokedRouter(engine: engine)
        let request = typed("Abre o Ardia, entra no YouTube e coloca Clair de Lune")
        // The opening runs first; the rest is planned on the new screen by the model that answers.
        let more = try #require(try await router.continuePlanner(
            transcript: request, context: RoutingContext(snapshot: browser, iteration: 1, sessionOpen: true)
        ))
        var next: [PlannedStep] = []
        for try await step in more { next.append(step) }
        guard case let .action(press)? = next.first else {
            Issue.record("expected QuebraGalho's plan, got \(next)")
            return
        }
        #expect(press.action == .press(try KeyCombo(key: "l", modifiers: [.command])))
        #expect(stale.recordedRequests().count == 1)
        #expect(quebraGalho.recordedRequests().count == 1)
    }

    @Test func decisionModelOnlyOpensTheBrowserAndExplainsTheRest() async throws {
        let router = await services().makeRouter()
        let request = typed("Abre o Ardia, entra no YouTube e coloca Clair de Lune")
        guard case let .planner(stream) = try await router.route(
            transcript: request, context: RoutingContext(snapshot: browser, sessionOpen: true)
        ) else {
            Issue.record("expected the opening and an explanation")
            return
        }
        var steps: [PlannedStep] = []
        for try await step in stream { steps.append(step) }
        guard case let .action(open)? = steps.first, case let .control(.cannot(reason))? = steps.last else {
            Issue.record("got \(steps)")
            return
        }
        #expect(open.action == .openApplication(name: "Ardia"))
        #expect(reason.contains("Ardia"))

        // After the opening the coordinator asks for more: it hears the same reason, never silence.
        let more = try #require(try await router.continuePlanner(
            transcript: request, context: RoutingContext(snapshot: browser, iteration: 1, sessionOpen: true)
        ))
        var next: [PlannedStep] = []
        for try await step in more { next.append(step) }
        #expect(next.count == 1)
        if case .control(.cannot)? = next.first {} else { Issue.record("got \(next)") }
    }

    private struct WindowMenu: MenuCommandPressing {
        func pressMenuItem(titledAnyOf titles: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome { .notPressed }
        func pressMenuItem(titledAnyOf titles: [String], inSubmenuTitledAnyOf submenus: [String], in app: AppRef, timeout: Duration) async -> MenuCommandOutcome {
            .pressed
        }
    }

    @Test func aWindowPlacedByItsMenuLeavesNothingToRunNorToExplain() async throws {
        var engine = try #require(await services().makeRouter() as? InvokedRouter).engine
        engine.menuCommand = WindowMenu()
        guard case let .local(steps, reply) = try await InvokedRouter(engine: engine).route(
            transcript: typed("Põe o Ardia na esquerda"), context: RoutingContext(snapshot: browser, sessionOpen: true)
        ) else {
            Issue.record("expected it done")
            return
        }
        #expect(steps.isEmpty && reply == nil)
    }
}
