import Foundation
import VersaillesCore

/// One piece of evidence sent to a decision model.
public enum DecisionEvidence: Hashable, Codable, Sendable {
    case text(String)
    case json(String)
    case image(ImagePayload)
    case audio(AudioPayload)
    case video(data: Data, mimeType: String)
}

/// A named piece of evidence; request order is significant.
public struct NamedEvidence: Hashable, Codable, Sendable {
    public var key: String
    public var value: DecisionEvidence

    public init(key: String, value: DecisionEvidence) {
        self.key = key
        self.value = value
    }
}

/// One option in a semantic choice question.
public struct ChoiceOption: Hashable, Codable, Sendable {
    public var key: String
    public var label: String

    public init(key: String, label: String) {
        self.key = key
        self.label = label
    }
}

/// A decision question, its grading criteria and its expected answer shape.
public struct DecisionQuestion: Hashable, Codable, Sendable {
    /// The answer shapes supported by decision providers.
    public enum Kind: Hashable, Codable, Sendable {
        case noul
        case choice(options: [ChoiceOption], allowNone: Bool)
        case score
        case box(imageEvidenceKey: String)
    }

    public var instructions: String
    public var criteria: String?
    public var kind: Kind

    public init(instructions: String, criteria: String? = nil, kind: Kind) {
        self.instructions = instructions
        self.criteria = criteria
        self.kind = kind
    }
}

/// One grouped decision request; all questions share the same evidence semantics.
public struct DecisionRequest: Hashable, Codable, Sendable {
    public var evidence: [NamedEvidence]
    public var questions: [String: DecisionQuestion]
    public var modelOverride: String?
    public var timeout: Duration?

    public init(
        evidence: [NamedEvidence],
        questions: [String: DecisionQuestion],
        modelOverride: String? = nil,
        timeout: Duration? = nil
    ) {
        self.evidence = evidence
        self.questions = questions
        self.modelOverride = modelOverride
        self.timeout = timeout
    }
}

/// One answer to a decision question.
public enum DecisionAnswer: Hashable, Codable, Sendable {
    case noul(Double)
    case choice(key: String?, scores: [String: Double])
    case score(Double)
    case box(Rect, confidence: Double?)
}

/// Usage accounting for one decision call.
public struct DecisionUsage: Hashable, Codable, Sendable {
    public var model: String
    public var inputTokens: Int?
    public var latency: Duration
    public var estimatedCostUSD: Double?

    public init(model: String, inputTokens: Int? = nil, latency: Duration, estimatedCostUSD: Double? = nil) {
        self.model = model
        self.inputTokens = inputTokens
        self.latency = latency
        self.estimatedCostUSD = estimatedCostUSD
    }
}

/// The grouped answers and usage returned by one decision call.
public struct DecisionResponse: Hashable, Codable, Sendable {
    public var answers: [String: DecisionAnswer]
    public var usage: DecisionUsage

    public init(answers: [String: DecisionAnswer], usage: DecisionUsage) {
        self.answers = answers
        self.usage = usage
    }
}

/// Provider-declared limits for grouped decision calls.
public struct DecisionLimits: Hashable, Codable, Sendable {
    public var maxQuestions: Int
    public var contextTokens: Int

    public init(maxQuestions: Int, contextTokens: Int) {
        self.maxQuestions = maxQuestions
        self.contextTokens = contextTokens
    }

    /// Router wait for a decision model that is not TypeSafe's own address. Measured 22/12/2026 on QuebraGalho with
    /// `jev-1.14` (8 calls, 2,900 tokens): median 914 ms, longest 2,059 ms; TypeSafe took 176 to 227 ms.
    public static let slowerAnswerTimeout: Duration = .milliseconds(2500)
}

/// A provider that answers grouped, low-latency decision questions.
public protocol DecisionProvider: Provider {
    /// Static limits callers should respect when batching questions and evidence.
    var limits: DecisionLimits { get }
    /// How long the router waits for this provider before the text model takes over. Nil: the router's own limit,
    /// which was measured on TypeSafe's own address.
    var answerTimeout: Duration? { get }
    /// Answers one grouped decision request.
    func decide(_ request: DecisionRequest) async throws -> DecisionResponse
    /// Opens or keeps warm the provider connection.
    func warmUp() async
}

public extension DecisionProvider {
    var answerTimeout: Duration? { nil }
}
