import Foundation

/// The high-level decision produced by the SafetyGate for one action step.
public enum SafetyVerdictKind: String, Sendable, Hashable, Codable {
    case allow
    case confirm
    case block
}

/// Stable machine-readable reasons behind a safety decision.
public enum SafetyReason: String, Sendable, Hashable, Codable {
    case secureField
    /// Card number, security code, card expiry or CPF typed or pasted by the agent: blocked forever (rodada 3).
    case paymentOrIdentityData
    /// A risky step right after the agent read instructions aimed at it on the screen:
    /// blocked, with no confirmation.
    case suspiciousScreenText
    /// Granting access, authorizing, approving, releasing or withdrawing: asks unless the
    /// person's own words asked for it.
    case grantOrApprove
    case secretPayload
    case secretExfiltration
    case permissionDialog
    case selfApproval
    case payment
    case purchase
    case send
    case submit
    case sharing
    case permanentDelete
    case massDelete
    case install
    case shellReadOnly
    case shellWrite
    case shellNetwork
    case remoteCodeExecution
    case securityTampering
    case catastrophicDestruction
    case dangerousURLScheme
    case customURLScheme
    case passwordManager
    case systemSettings
    case upload
    case download
    case possibleDataLoss
    case sensitiveFlow
    case credentialAutofill
    case authenticationApproval
    case clipboardSecret
    case clipboardSensitiveData
    case clipboardBulkTransfer
    case sensitiveDataInput
    case personalDataInput
    case urlDataExfiltration
    case unresolvedEffectiveInput
    case unknownTarget
    case untrustedOrigin
    case contaminatedSession
    case injectionObserved
    case injectionSuspected
    case controlCharacter
}

/// The immutable result of evaluating one action step in one resolved context.
public struct SafetyEvaluation: Sendable, Hashable, Codable {
    public var verdict: SafetyVerdictKind
    public var risk: RiskLevel
    public var reasons: [SafetyReason]
    public var summary: String
    /// The question with text of the screen in it, for the pill alone (`ConfirmationQuestion.shown`). Never encoded.
    public var shown: String?
    public var requiresPhysicalConfirmation: Bool
    public var voiceConfirmationAllowed: Bool
    /// What a spoken yes needs here, when one is allowed.
    public var voiceApproval: VoiceApproval
    public var sessionRememberAllowed: Bool

    public init(
        verdict: SafetyVerdictKind,
        risk: RiskLevel,
        reasons: [SafetyReason],
        summary: String,
        requiresPhysicalConfirmation: Bool,
        voiceConfirmationAllowed: Bool,
        sessionRememberAllowed: Bool,
        voiceApproval: VoiceApproval? = nil
    ) {
        self.verdict = verdict
        self.risk = risk
        self.reasons = SafetyEvaluation.uniqued(reasons)
        self.summary = summary
        self.requiresPhysicalConfirmation = requiresPhysicalConfirmation
        self.voiceConfirmationAllowed = voiceConfirmationAllowed
        self.voiceApproval = voiceConfirmationAllowed && !requiresPhysicalConfirmation ? voiceApproval ?? .needed(for: reasons) : .byHand
        self.sessionRememberAllowed = sessionRememberAllowed
    }

    private enum CodingKeys: String, CodingKey {
        case verdict, risk, reasons, summary, requiresPhysicalConfirmation, voiceConfirmationAllowed, voiceApproval, sessionRememberAllowed
    }

    static func uniqued(_ reasons: [SafetyReason]) -> [SafetyReason] {
        var seen = Set<SafetyReason>()
        var result: [SafetyReason] = []
        for reason in reasons where !seen.contains(reason) {
            seen.insert(reason)
            result.append(reason)
        }
        return result
    }
}
