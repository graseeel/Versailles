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
}
