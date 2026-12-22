import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// A generator that answers some text, then fails: the failure must reach the caller as is.
private struct HalfAnswerGenerator: GeneratorProvider {
    let id = ProviderID(rawValue: "half")
    let kind = ProviderKind.generator
    let displayName = "Half"
    let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.yield(.textDelta("press cmd+l\n"))
            continuation.finish(throwing: VersaillesError.http(status: 500, bodyPreview: ""))
        }
    }
}

/// The planner uses the first connected text model that can answer.
///
/// the test Mac (20/12/2026): Jev for decisions and QuebraGalho (key saved, `mistral-5-nano`) for text;
/// Anthropic, OpenAI, Gemini and OpenRouter switched on, probably without keys.
@Suite("GeneratorFallback")
struct GeneratorFallbackTests {
    private static let done: [GenerationEvent] = [
        .textDelta("done\n"),
        .finished(GenerationUsage(model: "fake", inputTokens: 0, outputTokens: 1, total: .zero)),
    ]

    private func text(of stream: AsyncThrowingStream<GenerationEvent, Error>) async throws -> String {
        var text = ""
        for try await event in stream {
            if case let .textDelta(delta) = event { text += delta }
        }
        return text
    }

    private func request(withImage: Bool) -> GenerationRequest {
        var content: [ContentPart] = [.text("plan")]
        if withImage {
            content.append(.image(ImagePayload(data: Data([1, 2, 3]), mimeType: "image/png", pixelWidth: 32, pixelHeight: 32)))
        }
        return GenerationRequest(messages: [ChatMessage(role: .user, content: content)])
    }

    // MARK: Selection with the field configuration

    private func fieldRegistry(extraSecrets: [String: String] = [:]) async -> ProviderRegistry {
        var configuration = ProvidersConfiguration.defaults
        configuration.providers.append(.quebraGalho(model: "mistral-5-nano"))
        var secrets: [SecretRef: Secret] = [
            SecretRef(name: "provider.jev.apiKey"): Secret("test-only"),
            SecretRef(name: "provider.quebragalho.apiKey"): Secret("test-only"),
        ]
        for (name, value) in extraSecrets { secrets[SecretRef(name: name)] = Secret(value) }
        let factory = ProviderFactory(
            secretStore: InMemorySecretStore(secrets: secrets), transport: MockHTTPTransport(),
            platformFactories: PlatformProviderFactories(makeJev: { _, _, _ in FakeDecisionProvider() })
        )
        return await factory.build(configuration: configuration).registry
    }

    @Test func providersWithoutAKeyNeverReachThePlanner() async {
        let registry = await fieldRegistry()
        let ids = await registry.generatorProviders(requiring: [.textGeneration, .streamingOutput]).map(\.id.rawValue)
        // Anthropic (95), OpenAI (90), Gemini (85) and OpenRouter (80) have no key: only QuebraGalho is left.
        #expect(ids == ["quebragalho"])
    }

    @Test func anOldKeyAboveQuebraGalhoNoLongerHidesIt() async {
        let registry = await fieldRegistry(extraSecrets: ["provider.anthropic.apiKey": "expired"])
        let ids = await registry.generatorProviders(requiring: [.textGeneration, .streamingOutput]).map(\.id.rawValue)
        #expect(ids == ["anthropic", "quebragalho"])
        // Before: only `generatorProvider` (the first) was used, so a 401 from Anthropic ended the turn.
        #expect(await registry.generatorProvider(requiring: [.textGeneration, .streamingOutput])?.id.rawValue == "anthropic")
    }

    // MARK: Falling back

    @Test func aRefusedKeyHandsTheTurnToTheNextModel() async throws {
        let stale = FakeGeneratorProvider(id: ProviderID(rawValue: "anthropic"), failure: .http(status: 401, bodyPreview: ""))
        let quebraGalho = FakeGeneratorProvider(id: ProviderID(rawValue: "quebragalho"), fallbackEvents: Self.done)
        let generator = try #require(GeneratorFallback.make([stale, quebraGalho]))
        #expect(try await text(of: generator.generate(request(withImage: false))) == "done\n")
        #expect(stale.recordedRequests().count == 1)
        #expect(quebraGalho.recordedRequests().count == 1)
    }

    @Test func expiredSessionsAndDownServicesMoveOnToo() {
        for error: VersaillesError in [
            .http(status: 400, bodyPreview: "temperature is deprecated"), .http(status: 403, bodyPreview: ""), .http(status: 404, bodyPreview: ""), .http(status: 429, bodyPreview: ""),
            .http(status: 503, bodyPreview: ""), .network("offline"), .providerUnavailable("signed out"),
        ] {
            #expect(GeneratorFallback.movesOn(after: error), "\(error)")
        }
    }

    @Test func aRefusedRequestFallsToTheNextModelInTheSameTurn() async throws {
        let first = FakeGeneratorProvider(failure: .http(status: 400, bodyPreview: "temperature is deprecated"))
        let second = FakeGeneratorProvider(fallbackEvents: Self.done)
        let generator = try #require(GeneratorFallback.make([first, second]))
        _ = try await text(of: generator.generate(request(withImage: false)))
        #expect(second.recordedRequests().count == 1)
    }

    @Test func aTimeoutDoesNotMakeTheTurnWaitTwice() async throws {
        for error: VersaillesError in [.timeout, .cancelled, .invalidInput("bad")] {
            let first = FakeGeneratorProvider(failure: error)
            let second = FakeGeneratorProvider(fallbackEvents: Self.done)
            let generator = try #require(GeneratorFallback.make([first, second]))
            await #expect(throws: VersaillesError.self) { _ = try await text(of: generator.generate(request(withImage: false))) }
            #expect(second.recordedRequests().isEmpty, "\(error)")
        }
    }

    @Test func anAnswerThatStartedIsNeverMixedWithAnotherModel() async throws {
        let second = FakeGeneratorProvider(fallbackEvents: Self.done)
        let generator = try #require(GeneratorFallback.make([HalfAnswerGenerator(), second]))
        await #expect(throws: VersaillesError.self) { _ = try await text(of: generator.generate(request(withImage: false))) }
        #expect(second.recordedRequests().isEmpty)
    }

    @Test func aTextOnlyModelGetsTheRequestWithoutTheScreenImage() async throws {
        let visual = FakeGeneratorProvider(failure: .http(status: 401, bodyPreview: ""))
        let textOnly = FakeGeneratorProvider(
            capabilities: [.textInput, .textGeneration, .streamingOutput], fallbackEvents: Self.done
        )
        let generator = try #require(GeneratorFallback.make([visual, textOnly]))
        _ = try await text(of: generator.generate(request(withImage: true)))
        #expect(visual.recordedRequests().first?.messages.first?.content.count == 2)
        let sent = try #require(textOnly.recordedRequests().first)
        #expect(sent.messages.first?.content == [.text("plan")])
    }

    @Test func oneOrNoGeneratorNeedsNoWrapper() {
        let only = FakeGeneratorProvider(id: ProviderID(rawValue: "quebragalho"))
        #expect(GeneratorFallback.make([only])?.id.rawValue == "quebragalho")
        #expect(!(GeneratorFallback.make([only]) is GeneratorFallback))
        #expect(GeneratorFallback.make([]) == nil)
    }
}
