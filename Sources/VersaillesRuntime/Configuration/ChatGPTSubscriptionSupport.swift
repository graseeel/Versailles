import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// Keeps the ChatGPT records in the platform `SecretStore`, under two fixed references.
public struct ChatGPTSecretStoreAdapter: ChatGPTCredentialStore {
    private let secretStore: any SecretStore

    public init(_ secretStore: any SecretStore) {
        self.secretStore = secretStore
    }

    public static func ref(for slot: ChatGPTCredentialSlot) -> SecretRef {
        SecretRef(name: "provider.chatgpt.\(slot.rawValue)")
    }

    public func value(for slot: ChatGPTCredentialSlot) async throws -> Secret? {
        try await secretStore.secret(for: Self.ref(for: slot))
    }

    public func setValue(_ value: Secret, for slot: ChatGPTCredentialSlot) async throws {
        try await secretStore.setSecret(value, for: Self.ref(for: slot))
    }

    public func removeValue(for slot: ChatGPTCredentialSlot) async throws {
        try await secretStore.removeSecret(for: Self.ref(for: slot))
    }
}

public extension ChatGPTSession {
    /// The app's ChatGPT account, stored in `secretStore`.
    init(secretStore: any SecretStore, transport: any HTTPTransport, gate: ChatGPTSessionGate = .shared) {
        self.init(store: ChatGPTSecretStoreAdapter(secretStore), transport: transport, gate: gate)
    }
}

public extension ConfiguredProvider {
    /// The model OpenAI's own plan-usage examples use. Which models exist depends on the account,
    /// so the UI should offer `ProviderConnectionTester.listModels` after sign-in.
    static let defaultChatGPTModel = "gpt-6.2-sol"

    /// The person's own ChatGPT plan. `secretRef` names the saved session, not an API key.
    static func chatGPTSubscription(
        model: String = defaultChatGPTModel,
        priority: Int = 90,
        enabled: Bool = true
    ) -> ConfiguredProvider {
        ConfiguredProvider(
            id: ChatGPTSubscriptionGenerator.Configuration.defaultID,
            type: .chatGPTSubscription,
            displayName: ChatGPTSubscriptionGenerator.Configuration.defaultDisplayName,
            capabilities: [.textInput, .imageInput, .textGeneration, .streamingOutput],
            priority: priority,
            enabled: enabled,
            baseURL: ChatGPTSubscriptionGenerator.Configuration.defaultBaseURL,
            model: model,
            secretRef: ChatGPTSecretStoreAdapter.ref(for: .session),
            limits: ProviderLimits(timeoutSeconds: 60)
        )
    }
}

/// Rules of the `chatGPTSubscription` type shared by the validator and the connection tester.
enum ChatGPTSubscriptionSupport {
    static var signInMessagePtBR: String {
        appText("Entre com o ChatGPT para usar este provedor.", "Sign in with ChatGPT to use this provider.")
    }

    /// The session may only go to OpenAI, and only this provider type may reference it: any other
    /// type would send the whole stored record as its API key.
    static func validate(_ entry: ConfiguredProvider, path: String) -> String? {
        guard entry.type == .chatGPTSubscription else {
            let reserved = ChatGPTCredentialSlot.allCases.map(ChatGPTSecretStoreAdapter.ref)
            return entry.secretRef.map(reserved.contains) == true
                ? "\(path).secretRef is reserved for chatGPTSubscription providers" : nil
        }
        guard entry.baseURL == ChatGPTSubscriptionGenerator.Configuration.defaultBaseURL else {
            return "\(path).baseURL is fixed for chatGPTSubscription providers"
        }
        guard entry.secretRef == ChatGPTSecretStoreAdapter.ref(for: .session) else {
            return "\(path).secretRef is fixed for chatGPTSubscription providers"
        }
        return nil
    }

    static func failure(for error: ChatGPTSubscriptionError) -> ProviderConnectionFailure {
        switch error {
        case .signInRequired, .planUseNotGranted: return .rejectedKey
        case .usageLimitReached: return .rateLimited
        case .temporarilyUnavailable: return .serverError
        case .incompleteResponse, .cutResponse: return .decoding
        case .planNotEligible, .requestRejected: return .requestRejected
        case .storageFailed: return .secretStoreError
        }
    }

    /// Replaces the generic "key" wording when the ChatGPT account was refused.
    static func explaining(_ report: ProviderConnectionReport) -> ProviderConnectionReport {
        let error: ChatGPTSubscriptionError
        switch report.httpStatus {
        case 401: error = .signInRequired
        case 403: error = .planNotEligible
        case 429: error = .usageLimitReached
        default: return report
        }
        var explained = report
        explained.failure = failure(for: error)
        explained.messagePtBR = error.messagePtBR
        return explained
    }

    /// Catalog of the signed-in account: `models[]` with `slug`, `display_name` and `visibility`.
    static func parseModels(from body: Data) -> [ProviderModelInfo]? {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let entries = object["models"] as? [[String: Any]] else { return nil }
        return entries.compactMap { entry in
            guard entry["visibility"] as? String == "list",
                  let slug = entry["slug"] as? String, !slug.isEmpty else { return nil }
            let name = entry["display_name"] as? String
            return ProviderModelInfo(id: slug, displayName: name == slug ? nil : name)
        }
    }
}
