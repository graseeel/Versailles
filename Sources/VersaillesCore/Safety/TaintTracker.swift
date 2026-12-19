import Foundation

/// A stable reason a task or session became contaminated by untrusted input.
public enum TaintReason: String, Sendable, Hashable, Codable {
    case externalInstructions
    case untrustedStep
    case injectionScore
    case thirdPartyAudio
    case explicitExternalFollowing
    case externalAgent
    case unknownProvenance
}

/// Whether the current task is clean or contaminated by external instruction-like content.
public enum TaintState: Sendable, Hashable, Codable {
    case clean
    case contaminated(since: Date, reasons: Set<TaintReason>)
}

/// The source of external content that entered the instruction channel.
///
/// Codable compatibility: cases are only ever added, never renamed or removed, so decoders
/// that know an older subset keep reading every value they produced before.
public enum ExternalContentSource: String, Sendable, Hashable, Codable {
    case webPage
    case email
    case document
    case notification
    case clipboard
    case file
    case audio
    case externalAgent
    /// Text read from the screen generically, when no more specific source applies.
    case screen
    /// Any external content whose source cannot be honestly classified.
    case other
}

/// Events that contaminate or deliberately reset the task taint state.
public enum TaintEvent: Sendable, Hashable, Codable {
    case externalInstructionsUsed(source: ExternalContentSource)
    case untrustedStepProposed
    case injectionObserved(probability: Double)
    case thirdPartyAudioEnteredPipeline
    case userRequestedExternalFollowing
    case externalAgentInstruction
    case trustedNewTaskStarted(at: Date)
    case userClearedContext(at: Date)
    case sessionExpired(at: Date, taskWasActive: Bool)
}

/// Tracks contamination of one task/session. Cleaning is deliberate and never model-driven.
public actor TaintTracker {
    private var currentState: TaintState
    private let policy: SafetyPolicy

    public init(policy: SafetyPolicy = .default, initialState: TaintState = .clean) {
        self.policy = policy
        self.currentState = initialState
    }

    public func state() -> TaintState {
        currentState
    }

    /// Records one event and returns the resulting state.
    public func record(_ event: TaintEvent) -> TaintState {
        switch event {
        case .externalInstructionsUsed:
            contaminate(reason: .externalInstructions)
        case .untrustedStepProposed:
            contaminate(reason: .untrustedStep)
        case let .injectionObserved(probability):
            if probability.isNaN || probability >= policy.injectionTaintThreshold {
                contaminate(reason: .injectionScore)
            }
        case .thirdPartyAudioEnteredPipeline:
            contaminate(reason: .thirdPartyAudio)
        case .userRequestedExternalFollowing:
            contaminate(reason: .explicitExternalFollowing)
        case .externalAgentInstruction:
            contaminate(reason: .externalAgent)
        case let .trustedNewTaskStarted(at):
            currentState = .clean
            _ = at
        case let .userClearedContext(at):
            currentState = .clean
            _ = at
        case let .sessionExpired(at, taskWasActive):
            if !taskWasActive {
                currentState = .clean
            }
            _ = at
        }
        return currentState
    }

    private func contaminate(reason: TaintReason, at date: Date = Date()) {
        switch currentState {
        case .clean:
            currentState = .contaminated(since: date, reasons: [reason])
        case let .contaminated(since, reasons):
            var updated = reasons
            updated.insert(reason)
            currentState = .contaminated(since: since, reasons: updated)
        }
    }
}
