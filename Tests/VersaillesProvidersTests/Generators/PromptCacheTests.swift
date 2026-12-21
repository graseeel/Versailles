import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

/// Every generator reports the prompt tokens its provider served from cache, and Anthropic marks the
/// fixed system prompt as a cacheable prefix.
@Suite("Prompt cache")
struct PromptCacheTests {
    private static let hello = GenerationRequest(messages: [
        ChatMessage(role: .system, content: [.text("Fixed rules.")]),
        ChatMessage(role: .user, content: [.text("go")]),
    ])

    private func usage(of stream: AsyncThrowingStream<GenerationEvent, Error>) async throws -> GenerationUsage? {
        var usage: GenerationUsage?
        for try await event in stream { if case let .finished(item) = event { usage = item } }
        return usage
    }

    @Test func openAICompatibleReadsCachedTokens() async throws {
        let fixture = """
        data: {"model":"gpt-6-luna","choices":[{"index":0,"delta":{"content":"done"},"finish_reason":"stop"}]}

        data: {"model":"gpt-6-luna","choices":[],"usage":{"prompt_tokens":1068,"completion_tokens":44,"prompt_tokens_details":{"cached_tokens":1065}}}

        data: [DONE]

        """
        let generator = OpenAICompatibleGenerator(
            configuration: .openAI(model: "gpt-6-luna", apiKey: Secret("sk-proj-testkey12345678")),
            transport: ScriptedSSEHTTPTransport(steps: ScriptedSSEHTTPTransport.chunkedSteps(from: fixture, byteChunkSize: 13)))
        let usage = try #require(try await usage(of: generator.generate(Self.hello)))
        #expect(usage.inputTokens == 1068)
        #expect(usage.cachedInputTokens == 1065)
    }

    @Test func openAICompatibleWithoutDetailsSaysNothing() async throws {
        // muse-ember through QuebraGalho: no `prompt_tokens_details` at all (measured 20/12/2026).
        let fixture = """
        data: {"model":"muse-ember-1.1","choices":[{"index":0,"delta":{"content":"done"},"finish_reason":"stop"}]}

        data: {"model":"muse-ember-1.1","choices":[],"usage":{"prompt_tokens":2248,"completion_tokens":242}}

        data: [DONE]

        """
        let generator = OpenAICompatibleGenerator(
            configuration: .openAI(model: "muse-ember-1.1", apiKey: Secret("sk-proj-testkey12345678")),
            transport: ScriptedSSEHTTPTransport(steps: [.text(fixture)]))
        let usage = try #require(try await usage(of: generator.generate(Self.hello)))
        #expect(usage.cachedInputTokens == nil)
    }

    @Test func anthropicMarksTheSystemPromptAsACacheablePrefix() throws {
        let request = try AnthropicGenerator.makeHTTPRequest(
            for: RichGenerationRequest(base: Self.hello),
            configuration: .init(model: "claude-haiku-5-5", apiKey: Secret("sk-ant-testkey12345678")))
        let body = try #require(request.body)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let system = try #require(json["system"] as? [[String: Any]])
        #expect(system.count == 1)
        #expect(system[0]["type"] as? String == "text")
        #expect(system[0]["text"] as? String == "Fixed rules.")
        #expect((system[0]["cache_control"] as? [String: String]) == ["type": "ephemeral"])
        // The request-dependent part stays after the breakpoint, unmarked.
        let messages = try #require(json["messages"] as? [[String: Any]])
        let blocks = try #require(messages.first?["content"] as? [[String: Any]])
        #expect(blocks.allSatisfy { $0["cache_control"] == nil })
        // Two calls with the same system prompt send the same bytes for it.
        let again = try AnthropicGenerator.makeHTTPRequest(
            for: RichGenerationRequest(base: GenerationRequest(messages: [Self.hello.messages[0],
                ChatMessage(role: .user, content: [.text("another request")])])),
            configuration: .init(model: "claude-haiku-5-5", apiKey: Secret("sk-ant-testkey12345678")))
        let againBody = try #require(again.body)
        let againJSON = try #require(JSONSerialization.jsonObject(with: againBody) as? [String: Any])
        let first = try JSONSerialization.data(withJSONObject: system, options: [.sortedKeys])
        let againSystem = try #require(againJSON["system"])
        let second = try JSONSerialization.data(withJSONObject: againSystem, options: [.sortedKeys])
        #expect(first == second)
    }

    @Test func anthropicCachingCanBeTurnedOff() throws {
        let request = try AnthropicGenerator.makeHTTPRequest(
            for: RichGenerationRequest(base: Self.hello),
            configuration: .init(model: "claude-haiku-5-5", apiKey: Secret("sk-ant-testkey12345678"), promptCaching: false))
        let body = try #require(request.body)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["system"] as? String == "Fixed rules.")
    }

    @Test func anthropicReadsCacheReadTokens() async throws {
        let fixture = """
        event: message_start
        data: {"type":"message_start","message":{"model":"claude-haiku-5-5","usage":{"input_tokens":310,"cache_creation_input_tokens":0,"cache_read_input_tokens":702,"output_tokens":0}}}

        event: content_block_delta
        data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"done"}}

        event: message_delta
        data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":2}}

        event: message_stop
        data: {"type":"message_stop"}

        """
        let generator = AnthropicGenerator(
            configuration: .init(model: "claude-haiku-5-5", apiKey: Secret("sk-ant-testkey12345678")),
            transport: ScriptedSSEHTTPTransport(steps: ScriptedSSEHTTPTransport.chunkedSteps(from: fixture, byteChunkSize: 17)))
        let usage = try #require(try await usage(of: generator.generate(Self.hello)))
        #expect(usage.inputTokens == 310)
        #expect(usage.cachedInputTokens == 702)
    }

    @Test func geminiReadsImplicitCacheTokens() async throws {
        let fixture = """
        data: {"candidates":[{"content":{"parts":[{"text":"done"}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":5000,"cachedContentTokenCount":4096,"candidatesTokenCount":1},"modelVersion":"gemini-3.1-flash-lite"}

        """
        let generator = GeminiGenerator(
            configuration: .init(model: "gemini-3.1-flash-lite", apiKey: Secret("AIzaSyFakeKey123456789")),
            transport: ScriptedSSEHTTPTransport(steps: [.text(fixture)]))
        let usage = try #require(try await usage(of: generator.generate(Self.hello)))
        #expect(usage.cachedInputTokens == 4096)
    }
}
