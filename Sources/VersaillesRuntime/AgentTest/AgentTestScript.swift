import Foundation
import VersaillesCore
import VersaillesProviders

/// A scripted replacement for the decision model and the planner, active only in agent test mode
/// (`VERSAILLES_AGENT_TEST_PROVIDER`). It makes no network call and costs nothing.
///
/// ```json
/// {
///   "version": 1,
///   "decisions": [{"route": {"choice": "agent_task"}, "addressed": {"noul": 1}}],
///   "plans": [["open \"Calculator\"", "press cmd+q", "done"]],
///   "hears": ["open the calculator and quit it"]
/// }
/// ```
///
/// Each decision call consumes the next entry of `decisions`; each planner call streams the
/// next entry of `plans`. Once a list runs out, decisions answer `agent_task` / addressed and
/// plans answer `done`. Plan lines are canonical action lines (`contratos.md` §3.1) or the
/// planner controls `done` and `ask "…"`; they are validated when the file is loaded.
///
/// `hears` is for a recording on a computer with no voice model: what each sentence of it says, in order. When it ends, the
/// next ones say nothing. Only the Windows app reads it; the Mac hears with the voice of its settings.
public struct AgentTestScript: Hashable, Codable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var decisions: [[String: ScriptedAnswer]]
    public var plans: [[String]]
    public var hears: [String]

    public init(decisions: [[String: ScriptedAnswer]] = [], plans: [[String]] = [], hears: [String] = []) {
        version = Self.currentVersion
        self.decisions = decisions
        self.plans = plans
        self.hears = hears
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case version, decisions, plans, hears
    }

    public init(from decoder: any Decoder) throws {
        try StrictKeys.check(decoder, allowed: CodingKeys.allCases.map(\.rawValue))
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        decisions = try container.decodeIfPresent([[String: ScriptedAnswer]].self, forKey: .decisions) ?? []
        plans = try container.decodeIfPresent([[String]].self, forKey: .plans) ?? []
        hears = try container.decodeIfPresent([String].self, forKey: .hears) ?? []
    }

    /// Decodes and validates a script file.
    public static func decode(_ data: Data) throws -> AgentTestScript {
        let script: AgentTestScript
        do {
            script = try JSONDecoder().decode(AgentTestScript.self, from: data)
        } catch let error as VersaillesError {
            throw error
        } catch {
            throw VersaillesError.invalidInput("agent test script: \(Self.describe(error))")
        }
        try script.validate()
        return script
    }

    public func validate() throws {
        guard version == Self.currentVersion else {
            throw VersaillesError.invalidInput("agent test script: unsupported version \(version)")
        }
        for (planIndex, plan) in plans.enumerated() {
            for (lineIndex, line) in plan.enumerated() where !Self.isPlannerLine(line) {
                throw VersaillesError.invalidInput(
                    "agent test script: plans[\(planIndex)][\(lineIndex)] is not a canonical action or control line")
            }
        }
    }

    /// A registry holding only the scripted decision provider and planner.
    public static func registry(for script: AgentTestScript) async -> ProviderRegistry {
        let registry = ProviderRegistry()
        await registry.register(ScriptedDecisionProvider(script: script), priority: 0)
        await registry.register(ScriptedPlannerProvider(script: script), priority: 0)
        return registry
    }

    static func isPlannerLine(_ raw: String) -> Bool {
        let line = raw.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty, !line.contains("\n"), !line.contains("\r") else { return false }
        if line.lowercased() == "done" { return true }
        if line.lowercased().hasPrefix("ask ") {
            let question = line.dropFirst(4).trimmingCharacters(in: .whitespaces)
            return question.count > 2 && question.hasPrefix("\"") && question.hasSuffix("\"")
        }
        return Action(line: line) != nil
    }

    private static func describe(_ error: any Error) -> String {
        switch error {
        case let DecodingError.dataCorrupted(context),
             let DecodingError.keyNotFound(_, context),
             let DecodingError.typeMismatch(_, context),
             let DecodingError.valueNotFound(_, context):
            let path = context.codingPath.map(\.stringValue).joined(separator: ".")
            return path.isEmpty ? context.debugDescription : "\(path): \(context.debugDescription)"
        default:
            return "unreadable JSON"
        }
    }
}

/// One scripted answer. Exactly one of `noul`, `score`, `choice` or `box` is set.
public enum ScriptedAnswer: Hashable, Codable, Sendable {
    case noul(Double)
    case score(Double)
    case choice(String?)
    case box(Rect, confidence: Double?)

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case noul, score, choice, box, confidence
    }

    private struct Box: Codable {
        var x: Double
        var y: Double
        var width: Double
        var height: Double
    }

    public init(from decoder: any Decoder) throws {
        try StrictKeys.check(decoder, allowed: CodingKeys.allCases.map(\.rawValue))
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kinds = [CodingKeys.noul, .score, .choice, .box].filter { container.contains($0) }
        guard kinds.count == 1, let kind = kinds.first else {
            throw VersaillesError.invalidInput("agent test script: each answer needs exactly one of noul, score, choice, box")
        }
        guard kind == .box || !container.contains(.confidence) else {
            throw VersaillesError.invalidInput("agent test script: confidence only applies to box")
        }
        switch kind {
        case .noul:
            let value = try container.decode(Double.self, forKey: .noul)
            guard (0...1).contains(value) else {
                throw VersaillesError.invalidInput("agent test script: noul must be between 0 and 1")
            }
            self = .noul(value)
        case .score:
            self = .score(try container.decode(Double.self, forKey: .score))
        case .choice:
            self = .choice(try container.decodeIfPresent(String.self, forKey: .choice))
        default:
            let box = try container.decode(Box.self, forKey: .box)
            self = .box(Rect(x: box.x, y: box.y, width: box.width, height: box.height),
                        confidence: try container.decodeIfPresent(Double.self, forKey: .confidence))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .noul(value): try container.encode(value, forKey: .noul)
        case let .score(value): try container.encode(value, forKey: .score)
        case let .choice(key): try container.encode(key, forKey: .choice)
        case let .box(rect, confidence):
            try container.encode(Box(x: rect.origin.x, y: rect.origin.y, width: rect.size.width,
                                     height: rect.size.height), forKey: .box)
            try container.encodeIfPresent(confidence, forKey: .confidence)
        }
    }
}

/// Rejects keys a script author probably mistyped (`plan` instead of `plans`).
private enum StrictKeys {
    private struct AnyKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }

    static func check(_ decoder: any Decoder, allowed: [String]) throws {
        let container = try decoder.container(keyedBy: AnyKey.self)
        if let unknown = container.allKeys.map(\.stringValue).sorted().first(where: { !allowed.contains($0) }) {
            throw VersaillesError.invalidInput("agent test script: unknown key \(unknown)")
        }
    }
}

/// Serves decisions from an `AgentTestScript`, in order.
public actor ScriptedDecisionProvider: DecisionProvider {
    public nonisolated let id = ProviderID(rawValue: "agent-test-scripted-decision")
    public nonisolated let kind = ProviderKind.decision
    public nonisolated let displayName = "Roteiro de teste (decisão)"
    public nonisolated let capabilities: Set<Capability> = [.textInput, .decisionNoul, .decisionChoice, .decisionScore]
    public nonisolated let limits = DecisionLimits(maxQuestions: 16, contextTokens: 128_000)

    private var pending: ArraySlice<[String: ScriptedAnswer]>

    public init(script: AgentTestScript) {
        pending = script.decisions[...]
    }

    public func decide(_ request: DecisionRequest) async throws -> DecisionResponse {
        let scripted = pending.popFirst() ?? [:]
        var answers: [String: DecisionAnswer] = [:]
        for (key, question) in request.questions {
            if let answer = try Self.answer(scripted[key], for: question, key: key) {
                answers[key] = answer
            }
        }
        return DecisionResponse(answers: answers,
                                usage: DecisionUsage(model: "agent-test-script", inputTokens: 0, latency: .zero,
                                                     estimatedCostUSD: 0))
    }

    public func warmUp() async {}

    private static func answer(_ scripted: ScriptedAnswer?, for question: DecisionQuestion,
                               key: String) throws -> DecisionAnswer? {
        switch (question.kind, scripted) {
        case (.noul, .noul(let value)?): return .noul(value)
        case (.noul, nil): return .noul(1)
        case (.score, .score(let value)?): return .score(value)
        case (.score, nil): return .score(1)
        case let (.choice(options, allowNone), scripted):
            let keys = options.map(\.key)
            let chosen: String?
            switch scripted {
            case let .choice(value)?: chosen = value
            case nil: chosen = keys.contains("agent_task") ? "agent_task" : keys.first
            default: throw mismatch(key)
            }
            if let chosen, !keys.contains(chosen) {
                throw VersaillesError.invalidInput("agent test script: \(chosen) is not an option of \(key)")
            }
            if chosen == nil, !allowNone {
                throw VersaillesError.invalidInput("agent test script: \(key) does not allow an empty choice")
            }
            let scores = Dictionary(uniqueKeysWithValues: keys.map { ($0, $0 == chosen ? 1.0 : 0.0) })
            return .choice(key: chosen, scores: scores)
        case (.box, .box(let rect, let confidence)?): return .box(rect, confidence: confidence)
        case (.box, nil): return nil
        default: throw mismatch(key)
        }
    }

    private static func mismatch(_ key: String) -> VersaillesError {
        .invalidInput("agent test script: answer for \(key) does not match the question kind")
    }
}

/// Streams planner output from an `AgentTestScript`, one plan per call.
public final class ScriptedPlannerProvider: GeneratorProvider, @unchecked Sendable {
    public let id = ProviderID(rawValue: "agent-test-scripted-planner")
    public let kind = ProviderKind.generator
    public let displayName = "Roteiro de teste (planejador)"
    public let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]

    // Guarded by `lock`; `generate` is synchronous by contract.
    private let lock = NSLock()
    private var pending: ArraySlice<[String]>

    public init(script: AgentTestScript) {
        pending = script.plans[...]
    }

    public func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let plan = lock.withLock { pending.popFirst() } ?? ["done"]
        return AsyncThrowingStream { continuation in
            for line in plan {
                continuation.yield(.textDelta(line + "\n"))
            }
            continuation.yield(.finished(GenerationUsage(model: "agent-test-script", inputTokens: 0,
                                                         outputTokens: 0, total: .zero)))
            continuation.finish()
        }
    }
}
