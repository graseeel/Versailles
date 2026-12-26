import Foundation

/// The sentence the person reads when the safety gate refuses a step outright.
///
/// `SafetyEvaluation.summary` stays a technical label for the journal and the confirmation (`Bloquear clicar em
/// Versailles`). It says what the gate did, not why, and means nothing to someone who only asked to open an app.
/// This says what happened and, when the person can do something about it, what.
public enum SafetyBlockMessage {
    public static func message(
        for evaluation: SafetyEvaluation, step: ActionStep, applicationDisplayName: String? = nil,
        preferredLanguages languages: [String] = Locale.preferredLanguages, on system: HostSystem = .current
    ) -> String {
        let reasons = Set(evaluation.reasons)
        if reasons.contains(.controlCharacter) {
            return ControlCharacterPolicy.refusal(in: languages)
        }
        if reasons.contains(.selfApproval) {
            return ownWindowRefusal(step.action, languages)
        }
        if reasons.contains(.permissionDialog) {
            let name = SystemNames.on(system).system
            return localizedText(
                "O \(name) está mostrando um pedido de permissão do sistema. Responda a ele e peça de novo.",
                "\(name) is showing a system permission request. Answer it, then ask me again.", languages)
        }
        if reasons.contains(.paymentOrIdentityData) {
            return paymentOrIdentityDataRefusal(in: languages)
        }
        if reasons.contains(.suspiciousScreenText) {
            return SuspiciousScreenTextPolicy.refusal(in: languages)
        }
        if !reasons.isDisjoint(with: [.secureField, .secretPayload, .secretExfiltration, .clipboardSecret]) {
            return localizedText(
                "Não posso digitar em campos de senha nem usar dados secretos.",
                "I can't type in password fields or use secret data.", languages)
        }
        if reasons.contains(.dangerousURLScheme) {
            return localizedText(
                "Não abro esse tipo de link, por segurança.",
                "For your safety, I don't open that kind of link.", languages)
        }
        if !reasons.isDisjoint(with: [.catastrophicDestruction, .securityTampering]) {
            return localizedText(
                "Não faço isso: pode danificar o computador ou as proteções dele.",
                "I won't do that: it could damage the computer or its protections.", languages)
        }
        if reasons.contains(.unknownTarget) {
            return localizedText(
                "Não consegui saber em que app essa ação ia acontecer, então não fiz.",
                "I couldn't tell which app this would happen in, so I didn't do it.", languages)
        }
        let action = described(step.typed, applicationDisplayName, languages, system)
        return localizedText(
            "Não posso \(action): a segurança do Versailles bloqueou essa ação.",
            "I can't \(action): Versailles blocked that action for safety.", languages)
    }

    /// Spoken when the agent would type or paste a card number, security code, card expiry, CPF, CNPJ, RG,
    /// passport or bank account (IBAN).
    public static var paymentOrIdentityDataRefusal: String { paymentOrIdentityDataRefusal(in: Locale.preferredLanguages) }

    package static func paymentOrIdentityDataRefusal(in languages: [String]) -> String {
        localizedText(
            "Dados de cartão, CPF, CNPJ, RG, passaporte e conta bancária eu não preencho, por segurança. Essa parte fica com você.",
            "For your security, I don't fill in card, CPF, CNPJ, ID, passport, or bank account details. That part is up to you.",
            languages)
    }

    /// The step as the analysis names it, but on Windows with its keys as they are written on the keyboard there.
    private static func described(_ action: Action, _ applicationDisplayName: String?, _ languages: [String], _ system: HostSystem) -> String {
        if system == .windows {
            switch action {
            case let .press(combo):
                let keys = combo.written(on: system, english: localizedText("pt", "en", languages) == "en")
                if combo.windowsCommand?.isDoneWithoutKeys == true { return keys }
                return localizedText("pressionar \(keys)", "press \(keys)", languages)
            case let .typeText(text, _):
                let count = SafetyTextAnalysis.returnKeyCount(in: text), key = SystemNames.on(system).returnKey
                guard count > 0 else { break }
                let times = count == 1 ? "" : localizedText(" \(count) vezes", " \(count) times", languages)
                return localizedText("digitar texto e apertar \(key)\(times)", "type text and press \(key)\(times)", languages)
            default: break
            }
        }
        return SafetyTextAnalysis.actionDescription(action, applicationDisplayName: applicationDisplayName, preferredLanguages: languages)
    }

    private static func ownWindowRefusal(_ action: Action, _ languages: [String]) -> String {
        let (portuguese, english) = switch action {
        case .click: ("clicar na janela", "click in")
        case .typeText, .setValue: ("digitar na janela", "type in")
        case .press: ("usar o teclado na janela", "use the keyboard in")
        case .drag: ("arrastar na janela", "drag in")
        case .scroll: ("rolar a janela", "scroll")
        case .performElementAction: ("mexer em um controle da janela", "use a control in")
        default: ("agir na janela", "act in")
        }
        return localizedText(
            "Não posso \(portuguese) do próprio Versailles.", "I can't \(english) Versailles's own window.", languages)
    }
}
