import Foundation

/// The sentence the person reads when the safety gate refuses a step outright.
///
/// `SafetyEvaluation.summary` stays a technical label for the journal and the confirmation (`Bloquear clicar em
/// Versailles`). It says what the gate did, not why, and means nothing to someone who only asked to open an app.
/// This says what happened and, when the person can do something about it, what.
public enum SafetyBlockMessage {
    public static func message(for evaluation: SafetyEvaluation, step: ActionStep, applicationDisplayName: String? = nil) -> String {
        let reasons = Set(evaluation.reasons)
        if reasons.contains(.controlCharacter) {
            return ControlCharacterPolicy.refusal
        }
        if reasons.contains(.selfApproval) {
            return "Não posso \(ownWindowAction(step.action)) do próprio Versailles."
        }
        if reasons.contains(.permissionDialog) {
            return "Não posso mexer em um pedido de permissão do sistema. Isso é com você."
        }
        if reasons.contains(.paymentOrIdentityData) {
            return paymentOrIdentityDataRefusal
        }
        if reasons.contains(.suspiciousScreenText) {
            return SuspiciousScreenTextPolicy.refusal
        }
        if !reasons.isDisjoint(with: [.secureField, .secretPayload, .secretExfiltration, .clipboardSecret]) {
            return "Não posso digitar em campos de senha nem usar dados secretos."
        }
        if reasons.contains(.dangerousURLScheme) {
            return "Não abro esse tipo de link, por segurança."
        }
        if !reasons.isDisjoint(with: [.catastrophicDestruction, .securityTampering]) {
            return "Não faço isso: pode danificar o computador ou as proteções dele."
        }
        if reasons.contains(.unknownTarget) {
            return "Não consegui saber em que app essa ação ia acontecer, então não fiz."
        }
        let action = SafetyTextAnalysis.actionDescription(step.action, applicationDisplayName: applicationDisplayName)
        return "Não posso \(action): a segurança do Versailles bloqueou essa ação."
    }

    /// Spoken when the agent would type or paste a card number, security code, card expiry, CPF, CNPJ, RG,
    /// passport or bank account (IBAN).
    public static let paymentOrIdentityDataRefusal =
        "Dados de cartão, CPF, CNPJ, RG, passaporte e conta bancária eu não preencho, por segurança. Essa parte fica com você."

    /// "clicar na janela" / "digitar na janela" ..., always followed by "do próprio Versailles".
    private static func ownWindowAction(_ action: Action) -> String {
        switch action {
        case .click: "clicar na janela"
        case .typeText, .setValue: "digitar na janela"
        case .press: "usar o teclado na janela"
        case .drag: "arrastar na janela"
        case .scroll: "rolar a janela"
        case .performElementAction: "mexer em um controle da janela"
        default: "agir na janela"
        }
    }
}
