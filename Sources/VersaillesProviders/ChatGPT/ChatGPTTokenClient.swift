import Foundation
import VersaillesCore

/// OpenAI's published OAuth addresses (`https://auth.openai.com/.well-known/openid-configuration`).
public struct ChatGPTEndpoints: Hashable, Sendable {
    // Invariant: static compile-time URL literals.
    public var authorize = URL(string: "https://auth.openai.com/api/accounts/authorize")!
    public var token = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    public var revoke = URL(string: "https://auth.openai.com/api/accounts/oauth/revoke")!
    public var keys = URL(string: "https://auth.openai.com/.well-known/jwks.json")!

    public init() {}

    static let issuer = "https://auth.openai.com"
    /// The audience the access token is issued for.
    static let resource = "https://api.openai.com/v1"
    /// The scope that lets the app use the person's ChatGPT plan.
    static let planUseScope = "chatgpt.tokens.use.direct"
}

/// Tokens of one signed-in account. Deliberately not `Codable`: only `ChatGPTSession` writes
/// them out, as one `Secret` for the secret store.
public struct ChatGPTTokens: Hashable, Sendable {
    /// The client these tokens were issued to; a refresh must use this one.
    public var clientID: String
    public var access: Secret
    public var refresh: Secret
    /// The last verified ID token, kept only as a hint for a later sign-in.
    public var identity: Secret
    public var scopes: Set<String>
    public var expiresAt: Date
    /// OpenAI refused these tokens, so only a new sign-in helps. They stay stored until then, for
    /// the sign-in hint and for the revocation on sign-out.
    public var isRejected: Bool

    public init(
        clientID: String, access: Secret, refresh: Secret, identity: Secret, scopes: Set<String>, expiresAt: Date,
        isRejected: Bool = false
    ) {
        self.clientID = clientID
        self.access = access
        self.refresh = refresh
        self.identity = identity
        self.scopes = scopes
        self.expiresAt = expiresAt
        self.isRejected = isRejected
    }

    public var allowsPlanUse: Bool { scopes.contains(ChatGPTEndpoints.planUseScope) }
}

/// What the token endpoint returned; fields it may omit stay optional.
struct ChatGPTTokenResponse: Sendable {
    var access: Secret
    var refresh: Secret?
    var identity: Secret?
    var scopes: Set<String>?
    var lifetime: TimeInterval
}

/// Form-encoded calls to the token and revocation endpoints, as a public client (no secret).
struct ChatGPTTokenClient: Sendable {
    /// A refusal from the token endpoint. `code` is the machine-readable OAuth error, never free text.
    struct Refusal: Error, Equatable {
        var status: Int
        var code: String?

        /// The grant itself is dead, so only a new sign-in helps.
        var endsSession: Bool {
            [
                "invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                "refresh_token_invalidated", "refresh_token_reused",
            ].contains(code)
        }
    }

    static let timeout: Duration = .seconds(30)

    var endpoints: ChatGPTEndpoints
    var transport: any HTTPTransport

    func refresh(_ tokens: ChatGPTTokens) async throws -> ChatGPTTokenResponse {
        try await requestToken([
            ("grant_type", "refresh_token"),
            ("client_id", tokens.clientID),
            ("refresh_token", tokens.refresh.reveal()),
            ("resource", ChatGPTEndpoints.resource),
        ])
    }

    func revoke(_ refreshToken: Secret, clientID: String) async throws {
        let response = try await post([
            ("token", refreshToken.reveal()),
            ("token_type_hint", "refresh_token"),
            ("client_id", clientID),
        ], to: endpoints.revoke)
        guard response.statusCode == 200 else { throw Self.refusal(from: response) }
    }

    func requestToken(_ fields: [(String, String)]) async throws -> ChatGPTTokenResponse {
        let response = try await post(fields, to: endpoints.token)
        guard response.statusCode == 200 else { throw Self.refusal(from: response) }
        guard let object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any],
              let access = Self.nonEmpty(object["access_token"]) else {
            throw VersaillesError.decoding("ChatGPT token response had an unexpected format")
        }
        let lifetime = GeneratorSupport.intValue(object["expires_in"])
            ?? (object["expires_in"] as? String).flatMap(Int.init)
            ?? 3600 // Documented access-token lifetime.
        return ChatGPTTokenResponse(
            access: Secret(access),
            refresh: Self.nonEmpty(object["refresh_token"]).map(Secret.init),
            identity: Self.nonEmpty(object["id_token"]).map(Secret.init),
            scopes: Self.nonEmpty(object["scope"]).map { Set($0.split(separator: " ").map(String.init)) },
            lifetime: TimeInterval(lifetime)
        )
    }

    private func post(_ fields: [(String, String)], to url: URL) async throws -> HTTPResponse {
        try await transport.send(HTTPRequest(
            url: url, method: "POST",
            headers: ["Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"],
            body: Data(Self.formEncoded(fields).utf8),
            timeout: Self.timeout
        ))
    }

    static func formEncoded(_ fields: [(String, String)]) -> String {
        // RFC 3986 unreserved characters only, so "+", "&" and "=" inside values survive.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }.joined(separator: "&")
    }

    private static func refusal(from response: HTTPResponse) -> Refusal {
        let object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]
        let code = object?["error"] as? String ?? (object?["error"] as? [String: Any])?["code"] as? String
        return Refusal(status: response.statusCode, code: code)
    }

    private static func nonEmpty(_ value: Any?) -> String? {
        (value as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}
