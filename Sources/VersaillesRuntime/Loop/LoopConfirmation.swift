import Foundation
import VersaillesCore

/// How a spoken utterance is classified while a confirmation request is pending.
public enum ConfirmationUtteranceClassification: Hashable, Sendable {
    /// User explicitly approved and policy permits voice approval.
    case approve
    /// User explicitly declined, cancelled, or asked to stop.
    case reject
    /// User uttered a yes-like answer that cannot approve under current safety rules
    /// (for example physical-only confirmation or missing required terms on high risk).
    /// Must not be treated as a barge-in.
    case nonAuthorizingAffirmative
    /// Unrelated new command or request that should barge in and cancel the active turn.
    case bargeIn
}

/// Classifies spoken replies while confirmation is pending, delegating safety rules to
/// `ConfirmationResponseEvaluator` whenever a `SafetyEvaluation` is attached.
public enum ConfirmationMatcher: Sendable {
    private static let genericApprovalPhrases: Set<String> = [
        "sim", "pode", "pode sim", "sim pode", "confirma", "confirmo", "confirmado", "aprovo", "aprovado",
        "autorizo", "autorizado", "yes", "yes confirm", "confirm", "confirmed", "approve", "approved",
        "allow", "allowed", "go ahead", "proceed",
    ]

    private static let genericRejectionPhrases: Set<String> = [
        "nao", "nao pode", "cancela", "cancelar", "cancele", "recuso", "recusar",
        "para", "pare", "parar", "interrompe", "interrompa", "no", "do not", "don t",
        "cancel", "stop", "reject", "rejected",
    ]

    public static func classify(
        _ text: String,
        evaluation: SafetyEvaluation?,
        voiceAllowed: Bool,
        expectedTerms: [String]
    ) -> ConfirmationUtteranceClassification {
        let normalized = normalize(text)
        guard !normalized.isEmpty else { return .bargeIn }

        // Confirmation answers are intentionally exact-match only. A compound sentence is a
        // new command, never an approval of the old pending action.
        if genericRejectionPhrases.contains(normalized) {
            return .reject
        }

        guard isExactAffirmative(normalized, evaluation: evaluation, expectedTerms: expectedTerms) else {
            return .bargeIn
        }

        if let evaluation {
            if ConfirmationResponseEvaluator.isApprovalText(
                normalized,
                evaluation: evaluation,
                expectedTerms: expectedTerms
            ) {
                return voiceAllowed ? .approve : .nonAuthorizingAffirmative
            }
            return .nonAuthorizingAffirmative
        }

        return voiceAllowed ? .approve : .nonAuthorizingAffirmative
    }

    /// Whether `text` can only be an answer to a question: an approval, alone or naming what is approved ("pode mandar"), or a
    /// refusal. What it answers, if anything, is `classify`'s to say.
    static func isAnswer(_ text: String) -> Bool {
        let words = normalize(text)
        if genericApprovalPhrases.contains(words) || genericRejectionPhrases.contains(words) { return true }
        return ["enviar", "pagar", "apagar", "fechar"].contains { term in
            let said = ConfirmationResponseEvaluator.sayingTheTerms(words, [term])
            return genericApprovalPhrases.contains { said == "\($0) \(term)" }
        }
    }

    private static func isExactAffirmative(
        _ normalized: String,
        evaluation: SafetyEvaluation?,
        expectedTerms: [String]
    ) -> Bool {
        if genericApprovalPhrases.contains(normalized) {
            return true
        }

        let normalized = ConfirmationResponseEvaluator.sayingTheTerms(normalized, expectedTerms)
        let terms = expectedTerms
            .map { normalize($0) }
            .filter { !$0.isEmpty }
        guard !terms.isEmpty else { return false }

        // An approval may repeat the critical terms, and at high risk it has to, but the whole utterance
        // still has to be exactly an approval variant plus those terms — nothing more.
        let termSequence = terms.joined(separator: " ")
        for approval in genericApprovalPhrases {
            if normalized == "\(approval) \(termSequence)" || normalized == "\(termSequence) \(approval)" {
                return true
            }
        }
        return false
    }

    private static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
        let cleaned = folded.unicodeScalars.map { scalar -> Character in
            if CharacterSet.alphanumerics.contains(scalar) {
                return Character(scalar)
            }
            return " "
        }
        return String(cleaned)
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }
}
