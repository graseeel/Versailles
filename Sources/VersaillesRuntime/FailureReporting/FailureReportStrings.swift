import Foundation

/// User-facing failure-reporting copy, ready for the future onboarding and report windows.
/// Portuguese is used when the first preferred system language is Portuguese; otherwise English.
public enum FailureReportStrings: Sendable {
    public static func isPortuguese(_ preferredLanguages: [String] = Locale.preferredLanguages) -> Bool {
        preferredLanguages.first?.lowercased().hasPrefix("pt") ?? false
    }

    public static func consentTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized("Guardar registros de erro neste Mac?", "Keep error logs on this Mac?", preferredLanguages)
    }

    public static func consentBody(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized(
            "Fica desligado por padrão. Se você aceitar, erros curtos e limpos serão guardados somente neste Mac. Nada é enviado automaticamente. Desligar apaga os registros.",
            "Off by default. If you accept, short, redacted errors are stored only on this Mac. Nothing is sent automatically. Turning it off deletes the logs.",
            preferredLanguages
        )
    }

    public static func consentAccept(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized("Aceitar guardar localmente", "Allow local logging", preferredLanguages)
    }

    public static func consentDecline(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized("Não, obrigado", "No, thanks", preferredLanguages)
    }

    public static func reportAction(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized("Relatar falha", "Report a problem", preferredLanguages)
    }

    public static func previewTitle(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized("Revise antes de enviar", "Review before sending", preferredLanguages)
    }

    public static func previewBody(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized(
            "Veja tudo o que será enviado. Nada sai deste Mac sem você tocar em Enviar. Não inclua dados pessoais no comentário.",
            "Review everything that will be sent. Nothing leaves this Mac until you tap Send. Do not include personal data in your comment.",
            preferredLanguages
        )
    }

    public static func commentPlaceholder(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized("O que você estava tentando fazer? (opcional)", "What were you trying to do? (optional)", preferredLanguages)
    }

    public static func sendAction(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized("Enviar relato", "Send report", preferredLanguages)
    }

    public static func cancelAction(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized("Cancelar", "Cancel", preferredLanguages)
    }

    public static func sentConfirmation(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized("Relato enviado. Obrigado.", "Report sent. Thank you.", preferredLanguages)
    }

    public static func sendFailure(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized("Não foi possível enviar. Seu texto e os registros continuam neste Mac.", "Could not send. Your text and logs remain on this Mac.", preferredLanguages)
    }

    private static func localized(
        _ portuguese: String,
        _ english: String,
        _ preferredLanguages: [String]
    ) -> String {
        isPortuguese(preferredLanguages) ? portuguese : english
    }
}
