import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

/// In-memory credential slots that can be told to fail.
actor MemoryChatGPTStore: ChatGPTCredentialStore {
    private(set) var values: [ChatGPTCredentialSlot: Secret] = [:]
    private var failing = false

    func setFailing(_ value: Bool) { failing = value }

    func value(for slot: ChatGPTCredentialSlot) async throws -> Secret? {
        if failing { throw VersaillesError.system(operation: "keychain.read", code: -25308) }
        return values[slot]
    }

    func setValue(_ value: Secret, for slot: ChatGPTCredentialSlot) async throws {
        if failing { throw VersaillesError.system(operation: "keychain.write", code: -25308) }
        values[slot] = value
    }

    func removeValue(for slot: ChatGPTCredentialSlot) async throws { values[slot] = nil }
}

/// Parses an `application/x-www-form-urlencoded` body.
func formFields(_ request: HTTPRequest) -> [String: String] {
    var components = URLComponents()
    components.percentEncodedQuery = request.body.flatMap { String(data: $0, encoding: .utf8) }
    return Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
}

func jsonResponse(_ status: Int, _ object: [String: Any]) throws -> HTTPResponse {
    HTTPResponse(statusCode: status, body: try JSONSerialization.data(withJSONObject: object))
}

let planScopes: Set<String> = [
    "openid", "profile", "email", "offline_access", "resource.invoke", "chatgpt.tokens.use.direct",
]

func makeTokens(access: String = "access-1", refresh: String = "refresh-1", expiresAt: Date) -> ChatGPTTokens {
    ChatGPTTokens(
        clientID: "oaiapp_test", access: Secret(access), refresh: Secret(refresh), identity: Secret("id-1"),
        scopes: planScopes, expiresAt: expiresAt
    )
}
