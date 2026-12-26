import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

/// Every generator asks for the lowest reasoning its API takes, sends one more request with the next
/// effort when the API refuses it (HTTP 400, before any text), and tells the log what it sent.
@Suite("Reasoning effort ladder", .timeLimit(.minutes(5)))
struct ReasoningEffortLadderTests {
    private static let key = Secret("sk-test-key-1234567890")
    private static let refusal = SequencedTransport.Answer.fail(VersaillesError.http(status: 400, bodyPreview: "unsupported value"))

    private func request(effort: String? = nil) -> GenerationRequest {
        GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("go")])], reasoningEffort: effort)
    }

    private func run(_ stream: AsyncThrowingStream<GenerationEvent, Error>) async throws -> (String, GenerationUsage?) {
        var text = ""
        var usage: GenerationUsage?
        for try await event in stream {
            switch event {
            case let .textDelta(delta): text += delta
            case let .finished(value): usage = value
            }
        }
        return (text, usage)
    }

    private func bodies(_ transport: SequencedTransport) -> [[String: Any]] {
        transport.recorded().compactMap { request in
            request.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        }
    }

    // MARK: OpenAI-compatible

    private static let openAIAnswer = """
    data: {"choices":[{"delta":{"content":"ok"},"index":0}],"model":"gpt-6-luna"}

    data: [DONE]

    """

    private func openAI(
        effort: String?, _ transport: SequencedTransport, memory: GeneratorSupport.EffortMemory = .init()
    ) -> OpenAICompatibleGenerator {
        OpenAICompatibleGenerator(
            configuration: .init(
                baseURL: URL(string: "https://api.quebragalho.dev/v1")!, model: "gpt-6-luna", apiKey: Self.key,
                reasoningEffort: effort
            ),
            transport: transport,
            effortMemory: memory
        )
    }

    /// The memory outlives the generators, so a 400 that had a passing cause must not lower the model for good.
    @Test func aRefusalIsForgottenAfterAWhileAndUsingItDoesNotRenewIt() async throws {
        let calls = GeneratorSupport.EffortMemory.callsPerRefusal
        let transport = SequencedTransport(
            steps: [Self.refusal] + Array(repeating: .sse(Self.openAIAnswer), count: calls + 3)
        )
        let generator = openAI(effort: "none", transport)
        for _ in 0..<(calls + 3) {
            _ = try await run(generator.generate(request()))
        }
        let sent = bodies(transport).map { $0["reasoning_effort"] as? String }
        #expect(sent == ["none"] + Array(repeating: "low", count: calls + 1) + ["none", "none"])
    }

    @Test func aRememberedRefusalIsNotCarriedToAnotherLadder() async throws {
        let memory = GeneratorSupport.EffortMemory()
        let transport = SequencedTransport(steps: [Self.refusal, .sse(Self.openAIAnswer), .sse(Self.openAIAnswer)])
        _ = try await run(openAI(effort: "none", transport, memory: memory).generate(request()))
        _ = try await run(openAI(effort: "low", transport, memory: memory).generate(request()))
        #expect(bodies(transport).map { $0["reasoning_effort"] as? String } == ["none", "low", "low"])
    }

    @Test func openAICompatibleFallsFromNoneToLowToNothingAndRemembersIt() async throws {
        let transport = SequencedTransport(steps: [Self.refusal, Self.refusal, .sse(Self.openAIAnswer), .sse(Self.openAIAnswer)])
        let generator = openAI(effort: "none", transport)
        let (text, usage) = try await run(generator.generate(request()))
        #expect(text == "ok")
        #expect(usage?.reasoningEffort == nil)
        #expect(bodies(transport).map { $0["reasoning_effort"] as? String } == ["none", "low", nil])
        // The next call starts where the last one succeeded: no more refused requests.
        _ = try await run(generator.generate(request()))
        #expect(bodies(transport).map { $0["reasoning_effort"] as? String } == ["none", "low", nil, nil])
    }

    @Test func openAICompatibleKeepsNoneWhenTheModelTakesItAndReportsIt() async throws {
        let transport = SequencedTransport(steps: [.sse(Self.openAIAnswer)])
        let (_, usage) = try await run(openAI(effort: "none", transport).generate(request()))
        #expect(bodies(transport).map { $0["reasoning_effort"] as? String } == ["none"])
        #expect(usage?.reasoningEffort == "none")
    }

    @Test func openAICompatibleFallsBackToLowAndReportsLow() async throws {
        let transport = SequencedTransport(steps: [Self.refusal, .sse(Self.openAIAnswer)])
        let (_, usage) = try await run(openAI(effort: "none", transport).generate(request()))
        #expect(bodies(transport).map { $0["reasoning_effort"] as? String } == ["none", "low"])
        #expect(usage?.reasoningEffort == "low")
    }

    // MARK: Gemini

    private static let geminiAnswer = """
    data: {"candidates":[{"content":{"parts":[{"text":"ok"}]}}],"modelVersion":"gemini-3.1-flash-lite"}


    """

    private func gemini(_ transport: SequencedTransport) -> GeminiGenerator {
        GeminiGenerator(
            configuration: .init(model: "gemini-3.1-flash-lite", apiKey: Self.key), transport: transport,
            effortMemory: .init()
        )
    }

    private func thinkingLevel(_ body: [String: Any]) -> String? {
        ((body["generationConfig"] as? [String: Any])?["thinkingConfig"] as? [String: Any])?["thinkingLevel"] as? String
    }

    @Test func geminiAsksForMinimalThinkingAndReportsIt() async throws {
        let transport = SequencedTransport(steps: [.sse(Self.geminiAnswer)])
        let (text, usage) = try await run(gemini(transport).generate(request()))
        #expect(text == "ok")
        #expect(bodies(transport).map(thinkingLevel) == ["minimal"])
        #expect(usage?.reasoningEffort == "minimal")
    }

    @Test func geminiRetriesOnceWithoutThinkingConfigWhenRefused() async throws {
        let transport = SequencedTransport(steps: [Self.refusal, .sse(Self.geminiAnswer)])
        let (text, usage) = try await run(gemini(transport).generate(request()))
        #expect(text == "ok")
        #expect(bodies(transport).map(thinkingLevel) == ["minimal", nil])
        #expect(bodies(transport).last?["generationConfig"] == nil)
        #expect(usage?.reasoningEffort == nil)
    }

    @Test func geminiRequestEffortWinsAndIsNeverRetried() async throws {
        let transport = SequencedTransport(steps: [Self.refusal, .sse(Self.geminiAnswer)])
        await #expect(throws: VersaillesError.self) {
            _ = try await run(gemini(transport).generate(request(effort: "high")))
        }
        #expect(bodies(transport).map(thinkingLevel) == ["high"])
    }

    // MARK: Anthropic

    private static let anthropicAnswer = """
    event: message_start
    data: {"type":"message_start","message":{"id":"m","model":"claude-haiku-5-5","usage":{"input_tokens":3,"output_tokens":0}}}

    event: content_block_start
    data: {"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}

    event: content_block_delta
    data: {"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"ok"}}

    event: message_delta
    data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":1}}

    event: message_stop
    data: {"type":"message_stop"}


    """

    private func anthropic(_ transport: SequencedTransport) -> AnthropicGenerator {
        AnthropicGenerator(
            configuration: .init(model: "claude-haiku-5-5", apiKey: Self.key), transport: transport,
            effortMemory: .init()
        )
    }

    private func outputEffort(_ body: [String: Any]) -> String? {
        (body["output_config"] as? [String: Any])?["effort"] as? String
    }

    @Test func anthropicAsksForLowEffortNeverDisabledThinking() async throws {
        let transport = SequencedTransport(steps: [.sse(Self.anthropicAnswer)])
        let (text, usage) = try await run(anthropic(transport).generate(request()))
        #expect(text == "ok")
        #expect(bodies(transport).map(outputEffort) == ["low"])
        #expect(bodies(transport).first?["thinking"] == nil)
        #expect(usage?.reasoningEffort == "low")
    }

    @Test func anthropicRetriesOnceWithoutEffortWhenRefused() async throws {
        let transport = SequencedTransport(steps: [Self.refusal, .sse(Self.anthropicAnswer)])
        let (text, _) = try await run(anthropic(transport).generate(request()))
        #expect(text == "ok")
        #expect(bodies(transport).map(outputEffort) == ["low", nil])
    }

    @Test func anthropicRemembersARefusalInTheNextInstance() async throws {
        let transport = SequencedTransport(
            steps: [Self.refusal, .sse(Self.anthropicAnswer), .sse(Self.anthropicAnswer)]
        )
        // A model of its own: the public initializer's memory lives as long as the test process.
        let model = "claude-test-\(UUID().uuidString)"
        for _ in 0..<2 {
            let generator = AnthropicGenerator(
                configuration: .init(model: model, apiKey: Self.key), transport: transport
            )
            _ = try await run(generator.generate(request()))
        }
        #expect(bodies(transport).map(outputEffort) == ["low", nil, nil])
    }

    // MARK: ChatGPT plan

    private static let chatGPTAnswer = """
    event: response.output_text.delta
    data: {"type":"response.output_text.delta","delta":"ok"}

    event: response.completed
    data: {"type":"response.completed","response":{"model":"gpt-6.2-sol","usage":{"input_tokens":1,"output_tokens":1}}}


    """

    private func chatGPT(_ transport: SequencedTransport) -> ChatGPTSubscriptionGenerator {
        ChatGPTSubscriptionGenerator(
            configuration: .init(model: "gpt-6.2-sol"), tokens: StaticTokens(), transport: transport,
            effortMemory: .init()
        )
    }

    private func responsesEffort(_ body: [String: Any]) -> String? {
        (body["reasoning"] as? [String: Any])?["effort"] as? String
    }

    @Test func chatGPTPlanFallsFromNoneToLowToNothing() async throws {
        let transport = SequencedTransport(steps: [Self.refusal, Self.refusal, .sse(Self.chatGPTAnswer)])
        let (text, usage) = try await run(chatGPT(transport).generate(request()))
        #expect(text == "ok")
        #expect(bodies(transport).map(responsesEffort) == ["none", "low", nil])
        #expect(usage?.reasoningEffort == nil)
    }

    @Test func chatGPTPlanKeepsNoneWhenAccepted() async throws {
        let transport = SequencedTransport(steps: [.sse(Self.chatGPTAnswer)])
        let (_, usage) = try await run(chatGPT(transport).generate(request()))
        #expect(bodies(transport).map(responsesEffort) == ["none"])
        #expect(usage?.reasoningEffort == "none")
    }

    @Test func chatGPTPlanDoesNotRetryOtherRefusals() async throws {
        let transport = SequencedTransport(steps: [.fail(VersaillesError.http(status: 429, bodyPreview: ""))])
        await #expect(throws: ChatGPTSubscriptionError.self) {
            _ = try await run(chatGPT(transport).generate(request()))
        }
        #expect(bodies(transport).count == 1)
    }
}

/// Answers each `stream` call with the next scripted answer (the shared fake replays one script for every call).
private final class SequencedTransport: HTTPTransport, @unchecked Sendable {
    enum Answer: Sendable {
        case sse(String)
        case fail(VersaillesError)
    }

    private let lock = NSLock()
    private var answers: [Answer]
    private var requests: [HTTPRequest] = []

    init(steps: [Answer]) { answers = steps }

    func recorded() -> [HTTPRequest] { lock.withLock { requests } }

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        throw VersaillesError.unsupported("send")
    }

    func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
        let answer: Answer = lock.withLock {
            requests.append(request)
            return answers.isEmpty ? .fail(.network("no more answers")) : answers.removeFirst()
        }
        return AsyncThrowingStream { continuation in
            switch answer {
            case let .sse(text):
                continuation.yield(Data(text.utf8))
                continuation.finish()
            case let .fail(error):
                continuation.finish(throwing: error)
            }
        }
    }
}

private struct StaticTokens: ChatGPTTokenSource {
    func accessToken() async throws -> Secret { Secret("fake-access-token-for-tests") }
    func reject(_ token: Secret) async {}
}
