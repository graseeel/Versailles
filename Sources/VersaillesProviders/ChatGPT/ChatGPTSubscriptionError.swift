import Foundation
import VersaillesCore

/// Why a request that uses the person's own ChatGPT plan could not go ahead.
/// Only `requestRejected(status:reason:)` carries server text, and only after redacting the
/// active token and secret shapes and truncating to `reasonLimit` characters.
public enum ChatGPTSubscriptionError: Error, Hashable, Sendable {
    /// Maximum length of the server-provided refusal reason shown to the user.
    public static let reasonLimit = 140

    /// No usable session: never signed in, signed out, or the refresh token is dead.
    case signInRequired
    /// Signed in, but the person did not allow the app to use the ChatGPT plan.
    case planUseNotGranted
    /// The account, workspace, policy or region has no access to plan usage.
    case planNotEligible
    /// The plan limit or the limit set for this app was reached.
    case usageLimitReached
    /// Transient failure; the saved session is still good.
    case temporarilyUnavailable
    /// The stream ended without `response.completed`.
    case incompleteResponse
    /// The model says that it stopped before the end, for lack of room or because the rest was held back.
    case cutResponse
    /// OpenAI refused this exact request, so repeating it cannot help.
    case requestRejected(status: Int, reason: String? = nil)
    /// The secret store could not be read or written.
    case storageFailed

    /// Page where the person reviews and adjusts plan usage.
    // Invariant: static compile-time URL literal.
    public static let manageUsageURL = URL(string: "https://chatgpt.com/settings/usage")!

    /// OpenAI's page on which plans and regions can use this; the app never lists them itself.
    // Invariant: static compile-time URL literal.
    public static let eligibilityURL = URL(string: "https://help.openai.com/articles/20001542")!

    /// Ready-to-show message in the person's language.
    public var messagePtBR: String { message() }

    /// The same, in a given language and as a given system calls where the sign-in is saved.
    public func message(preferredLanguages languages: [String] = Locale.preferredLanguages, on system: HostSystem = .current) -> String {
        func say(_ portuguese: String, _ english: String) -> String { localizedText(portuguese, english, languages) }
        switch self {
        case .signInRequired:
            return say("Entre de novo com o ChatGPT.", "Sign in with ChatGPT again.")
        case .planUseNotGranted:
            return say("O login funcionou, mas faltou permitir o uso do seu plano do ChatGPT. Entre de novo e aceite essa permissão.", "You signed in, but you didn't allow the use of your ChatGPT plan. Sign in again and accept that permission.")
        case .planNotEligible:
            return say("O ChatGPT não liberou o uso do plano para esta conta. Confira seu plano, o workspace e a região, ou use uma chave de API.", "ChatGPT doesn't allow plan use for this account. Check your plan, workspace, and region, or use an API key.")
        case .usageLimitReached:
            return say("Você chegou ao limite de uso do ChatGPT. Confira o limite do plano e o deste app nos ajustes de uso do ChatGPT.", "You've reached your ChatGPT usage limit. Check the limits for your plan and for this app in ChatGPT's usage settings.")
        case .temporarilyUnavailable:
            return say("O ChatGPT está indisponível agora. Tente de novo em instantes.", "ChatGPT is unavailable right now. Try again in a moment.")
        case .incompleteResponse, .cutResponse:
            return say("O ChatGPT interrompeu a resposta antes do fim. Tente de novo.", "ChatGPT stopped the answer before the end. Try again.")
        case let .requestRejected(status, reason):
            if let reason {
                return say("O ChatGPT recusou o pedido (\(status)): \(reason)", "ChatGPT rejected the request (\(status)): \(reason)")
            }
            return say("O ChatGPT recusou o pedido (\(status)). Confira o modelo escolhido.", "ChatGPT rejected the request (\(status)). Check the selected model.")
        case .storageFailed:
            return switch system {
            case .mac: say("Não foi possível acessar o login salvo nas Chaves do Mac. Tente de novo.", "Couldn't access the sign-in saved in the Mac's keychain. Try again.")
            case .windows: say("Não foi possível acessar o login salvo no Gerenciador de Credenciais. Tente de novo.", "Couldn't access the sign-in saved in Credential Manager. Try again.")
            case .linux: say("Não foi possível acessar o login salvo no chaveiro do sistema. Tente de novo.", "Couldn't access the sign-in saved in the system keyring. Try again.")
            }
        }
    }

    /// Maps an inference failure from its HTTP status and whatever was kept of the body.
    /// The body may be truncated, hence the search for known codes instead of JSON parsing.
    static func inference(status: Int?, body: String, secret: Secret? = nil) -> ChatGPTSubscriptionError {
        if body.contains("subscription_sharing_usage_limit_exceeded") { return .usageLimitReached }
        if body.contains("subscription_sharing_user_not_eligible") { return .planNotEligible }
        if body.contains("subscription_sharing_usage_unavailable")
            || body.contains("subscription_sharing_user_unavailable") { return .temporarilyUnavailable }
        if body.contains("subscription_sharing_invalid_user") { return .signInRequired }
        switch status {
        case 401: return .signInRequired
        case 403:
            let isIntegrationFault = body.contains("subscription_sharing_route_not_supported")
                || body.contains("chatpass_v2_")
            if isIntegrationFault {
                let reason = serverReason(from: body, secret: secret)
                    ?? localizedText("rota ou recurso não suportado pela integração", "route or feature not supported by the integration")
                return .requestRejected(status: 403, reason: reason)
            }
            return .planNotEligible
        case 429: return .usageLimitReached
        case let status? where (400..<500).contains(status) && status != 408:
            let fallback = body.contains("subscription_sharing_unsupported_capability")
                ? localizedText("entrada ou ajuste não suportado por este modelo", "input or setting not supported by this model")
                : nil
            return .requestRejected(status: status, reason: serverReason(from: body, secret: secret) ?? fallback)
        default:
            if body.contains("subscription_sharing_unsupported_capability") {
                return .requestRejected(
                    status: status ?? 400,
                    reason: serverReason(from: body, secret: secret) ?? localizedText("entrada ou ajuste não suportado por este modelo", "input or setting not supported by this model")
                )
            }
            return .temporarilyUnavailable
        }
    }

    /// Extracts a short, token-free refusal reason matching `ProviderConnectionTester.serverReason`.
    /// Understands OpenAI-style (`error.message`) and flat (`message`, `detail`, `error_description`)
    /// JSON shapes. Scrubs the active token, its base64 form and known secret shapes, collapses
    /// whitespace, and truncates to `reasonLimit` characters. Ignores empty or HTML bodies.
    static func serverReason(from body: String, secret: Secret? = nil) -> String? {
        guard !body.isEmpty else { return nil }
        let raw: String?
        if let data = body.data(using: .utf8), let object = try? JSONSerialization.jsonObject(with: data) {
            raw = reasonText(from: object)
        } else {
            let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
            raw = trimmed.hasPrefix("<") ? nil : trimmed
        }
        guard let raw else { return nil }
        return sanitizedReason(raw, secret: secret)
    }

    private static func reasonText(from object: Any) -> String? {
        if let text = object as? String { return text.isEmpty ? nil : text }
        if let list = object as? [Any] { return list.compactMap(reasonText).first }
        guard let dictionary = object as? [String: Any] else { return nil }
        for key in ["message", "detail", "error_description", "error"] {
            if let value = dictionary[key], let text = reasonText(from: value) { return text }
        }
        return nil
    }

    private static func sanitizedReason(_ raw: String, secret: Secret?) -> String? {
        var text = raw
        if let revealed = secret?.reveal(), !revealed.isEmpty {
            text = text.replacingOccurrences(of: revealed, with: "<redacted>")
            let base64 = Data(revealed.utf8).base64EncodedString()
            if !base64.isEmpty { text = text.replacingOccurrences(of: base64, with: "<redacted>") }
        }
        text = Redactor.redact(text)
        let collapsed = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !collapsed.isEmpty else { return nil }
        guard collapsed.count > reasonLimit else { return collapsed }
        return String(collapsed.prefix(reasonLimit - 1)) + "…"
    }
}

extension ChatGPTSubscriptionError: LocalizedError, CustomStringConvertible {
    /// The session loop shows errors it does not know through `String(describing:)`.
    public var description: String { messagePtBR }
    public var errorDescription: String? { messagePtBR }
}
