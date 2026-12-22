import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

/// OpenRouter Decisions wire tests over `MockHTTPTransport` (no network, no key). The fixtures follow the shapes in
/// OpenRouter's documentation (`/docs/guides/features/decisions` and `decisions-schema`): typed answers, `probabilities`
/// on `choice`, `score` on `0…N-1`, and `refusal`.
@Suite("OpenRouterDecisionProvider")
struct OpenRouterDecisionProviderTests {
    private static let endpoint = URL(string: "https://openrouter.ai/api/v1/decisions")!
    private static let model = "nvidia/nemotron-3.5-decision-8b:free"

    private func makeProvider(
        transport: MockHTTPTransport,
        limits: DecisionLimits = DecisionLimits(maxQuestions: 32, contextTokens: 32_000)
    ) -> OpenRouterDecisionProvider {
        OpenRouterDecisionProvider(
            configuration: .init(model: Self.model, apiKey: Secret("test-key"), limits: limits),
            transport: transport
        )
    }

    private func reply(_ transport: MockHTTPTransport, _ body: String, status: Int = 200) {
        transport.addResponse(HTTPResponse(statusCode: status, body: Data(body.utf8)), for: Self.endpoint)
    }

    private let options = [ChoiceOption(key: "e0", label: "Send"), ChoiceOption(key: "e1", label: "Send Later")]

    private func elementRequest(allowNone: Bool = true) -> DecisionRequest {
        DecisionRequest(
            evidence: [
                NamedEvidence(key: "app", value: .text("Mail")),
                NamedEvidence(key: "requested_action", value: .text("send it now")),
            ],
            questions: [
                "element": DecisionQuestion(instructions: "Pick one", kind: .choice(options: options, allowNone: allowNone)),
                "exists": DecisionQuestion(instructions: "Does one exist?", kind: .noul),
            ]
        )
    }

    private func jsonObject(_ data: Data?) throws -> [String: Any] {
        let data = try #require(data)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: switch

    @Test func isOffUnlessTheInternalSwitchIsOn() {
        let configuration = OpenRouterDecisionProvider.Configuration(model: Self.model)
        #expect(OpenRouterDecisionProvider.makeIfEnabled(environment: [:], configuration: configuration, transport: MockHTTPTransport()) == nil)
        for value in ["", "0", "false", "no", "2"] {
            #expect(!OpenRouterDecisionProvider.isEnabled(environment: [OpenRouterDecisionProvider.enableVariable: value]))
        }
        for value in ["1", "true", "TRUE", " 1 "] {
            let provider = OpenRouterDecisionProvider.makeIfEnabled(
                environment: [OpenRouterDecisionProvider.enableVariable: value], configuration: configuration, transport: MockHTTPTransport()
            )
            #expect(provider != nil)
        }
    }

    // MARK: request

    @Test func sendsOneGroupedCallInTheJevFormatToTheDecisionsURL() async throws {
        let transport = MockHTTPTransport()
        reply(transport, """
        {"id":"gen-dec-1","model":"nvidia/nemotron-3.5-decision-8b:free","provider":"NVIDIA","answers":{"element":{"type":"choice","choice":"e0","probabilities":{"e0":0.97,"e1":0.03},"confidence":0.97},"exists":{"type":"noul","noul":0.99,"confidence":0.99}},"usage":{"input_tokens":120,"output_tokens":0,"cost":0}}
        """)
        let response = try await makeProvider(transport: transport).decide(elementRequest())

        #expect(response.answers["element"] == .choice(key: "e0", scores: ["e0": 0.97, "e1": 0.03]))
        #expect(response.answers["exists"] == .noul(0.99))
        #expect(response.usage.inputTokens == 120)
        #expect(response.usage.model == "nvidia/nemotron-3.5-decision-8b:free")
        #expect(response.usage.estimatedCostUSD == 0)

        let recorded = transport.recordedRequests()
        #expect(recorded.count == 1)
        let request = try #require(recorded.first)
        #expect(request.method == "POST")
        #expect(request.url == Self.endpoint)
        #expect(request.headers["Authorization"] == "Bearer test-key")
        #expect(request.headers["Content-Type"] == "application/json")
        #expect(request.headers["TypeSafe-Danger-Zone-Images"] == nil)
        let payload = try jsonObject(request.body)
        #expect(payload["model"] as? String == Self.model)
        #expect((payload["state"] as? [String: Any])?["app"] as? String == "Mail")
        #expect(payload["assets"] == nil)
        let questions = try #require(payload["questions"] as? [String: Any])
        #expect(Set(questions.keys) == ["element", "exists"])
        let element = try #require(questions["element"] as? [String: Any])
        #expect(element["type"] as? String == "choice")
        #expect(element["criteria"] as? [String: String] == ["e0": "Send", "e1": "Send Later", "none": "None of the options matches"])
        #expect((questions["exists"] as? [String: Any])?["type"] as? String == "noul")
    }

    @Test func aSingleTextEvidenceIsTheBareState() async throws {
        let transport = MockHTTPTransport()
        reply(transport, #"{"model":"m","answers":{"q":{"type":"noul","noul":0.2}},"usage":{"input_tokens":5}}"#)
        _ = try await makeProvider(transport: transport).decide(DecisionRequest(
            evidence: [NamedEvidence(key: "utterance", value: .text("abre o Mail"))],
            questions: ["q": DecisionQuestion(instructions: "É comigo?", kind: .noul)]
        ))
        let payload = try jsonObject(try #require(transport.recordedRequests().first).body)
        #expect(payload["state"] as? String == "abre o Mail")
    }

    @Test func stateAsMessagesSendsAOneMessageConversation() async throws {
        let transport = MockHTTPTransport()
        reply(transport, #"{"model":"m","answers":{"element":{"type":"choice","choice":"e0","confidence":0.9},"exists":{"type":"noul","noul":0.9}},"usage":{"input_tokens":5}}"#)
        let provider = OpenRouterDecisionProvider(
            configuration: .init(model: "langchain/raven-1:free", apiKey: Secret("test-key"), stateAsMessages: true), transport: transport
        )
        _ = try await provider.decide(elementRequest())
        let payload = try jsonObject(try #require(transport.recordedRequests().first).body)
        let state = try #require(payload["state"] as? [[String: Any]])
        #expect(state.count == 1)
        #expect(state[0]["role"] as? String == "user")
        #expect(state[0]["content"] as? String == "app: Mail\nrequested_action: send it now")
        // an image cannot ride in a message list here
        let image = ImagePayload(data: Data([1]), mimeType: "image/png", pixelWidth: 300, pixelHeight: 300)
        await #expect(throws: VersaillesError.self) {
            _ = try await provider.decide(DecisionRequest(
                evidence: [NamedEvidence(key: "i", value: .image(image))], questions: ["q": DecisionQuestion(instructions: "?", kind: .noul)]
            ))
        }
    }

    @Test func imagesGoToAssetsAsPureBase64AndStateReferencesThem() async throws {
        let transport = MockHTTPTransport()
        reply(transport, #"{"model":"m","answers":{"q":{"type":"noul","noul":0.5}},"usage":{"input_tokens":5}}"#)
        let image = ImagePayload(data: Data([1, 2, 3]), mimeType: "image/jpeg", pixelWidth: 300, pixelHeight: 300)
        _ = try await makeProvider(transport: transport).decide(DecisionRequest(
            evidence: [NamedEvidence(key: "screen", value: .image(image)), NamedEvidence(key: "target", value: .text("Send"))],
            questions: ["q": DecisionQuestion(instructions: "Is it visible?", kind: .noul)]
        ))
        let request = try #require(transport.recordedRequests().first)
        #expect(request.headers["TypeSafe-Danger-Zone-Images"] == nil)
        let payload = try jsonObject(request.body)
        let assets = try #require(payload["assets"] as? [String: Any])
        let screen = try #require(assets["screen"] as? [String: Any])
        #expect(screen["format"] as? String == "jpeg")
        #expect(screen["type"] as? String == "image")
        #expect(screen["data_base64"] as? String == Data([1, 2, 3]).base64EncodedString())
        let state = try #require(payload["state"] as? [String: Any])
        #expect(state["screen"] as? String == "screen")
        #expect(state["target"] as? String == "Send")
    }

    @Test func rejectsBeforeAnyCallWhatItCannotSend() async throws {
        let transport = MockHTTPTransport()
        let provider = makeProvider(transport: transport)
        let text = [NamedEvidence(key: "s", value: .text("x"))]
        let noul = DecisionQuestion(instructions: "?", kind: .noul)

        for badKey in ["", "a b", "chave:dois", "é", String(repeating: "k", count: 65)] {
            await #expect(throws: VersaillesError.self) {
                _ = try await provider.decide(DecisionRequest(evidence: text, questions: [badKey: noul]))
            }
        }
        await #expect(throws: VersaillesError.self) {
            _ = try await provider.decide(DecisionRequest(evidence: text, questions: ["b": DecisionQuestion(instructions: "?", kind: .box(imageEvidenceKey: "s"))]))
        }
        await #expect(throws: VersaillesError.self) {
            _ = try await provider.decide(DecisionRequest(evidence: [NamedEvidence(key: "a", value: .video(data: Data([1]), mimeType: "video/mp4"))], questions: ["q": noul]))
        }
        let webp = ImagePayload(data: Data([1]), mimeType: "image/webp", pixelWidth: 300, pixelHeight: 300)
        await #expect(throws: VersaillesError.self) {
            _ = try await provider.decide(DecisionRequest(evidence: [NamedEvidence(key: "i", value: .image(webp))], questions: ["q": noul]))
        }
        #expect(transport.recordedRequests().isEmpty) // every one failed before the network
    }

    // MARK: answers

    @Test func scoreIsNormalisedFromTheLevelIndexToZeroOne() async throws {
        let transport = MockHTTPTransport()
        reply(transport, #"{"model":"m","answers":{"u":{"type":"score","score":1.5,"probabilities":{"0":0.1,"1":0.4,"2":0.5},"confidence":0.5}},"usage":{"input_tokens":5}}"#)
        let response = try await makeProvider(transport: transport).decide(DecisionRequest(
            evidence: [NamedEvidence(key: "s", value: .text("x"))],
            questions: ["u": DecisionQuestion(instructions: "Urgency", criteria: "Low\nMedium\nHigh", kind: .score)]
        ))
        #expect(response.answers["u"] == .score(0.75))
        let payload = try jsonObject(try #require(transport.recordedRequests().first).body)
        let urgency = try #require((payload["questions"] as? [String: Any])?["u"] as? [String: Any])
        #expect(urgency["criteria"] as? [String] == ["Low", "Medium", "High"])
    }

    @Test func choiceNoneAndConfidenceFallback() async throws {
        let transport = MockHTTPTransport()
        reply(transport, #"{"model":"m","answers":{"element":{"type":"choice","choice":"none","confidence":0.9},"exists":{"type":"noul","noul":0.1}},"usage":{"input_tokens":5}}"#)
        let response = try await makeProvider(transport: transport).decide(elementRequest())
        // Without `probabilities`, the scores follow the Jev convention: chosen = confidence, the others 0.
        #expect(response.answers["element"] == .choice(key: nil, scores: ["e0": 0, "e1": 0, "none": 0.9]))
        #expect(response.answers["exists"] == .noul(0.1))
    }

    @Test func aRefusalFailsTheWholeCallClosed() async throws {
        let transport = MockHTTPTransport()
        reply(transport, #"{"model":"m","answers":{"element":{"type":"choice","choice":"e0","confidence":1},"exists":{"type":"refusal"}},"usage":{"input_tokens":5}}"#)
        do {
            _ = try await makeProvider(transport: transport).decide(elementRequest())
            Issue.record("a refusal must not produce a response")
        } catch let error as VersaillesError {
            guard case let .decoding(message) = error else { Issue.record("expected decoding, got \(error)"); return }
            #expect(message.contains("refused"))
            #expect(message.contains("exists"))
        }
    }

    @Test(arguments: [
        // missing answer
        #"{"model":"m","answers":{"element":{"type":"choice","choice":"e0","confidence":1}},"usage":{}}"#,
        // wrong type
        #"{"model":"m","answers":{"element":{"type":"noul","noul":0.5},"exists":{"type":"noul","noul":0.9}},"usage":{}}"#,
        // no type
        #"{"model":"m","answers":{"element":{"choice":"e0"},"exists":{"noul":0.9}},"usage":{}}"#,
        // unknown option
        #"{"model":"m","answers":{"element":{"type":"choice","choice":"zzz","confidence":1},"exists":{"type":"noul","noul":0.9}},"usage":{}}"#,
        // probability out of range
        #"{"model":"m","answers":{"element":{"type":"choice","choice":"e0","confidence":1},"exists":{"type":"noul","noul":1.4}},"usage":{}}"#,
        // boolean where a number belongs
        #"{"model":"m","answers":{"element":{"type":"choice","choice":"e0","confidence":1},"exists":{"type":"noul","noul":true}},"usage":{}}"#,
        // probability for an undeclared key
        #"{"model":"m","answers":{"element":{"type":"choice","choice":"e0","probabilities":{"e0":0.5,"x":0.5}},"exists":{"type":"noul","noul":0.9}},"usage":{}}"#,
        // no answers object
        #"{"model":"m"}"#,
        // not an object
        #"[1,2]"#,
    ])
    func malformedAnswersAreDecodingErrors(body: String) async throws {
        let transport = MockHTTPTransport()
        reply(transport, body)
        do {
            _ = try await makeProvider(transport: transport).decide(elementRequest())
            Issue.record("must fail: \(body)")
        } catch let error as VersaillesError {
            guard case .decoding = error else { Issue.record("expected decoding, got \(error)"); return }
        }
    }

    @Test func scoreOutsideTheLevelsIsADecodingError() async throws {
        let transport = MockHTTPTransport()
        reply(transport, #"{"model":"m","answers":{"u":{"type":"score","score":2.4}},"usage":{}}"#)
        await #expect(throws: VersaillesError.self) {
            _ = try await makeProvider(transport: transport).decide(DecisionRequest(
                evidence: [NamedEvidence(key: "s", value: .text("x"))],
                questions: ["u": DecisionQuestion(instructions: "?", criteria: "a;b;c", kind: .score)]
            ))
        }
    }

    // MARK: errors

    @Test func rateLimitSurfacesAsHTTP429WithoutRetryAndWithoutTheKey() async throws {
        let transport = MockHTTPTransport()
        reply(transport, #"{"error":{"code":429,"message":"Rate limit exceeded: free-models-per-day. key test-key"}}"#, status: 429)
        do {
            _ = try await makeProvider(transport: transport).decide(elementRequest())
            Issue.record("429 must throw")
        } catch let error as VersaillesError {
            guard case let .http(status, preview) = error else { Issue.record("expected http, got \(error)"); return }
            #expect(status == 429)
            #expect(!preview.contains("test-key"))
        }
        #expect(transport.recordedRequests().count == 1) // never retried: the caller's budget counts every attempt
    }

    @Test func transportErrorsPropagateAndTimeoutsMap() async throws {
        let transport = MockHTTPTransport()
        transport.addRoute(MockHTTPRoute(url: Self.endpoint, error: .timeout))
        await #expect(throws: VersaillesError.timeout) {
            _ = try await makeProvider(transport: transport).decide(elementRequest())
        }
    }

    @Test func respectsTheQuestionLimit() async throws {
        let transport = MockHTTPTransport()
        let provider = makeProvider(transport: transport, limits: DecisionLimits(maxQuestions: 1, contextTokens: 1_000))
        await #expect(throws: VersaillesError.self) {
            _ = try await provider.decide(self.elementRequest())
        }
        #expect(transport.recordedRequests().isEmpty)
    }
}
