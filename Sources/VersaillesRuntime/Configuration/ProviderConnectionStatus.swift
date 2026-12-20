import Foundation
import VersaillesCore
import VersaillesProviders

/// Persisted outcome of the last real connection check of ONE provider.
/// Holds only the provider id and a closed status code (see
/// `OnboardingStateValidator.allowedConnectionTestCodes`): no free text, no secrets.
public struct ProviderConnectionRecord: Hashable, Codable, Sendable {
    public enum Outcome: String, Hashable, Codable, Sendable {
        case passed
        case failed
    }

    public var providerID: ProviderID
    public var outcome: Outcome
    public var code: String

    public init(providerID: ProviderID, outcome: Outcome, code: String) {
        self.providerID = providerID
        self.outcome = outcome
        self.code = code
    }

    static let allowedKeys: Set<String> = ["providerID", "outcome", "code"]

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case providerID, outcome, code
    }

    public init(from decoder: any Decoder) throws {
        try StrictDecoding.rejectUnknownKeys(in: decoder, allowed: CodingKeys.allCases.map(\.rawValue), path: "$.providerConnectionRecords[]")
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.providerID = try container.decode(ProviderID.self, forKey: .providerID)
        self.outcome = try container.decode(Outcome.self, forKey: .outcome)
        self.code = try container.decode(String.self, forKey: .code)
    }
}

/// What the UI should say about a provider's connection, replacing the old "Configurado"
/// badge (which only meant "a key was saved"). Three honest states:
/// - `keySaved`: nothing was tested yet (or the key/settings changed since the last test);
/// - `verified`: the last real test succeeded;
/// - `failed`: the last real test failed (`detailPtBR` says why, from a closed code).
public struct ProviderConnectionStatus: Hashable, Sendable {
    public enum State: String, Hashable, Sendable {
        case keySaved
        case verified
        case failed
    }

    public var providerID: ProviderID
    public var state: State
    /// Closed status code of the last test (`nil` for `.keySaved`).
    public var code: String?

    public init(providerID: ProviderID, state: State, code: String? = nil) {
        self.providerID = providerID
        self.state = state
        self.code = code
    }

    /// Short badge text in Brazilian Portuguese.
    public var labelPtBR: String {
        switch state {
        case .keySaved: return "Chave salva"
        case .verified: return "Testado e funcionando"
        case .failed: return "Falhou no último teste"
        }
    }

    /// Optional one-line explanation (tooltip/subtitle) derived from the closed code.
    public var detailPtBR: String? {
        switch state {
        case .keySaved:
            return "A chave está guardada, mas ainda não foi testada."
        case .verified:
            switch code {
            case "paid_call_ok": return "Funcionou numa chamada real."
            case "local_only": return "Roda no próprio Mac."
            default: return "A conexão respondeu."
            }
        case .failed:
            switch code {
            case "rejected_key": return "O provedor recusou a chave."
            case "insufficient_balance": return "Sem saldo no provedor."
            case "request_rejected": return "O provedor recusou o pedido de teste."
            case "rate_limited": return "O provedor pediu para esperar. Tente de novo."
            case "server_error": return "O servidor do provedor falhou. Tente de novo."
            case "timeout": return "O provedor demorou demais para responder."
            case "unreachable": return "Não foi possível falar com o servidor."
            case "endpoint_not_found": return "O endereço do provedor não foi encontrado."
            case "invalid_configuration": return "A configuração do provedor está inválida."
            case "missing_secret": return "Falta a chave."
            default: return "O teste não passou."
            }
        }
    }
}

public extension ProviderConnectionStatus {
    /// Badge text for `entry`. For the ChatGPT plan it names the account instead of a key;
    /// `account` comes from `ChatGPTSession.account()`. When signed out (including after a 401
    /// or `invalid_grant`), it asks the person to sign in again instead of claiming "Conectado".
    /// Other providers keep `labelPtBR`.
    func labelPtBR(for entry: ConfiguredProvider, account: ChatGPTAccountState) -> String {
        guard entry.type == .chatGPTSubscription else { return labelPtBR }
        if case .signedOut = account { return "Entre com o ChatGPT" }
        guard state != .failed else { return labelPtBR }
        if case let .connected(email) = account {
            return email.map { "Conectado como \($0)" } ?? "Conectado ao ChatGPT"
        }
        return labelPtBR
    }

    /// Tooltip text for `entry`, with the same substitution.
    func detailPtBR(for entry: ConfiguredProvider) -> String? {
        guard entry.type == .chatGPTSubscription else { return detailPtBR }
        switch (state, code) {
        case (.keySaved, _): return "Login feito, mas a conexão ainda não foi testada."
        case (.failed, "rejected_key"): return ChatGPTSubscriptionError.signInRequired.messagePtBR
        case (.failed, "missing_secret"): return ChatGPTSubscriptionSupport.signInMessagePtBR
        case (.failed, "request_rejected"):
            return "O ChatGPT recusou o pedido. Confira o modelo, o seu plano e a região."
        case (.failed, "rate_limited"): return ChatGPTSubscriptionError.usageLimitReached.messagePtBR
        default: return detailPtBR
        }
    }
}
