import Foundation
import VersaillesCore

/// Which decision and planner providers the run used.
public enum AgentTestProviderMode: String, Hashable, Codable, Sendable {
    /// The user's saved configuration (FastPath only when no key is configured).
    case configured
    /// `VERSAILLES_AGENT_TEST_PROVIDER` script; no network.
    case scripted
}

/// Source of provider configuration when running in configured mode.
public enum AgentTestProviderConfigSource: String, Hashable, Codable, Sendable {
    /// Real saved configuration from the machine (onboarding completed).
    case userConfig
    /// Minimal in-memory test configuration built via `ProviderFactory` (`--agent-test-keys`, no onboarding).
    case testConfig
}

/// Final classification of one agent test run.
public enum AgentTestOutcome: String, Hashable, Codable, Sendable {
    /// The turn finished with every action successful.
    case succeeded
    /// The flow asked for a confirmation; the test mode never approves, so the run stopped there.
    case awaitingConfirmation
    /// The safety gate blocked a step.
    case blocked
    /// The run hit the paid HTTP call ceiling and stopped before leaving the machine.
    case paidCallLimit
    /// The run hit the timeout ceiling and was interrupted.
    case timedOut
    /// The session or its setup reported an error.
    case error
    /// The turn ended without success and without a more specific reason.
    case failed
}

/// `result.json` of one agent test run. Every free-text field is redacted before it is stored.
public struct AgentTestReport: Hashable, Codable, Sendable {
    public struct StateEntry: Hashable, Codable, Sendable {
        public var state: AgentState
        public var atMs: Int
    }

    public struct StageEntry: Hashable, Codable, Sendable {
        public var stage: LoopTimingStage
        public var detail: String?
        /// Milliseconds since the start of the turn, as measured by the coordinator.
        public var atMs: Int
    }

    public struct ActionEntry: Hashable, Codable, Sendable {
        /// The journal's sanitized canonical line (typed text and secure values are masked).
        public var line: String
        public var origin: ActionOrigin
        public var risk: RiskLevel?
        /// `success`, `failed`, `skipped` or `cancelled`.
        public var outcome: String
        public var reason: String?
        public var durationMs: Int
    }

    public struct ConfirmationEntry: Hashable, Codable, Sendable {
        public var summary: String
        public var risk: RiskLevel
        public var atMs: Int
        /// Always `false`: the test mode never approves a confirmation.
        public var approved: Bool
    }

    public struct Captures: Hashable, Codable, Sendable {
        public var before: String?
        public var after: String?

        public init(before: String? = nil, after: String? = nil) {
            self.before = before
            self.after = after
        }
    }

    public var schemaVersion: Int
    public var command: String
    public var provider: AgentTestProviderMode
    public var outcome: AgentTestOutcome
    public var error: String?
    public var startedAt: Date
    public var durationMs: Int
    public var states: [StateEntry]
    public var stages: [StageEntry]
    public var actions: [ActionEntry]
    public var confirmation: ConfirmationEntry?
    public var interruptions: [String]
    public var captures: Captures
    public var paidCalls: Int
    public var providerConfigSource: AgentTestProviderConfigSource?
    /// Present only when a recording took the microphone's place.
    public var audio: AgentTestAudioReport?
    /// What the pill answered, when the request was a question. Already without secrets (`AnswerText`); it stays in
    /// this local file and never goes to the log.
    public var answer: String?

    public init(schemaVersion: Int, command: String, provider: AgentTestProviderMode,
                outcome: AgentTestOutcome, error: String?, startedAt: Date, durationMs: Int,
                states: [StateEntry], stages: [StageEntry], actions: [ActionEntry],
                confirmation: ConfirmationEntry?, interruptions: [String], captures: Captures,
                paidCalls: Int = 0,
                providerConfigSource: AgentTestProviderConfigSource? = nil) {
        self.schemaVersion = schemaVersion
        self.command = command
        self.provider = provider
        self.outcome = outcome
        self.error = error
        self.startedAt = startedAt
        self.durationMs = durationMs
        self.states = states
        self.stages = stages
        self.actions = actions
        self.confirmation = confirmation
        self.interruptions = interruptions
        self.captures = captures
        self.paidCalls = paidCalls
        self.providerConfigSource = providerConfigSource
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decode(Int.self, forKey: .schemaVersion)
        command = try container.decode(String.self, forKey: .command)
        provider = try container.decode(AgentTestProviderMode.self, forKey: .provider)
        outcome = try container.decode(AgentTestOutcome.self, forKey: .outcome)
        error = try container.decodeIfPresent(String.self, forKey: .error)
        startedAt = try container.decode(Date.self, forKey: .startedAt)
        durationMs = try container.decode(Int.self, forKey: .durationMs)
        states = try container.decode([StateEntry].self, forKey: .states)
        stages = try container.decode([StageEntry].self, forKey: .stages)
        actions = try container.decode([ActionEntry].self, forKey: .actions)
        confirmation = try container.decodeIfPresent(ConfirmationEntry.self, forKey: .confirmation)
        interruptions = try container.decode([String].self, forKey: .interruptions)
        captures = try container.decode(Captures.self, forKey: .captures)
        paidCalls = try container.decodeIfPresent(Int.self, forKey: .paidCalls) ?? 0
        providerConfigSource = try container.decodeIfPresent(AgentTestProviderConfigSource.self,
                                                             forKey: .providerConfigSource)
        audio = try container.decodeIfPresent(AgentTestAudioReport.self, forKey: .audio)
        answer = try container.decodeIfPresent(String.self, forKey: .answer)
    }

    /// Pretty, key-sorted JSON with ISO-8601 dates.
    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    /// Masks credentials and personal data in a captured log.
    public static func redactLog(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { AgentTestRedaction.clean(String($0)) }
            .joined(separator: "\n")
    }
}

extension JSONDecoder {
    /// Decoder matching `AgentTestReport.encoded()`.
    public static var agentTest: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

enum AgentTestRedaction {
    private static let privacy = PrivacyRedactor()

    static func clean(_ text: String) -> String {
        privacy.redactText(Redactor.redact(text)).text
    }
}

/// Collects one run's events and builds its report. Events after `finish` are ignored.
public actor AgentTestRecorder {
    private let command: String
    private let provider: AgentTestProviderMode
    private let startedAt: Date
    private var states: [AgentTestReport.StateEntry] = []
    private var stages: [AgentTestReport.StageEntry] = []
    private var confirmation: AgentTestReport.ConfirmationEntry?
    private var interruptions: [String] = []
    private var errors: [String] = []
    private var finished: AgentTestReport?

    public init(command: String, provider: AgentTestProviderMode, startedAt: Date) {
        self.command = command
        self.provider = provider
        self.startedAt = startedAt
    }

    public var confirmationRequested: Bool { confirmation != nil }

    public func record(_ event: AgentEvent, at date: Date) {
        guard finished == nil else { return }
        let atMs = milliseconds(from: startedAt, to: date)
        switch event {
        case let .stateChanged(state):
            states.append(.init(state: state, atMs: atMs))
        case let .confirmationRequested(request):
            guard confirmation == nil else { return }
            confirmation = .init(summary: AgentTestRedaction.clean(request.summary), risk: request.risk,
                                 atMs: atMs, approved: false)
        case let .interrupted(source):
            interruptions.append(source.rawValue)
        case let .failure(error):
            errors.append(AgentTestRedaction.clean(String(describing: error)))
        case .transcript, .stepProposed, .stepFinished, .assistantSpeech:
            // Steps come from the journal's sanitized lines; speech and transcripts can echo input.
            break
        }
    }

    public func record(_ timing: LoopTimingEvent) {
        guard finished == nil else { return }
        stages.append(.init(stage: timing.stage, detail: timing.detail.map(AgentTestRedaction.clean),
                            atMs: Self.milliseconds(timing.elapsedSinceTurnStart)))
    }

    /// Records a failure outside the session, such as missing permissions or an unreadable script.
    public func recordError(_ message: String) {
        guard finished == nil else { return }
        errors.append(AgentTestRedaction.clean(message))
    }

    public func finish(succeeded: Bool, timedOut: Bool, journal: [JournalEntry],
                       captures: AgentTestReport.Captures, finishedAt: Date,
                       paidCalls: Int = 0, paidCallLimitExceeded: Bool = false,
                       providerConfigSource: AgentTestProviderConfigSource? = nil) -> AgentTestReport {
        if let finished { return finished }
        let outcome: AgentTestOutcome
        if confirmation != nil {
            outcome = .awaitingConfirmation
        } else if paidCallLimitExceeded {
            outcome = .paidCallLimit
        } else if timedOut {
            outcome = .timedOut
        } else if stages.contains(where: { $0.stage == .gateEvaluated && $0.detail == "block" }) {
            outcome = .blocked
        } else if !errors.isEmpty {
            outcome = .error
        } else {
            outcome = succeeded ? .succeeded : .failed
        }
        let report = AgentTestReport(
            schemaVersion: 1,
            command: AgentTestRedaction.clean(command),
            provider: provider,
            outcome: outcome,
            error: errors.isEmpty ? nil : errors.joined(separator: "; "),
            startedAt: startedAt,
            durationMs: milliseconds(from: startedAt, to: finishedAt),
            states: states,
            stages: stages,
            actions: journal.map(Self.action),
            confirmation: confirmation,
            interruptions: interruptions,
            captures: captures,
            paidCalls: paidCalls,
            providerConfigSource: providerConfigSource)
        finished = report
        return report
    }

    private static func action(_ entry: JournalEntry) -> AgentTestReport.ActionEntry {
        let outcome: String
        let reason: String?
        switch entry.outcome {
        case .success: (outcome, reason) = ("success", nil)
        case let .failed(why): (outcome, reason) = ("failed", why)
        case let .skipped(why): (outcome, reason) = ("skipped", why)
        case .cancelled: (outcome, reason) = ("cancelled", nil)
        }
        return .init(line: AgentTestRedaction.clean(entry.redactedLine ?? "<unrecorded>"), origin: entry.origin,
                     risk: entry.risk, outcome: outcome, reason: reason.map(AgentTestRedaction.clean),
                     durationMs: milliseconds(entry.duration))
    }

    private func milliseconds(from start: Date, to end: Date) -> Int {
        max(0, Int((end.timeIntervalSince(start) * 1000).rounded()))
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        return Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)
    }
}
