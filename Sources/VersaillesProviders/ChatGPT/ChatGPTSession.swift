import Foundation
import VersaillesCore

/// The two records kept for the ChatGPT account, both in the secret store.
public enum ChatGPTCredentialSlot: String, CaseIterable, Hashable, Sendable {
    /// Access, refresh and ID tokens. Removed on sign-out.
    case session
    /// Host and client identifiers plus the account e-mail. Kept after sign-out, as OpenAI asks,
    /// so the next sign-in reuses the same registration.
    case registration
}

/// Where the records live. The runtime backs it with the platform `SecretStore`.
public protocol ChatGPTCredentialStore: Sendable {
    func value(for slot: ChatGPTCredentialSlot) async throws -> Secret?
    func setValue(_ value: Secret, for slot: ChatGPTCredentialSlot) async throws
    func removeValue(for slot: ChatGPTCredentialSlot) async throws
}

/// This installation's registration with OpenAI. Holds identifiers, not credentials.
public struct ChatGPTRegistration: Hashable, Codable, Sendable {
    /// Stable opaque id of this installation (`urn:uuid:…`).
    public var hostID: String
    /// Issued by OpenAI on the first sign-in; nil until then.
    public var clientID: String?
    /// Verified account identity (`sub`).
    public var subject: String?
    public var email: String?
    /// The person declined plan use before, so the next sign-in must show the consent again.
    public var needsConsent: Bool
    /// Issued client ID for an in-progress account switch, persisted before code exchange
    /// so a failed attempt reuses the same registration instead of creating a new one.
    public var pendingClientID: String?

    public init(
        hostID: String, clientID: String? = nil, subject: String? = nil, email: String? = nil,
        needsConsent: Bool = false, pendingClientID: String? = nil
    ) {
        self.hostID = hostID
        self.clientID = clientID
        self.subject = subject
        self.email = email
        self.needsConsent = needsConsent
        self.pendingClientID = pendingClientID
    }

    private enum CodingKeys: String, CodingKey {
        case hostID, clientID, subject, email, needsConsent, pendingClientID
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        hostID = try container.decode(String.self, forKey: .hostID)
        clientID = try container.decodeIfPresent(String.self, forKey: .clientID)
        subject = try container.decodeIfPresent(String.self, forKey: .subject)
        email = try container.decodeIfPresent(String.self, forKey: .email)
        needsConsent = try container.decodeIfPresent(Bool.self, forKey: .needsConsent) ?? false
        pendingClientID = try container.decodeIfPresent(String.self, forKey: .pendingClientID)
    }
}

public enum ChatGPTAccountState: Hashable, Sendable {
    case connected(email: String?)
    /// `lastEmail` names the registration that "sign in again" would reuse.
    case signedOut(lastEmail: String?)
}

/// Runs the operations that read and replace the tokens one at a time.
///
/// Refresh tokens rotate, so two renewals in parallel would kill the session. The generator, the
/// connection tester and the settings screen each build their own `ChatGPTSession`, hence the shared
/// instance. It holds no credential: the secret store stays the only source of truth, and whoever
/// enters reads it again.
public actor ChatGPTSessionGate {
    public static let shared = ChatGPTSessionGate()

    private var last: Task<Void, Never>?

    public init() {}

    /// `operation` runs to the end even if the caller is cancelled: stopping between the renewal
    /// and the save would lose the replacement refresh token.
    func run<Value: Sendable>(_ operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let previous = last
        let task = Task {
            await previous?.value
            return try await operation()
        }
        last = Task { _ = await task.result }
        return try await task.value
    }
}

/// Supplies the bearer token for plan-usage requests.
public protocol ChatGPTTokenSource: Sendable {
    /// A token good for a request right now. Throws `ChatGPTSubscriptionError`.
    func accessToken() async throws -> Secret
    /// Reports that OpenAI refused `access` (HTTP 401), so the person has to sign in again.
    func reject(_ access: Secret) async
}

/// The signed-in ChatGPT account: hands out a valid access token, renews it, and signs out.
public struct ChatGPTSession: ChatGPTTokenSource {
    /// Renew this long before the access token expires.
    static let renewalMargin: TimeInterval = 300
    private static let revocationAttempts = 3

    private let store: any ChatGPTCredentialStore
    private let client: ChatGPTTokenClient
    private let gate: ChatGPTSessionGate
    private let retryDelay: Duration
    private let now: @Sendable () -> Date

    public init(
        store: any ChatGPTCredentialStore,
        transport: any HTTPTransport,
        endpoints: ChatGPTEndpoints = ChatGPTEndpoints(),
        gate: ChatGPTSessionGate = .shared,
        retryDelay: Duration = .milliseconds(500),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.store = store
        self.client = ChatGPTTokenClient(endpoints: endpoints, transport: transport)
        self.gate = gate
        self.retryDelay = retryDelay
        self.now = now
    }

    // MARK: - Use

    /// A token good for a request right now, renewed first when it is about to expire.
    /// Throws `ChatGPTSubscriptionError`.
    public func accessToken() async throws -> Secret {
        if let tokens = try await usableTokens(), !isExpiring(tokens) { return tokens.access }
        return try await gate.run {
            // Someone else may have renewed, or signed out, while this call waited.
            guard let tokens = try await usableTokens() else { throw ChatGPTSubscriptionError.signInRequired }
            return isExpiring(tokens) ? try await renew(tokens) : tokens.access
        }
    }

    public func reject(_ access: Secret) async {
        // Best effort: if this cannot be saved, the next request is refused and reported again.
        try? await gate.run {
            // A renewal or a new sign-in may have replaced the refused token already.
            guard var tokens = try await tokens(), tokens.access == access else { return }
            tokens.isRejected = true
            try await write(TokenRecord(tokens), .session)
        }
    }

    public func account() async throws -> ChatGPTAccountState {
        let email = try await registration()?.email
        guard let tokens = try await tokens(), !tokens.isRejected else { return .signedOut(lastEmail: email) }
        return .connected(email: email)
    }

    /// Deletes the local tokens, then revokes the renewable session at OpenAI. The result says
    /// whether OpenAI confirmed the revocation; the tokens are gone either way.
    @discardableResult
    public func signOut() async throws -> Bool {
        let removed = try await gate.run {
            let tokens = try? await tokens() // An unreadable record still has to be deleted.
            try await storage { try await store.removeValue(for: .session) }
            return tokens
        }
        guard let removed else { return true }
        return await revoke(removed.refresh, clientID: removed.clientID)
    }

    // MARK: - Records

    public func registration() async throws -> ChatGPTRegistration? {
        try await read(ChatGPTRegistration.self, .registration)
    }

    public func tokens() async throws -> ChatGPTTokens? {
        try await read(TokenRecord.self, .session)?.value
    }

    public func save(_ registration: ChatGPTRegistration) async throws {
        try await gate.run { try await write(registration, .registration) }
    }

    public func save(_ tokens: ChatGPTTokens) async throws {
        try await gate.run { try await write(TokenRecord(tokens), .session) }
    }

    // MARK: - Renewal

    private func isExpiring(_ tokens: ChatGPTTokens) -> Bool {
        tokens.expiresAt.timeIntervalSince(now()) <= Self.renewalMargin
    }

    private func usableTokens() async throws -> ChatGPTTokens? {
        guard let tokens = try await tokens(), !tokens.isRejected else { return nil }
        guard tokens.allowsPlanUse else { throw ChatGPTSubscriptionError.planUseNotGranted }
        return tokens
    }

    /// Call only inside the gate.
    private func renew(_ tokens: ChatGPTTokens) async throws -> Secret {
        let response: ChatGPTTokenResponse
        do {
            response = try await client.refresh(tokens)
        } catch {
            let refusal = error as? ChatGPTTokenClient.Refusal
            if refusal?.endsSession == true {
                try await storage { try await store.removeValue(for: .session) }
                throw ChatGPTSubscriptionError.signInRequired
            }
            // Early renewal failed but the current token still works.
            if tokens.expiresAt > now() { return tokens.access }
            if let refusal, (400..<500).contains(refusal.status), ![408, 429].contains(refusal.status) {
                throw ChatGPTSubscriptionError.requestRejected(status: refusal.status)
            }
            throw ChatGPTSubscriptionError.temporarilyUnavailable
        }
        var renewed = tokens
        renewed.access = response.access
        renewed.refresh = response.refresh ?? tokens.refresh
        renewed.scopes = response.scopes ?? tokens.scopes
        renewed.expiresAt = now() + response.lifetime
        renewed.isRejected = !renewed.allowsPlanUse
        // A refreshed ID token was not verified here, so the verified one stays as the hint.
        try await write(TokenRecord(renewed), .session)
        guard renewed.allowsPlanUse else {
            if var registration = try await registration() {
                registration.needsConsent = true
                try await write(registration, .registration)
            }
            throw ChatGPTSubscriptionError.planUseNotGranted
        }
        return renewed.access
    }

    /// Best effort with backoff on network failures and 5xx, as OpenAI documents.
    func revoke(_ refreshToken: Secret, clientID: String) async -> Bool {
        var delay = retryDelay
        for attempt in 1...Self.revocationAttempts {
            do {
                try await client.revoke(refreshToken, clientID: clientID)
                return true
            } catch {
                if let refusal = error as? ChatGPTTokenClient.Refusal, refusal.status < 500 { return false }
                guard attempt < Self.revocationAttempts else { return false }
                try? await Task.sleep(for: delay)
                delay *= 2
            }
        }
        return false
    }

    // MARK: - Storage

    private func read<Record: Decodable>(_ type: Record.Type, _ slot: ChatGPTCredentialSlot) async throws -> Record? {
        guard let secret = try await storage({ try await store.value(for: slot) }) else { return nil }
        // A record this build cannot read is the same as none: the person signs in again.
        return try? JSONDecoder().decode(type, from: Data(secret.reveal().utf8))
    }

    private func write(_ record: some Encodable, _ slot: ChatGPTCredentialSlot) async throws {
        try await storage {
            let text = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
            try await store.setValue(Secret(text), for: slot)
        }
    }

    private func storage<Value>(_ operation: () async throws -> Value) async throws -> Value {
        do { return try await operation() } catch is CancellationError { throw CancellationError() } catch {
            throw ChatGPTSubscriptionError.storageFailed
        }
    }
}

// MARK: - Stored format

/// Private on purpose: plain-text tokens exist only between this record and the secret store.
private struct TokenRecord: Codable {
    var clientID: String
    var access: String
    var refresh: String
    var identity: String
    var scopes: [String]
    var expiresAt: Date
    var isRejected: Bool

    init(_ tokens: ChatGPTTokens) {
        clientID = tokens.clientID
        access = tokens.access.reveal()
        refresh = tokens.refresh.reveal()
        identity = tokens.identity.reveal()
        scopes = tokens.scopes.sorted()
        expiresAt = tokens.expiresAt
        isRejected = tokens.isRejected
    }

    var value: ChatGPTTokens {
        ChatGPTTokens(
            clientID: clientID, access: Secret(access), refresh: Secret(refresh), identity: Secret(identity),
            scopes: Set(scopes), expiresAt: expiresAt, isRejected: isRejected
        )
    }
}
