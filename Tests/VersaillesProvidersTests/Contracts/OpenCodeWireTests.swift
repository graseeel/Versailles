import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

@Suite("OpenCode session and refusals")
struct OpenCodeWireTests {
    private let key = Secret("fake-key-for-tests")
    private let request = RichGenerationRequest(base: GenerationRequest(messages: [ChatMessage(role: .user, content: [.text("oi")])]))
    private let modelOff = #"{"error":{"type":"permission_error","message":"Model access is disabled for m in this workspace. Change model access at https://opencode.ai/console/acct-12345/go?models=1"}}"#

    @Test func theSessionGoesOnlyInTextRequestsToOpenCode() throws {
        func messages(_ address: String) throws -> HTTPRequest {
            try AnthropicGenerator.makeHTTPRequest(for: request, configuration: .init(
                baseURL: #require(URL(string: address)), model: "m", apiKey: key))
        }
        func chat(_ address: String) throws -> HTTPRequest {
            try OpenAICompatibleGenerator.makeHTTPRequest(for: request, configuration: .init(
                baseURL: #require(URL(string: address)), model: "m", apiKey: key))
        }
        let sent = try [
            messages("https://opencode.ai/inference/go/anthropic"), messages("https://opencode.ai/inference/anthropic"),
            chat("https://opencode.ai/inference/go/openai/v1"), chat("https://opencode.ai/inference/openai/v1"),
        ].map { $0.headers[OpenCodeSession.header] }
        #expect(sent[0] != nil && UUID(uuidString: sent[0] ?? "") != nil)
        #expect(Set(sent).count == 1)
        for address in ["https://api.quebragalho.dev/v1", "https://opencode.ai.example.com/v1", "https://example.com/opencode.ai"] {
            #expect(try messages(address).headers[OpenCodeSession.header] == nil)
            #expect(try chat(address).headers[OpenCodeSession.header] == nil)
        }
        let decision = try JevDecisionProvider.makeHTTPRequest(
            for: DecisionRequest(evidence: [], questions: ["a": DecisionQuestion(instructions: "?", kind: .noul)]), model: "jev-1.16",
            configuration: .init(baseURL: #require(URL(string: "https://opencode.ai/inference/go/systemone/v1")), apiKey: key))
        #expect(decision.headers[OpenCodeSession.header] == nil)
    }

    private func textError(status: Int, body: String, at address: String) async throws -> (any Error)? {
        let base = try #require(URL(string: address))
        let transport = MockHTTPTransport(routes: [MockHTTPRoute(
            url: base.appending(path: "chat/completions"), error: VersaillesError.http(status: status, bodyPreview: body))])
        let generator = OpenAICompatibleGenerator(configuration: .init(baseURL: base, model: "m", apiKey: key), transport: transport)
        do {
            for try await _ in generator.generate(request.base) {}
            return nil
        } catch { return error }
    }

    @Test func aTextRefusalIsNamedAndLosesTheAccountAddress() async throws {
        let go = "https://opencode.ai/inference/go/openai/v1", balance = "https://opencode.ai/inference/openai/v1"
        let cases: [(Int, String, String, OpenCodeRefusal)] = [
            (402, "x", balance, .noBalance), (402, "x", go, .goLimit), (429, "x", go, .goLimit), (403, modelOff, go, .modelOff),
        ]
        for (status, body, address, refusal) in cases {
            let error = try #require(try await textError(status: status, body: body, at: address))
            #expect(OpenCodeRefusal(error) == refusal)
            #expect(!String(describing: error).contains("acct-12345"))
        }
        // An unknown refusal keeps its text, without the account; another service is left as it is.
        let other = try #require(try await textError(status: 400, body: "see https://opencode.ai/console/acct-12345/go now", at: go))
        #expect(other as? VersaillesError == .http(status: 400, bodyPreview: "see https://opencode.ai/console now"))
        let elsewhere = try #require(try await textError(status: 402, body: "x", at: "https://api.quebragalho.dev/v1"))
        #expect(elsewhere as? VersaillesError == .http(status: 402, bodyPreview: "x"))
    }

    @Test("the session and the refusal do not depend on how the address was typed", arguments: [
        "https://opencode.ai/inference/go/openai/v1/", "https://OpenCode.ai/inference/go/openai/v1", "https://opencode.ai/Inference/Go/OpenAI/V1",
    ])
    func typedByHand(_ address: String) async throws {
        let sent = try OpenAICompatibleGenerator.makeHTTPRequest(for: request, configuration: .init(
            baseURL: #require(URL(string: address)), model: "m", apiKey: key))
        #expect(sent.headers[OpenCodeSession.header] == OpenCodeSession.id)
        let url = sent.url
        #expect(OpenCodeRefusal(status: 402, body: "x", url: url) == .goLimit)
        #expect(OpenCodeRefusal(status: 429, body: "x", url: url) == .goLimit)
    }

    @Test("an address of messages that ends in v1 is the same one, with the session", arguments: [
        "https://opencode.ai/inference/anthropic", "https://opencode.ai/inference/anthropic/v1", "https://opencode.ai/inference/anthropic/v1/",
    ])
    func messagesTypedByHand(_ address: String) throws {
        let sent = try AnthropicGenerator.makeHTTPRequest(for: request, configuration: .init(
            baseURL: #require(URL(string: address)), model: "m", apiKey: key))
        #expect(sent.url.absoluteString == "https://opencode.ai/inference/anthropic/v1/messages")
        #expect(sent.headers[OpenCodeSession.header] == OpenCodeSession.id)
    }

    @Test func aDecisionRefusalIsNamedToo() async throws {
        let base = try #require(URL(string: "https://opencode.ai/inference/go/systemone/v1"))
        let transport = MockHTTPTransport()
        transport.addResponse(HTTPResponse(statusCode: 403, body: Data(modelOff.utf8)), for: base.appending(path: "systemone"))
        let provider = JevDecisionProvider(configuration: .init(baseURL: base, model: "jev-1.16", apiKey: key), transport: transport)
        await #expect(throws: VersaillesError.http(status: 403, bodyPreview: OpenCodeRefusal.modelOff.rawValue)) {
            _ = try await provider.decide(DecisionRequest(
                evidence: [NamedEvidence(key: "state", value: .text("a"))],
                questions: ["a": DecisionQuestion(instructions: "?", kind: .noul)]))
        }
    }
}
