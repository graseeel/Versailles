import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// Every app takes the models that decide from the same place.
@Suite("The models that decide")
struct DecisionFactoriesTests {
    @Test(arguments: [ConfiguredProvider.jev(), .geminiDecision(), .openCodeDecision(), .quebraGalhoDecision()])
    func eachIsMadeAsItsEntrySays(_ preset: ConfiguredProvider) async throws {
        var entry = preset
        entry.capabilities = [.decisionChoice, .decisionNoul]
        entry.limits = ProviderLimits(maxQuestions: 3, contextTokens: 9_000, timeoutSeconds: 4)
        let secrets = InMemorySecretStore(), transport = MockHTTPTransport()
        try await secrets.setSecret(Secret("chave-inventada"), for: #require(entry.secretRef))
        let built = await ProviderFactory(secretStore: secrets, transport: transport, platformFactories: .decisions)
            .build(configuration: ProvidersConfiguration(providers: [entry]))
        #expect(built.issues.isEmpty)

        let provider = try #require(await built.registry.decisionProvider(requiring: [.decisionChoice, .decisionNoul]))
        #expect(provider.id == entry.id && provider.displayName == entry.displayName)
        #expect(provider.capabilities == entry.capabilities)
        #expect(provider.limits == DecisionLimits(maxQuestions: 3, contextTokens: 9_000))

        // Nobody is there to answer: what counts is who was asked, and with which key.
        await #expect(throws: (any Error).self) {
            try await provider.decide(DecisionRequest(
                evidence: [NamedEvidence(key: "utterance", value: .text("abre a porta"))],
                questions: ["addressed": DecisionQuestion(instructions: "É um pedido?", kind: .noul)]))
        }
        let asked = try #require(transport.recordedRequests().first), address = try #require(entry.baseURL)
        #expect(asked.url.absoluteString.hasPrefix(address.absoluteString))
        #expect(asked.headers.values.contains { $0.hasSuffix("chave-inventada") })
        #expect(asked.timeout == .seconds(4))
    }
}
