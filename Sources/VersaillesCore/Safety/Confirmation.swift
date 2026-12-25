import Foundation

/// Creates confirmation requests with a deterministic timeout and a payload-free summary.
public struct ConfirmationRequestFactory: Sendable {
    public var timeout: Duration

    public init(timeout: Duration) {
        self.timeout = timeout
    }

    /// Builds the request for one step and evaluation. Calling code creates it only for `.confirm` verdicts.
    public func makeRequest(
        step: ActionStep,
        evaluation: SafetyEvaluation,
        now: Date,
        id: UUID = UUID()
    ) -> ConfirmationRequest {
        var request = ConfirmationRequest(
            id: id,
            summary: evaluation.summary,
            risk: evaluation.risk,
            step: step,
            expiresAt: now.addingTimeInterval(timeout.safetyTimeInterval)
        )
        request.shown = evaluation.shown
        return request
    }
}

/// Interprets textual approval or rejection. It does not authenticate the voice channel by itself.
public enum ConfirmationResponseEvaluator {
    private static let approvalPhrases: Set<String> = [
        "sim", "pode", "pode sim", "sim pode", "confirma", "confirmo", "confirmado", "aprovo", "aprovado",
        "autorizo", "autorizado", "yes", "yes confirm", "confirm", "confirmed", "approve", "approved",
        "allow", "allowed", "go ahead", "proceed",
    ]

    private static let rejectionPhrases: Set<String> = [
        "nao", "não", "nao pode", "não pode", "cancela", "cancelar", "cancele", "recuso", "recusar",
        "para", "pare", "parar", "interrompe", "interrompa", "no", "do not", "don't", "cancel", "stop", "reject", "rejected",
    ]

    /// Returns whether normalized text is an eligible approval for this evaluation.
    ///
    /// High-risk voice approval is parameterized: the text must repeat every critical term supplied
    /// by trusted caller code. Without those terms the evaluator fails closed for high risk.
    public static func isApprovalText(
        _ normalized: String,
        evaluation: SafetyEvaluation,
        expectedTerms: [String]
    ) -> Bool {
        let text = sayingTheTerms(normalized, expectedTerms)
        guard !text.isEmpty, evaluation.voiceConfirmationAllowed, !evaluation.requiresPhysicalConfirmation else { return false }
        guard !isRejectionText(text) else { return false }

        if evaluation.risk == .high {
            let terms = expectedTerms.map { SafetyTextAnalysis.normalized($0) }.filter { !$0.isEmpty }
            guard !terms.isEmpty else { return false }
            guard terms.allSatisfy({ text.contains($0) }) else { return false }
            return containsApprovalIntent(text)
        }

        return containsApprovalIntent(text)
    }

    /// `text` with every form or synonym of a critical term's verb written as the term: "pode mandar" says "enviar" as well
    /// as "pode enviar" does.
    public static func sayingTheTerms(_ text: String, _ terms: [String]) -> String {
        let families = terms.compactMap { term -> (term: String, verbs: Set<String>)? in
            switch SafetyTextAnalysis.normalized(term) {
            case "enviar": (term, ActionVerbs.send.union(ActionVerbs.forward))
            case "pagar": (term, ActionVerbs.pay)
            case "apagar": (term, ActionVerbs.delete.union(ActionVerbs.empty))
            case "fechar": (term, ActionVerbs.close.union(ActionVerbs.quit))
            default: nil
            }
        }
        return SafetyTextAnalysis.normalized(text).split(separator: " ").map { word in
            families.first { $0.verbs.contains(String(word)) }?.term ?? String(word)
        }.joined(separator: " ")
    }

    /// Returns whether normalized text is a safe rejection, cancellation or stop command.
    public static func isRejectionText(_ normalized: String) -> Bool {
        let text = SafetyTextAnalysis.normalized(normalized)
        guard !text.isEmpty else { return false }
        if rejectionPhrases.contains(text) { return true }
        let tokens = wordTokens(text)
        let exactRejectionTokens: Set<String> = [
            "nao", "no", "cancela", "cancelar", "cancele", "cancel", "recuso", "recusar",
            "interrompe", "interrompa", "stop", "reject", "rejected",
        ]
        if tokens.contains(where: { exactRejectionTokens.contains($0) }) { return true }
        let startsWithStopCommand = tokens.first == "para" || tokens.first == "pare" || tokens.first == "parar"
            || tokens.first == "nao" || tokens.first == "no"
        return startsWithStopCommand || text.contains(" do not ") || text.contains(" don't ")
    }

    private static func containsApprovalIntent(_ text: String) -> Bool {
        if approvalPhrases.contains(text) { return true }
        let tokens = wordTokens(text)
        let approvalTokens: Set<String> = [
            "sim", "pode", "confirma", "confirmo", "confirmado", "aprovo", "aprovado",
            "autorizo", "autorizado", "yes", "confirm", "confirmed", "approve", "approved", "allow", "allowed",
        ]
        return tokens.contains(where: { approvalTokens.contains($0) })
            || text.contains("go ahead")
    }

    private static func wordTokens(_ text: String) -> [String] {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
}
