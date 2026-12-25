import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesWindows

/// With a model chosen and nothing to build it, nobody decides here, and nothing says so.
@Suite("Who decides on Windows", .serialized)
struct WindowsWhoDecidesTests {
    @Test(arguments: [ConfiguredProvider.jev(), .geminiDecision(), .openCodeDecision(), .quebraGalhoDecision()])
    func theOneThatWasChosenIsAsked(_ entry: ConfiguredProvider) async throws {
        let bench = try await SessionBench([entry]), now = Date()
        #expect(bench.router.engine.decisionProvider?.id == entry.id)
        let button = ScreenElement(id: ElementID(rawValue: "enviar"), role: .button, rawRole: "Button", label: "Enviar")
        let screen = AccessibilitySnapshot(app: AppRef(bundleID: "exemplo", name: "Exemplo", pid: 1), windowTitle: "Exemplo", elements: [button], capturedAt: now)
        let request = Transcript(id: UUID(), text: "acha o botão de enviar", isFinal: true, locale: "pt-BR",
                                 startedAt: now, updatedAt: now, providerID: FastPathEngine.typedProviderID)
        _ = try await bench.router.route(transcript: request, context: RoutingContext(snapshot: screen, sessionOpen: true))
        #expect(bench.transport.recordedRequests().map(\.url.host).contains(entry.baseURL?.host))
    }

    @Test func localModeAsksNobodyAndIsNotAMissingKey() async throws {
        let models = [ConfiguredProvider.jev(), .anthropic()]
        let chosen = try JSONEncoder().encode(OnboardingState(fastPathOnlyMode: true, fastPathOnlyUserChoice: true))
        let notChosen = try JSONEncoder().encode(OnboardingState())
        let welcomes: [(Data?, asks: Bool)] = [(nil, true), (notChosen, true), (chosen, false), (Data("{".utf8), false)]
        for (welcome, asks) in welcomes {
            let engine = try await SessionBench(models, welcome: welcome).router.engine
            #expect((engine.decisionProvider != nil) == asks && (engine.generator != nil) == asks)
            #expect(engine.missingDecision == (asks ? .notConfigured : .localMode))
        }
        let noKey = try await SessionBench(models, hasKeys: false, welcome: chosen).router.engine
        #expect(noKey.decisionProvider == nil && noKey.missingDecision == .notConfigured)
    }

    @Test(arguments: ["pt-BR", "en-US"])
    func nobodyToDecideUsesNoModelAndSaysWhatIsMissing(_ language: String) async throws {
        let previous = Locale.windowsLanguages
        Locale.windowsLanguages = [language]
        defer { Locale.windowsLanguages = previous }
        let bench = try await SessionBench([.openAI()]), now = Date()
        let request = Transcript(id: UUID(), text: "organiza os arquivos", isFinal: true, locale: language,
                                 startedAt: now, updatedAt: now, providerID: FastPathEngine.typedProviderID)
        let screen = AccessibilitySnapshot(app: AppRef(bundleID: "exemplo", name: "Exemplo", pid: 1),
                                           windowTitle: "Exemplo", elements: [], capturedAt: now)
        let route = try await bench.router.route(transcript: request, context: RoutingContext(snapshot: screen, sessionOpen: true))
        guard case let .local(steps, reply) = route else {
            Issue.record("Without a decision model, expected a spoken explanation, got \(route)")
            return
        }
        #expect(steps.isEmpty)
        #expect(reply == SpokenMessages.needsDecisionKey(preferredLanguages: [language], on: .windows))
        #expect(bench.transport.recordedRequests().isEmpty)
    }

    @Test func reservesAnswerInTheOrderOfTheScreenWhenTheFirstIsDown() async throws {
        let first = ConfiguredProvider.openAICompatible(
            id: ProviderID(rawValue: "first"), displayName: "Primeiro",
            baseURL: URL(string: "https://first.example/v1")!, model: "first-model",
            secretRef: SecretRef(name: "provider.first.apiKey"), priority: 100)
        let second = ConfiguredProvider.openAICompatible(
            id: ProviderID(rawValue: "second"), displayName: "Segundo",
            baseURL: URL(string: "https://second.example/v1")!, model: "second-model",
            secretRef: SecretRef(name: "provider.second.apiKey"), priority: 90)
        let bench = try await SessionBench([.jev(), first, second]), now = Date()
        let firstURL = URL(string: "https://first.example/v1/chat/completions")!
        let secondURL = URL(string: "https://second.example/v1/chat/completions")!
        bench.transport.addResponse(HTTPResponse(statusCode: 503, body: Data("down".utf8)), for: firstURL)
        bench.transport.addResponse(HTTPResponse(statusCode: 200, body: Data(Self.plan.utf8)), for: secondURL)

        let request = Transcript(id: UUID(), text: "organiza os arquivos", isFinal: true, locale: "pt-BR",
                                 startedAt: now, updatedAt: now, providerID: FastPathEngine.typedProviderID)
        let screen = AccessibilitySnapshot(app: AppRef(bundleID: "exemplo", name: "Exemplo", pid: 1),
                                           windowTitle: "Exemplo", elements: [], capturedAt: now)
        let context = RoutingContext(snapshot: screen, sessionOpen: true)
        guard case let .planner(stream) = try await bench.router.route(transcript: request, context: context) else {
            Issue.record("Expected the reserve to plan the request")
            return
        }
        var steps: [PlannedStep] = []
        for try await step in stream { steps.append(step) }
        #expect(steps == [.control(.done)])
        #expect(bench.transport.recordedRequests().map(\.url) == [firstURL, secondURL])
    }

    @Test func movingAReserveOnTheScreenChangesTheOrderOfTheNextSession() async throws {
        let first = ConfiguredProvider.openAICompatible(
            id: ProviderID(rawValue: "first"), displayName: "Primeiro",
            baseURL: URL(string: "https://first.example/v1")!, model: "first-model",
            secretRef: SecretRef(name: "provider.first.apiKey"), priority: 100)
        let second = ConfiguredProvider.openAICompatible(
            id: ProviderID(rawValue: "second"), displayName: "Segundo",
            baseURL: URL(string: "https://second.example/v1")!, model: "second-model",
            secretRef: SecretRef(name: "provider.second.apiKey"), priority: 90)
        let secrets = InMemorySecretStore()
        for entry in [ConfiguredProvider.jev(), first, second] {
            try await secrets.setSecret(Secret("chave-inventada"), for: try #require(entry.secretRef))
        }
        let settings = try Bench(saved: [.jev(), first, second], secrets: secrets)
        defer { settings.end() }
        await settings.settings.show(welcome: false)
        await settings.take("provider.up:second\t")
        #expect(try settings.store.load().groupedForUI()[1].entries.map(\.provider.id.rawValue) == ["second", "first"])

        let bench = try await SessionBench(store: settings.store, secrets: secrets), now = Date()
        let firstURL = URL(string: "https://first.example/v1/chat/completions")!
        let secondURL = URL(string: "https://second.example/v1/chat/completions")!
        bench.transport.addResponse(HTTPResponse(statusCode: 503, body: Data("down".utf8)), for: secondURL)
        bench.transport.addResponse(HTTPResponse(statusCode: 200, body: Data(Self.plan.utf8)), for: firstURL)
        let request = Transcript(id: UUID(), text: "organiza os arquivos", isFinal: true, locale: "pt-BR",
                                 startedAt: now, updatedAt: now, providerID: FastPathEngine.typedProviderID)
        let screen = AccessibilitySnapshot(app: AppRef(bundleID: "exemplo", name: "Exemplo", pid: 1),
                                           windowTitle: "Exemplo", elements: [], capturedAt: now)
        guard case let .planner(stream) = try await bench.router.route(
            transcript: request, context: RoutingContext(snapshot: screen, sessionOpen: true)
        ) else {
            Issue.record("Expected the reserve to plan the request")
            return
        }
        for try await _ in stream {}
        #expect(bench.transport.recordedRequests().map(\.url) == [secondURL, firstURL])
    }

    private static let plan = """
    data: {"id":"chatcmpl-test","model":"second-model","choices":[{"index":0,"delta":{"content":"done\\n"},"finish_reason":"stop"}]}

    data: [DONE]

    """
}
