import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

/// Every generator tells whether its text stopped before the end, as its service says it, and nothing when the service does not say.
@Suite("Why a text stopped")
struct StopReasonTests {
    private static let request = GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("go")])])

    private func finished(_ generator: any GeneratorProvider) async throws -> (text: String, wasCut: Bool?) {
        var text = "", usage: GenerationUsage?
        for try await event in generator.generate(Self.request) {
            switch event {
            case let .textDelta(delta): text += delta
            case let .finished(value): usage = value
            }
        }
        return (text, try #require(usage).wasCut)
    }

    private static func script(_ lines: String...) -> ScriptedSSEHTTPTransport {
        ScriptedSSEHTTPTransport(steps: [.text(lines.map { "data: \($0)\n\n" }.joined())])
    }

    /// The reason comes before the count, and a gateway may leave it out or use a word of its own.
    @Test(arguments: [("\"stop\"", false), ("\"length\"", true), ("\"content_filter\"", true), ("null", nil), ("\"\"", nil), ("\"eos\"", nil)] as [(String, Bool?)])
    func openAICompatible(_ reason: String, _ wasCut: Bool?) async throws {
        let transport = Self.script(
            #"{"choices":[{"index":0,"delta":{"content":"O mar"},"finish_reason":null}]}"#,
            #"{"choices":[{"index":0,"delta":{},"finish_reason":\#(reason)}]}"#,
            #"{"choices":[],"usage":{"prompt_tokens":9,"completion_tokens":2}}"#, "[DONE]")
        let answer = try await finished(OpenAICompatibleGenerator(configuration: .ollama(model: "test"), transport: transport))
        #expect(answer.text == "O mar" && answer.wasCut == wasCut)
    }

    /// The last piece may hold the reason and no text at all. Only one reason is an end, and a stream that stops before it gives any is cut.
    @Test(arguments: [("STOP", false), ("MAX_TOKENS", true), ("SAFETY", true), ("OTHER", true), ("LANGUAGE", true), ("A_NEW_ONE", true), (nil, true)] as [(String?, Bool)])
    func gemini(_ said: String?, _ wasCut: Bool) async throws {
        let reason = said.map { #","finishReason":"\#($0)""# } ?? ""
        let transport = Self.script(
            #"{"candidates":[{"content":{"parts":[{"text":"O mar"}]}}]}"#,
            #"{"candidates":[{"index":0\#(reason)}],"usageMetadata":{"candidatesTokenCount":2,"thoughtsTokenCount":600}}"#)
        let answer = try await finished(GeminiGenerator(configuration: .init(model: "test"), transport: transport))
        #expect(answer.text == "O mar" && answer.wasCut == wasCut)
    }

    @Test(arguments: [("\"end_turn\"", false), ("\"stop_sequence\"", false), ("\"max_tokens\"", true), ("\"refusal\"", true), ("null", nil)] as [(String, Bool?)])
    func anthropic(_ reason: String, _ wasCut: Bool?) async throws {
        let transport = Self.script(
            #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"O mar"}}"#,
            #"{"type":"message_delta","delta":{"stop_reason":\#(reason)},"usage":{"output_tokens":2}}"#, #"{"type":"message_stop"}"#)
        let answer = try await finished(AnthropicGenerator(configuration: .init(model: "test"), transport: transport))
        #expect(answer.text == "O mar" && answer.wasCut == wasCut)

        // The command-line client passes the same words on.
        var state = ClaudeCodeGenerator.StreamState(model: "test")
        let outcome = ClaudeCodeGenerator.process(
            #"{"type":"stream_event","event":{"type":"message_delta","delta":{"stop_reason":\#(reason)}}}"#, state: &state)
        #expect(outcome == .none && state.usage().wasCut == wasCut)
    }
}
