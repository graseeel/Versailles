import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesTestSupport

@Test func providerRegistryRoutesToHighestPriorityEnabledProviderWithCapabilities() async {
    let registry = ProviderRegistry()
    let full = FakeDecisionProvider(id: ProviderID(rawValue: "full"), capabilities: [.decisionNoul, .decisionChoice, .decisionBox])
    let fast = FakeDecisionProvider(id: ProviderID(rawValue: "fast"), capabilities: [.decisionNoul, .decisionChoice])

    await registry.register(full, priority: 10)
    await registry.register(fast, priority: 20)

    #expect(await registry.decisionProvider(requiring: [.decisionNoul])?.id == fast.id)
    #expect(await registry.decisionProvider(requiring: [.decisionBox])?.id == full.id)

    await registry.setEnabled(false, id: fast.id, kind: .decision)
    #expect(await registry.decisionProvider(requiring: [.decisionNoul])?.id == full.id)

    await registry.setEnabled(false, id: full.id, kind: .decision)
    #expect(await registry.decisionProvider(requiring: [.decisionBox]) == nil)
}

@Test func providerRegistryRoutesEachProviderKindAndReturnsDescriptors() async {
    let registry = ProviderRegistry()
    let decision = FakeDecisionProvider(id: ProviderID(rawValue: "decision"))
    let generator = FakeGeneratorProvider(id: ProviderID(rawValue: "generator"))
    let speech = FakeSpeechToText(id: ProviderID(rawValue: "speech"))
    let voice = FakeTextToSpeech(id: ProviderID(rawValue: "voice"))

    await registry.register(decision, priority: 30)
    await registry.register(generator, priority: 20)
    await registry.register(speech, priority: 10)
    await registry.register(voice, priority: 5)

    #expect(await registry.decisionProvider()?.id == decision.id)
    #expect(await registry.generatorProvider(requiring: [.streamingOutput])?.id == generator.id)
    #expect(await registry.speechToTextProvider(requiring: [.streamingSpeechToText])?.id == speech.id)
    #expect(await registry.textToSpeechProvider()?.id == voice.id)

    let descriptors = await registry.all()
    #expect(descriptors.count == 4)
    #expect(descriptors.map(\.priority) == [30, 20, 10, 5])
    #expect(descriptors.first?.displayName == decision.displayName)
}

@Test func providerRegistryBreaksPriorityTiesByRegistrationOrder() async {
    let registry = ProviderRegistry()
    let first = FakeDecisionProvider(id: ProviderID(rawValue: "first"))
    let second = FakeDecisionProvider(id: ProviderID(rawValue: "second"))

    await registry.register(first, priority: 10)
    await registry.register(second, priority: 10)

    #expect(await registry.decisionProvider()?.id == first.id)
}

@Test func providerRegistryFallsBackWhenHigherPriorityCandidateIsOnlyPlainProvider() async {
    let registry = ProviderRegistry()
    let plain = FakeProvider(
        id: ProviderID(rawValue: "plain-decision"),
        kind: .decision,
        capabilities: [.decisionNoul]
    )
    let real = FakeDecisionProvider(id: ProviderID(rawValue: "real-decision"))

    await registry.register(plain, priority: 100)
    await registry.register(real, priority: 10)

    #expect(await registry.decisionProvider(requiring: [.decisionNoul])?.id == real.id)
}

@Test func providerRegistryRoutesByProtocolConformanceEvenWhenKindIsMislabeled() async {
    let registry = ProviderRegistry()
    let mislabeled = MislabeledDecisionProvider(id: ProviderID(rawValue: "mislabeled"))

    await registry.register(mislabeled, priority: 10)

    #expect(await registry.decisionProvider(requiring: [.decisionNoul])?.id == mislabeled.id)
}

private struct MislabeledDecisionProvider: DecisionProvider {
    let id: ProviderID
    let kind = ProviderKind.generator
    let displayName = "Mislabeled Decision"
    let capabilities: Set<Capability> = [.decisionNoul]
    let limits = DecisionLimits(maxQuestions: 1, contextTokens: 1)

    func decide(_ request: DecisionRequest) async throws -> DecisionResponse {
        DecisionResponse(
            answers: [:],
            usage: DecisionUsage(model: "mislabeled", latency: .zero)
        )
    }

    func warmUp() async {}
}
