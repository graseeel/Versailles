import Foundation
import Testing
@testable import VersaillesProviders
import VersaillesCore
import VersaillesTestSupport

/// Wire regression for `noul` questions. Live fact: Jev answers 422
/// (`questions.<key>.noul.criteria`: "Input should be a valid dictionary or object") when
/// `criteria` is a string, and 200 for the minimal `{type, instructions}` body.
@Suite("noul wire format")
struct NoulWireTests {
    private static let jevEndpoint = URL(string: "https://api.typesafe.ai/v1/systemone")!
    private static let geminiEndpoint = URL(string: "https://generativelanguage.googleapis.com/v1beta/decisions")!
    private static let okBody = "{\"answers\":{\"q\":{\"type\":\"noul\",\"noul\":0.5}}}"

    private func wireQuestion(_ question: DecisionQuestion) throws -> [String: Any] {
        try DecisionSupport.encodeQuestion(question, questionKey: "q")
    }

    @Test func noulWithoutCriteriaIsTheMinimalBody() throws {
        let wire = try wireQuestion(DecisionQuestion(instructions: "Is it a ping?", kind: .noul))
        #expect(Set(wire.keys) == ["type", "instructions"])
        #expect(wire["type"] as? String == "noul")
        #expect(wire["instructions"] as? String == "Is it a ping?")
    }

    @Test func noulCriteriaIsNeverSentAsAString() throws {
        let wire = try wireQuestion(DecisionQuestion(instructions: "Is it a ping?", criteria: "Only the word ping.", kind: .noul))
        #expect(wire["criteria"] == nil, "a string `criteria` makes Jev answer 422")
        #expect(wire["instructions"] as? String == "Is it a ping?\n\nCriteria: Only the word ping.")
    }

    @Test func blankNoulCriteriaIsTreatedAsAbsent() throws {
        let wire = try wireQuestion(DecisionQuestion(instructions: "Is it a ping?", criteria: " \n ", kind: .noul))
        #expect(Set(wire.keys) == ["type", "instructions"])
        #expect(wire["instructions"] as? String == "Is it a ping?")
    }

    @Test func scoreAndChoiceKeepTheirCriteriaShape() throws {
        let score = try wireQuestion(DecisionQuestion(instructions: "?", criteria: "Low;High", kind: .score))
        #expect(score["criteria"] as? [String] == ["Low", "High"])
        let choice = try wireQuestion(DecisionQuestion(
            instructions: "?", kind: .choice(options: [ChoiceOption(key: "a", label: "A")], allowNone: true)
        ))
        let criteria = try #require(choice["criteria"] as? [String: String])
        #expect(criteria["a"] == "A")
        #expect(criteria["none"] != nil)
        #expect(score["instructions"] as? String == "?")
    }

    @Test func jevAndGeminiSendTheSameNoulQuestion() async throws {
        let question = DecisionQuestion(instructions: "Addressed?", criteria: "Calibrated probability.", kind: .noul)
        let request = DecisionRequest(
            evidence: [NamedEvidence(key: "state", value: .text("oi"))], questions: ["q": question]
        )

        let jevTransport = MockHTTPTransport()
        jevTransport.addResponse(HTTPResponse(statusCode: 200, body: Data(Self.okBody.utf8)), for: Self.jevEndpoint)
        _ = try await JevDecisionProvider(
            configuration: .init(apiKey: Secret("k")), transport: jevTransport
        ).decide(request)

        let geminiTransport = MockHTTPTransport()
        geminiTransport.addResponse(HTTPResponse(statusCode: 200, body: Data(Self.okBody.utf8)), for: Self.geminiEndpoint)
        _ = try await GeminiDecisionProvider(
            configuration: .init(model: "gemini-decision-2", apiKey: Secret("k")), transport: geminiTransport
        ).decide(request)

        func sentQuestion(_ transport: MockHTTPTransport) throws -> [String: Any] {
            let body = try #require(transport.recordedRequests().first?.body)
            let json = try JSONSerialization.jsonObject(with: body)
            let root = try #require(json as? [String: Any])
            let questions = try #require(root["questions"] as? [String: Any])
            return try #require(questions["q"] as? [String: Any])
        }
        let jev = try sentQuestion(jevTransport)
        let gemini = try sentQuestion(geminiTransport)
        #expect(NSDictionary(dictionary: jev) == NSDictionary(dictionary: gemini))
        #expect(jev["criteria"] == nil)
    }
}
