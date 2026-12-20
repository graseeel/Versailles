import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

@Suite("ChatGPT subscription configuration", .timeLimit(.minutes(1)))
struct ChatGPTSubscriptionConfigurationTests {
    private let secrets = InMemorySecretStore()
    private let gate = ChatGPTSessionGate()

    private func signIn(expiresIn seconds: TimeInterval = 3600, transport: any HTTPTransport = MockHTTPTransport()) async throws {
        let session = ChatGPTSession(secretStore: secrets, transport: transport, gate: gate)
        try await session.save(ChatGPTRegistration(hostID: "urn:uuid:h", clientID: "oaiapp_t", email: "ana@example.com"))
        try await session.save(ChatGPTTokens(
            clientID: "oaiapp_t", access: Secret("plan-access-value"), refresh: Secret("plan-refresh-value"),
            identity: Secret("plan-identity-value"), scopes: ["chatgpt.tokens.use.direct"],
            expiresAt: Date() + seconds
        ))
    }

    private func modelsTransport(status: Int = 200, _ json: String = "{}") -> ScriptedSSEHTTPTransport {
        ScriptedSSEHTTPTransport(sendHandler: { _ in HTTPResponse(statusCode: status, body: Data(json.utf8)) })
    }

    @Test func presetBelongsToTheTextGroupAndIsAddedOnce() throws {
        var configuration = ProvidersConfiguration.defaults
        let entry = try configuration.addChatGPTSubscription()
        #expect(entry.type == .chatGPTSubscription)
        #expect(entry.functionGroup == .text)
        #expect(configuration.groupedForUI().first { $0.group == .text }?.entries.last?.provider.id == entry.id)
        #expect(throws: VersaillesError.self) { try configuration.addChatGPTSubscription() }
    }

    @Test func savedConfigurationHasNoTokenAndRoundTrips() async throws {
        try await signIn()
        var configuration = ProvidersConfiguration()
        try configuration.addChatGPTSubscription()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ConfigurationStore(fileURL: folder.appendingPathComponent("providers.json"))
        try store.save(configuration)
        let text = try String(contentsOf: store.fileURL, encoding: .utf8)
        for forbidden in ["plan-access", "plan-refresh", "plan-identity", "ana@example.com", "oaiapp_t"] {
            #expect(!text.contains(forbidden))
        }
        #expect(try store.load() == configuration)
    }

    @Test func tokensOnlyEverGoToOpenAI() {
        var redirected = ConfiguredProvider.chatGPTSubscription()
        redirected.baseURL = URL(string: "https://evil.example/v1")
        #expect(ConfigurationValidator.validate(redirected) != nil)

        var otherSecret = ConfiguredProvider.chatGPTSubscription()
        otherSecret.secretRef = SecretRef(name: "provider.openai.apiKey")
        #expect(ConfigurationValidator.validate(otherSecret) != nil)

        // Another provider pointing at the ChatGPT records would send them as its API key.
        for name in ["provider.chatgpt.session", "provider.chatgpt.registration"] {
            var thief = ConfiguredProvider.openAI()
            thief.secretRef = SecretRef(name: name)
            #expect(ConfigurationValidator.validate(thief) != nil)
        }
        #expect(ConfigurationValidator.validate(.chatGPTSubscription()) == nil)
    }

    @Test func factoryBuildsTheGeneratorOnlyWhenSignedIn() async throws {
        let configuration = ProvidersConfiguration(providers: [.chatGPTSubscription()])
        let transport = ScriptedSSEHTTPTransport(steps: [.text("""
        data: {"type":"response.output_text.delta","delta":"oi"}

        data: {"type":"response.completed","response":{}}


        """)])
        let factory = ProviderFactory(secretStore: secrets, transport: transport, chatGPTGate: gate)
        let signedOut = await factory.build(configuration: configuration)
        #expect(signedOut.issues.map(\.kind) == [.missingSecret])

        try await signIn()
        let built = await factory.build(configuration: configuration)
        #expect(built.issues.isEmpty)
        let generator = try #require(await built.registry.generatorProvider())
        var text = ""
        for try await event in generator.generate(GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("oi")])])) {
            if case let .textDelta(delta) = event { text += delta }
        }
        #expect(text == "oi")
        // The access token, not the stored record that also holds the refresh token.
        #expect(transport.recordedRequests().first?.headers["Authorization"] == "Bearer plan-access-value")
    }

    @Test func connectionTestUsesTheModelListWithoutSpendingThePlan() async throws {
        try await signIn()
        let transport = modelsTransport(status: 200, #"{"models":[]}"#)
        let report = await ProviderConnectionTester(secretStore: secrets, transport: transport, chatGPTGate: gate).test(.chatGPTSubscription())
        #expect(report.isSuccess)
        let request = try #require(transport.recordedRequests().first)
        #expect(request.url.absoluteString == "https://api.openai.com/v1/models")
        #expect(request.headers["Authorization"] == "Bearer plan-access-value")
    }

    @Test(arguments: [
        (401, ProviderConnectionFailure.rejectedKey, "Entre de novo com o ChatGPT."),
        (403, .requestRejected, ChatGPTSubscriptionError.planNotEligible.messagePtBR),
        (429, .rateLimited, ChatGPTSubscriptionError.usageLimitReached.messagePtBR),
    ])
    func connectionTestExplainsRefusals(status: Int, failure: ProviderConnectionFailure, message: String) async throws {
        try await signIn()
        let tester = ProviderConnectionTester(secretStore: secrets, transport: modelsTransport(status: status), chatGPTGate: gate)
        let report = await tester.test(.chatGPTSubscription())
        #expect(report.failure == failure)
        #expect(report.messagePtBR == message)
        #expect(report.httpStatus == status)
        // A 401 puts the sign-in button back; a limit or a plan refusal does not.
        let account = try await ChatGPTSession(secretStore: secrets, transport: MockHTTPTransport(), gate: gate).account()
        #expect(account == (status == 401 ? .signedOut(lastEmail: "ana@example.com") : .connected(email: "ana@example.com")))
    }

    @Test func connectionTestWithoutAUsableSession() async throws {
        let tester = ProviderConnectionTester(
            secretStore: secrets,
            transport: modelsTransport(status: 400, #"{"error":"invalid_grant"}"#),
            chatGPTGate: gate
        )
        let never = await tester.test(.chatGPTSubscription())
        #expect(never.failure == .missingSecret)
        #expect(never.messagePtBR == "Entre com o ChatGPT para usar este provedor.")

        try await signIn(expiresIn: -1)
        let expired = await tester.test(.chatGPTSubscription())
        #expect(expired.failure == .rejectedKey)
        #expect(expired.messagePtBR == "Entre de novo com o ChatGPT.")
    }

    @Test func modelListKeepsTheServerOrderAndHidesInternalModels() async throws {
        try await signIn()
        let transport = modelsTransport(status: 200, """
        {"models":[
          {"slug":"gpt-6.2-sol","display_name":"GPT-6.2 Sol","visibility":"list"},
          {"slug":"internal","display_name":"Interno","visibility":"hide"},
          {"slug":"gpt-6-luna","display_name":"GPT-6 Luna","visibility":"list"}
        ]}
        """)
        let result = await ProviderConnectionTester(secretStore: secrets, transport: transport, chatGPTGate: gate)
            .listModels(for: .chatGPTSubscription())
        guard case let .loaded(models) = result else {
            Issue.record("expected models, got \(result)")
            return
        }
        #expect(models.map(\.id) == ["gpt-6.2-sol", "gpt-6-luna"])
        #expect(models.map(\.displayName) == ["GPT-6.2 Sol", "GPT-6 Luna"])
    }

    @Test func statusSpeaksOfTheAccountInsteadOfAKey() {
        let entry = ConfiguredProvider.chatGPTSubscription()
        func status(_ state: ProviderConnectionStatus.State, _ code: String? = nil) -> ProviderConnectionStatus {
            ProviderConnectionStatus(providerID: entry.id, state: state, code: code)
        }
        #expect(status(.keySaved).labelPtBR(for: entry, account: .connected(email: "ana@example.com")) == "Conectado como ana@example.com")
        #expect(status(.verified).labelPtBR(for: entry, account: .connected(email: nil)) == "Conectado ao ChatGPT")
        // After a 401 or invalid_grant, the badge must never claim "Conectado", even if the last test was verified.
        #expect(status(.keySaved).labelPtBR(for: entry, account: .signedOut(lastEmail: "ana@example.com")) == "Entre com o ChatGPT")
        #expect(status(.verified).labelPtBR(for: entry, account: .signedOut(lastEmail: "ana@example.com")) == "Entre com o ChatGPT")
        #expect(status(.failed, "rejected_key").labelPtBR(for: entry, account: .signedOut(lastEmail: nil)) == "Entre com o ChatGPT")
        #expect(status(.failed, "rate_limited").labelPtBR(for: entry, account: .connected(email: "ana@example.com")) == "Falhou no último teste")
        #expect(status(.failed, "rejected_key").detailPtBR(for: entry) == "Entre de novo com o ChatGPT.")
        #expect(status(.failed, "request_rejected").detailPtBR(for: entry) == "O ChatGPT recusou o pedido. Confira o modelo, o seu plano e a região.")
        #expect(status(.failed, "missing_secret").detailPtBR(for: entry) == "Entre com o ChatGPT para usar este provedor.")
        // Every other provider keeps the existing texts.
        #expect(status(.keySaved).labelPtBR(for: .openAI(), account: .signedOut(lastEmail: nil)) == "Chave salva")
    }
}
