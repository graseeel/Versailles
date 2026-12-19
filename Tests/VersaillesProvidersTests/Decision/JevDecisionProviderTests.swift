import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

/// Jev wire tests over `MockHTTPTransport` (no network). Fixtures follow the
/// **real** wire measured live in the Saint-Simon review: `score` criteria
/// is a flat list of levels, answers carry `legend`/`probabilities`, and
/// `box` needs `state` as an object referencing the image asset.
@Suite("JevDecisionProvider")
struct JevDecisionProviderTests {
    private static let endpoint = URL(string: "https://api.typesafe.ai/v1/systemone")!

    private func makeProvider(
        transport: MockHTTPTransport,
        limits: DecisionLimits = DecisionLimits(maxQuestions: 32, contextTokens: 128_000)
    ) -> JevDecisionProvider {
        JevDecisionProvider(
            configuration: .init(model: "jev-1.16.0", apiKey: Secret("test-key"), limits: limits),
            transport: transport
        )
    }

    private func image(_ w: Int = 300, _ h: Int = 300) -> ImagePayload {
        ImagePayload(data: Data([1, 2, 3]), mimeType: "image/png", pixelWidth: w, pixelHeight: h)
    }

    @Test func batchesQuestionsInOneCallAndDecodesAnswers() async throws {
        // Real score answer shape: score + legend + probabilities.
        let body = """
        {"answers":{"addressed":{"noul":0.97},"route":{"choice":"local_command","confidence":0.91},"urgency":{"score":0.03,"legend":{"low":"Baixa","high":"Alta"},"probabilities":{"low":0.9,"high":0.1}}},"usage":{"input_tokens":707}}
        """
        let transport = MockHTTPTransport()
        transport.addResponse(HTTPResponse(statusCode: 200, body: Data(body.utf8)), for: Self.endpoint)
        let provider = makeProvider(transport: transport)

        let response = try await provider.decide(DecisionRequest(
            evidence: [NamedEvidence(key: "utterance", value: .text("Versailles, abre o Mail"))],
            questions: [
                "addressed": DecisionQuestion(instructions: "É comigo?", kind: .noul),
                "route": DecisionQuestion(
                    instructions: "Classifique",
                    kind: .choice(options: [ChoiceOption(key: "local_command", label: "Comando local"), ChoiceOption(key: "agent_task", label: "Tarefa")], allowNone: false)
                ),
                "urgency": DecisionQuestion(instructions: "Urgência", criteria: "Baixa\nAlta", kind: .score),
            ]
        ))

        #expect(response.answers["addressed"] == .noul(0.97))
        #expect(response.answers["route"] == .choice(key: "local_command", scores: ["local_command": 0.91, "agent_task": 0.0]))
        #expect(response.answers["urgency"] == .score(0.03))
        #expect(response.usage.model == "jev-1.16.0")
        #expect(response.usage.inputTokens == 707)

        let recorded = transport.recordedRequests()
        #expect(recorded.count == 1) // one grouped call, never one per question
        let request = try #require(recorded.first)
        #expect(request.method == "POST")
        #expect(request.url == Self.endpoint)
        #expect(request.headers["Authorization"] == "Bearer test-key")
        #expect(request.headers["TypeSafe-Danger-Zone-Images"] == nil)
        let payload = try jsonObject(request.body)
        #expect(payload["model"] as? String == "jev-1.16.0")
        #expect(payload["state"] as? String == "Versailles, abre o Mail")
        let questions = try #require(payload["questions"] as? [String: Any])
        #expect(Set(questions.keys) == ["addressed", "route", "urgency"])
        #expect((questions["addressed"] as? [String: Any])?["type"] as? String == "noul")
        // D1: score criteria is a flat LIST of levels, never a string.
        let urgency = try #require(questions["urgency"] as? [String: Any])
        #expect(urgency["type"] as? String == "score")
        #expect(urgency["criteria"] as? [String] == ["Baixa", "Alta"])
    }

    @Test func boxWithTextAndImageUsesObjectStateReferencingAsset() async throws {
        let body = """
        {"answers":{"target_box":{"box":{"left":0.1,"top":0.2,"right":0.4,"bottom":0.5},"confidence":0.88}},"usage":{"input_tokens":100}}
        """
        let transport = MockHTTPTransport()
        transport.addResponse(HTTPResponse(statusCode: 200, body: Data(body.utf8)), for: Self.endpoint)
        let provider = makeProvider(transport: transport)

        let response = try await provider.decide(DecisionRequest(
            evidence: [
                NamedEvidence(key: "screen_img", value: .image(image())),
                NamedEvidence(key: "target", value: .text("Send button")),
            ],
            questions: ["target_box": DecisionQuestion(instructions: "Locate the Send button", kind: .box(imageEvidenceKey: "screen_img"))]
        ))

        guard case let .box(rect, confidence) = response.answers["target_box"] else {
            Issue.record("expected box answer, got \(String(describing: response.answers["target_box"]))")
            return
        }
        #expect(rect.origin.x == 0.1 && rect.origin.y == 0.2)
        #expect(abs(rect.size.width - 0.3) < 1e-9 && abs(rect.size.height - 0.3) < 1e-9)
        #expect(confidence == 0.88)

        let recorded = try #require(transport.recordedRequests().first)
        #expect(recorded.headers["TypeSafe-Danger-Zone-Images"] == "true")
        let payload = try jsonObject(recorded.body)
        // D2: with assets, state is an OBJECT mapping evidence→asset keys,
        // even with exactly one text entry (the bench/canonical form).
        let state = try #require(payload["state"] as? [String: Any])
        #expect(state["screen_img"] as? String == "screen_img")
        #expect(state["target"] as? String == "Send button")
        let assets = try #require(payload["assets"] as? [String: Any])
        let asset = try #require(assets["screen_img"] as? [String: Any])
        #expect(asset["type"] as? String == "image")
        #expect(asset["format"] as? String == "png")
        // Pure base64: no "data:" prefix (TypeSafe docs ≥1.16).
        #expect(asset["data_base64"] as? String == "AQID")
    }

    @Test func boxWithSingleImageOnlyUsesObjectState() async throws {
        let body = """
        {"answers":{"b":{"box":{"left":0,"top":0,"right":1,"bottom":1},"confidence":0.96}},"usage":{}}
        """
        let transport = MockHTTPTransport()
        transport.addResponse(HTTPResponse(statusCode: 200, body: Data(body.utf8)), for: Self.endpoint)
        let provider = makeProvider(transport: transport)
        _ = try await provider.decide(DecisionRequest(
            evidence: [NamedEvidence(key: "screen", value: .image(image()))],
            questions: ["b": DecisionQuestion(instructions: "Where?", kind: .box(imageEvidenceKey: "screen"))]
        ))
        let recorded = try #require(transport.recordedRequests().first)
        let payload = try jsonObject(recorded.body)
        let state = try #require(payload["state"] as? [String: Any])
        #expect(state["screen"] as? String == "screen")
    }

    @Test func scoreWithoutLevelsFailsPreflightWithoutSending() async throws {
        let transport = MockHTTPTransport()
        let provider = makeProvider(transport: transport)
        // No criteria at all → the real API would 422; we fail before sending.
        let request = DecisionRequest(
            evidence: [NamedEvidence(key: "u", value: .text("oi"))],
            questions: ["urgency": DecisionQuestion(instructions: "Urgência", kind: .score)]
        )
        await #expect(throws: VersaillesError.self) { _ = try await provider.decide(request) }
        #expect(transport.recordedRequests().isEmpty)

        // A single level is also rejected pre-flight.
        let oneLevel = DecisionRequest(
            evidence: [NamedEvidence(key: "u", value: .text("oi"))],
            questions: ["urgency": DecisionQuestion(instructions: "Urgência", criteria: "Alta", kind: .score)]
        )
        await #expect(throws: VersaillesError.self) { _ = try await provider.decide(oneLevel) }
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func boxReferencingMissingImageFailsPreflight() async throws {
        let transport = MockHTTPTransport()
        let provider = makeProvider(transport: transport)
        let request = DecisionRequest(
            evidence: [NamedEvidence(key: "utterance", value: .text("Send button"))],
            questions: ["target_box": DecisionQuestion(instructions: "Locate", kind: .box(imageEvidenceKey: "nonexistent"))]
        )
        await #expect(throws: VersaillesError.self) { _ = try await provider.decide(request) }
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func tinyImageFailsPreflight() async throws {
        let transport = MockHTTPTransport()
        let provider = makeProvider(transport: transport)
        let request = DecisionRequest(
            evidence: [NamedEvidence(key: "screen", value: .image(image(1, 1)))],
            questions: ["b": DecisionQuestion(instructions: "Where?", kind: .box(imageEvidenceKey: "screen"))]
        )
        await #expect(throws: VersaillesError.self) { _ = try await provider.decide(request) }
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func mapsHTTPErrorScrubbingLiteralKeyAndTimeout() async throws {
        // D4: the literal configured key in the body must never leak.
        let transport = MockHTTPTransport()
        transport.addResponse(
            HTTPResponse(statusCode: 500, body: Data("boom test-key tail".utf8)),
            for: Self.endpoint
        )
        let provider = makeProvider(transport: transport)
        let request = DecisionRequest(
            evidence: [NamedEvidence(key: "utterance", value: .text("oi"))],
            questions: ["warm": DecisionQuestion(instructions: "Saudação?", kind: .noul)]
        )
        do {
            _ = try await provider.decide(request)
            Issue.record("expected http error")
        } catch let error as VersaillesError {
            guard case let .http(status, preview) = error else {
                Issue.record("expected .http, got \(error)")
                return
            }
            #expect(status == 500)
            #expect(!preview.contains("test-key"))
            #expect(preview.contains("<redacted>"))
        }

        // Pattern-shaped secrets still redacted (api_key=…).
        let transport2 = MockHTTPTransport()
        transport2.addResponse(
            HTTPResponse(statusCode: 429, body: Data("rate limited api_key=should-not-leak".utf8)),
            for: Self.endpoint
        )
        let provider2 = makeProvider(transport: transport2)
        await #expect(throws: VersaillesError.http(status: 429, bodyPreview: "rate limited api_key=<redacted>")) {
            _ = try await provider2.decide(request)
        }

        let timeoutTransport = MockHTTPTransport()
        timeoutTransport.addRoute(MockHTTPRoute(url: Self.endpoint, error: .timeout))
        let timeoutProvider = makeProvider(transport: timeoutTransport)
        await #expect(throws: VersaillesError.timeout) {
            _ = try await timeoutProvider.decide(request)
        }
    }

    @Test func validatesAnswerDomains() async throws {
        // D5: noul outside [0,1], score:true (Bool), choice outside options,
        // box outside [0,1] / inverted → decoding, never clamped/fabricated.
        let cases: [(String, DecisionQuestion, String)] = [
            (#"{"answers":{"q":{"noul":1.7}},"usage":{}}"#,
             DecisionQuestion(instructions: "?", kind: .noul), "q"),
            (#"{"answers":{"q":{"noul":-0.5}},"usage":{}}"#,
             DecisionQuestion(instructions: "?", kind: .noul), "q"),
            (#"{"answers":{"q":{"score":true}},"usage":{}}"#,
             DecisionQuestion(instructions: "?", criteria: "Baixa\nAlta", kind: .score), "q"),
            (#"{"answers":{"q":{"choice":"evil_key","confidence":0.5}},"usage":{}}"#,
             DecisionQuestion(instructions: "?", kind: .choice(options: [ChoiceOption(key: "a", label: "A")], allowNone: false)), "q"),
            (#"{"answers":{"q":{"choice":"none","confidence":0.5}},"usage":{}}"#,
             DecisionQuestion(instructions: "?", kind: .choice(options: [ChoiceOption(key: "a", label: "A")], allowNone: false)), "q"),
            (#"{"answers":{"q":{"box":{"left":-0.5,"top":0,"right":2,"bottom":1},"confidence":0.5}},"usage":{}}"#,
             DecisionQuestion(instructions: "?", kind: .box(imageEvidenceKey: "screen")), "q"),
            (#"{"answers":{"q":{"box":{"left":0.8,"top":0,"right":0.2,"bottom":1},"confidence":0.5}},"usage":{}}"#,
             DecisionQuestion(instructions: "?", kind: .box(imageEvidenceKey: "screen")), "q"),
        ]
        for (body, question, key) in cases {
            let transport = MockHTTPTransport()
            transport.addResponse(HTTPResponse(statusCode: 200, body: Data(body.utf8)), for: Self.endpoint)
            let provider = makeProvider(transport: transport)
            var evidence = [NamedEvidence(key: "u", value: .text("oi"))]
            if case .box = question.kind {
                evidence.append(NamedEvidence(key: "screen", value: .image(image())))
            }
            let request = DecisionRequest(evidence: evidence, questions: [key: question])
            do {
                _ = try await provider.decide(request)
                Issue.record("expected decoding error for body: \(body)")
            } catch let error as VersaillesError {
                guard case .decoding = error else {
                    Issue.record("expected .decoding for \(body), got \(error)")
                    return
                }
            }
        }
    }

    @Test func rejectsNoneOptionWithAllowNonePreflight() async throws {
        // D6: a user option keyed "none" collides with the sentinel.
        let transport = MockHTTPTransport()
        let provider = makeProvider(transport: transport)
        let request = DecisionRequest(
            evidence: [NamedEvidence(key: "u", value: .text("oi"))],
            questions: ["q": DecisionQuestion(
                instructions: "?",
                kind: .choice(options: [ChoiceOption(key: "none", label: "The None Button"), ChoiceOption(key: "x", label: "X")], allowNone: true)
            )]
        )
        await #expect(throws: VersaillesError.self) { _ = try await provider.decide(request) }
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func rejectsDegenerateRequestsPreflight() async throws {
        // D7: zero questions, duplicate evidence keys.
        let transport = MockHTTPTransport()
        let provider = makeProvider(transport: transport)
        let empty = DecisionRequest(evidence: [], questions: [:])
        await #expect(throws: VersaillesError.self) { _ = try await provider.decide(empty) }
        let dup = DecisionRequest(
            evidence: [NamedEvidence(key: "a", value: .text("1")), NamedEvidence(key: "a", value: .text("2"))],
            questions: ["q": DecisionQuestion(instructions: "?", kind: .noul)]
        )
        await #expect(throws: VersaillesError.self) { _ = try await provider.decide(dup) }
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func acceptsLiteralNoneOptionWithoutAllowNone() async throws {
        // C-R1: user option keyed "none" with allowNone == false decodes as "none", not nil.
        let transport = MockHTTPTransport()
        transport.addResponse(
            HTTPResponse(statusCode: 200, body: Data(#"{"answers":{"q":{"choice":"none","confidence":0.85}}}"#.utf8)),
            for: Self.endpoint
        )
        let provider = makeProvider(transport: transport)
        let request = DecisionRequest(
            evidence: [NamedEvidence(key: "u", value: .text("oi"))],
            questions: ["q": DecisionQuestion(
                instructions: "?",
                kind: .choice(options: [ChoiceOption(key: "none", label: "The None Button"), ChoiceOption(key: "x", label: "X")], allowNone: false)
            )]
        )
        let response = try await provider.decide(request)
        #expect(response.answers["q"] == .choice(key: "none", scores: ["none": 0.85, "x": 0.0]))
    }

    @Test func rejectsDuplicateChoiceOptionKeysPreflight() async throws {
        // C-R2: duplicate option keys must fail pre-flight instead of collapsing silently.
        let transport = MockHTTPTransport()
        let provider = makeProvider(transport: transport)
        let request = DecisionRequest(
            evidence: [NamedEvidence(key: "u", value: .text("oi"))],
            questions: ["q": DecisionQuestion(
                instructions: "?",
                kind: .choice(options: [ChoiceOption(key: "a", label: "One"), ChoiceOption(key: "a", label: "Two")], allowNone: false)
            )]
        )
        await #expect(throws: VersaillesError.self) { _ = try await provider.decide(request) }
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func trimsModelOverrideWhitespaceAndRejectsBlank() async throws {
        // C-R3: surrounding whitespace is trimmed before validation; blank fails pre-flight.
        let transport = MockHTTPTransport()
        transport.addResponse(
            HTTPResponse(statusCode: 200, body: Data(#"{"answers":{"q":{"noul":0.9}}}"#.utf8)),
            for: Self.endpoint
        )
        let provider = makeProvider(transport: transport)
        let trimmed = DecisionRequest(
            evidence: [NamedEvidence(key: "u", value: .text("oi"))],
            questions: ["q": DecisionQuestion(instructions: "?", kind: .noul)],
            modelOverride: "  jev-custom  "
        )
        _ = try await provider.decide(trimmed)
        let body = try jsonObject(transport.recordedRequests().first?.body)
        #expect(body["model"] as? String == "jev-custom")

        let blank = DecisionRequest(
            evidence: [NamedEvidence(key: "u", value: .text("oi"))],
            questions: ["q": DecisionQuestion(instructions: "?", kind: .noul)],
            modelOverride: "   "
        )
        await #expect(throws: VersaillesError.self) { _ = try await provider.decide(blank) }
    }

    @Test func rejectsInvalidBoxConfidence() async throws {
        // C-R4: present-but-invalid confidence is a decoding error, never coerced to nil.
        let img = ImagePayload(data: Data([1, 2, 3]), mimeType: "image/png", pixelWidth: 300, pixelHeight: 300)
        for badBody in [
            #"{"answers":{"b":{"left":0.1,"top":0.2,"right":0.5,"bottom":0.6,"confidence":2.0}}}"#,
            #"{"answers":{"b":{"left":0.1,"top":0.2,"right":0.5,"bottom":0.6,"confidence":-0.1}}}"#,
            #"{"answers":{"b":{"left":0.1,"top":0.2,"right":0.5,"bottom":0.6,"confidence":true}}}"#,
        ] {
            let transport = MockHTTPTransport()
            transport.addResponse(
                HTTPResponse(statusCode: 200, body: Data(badBody.utf8)),
                for: Self.endpoint
            )
            let provider = makeProvider(transport: transport)
            let request = DecisionRequest(
                evidence: [NamedEvidence(key: "screen", value: .image(img))],
                questions: ["b": DecisionQuestion(instructions: "?", kind: .box(imageEvidenceKey: "screen"))]
            )
            do {
                _ = try await provider.decide(request)
                Issue.record("expected .decoding for \(badBody)")
            } catch let error as VersaillesError {
                guard case .decoding = error else {
                    Issue.record("expected .decoding for \(badBody), got \(error)")
                    return
                }
            }
        }
    }

    @Test func rejectsRequestsAboveMaxQuestions() async throws {
        let transport = MockHTTPTransport()
        let provider = makeProvider(
            transport: transport,
            limits: DecisionLimits(maxQuestions: 1, contextTokens: 1000)
        )
        let request = DecisionRequest(
            evidence: [],
            questions: [
                "a": DecisionQuestion(instructions: "A?", kind: .noul),
                "b": DecisionQuestion(instructions: "B?", kind: .noul),
            ]
        )
        await #expect(throws: VersaillesError.self) {
            _ = try await provider.decide(request)
            Issue.record("expected invalidInput for too many questions")
        }
        #expect(transport.recordedRequests().isEmpty)
    }

    private func jsonObject(_ data: Data?) throws -> [String: Any] {
        let data = try #require(data)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}
