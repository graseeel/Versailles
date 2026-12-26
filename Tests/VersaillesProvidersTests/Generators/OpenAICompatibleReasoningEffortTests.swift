import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

/// A provider-level reasoning effort (QuebraGalho's reasoning models answer the planner in 1.9 s
/// with "low" instead of 6.8 s), which never breaks an endpoint that refuses the field.
@Suite("OpenAICompatibleGenerator reasoning effort")
struct OpenAICompatibleReasoningEffortTests {
    /// Answers each `stream` call with the next scripted outcome and records every request body.
    final class SequencedTransport: HTTPTransport, @unchecked Sendable {
        enum Answer: Sendable {
            case sse(String)
            case fail(VersaillesError)
        }

        private let lock = NSLock()
        private var answers: [Answer]
        private var bodies: [[String: Any]] = []

        init(_ answers: [Answer]) {
            self.answers = answers
        }

        func requestBodies() -> [[String: Any]] {
            lock.withLock { bodies }
        }

        func send(_ request: HTTPRequest) async throws -> HTTPResponse {
            throw VersaillesError.unsupported("send")
        }

        func stream(_ request: HTTPRequest) -> AsyncThrowingStream<Data, Error> {
            let answer: Answer = lock.withLock {
                if let body = request.body,
                   let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] {
                    bodies.append(json)
                }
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

    private static let answer = """
    data: {"choices":[{"delta":{"role":"assistant"},"index":0}],"model":"muse-ember-1.1"}

    data: {"choices":[{"delta":{"content":"click @e1"},"index":0}],"model":"muse-ember-1.1"}

    data: [DONE]

    """

    private func configuration(effort: String?) -> OpenAICompatibleGenerator.Configuration {
        OpenAICompatibleGenerator.Configuration(
            id: ProviderID(rawValue: "quebragalho"),
            displayName: "QuebraGalho",
            baseURL: URL(string: "https://api.quebragalho.dev/v1")!,
            model: "muse-ember-1.1",
            apiKey: Secret("qg-sk-testkey12345678"),
            capabilities: [.textInput, .textGeneration, .streamingOutput],
            reasoningEffort: effort
        )
    }

    private func request(effort: String? = nil) -> GenerationRequest {
        GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("go")])], reasoningEffort: effort)
    }

    private func text(of stream: AsyncThrowingStream<GenerationEvent, Error>) async throws -> String {
        var text = ""
        for try await event in stream {
            if case let .textDelta(delta) = event { text += delta }
        }
        return text
    }

    @Test func providerDefaultIsSentWhenTheRequestSetsNone() async throws {
        let transport = SequencedTransport([.sse(Self.answer)])
        let generator = OpenAICompatibleGenerator(configuration: configuration(effort: "low"), transport: transport, effortMemory: .init())
        #expect(try await text(of: generator.generate(request())) == "click @e1")
        #expect(transport.requestBodies().map { $0["reasoning_effort"] as? String } == ["low"])
    }

    @Test func theRequestsOwnEffortWins() async throws {
        let transport = SequencedTransport([.sse(Self.answer)])
        let generator = OpenAICompatibleGenerator(configuration: configuration(effort: "low"), transport: transport, effortMemory: .init())
        _ = try await text(of: generator.generate(request(effort: "high")))
        #expect(transport.requestBodies().map { $0["reasoning_effort"] as? String } == ["high"])
    }

    @Test func withoutADefaultNothingIsSent() async throws {
        let transport = SequencedTransport([.sse(Self.answer)])
        let generator = OpenAICompatibleGenerator(configuration: configuration(effort: nil), transport: transport, effortMemory: .init())
        _ = try await text(of: generator.generate(request()))
        #expect(transport.requestBodies().count == 1)
        #expect(transport.requestBodies().first?["reasoning_effort"] == nil)
    }

    @Test func aRefusedDefaultIsDroppedOnceAndTheAnswerArrives() async throws {
        let transport = SequencedTransport([
            .fail(.http(status: 400, bodyPreview: "Unrecognized request argument supplied: reasoning_effort")),
            .sse(Self.answer),
        ])
        let generator = OpenAICompatibleGenerator(configuration: configuration(effort: "low"), transport: transport, effortMemory: .init())
        #expect(try await text(of: generator.generate(request())) == "click @e1")
        let bodies = transport.requestBodies()
        #expect(bodies.count == 2)
        #expect(bodies.first?["reasoning_effort"] as? String == "low")
        #expect(bodies.last?["reasoning_effort"] == nil)
    }

    @Test func aRequestedEffortIsNeverDroppedNorRetried() async throws {
        let transport = SequencedTransport([
            .fail(.http(status: 400, bodyPreview: "bad request")),
            .sse(Self.answer),
        ])
        let generator = OpenAICompatibleGenerator(configuration: configuration(effort: "low"), transport: transport, effortMemory: .init())
        await #expect(throws: VersaillesError.self) {
            _ = try await text(of: generator.generate(request(effort: "high")))
        }
        #expect(transport.requestBodies().count == 1)
    }

    @Test func otherFailuresAreNotRetried() async throws {
        let transport = SequencedTransport([
            .fail(.http(status: 503, bodyPreview: "all combo targets unavailable")),
            .sse(Self.answer),
        ])
        let generator = OpenAICompatibleGenerator(configuration: configuration(effort: "low"), transport: transport, effortMemory: .init())
        do {
            _ = try await text(of: generator.generate(request()))
            Issue.record("a 503 must surface")
        } catch let VersaillesError.http(status, _) {
            #expect(status == 503)
        }
        #expect(transport.requestBodies().count == 1)
    }

    /// The answer QuebraGalho gave `mistral-5-flash` on 20/12/2026 (status 200): keep-alive comments for
    /// 29 s, then an upstream error in the stream. No text comes out, and the error says the service failed.
    @Test func heartbeatsThenUpstreamErrorYieldNoTextAndAnUnavailableError() async throws {
        let recorded = """
        : heartbeat

        : heartbeat

        data: {"error":{"message":"upstream error","type":"api_error","code":"upstream_error"}}

        data: [DONE]

        """
        let transport = SequencedTransport([.sse(recorded)])
        let generator = OpenAICompatibleGenerator(configuration: configuration(effort: "low"), transport: transport, effortMemory: .init())
        var texts = 0
        do {
            for try await event in generator.generate(request()) {
                if case .textDelta = event { texts += 1 }
            }
            Issue.record("the upstream error must surface")
        } catch let VersaillesError.providerUnavailable(message) {
            #expect(message.contains("upstream error"))
        }
        #expect(texts == 0)
    }
}
