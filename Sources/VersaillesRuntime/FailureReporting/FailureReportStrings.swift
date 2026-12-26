import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import VersaillesCore

/// User-facing failure-reporting copy, for the setup and the report window.
/// Portuguese is used when the first preferred system language is Portuguese; otherwise English.
public enum FailureReportStrings: Sendable {
    public static func isPortuguese(_ preferredLanguages: [String] = Locale.preferredLanguages) -> Bool {
        preferredLanguages.first?.lowercased().hasPrefix("pt") ?? false
    }

    public static func consentTitle(preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current) -> String {
        let computer = SystemNames.on(system).computer
        return localized("Guardar um registro de erros neste \(computer)?", "Keep an error log on this \(computer)?", preferredLanguages)
    }

    public static func consentBody(preferredLanguages: [String] = Locale.preferredLanguages, on system: HostSystem = .current) -> String {
        let computer = SystemNames.on(system).computer
        return localized(
            "Só detalhes técnicos. Nada sai do \(computer) sozinho.",
            "Technical details only. Nothing leaves this \(computer) on its own.",
            preferredLanguages
        )
    }

    public static func reportAction(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized("Relatar falha", "Report a problem", preferredLanguages)
    }

    public static func sentConfirmation(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        localized("Relato enviado. Obrigado.", "Report sent. Thank you.", preferredLanguages)
    }

    /// What happened to a send, and what the person can still do with the report.
    public static func sendFailure(_ error: any Error, preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        let (portuguese, english) = sendFailureReason(error)
        return localized(portuguese, english, preferredLanguages) + " " + localized(
            "Você pode copiar ou salvar o relatório.", "You can copy or save the report.", preferredLanguages)
    }

    private static func sendFailureReason(_ error: any Error) -> (String, String) {
        let tookTooLong = ("O serviço demorou demais para responder.", "The service took too long to answer.")
        switch error {
        case let error as URLError:
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
                return ("Sem conexão com a internet.", "No internet connection.")
            case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return ("Não foi possível alcançar o serviço. Confira a internet.",
                        "Could not reach the service. Check your internet connection.")
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid:
                return ("A conexão segura com o serviço falhou.", "The secure connection to the service failed.")
            case .timedOut:
                return tookTooLong
            default: break
            }
        case VersaillesError.timeout:
            return tookTooLong
        case VersaillesError.http(status: 429, bodyPreview: _):
            return ("O limite de relatos foi atingido. Tente amanhã.", "The report limit was reached. Try again tomorrow.")
        case VersaillesError.http(status: 500..<600, bodyPreview: _):
            return ("O serviço não conseguiu registrar o relato agora.", "The service couldn't record the report right now.")
        case VersaillesError.http(status: let status, bodyPreview: _):
            return ("O serviço recusou o relato (erro \(status)).", "The service refused the report (error \(status)).")
        default: break
        }
        return ("Não foi possível enviar.", "Could not send.")
    }

    private static func localized(
        _ portuguese: String,
        _ english: String,
        _ preferredLanguages: [String]
    ) -> String {
        isPortuguese(preferredLanguages) ? portuguese : english
    }
}
