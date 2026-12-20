import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore

/// Optional smoke tests that hit real provider APIs only when `VERSAILLES_LIVE=1`.
@Suite("LiveGenerators", .enabled(if: ProcessInfo.processInfo.environment["VERSAILLES_LIVE"] == "1"))
struct LiveGeneratorTests {
    @Test func openRouterLiveStreamSmokeTest() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let key = env["VERSAILLES_OPENROUTER_API_KEY"], !key.isEmpty else {
            return
        }
        let model = env["VERSAILLES_LIVE_OPENROUTER_MODEL"] ?? "openai/gpt-6-luna"
        let generator = OpenAICompatibleGenerator(
            configuration: .openRouter(model: model, apiKey: Secret(key), appTitle: "Versailles Live Test")
        )

        var output = ""
        for try await event in generator.generate(GenerationRequest(
            messages: [ChatMessage(role: .user, content: [.text("Reply with exactly: ok")])],
            maxOutputTokens: 16
        )) {
            if case let .textDelta(chunk) = event { output.append(chunk) }
        }
        #expect(!output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    @Test func geminiLiveStreamSmokeTest() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let key = env["VERSAILLES_GEMINI_API_KEY"], !key.isEmpty else {
            return
        }
        // Default verified against `GET /v1beta/models` on 19/12/2026: `gemini-2.5-flash`
        // is still listed, but generation returns HTTP 404 NOT_FOUND ("no longer available
        // to new users"), and Google's 404 message recommends `gemini-3.5-flash-lite`.
        // `VERSAILLES_LIVE_GEMINI_MODEL` overrides it (an empty value falls back too).
        let model = env["VERSAILLES_LIVE_GEMINI_MODEL"].flatMap { $0.isEmpty ? nil : $0 }
            ?? "gemini-3.5-flash-lite"
        let generator = GeminiGenerator(configuration: .init(model: model, apiKey: Secret(key)))

        var output = ""
        var usage: GenerationUsage?
        for try await event in generator.generate(GenerationRequest(
            messages: [ChatMessage(role: .user, content: [.text("Reply with exactly: ok")])],
            maxOutputTokens: 16
        )) {
            switch event {
            case let .textDelta(chunk):
                output.append(chunk)
            case let .finished(finishedUsage):
                usage = finishedUsage
            }
        }
        #expect(!output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        // End-to-end smoke: the `.finished` event arrives with real token accounting.
        #expect(usage != nil)
        #expect(usage?.inputTokens != nil)
        #expect(usage?.outputTokens != nil)
    }

    @Test func anthropicLiveStreamSmokeTest() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let key = env["ANTHROPIC_API_KEY"], !key.isEmpty else {
            return
        }
        let model = env["VERSAILLES_LIVE_ANTHROPIC_MODEL"] ?? "claude-haiku-5-5"
        let generator = AnthropicGenerator(configuration: .init(model: model, apiKey: Secret(key)))

        var output = ""
        for try await event in generator.generate(GenerationRequest(
            messages: [ChatMessage(role: .user, content: [.text("Reply with exactly: ok")])],
            maxOutputTokens: 16
        )) {
            if case let .textDelta(chunk) = event { output.append(chunk) }
        }
        #expect(!output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}
