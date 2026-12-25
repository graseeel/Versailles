import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// QuebraGalho's text model is asked for little hidden reasoning (first line in 1.9 s instead
/// of 6.8 s with `muse-ember-1.1`; `gpt-6-luna` 1.3 s with `none`); other endpoints are sent nothing.
@Suite("Reasoning effort default")
struct ReasoningEffortDefaultTests {
    private func builtGenerator(_ entry: ConfiguredProvider) async throws -> OpenAICompatibleGenerator {
        let secrets = InMemorySecretStore()
        if let ref = entry.secretRef {
            try await secrets.setSecret(Secret("qg-sk-testkey12345678"), for: ref)
        }
        let factory = ProviderFactory(secretStore: secrets, transport: MockHTTPTransport())
        let result = await factory.build(configuration: ProvidersConfiguration(providers: [entry]))
        let generator = await result.registry.generatorProvider(requiring: [.textGeneration])
        return try #require(generator as? OpenAICompatibleGenerator)
    }

    @Test func quebraGalhoAsksForLowReasoningExceptForGPTModelsWhichTakeNone() async throws {
        // The saved entry of 20/12/2026: mistral-5-flash, no options.
        var entry = ConfiguredProvider.quebraGalho(model: "mistral-5-flash", priority: 95)
        #expect(entry.options.isEmpty)
        #expect(try await builtGenerator(entry).configuration.reasoningEffort == "low")
        entry.model = "muse-ember-1.1"
        #expect(try await builtGenerator(entry).configuration.reasoningEffort == "low")
        // `none` is slower than `low` there (6.3 to 9.7 s against 1.9 to 2.4 s), faster on gpt-6-luna (1.3 s).
        entry.model = "gpt-6-luna"
        #expect(try await builtGenerator(entry).configuration.reasoningEffort == "none")
    }

    @Test func otherProvidersAreUnchanged() async throws {
        let openAI = try await builtGenerator(.openAI())
        #expect(openAI.configuration.reasoningEffort == "none")
        let custom = ConfiguredProvider.openAICompatible(
            id: ProviderID(rawValue: "meu"), displayName: "Meu", baseURL: URL(string: "https://llm.example.com/v1")!,
            model: "x", secretRef: SecretRef(name: "provider.meu.apiKey"), priority: 50
        )
        #expect(try await builtGenerator(custom).configuration.reasoningEffort == nil)
        #expect(ConfiguredProvider.quebraGalhoAnthropic().defaultReasoningEffort == nil)
    }

    @Test func chatGPTSubscriptionRemembersRefusedEffortsAcrossTenFactoryBuilds() async throws {
        let secrets = InMemorySecretStore()
        let gate = ChatGPTSessionGate()
        let session = ChatGPTSession(secretStore: secrets, transport: MockHTTPTransport(), gate: gate)
        try await session.save(ChatGPTRegistration(hostID: "urn:uuid:h", clientID: "oaiapp_t", email: "test@example.com"))
        try await session.save(ChatGPTTokens(
            clientID: "oaiapp_t", access: Secret("plan-access-value"), refresh: Secret("plan-refresh-value"),
            identity: Secret("plan-identity-value"), scopes: ["chatgpt.tokens.use.direct"],
            expiresAt: Date() + 3600
        ))
        var entry = ConfiguredProvider.chatGPTSubscription()
        entry.model = "gpt-effort-plan"
        let transport = EffortRefusingTransport(
            sse: """
            event: response.output_text.delta
            data: {"type":"response.output_text.delta","delta":"ok"}

            event: response.completed
            data: {"type":"response.completed","response":{"model":"\(entry.model)","usage":{"input_tokens":1,"output_tokens":1}}}


            """,
            shouldRefuse: { body in
                let effort = (body["reasoning"] as? [String: Any])?["effort"] as? String
                return effort == "none" || effort == "low"
            }
        )
        let factory = ProviderFactory(secretStore: secrets, transport: transport, chatGPTGate: gate)
        for _ in 0..<10 {
            let built = await factory.build(configuration: ProvidersConfiguration(providers: [entry]))
            #expect(built.issues.isEmpty)
            let generator = try #require(await built.registry.generatorProvider(requiring: [.textGeneration]))
            #expect(try await runText(generator) == "ok")
        }
        #expect(transport.requestCount == 12)
    }

    @Test func geminiRemembersRefusedEffortAcrossTenFactoryBuilds() async throws {
        let model = "gemini-effort-ten-builds"
        let entry = ConfiguredProvider.gemini(model: model)
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("AIzaSyTestKey1234567890"), for: try #require(entry.secretRef))
        let transport = EffortRefusingTransport(
            sse: """
            data: {"candidates":[{"content":{"parts":[{"text":"ok"}]},"finishReason":"STOP"}],"modelVersion":"\(model)"}


            """,
            shouldRefuse: { body in
                let level = ((body["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any])?["thinkingLevel"] as? String
                return level == "minimal"
            }
        )
        let factory = ProviderFactory(secretStore: secrets, transport: transport)
        for _ in 0..<10 {
            let built = await factory.build(configuration: ProvidersConfiguration(providers: [entry]))
            #expect(built.issues.isEmpty)
            let generator = try #require(await built.registry.generatorProvider(requiring: [.textGeneration]))
            #expect(try await runText(generator) == "ok")
        }
        #expect(transport.requestCount == 11)
    }

    @Test func openAICompatibleRemembersRefusedEffortsAcrossTenFactoryBuilds() async throws {
        let model = "gpt-effort-ten-builds"
        let entry = ConfiguredProvider.openAI(model: model)
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("sk-test-key-1234567890"), for: try #require(entry.secretRef))
        let transport = EffortRefusingTransport(
            sse: """
            data: {"choices":[{"delta":{"content":"ok"},"index":0}],"model":"\(model)"}

            data: [DONE]

            """,
            shouldRefuse: { body in
                let effort = body["reasoning_effort"] as? String
                return effort == "none" || effort == "low"
            }
        )
        let factory = ProviderFactory(secretStore: secrets, transport: transport)
        for _ in 0..<10 {
            let built = await factory.build(configuration: ProvidersConfiguration(providers: [entry]))
            #expect(built.issues.isEmpty)
            let generator = try #require(await built.registry.generatorProvider(requiring: [.textGeneration]))
            #expect(try await runText(generator) == "ok")
        }
        #expect(transport.requestCount == 12)
    }

    @Test func openAICompatibleMemoryDoesNotCrossDifferentHosts() async throws {
        let sharedModel = "gpt-effort-two-hosts"
        let openAIEntry = ConfiguredProvider.openAI(model: sharedModel)
        let quebraGalhoEntry = ConfiguredProvider.quebraGalho(model: sharedModel)
        let secrets = InMemorySecretStore()
        try await secrets.setSecret(Secret("sk-test-key-1234567890"), for: try #require(openAIEntry.secretRef))
        try await secrets.setSecret(Secret("qg-sk-testkey12345678"), for: try #require(quebraGalhoEntry.secretRef))
        let sse = """
        data: {"choices":[{"delta":{"content":"ok"},"index":0}],"model":"\(sharedModel)"}

        data: [DONE]

        """
        let openAITransport = EffortRefusingTransport(sse: sse) { body in
            let effort = body["reasoning_effort"] as? String
            return effort == "none" || effort == "low"
        }
        let openAIFactory = ProviderFactory(secretStore: secrets, transport: openAITransport)
        let openAIBuilt = await openAIFactory.build(configuration: ProvidersConfiguration(providers: [openAIEntry]))
        let openAIGen = try #require(await openAIBuilt.registry.generatorProvider(requiring: [.textGeneration]))
        #expect(try await runText(openAIGen) == "ok")
        let openAIAgain = await openAIFactory.build(configuration: ProvidersConfiguration(providers: [openAIEntry]))
        let openAIGenAgain = try #require(await openAIAgain.registry.generatorProvider(requiring: [.textGeneration]))
        #expect(try await runText(openAIGenAgain) == "ok")
        #expect(openAITransport.efforts == ["none", "low", nil, nil])

        // Same model name on another host still asks for "none" first.
        let qgTransport = EffortRefusingTransport(sse: sse) { _ in false }
        let qgFactory = ProviderFactory(secretStore: secrets, transport: qgTransport)
        let qgBuilt = await qgFactory.build(configuration: ProvidersConfiguration(providers: [quebraGalhoEntry]))
        let qgGen = try #require(await qgBuilt.registry.generatorProvider(requiring: [.textGeneration]))
        #expect(try await runText(qgGen) == "ok")
        #expect(qgTransport.efforts == ["none"])
    }

    private func runText(_ generator: any GeneratorProvider) async throws -> String {
        var text = ""
        let request = GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("go")])])
        for try await event in generator.generate(request) {
            if case let .textDelta(delta) = event { text += delta }
        }
        return text
    }
}

private final class EffortRefusingTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedBodies: [[String: Any]] = []
    private let sse: String
    private let shouldRefuse: @Sendable ([String: Any]) -> Bool

    init(sse: String, shouldRefuse: @escaping @Sendable ([String: Any]) -> Bool) {
        self.sse = sse
        self.shouldRefuse = shouldRefuse
    }

    var requestCount: Int { lock.withLock { recordedBodies.count } }
    var efforts: [String?] { lock.withLock { recordedBodies.map { $0["reasoning_effort"] as? String } } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        throw VersaillesError.unsupported("send")
    }

    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        let body = request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        lock.withLock { recordedBodies.append(body) }
        let refuse = shouldRefuse(body)
        let sse = sse
        return AsyncThrowingStream { continuation in
            if refuse {
                continuation.finish(throwing: VersaillesError.http(status: 400, bodyPreview: "unsupported value"))
            } else {
                continuation.yield(Data(sse.utf8))
                continuation.finish()
            }
        }
    }
}
