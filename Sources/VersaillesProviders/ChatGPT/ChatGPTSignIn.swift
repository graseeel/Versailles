import Foundation
import VersaillesCore

/// Why a sign-in attempt did not finish. Never carries server text, codes or tokens.
public enum ChatGPTSignInError: Error, Hashable, Sendable {
    case cancelled
    case timedOut
    /// The person refused in the browser.
    case declined
    /// Signed in, but without permission to use the ChatGPT plan.
    case planUseNotGranted
    /// The browser came back with another account than the saved one.
    case wrongAccount
    /// The callback, the issued client or the ID token failed a check.
    case invalidResponse
    /// The one-time code could not be exchanged (expired, or OpenAI unavailable).
    case exchangeFailed
    case browserUnavailable
    /// No local port could be opened for the browser to come back to.
    case callbackUnavailable

    /// Ready-to-show message in the person's language.
    public var messagePtBR: String { message() }

    public func message(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        func say(_ portuguese: String, _ english: String) -> String {
            localizedText(portuguese, english, preferredLanguages)
        }
        switch self {
        case .cancelled: return say("Login cancelado.", "Sign-in canceled.")
        case .timedOut: return say("O login passou de 5 minutos e foi encerrado. Tente de novo.", "Sign-in took longer than 5 minutes and was ended. Try again.")
        case .declined: return say("O acesso não foi autorizado no ChatGPT.", "Access wasn't authorized in ChatGPT.")
        case .planUseNotGranted: return ChatGPTSubscriptionError.planUseNotGranted.message(preferredLanguages: preferredLanguages)
        case .wrongAccount: return say("Você entrou com outra conta do ChatGPT. Para trocar, escolha “Usar outra conta”.", "You signed in with a different ChatGPT account. To switch, choose “Use Another Account”.")
        case .invalidResponse: return say("A resposta do login não passou na verificação de segurança. Tente de novo.", "The sign-in response didn't pass the security check. Try again.")
        case .exchangeFailed: return say("O ChatGPT não concluiu o login. Confira sua internet e tente de novo.", "ChatGPT didn't complete the sign-in. Check your internet connection and try again.")
        case .browserUnavailable: return say("Não foi possível abrir o navegador.", "Couldn't open the browser.")
        case .callbackUnavailable: return say("Não foi possível preparar o retorno do navegador. Tente de novo.", "Couldn't prepare the return from the browser. Try again.")
        }
    }
}

extension ChatGPTSignInError: LocalizedError {
    public var errorDescription: String? { messagePtBR }
}

/// One-time random values of a sign-in attempt, produced by the platform.
public struct ChatGPTSignInSecrets: Hashable, Sendable {
    var state: Secret
    var nonce: Secret
    var verifier: Secret
    /// Unpadded base64url of the SHA-256 of `verifier` (PKCE S256).
    var challenge: String

    public init(state: Secret, nonce: Secret, verifier: Secret, challenge: String) {
        self.state = state
        self.nonce = nonce
        self.verifier = verifier
        self.challenge = challenge
    }
}

/// A started attempt, waiting for the browser to come back.
public struct ChatGPTSignInAttempt: Hashable, Sendable {
    /// Open in the system browser. May carry the ID token hint, so never log it.
    public let authorizationURL: URL
    let redirectURI: String
    let secrets: ChatGPTSignInSecrets
    let registration: ChatGPTRegistration
    let isNewAccount: Bool

    /// True when the callback belongs to this attempt. Anything else must be ignored.
    public func accepts(_ callback: [URLQueryItem]) -> Bool {
        let states = callback.filter { $0.name == "state" }
        return states.count == 1 && constantTimeEqual(states[0].value ?? "", secrets.state.reveal())
    }
}

/// The portable part of "Sign in with ChatGPT" for open-source apps: builds the authorization URL
/// and turns the callback into a saved session.
/// https://developers.openai.com/siwc/token-sharing-open-source/sign-in
///
/// The platform supplies the browser, the loopback listener, the random values and the RSA check.
public struct ChatGPTSignIn: Sendable {
    /// Path registered on the first sign-in. Only the port may change afterwards.
    public static let callbackPath = "/auth/callback"
    static let registrationClientID = "dynamic_agent_client"
    static let agentName = "Versailles"
    static let scope = "openid profile email offline_access resource.invoke \(ChatGPTEndpoints.planUseScope)"

    public let session: ChatGPTSession
    private let client: ChatGPTTokenClient
    private let verifier: ChatGPTIDTokenVerifier

    public init(
        session: ChatGPTSession,
        transport: any HTTPTransport,
        endpoints: ChatGPTEndpoints = ChatGPTEndpoints(),
        checkSignature: @escaping ChatGPTSigningKey.Check,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.session = session
        self.client = ChatGPTTokenClient(endpoints: endpoints, transport: transport)
        self.verifier = ChatGPTIDTokenVerifier(
            keysURL: endpoints.keys, transport: transport, checkSignature: checkSignature, now: now
        )
    }

    /// Starts an attempt. `newAccount` registers again instead of reusing the saved account.
    public func prepare(
        redirectURI: String, secrets: ChatGPTSignInSecrets, newAccount: Bool = false
    ) async throws -> ChatGPTSignInAttempt {
        var registration: ChatGPTRegistration
        if let saved = try await session.registration() {
            registration = saved
        } else {
            registration = ChatGPTRegistration(hostID: "urn:uuid:\(UUID().uuidString.lowercased())")
            try await session.save(registration)
        }
        if newAccount {
            // Reuse a pending client ID if a previous switch failed before completing, so retries
            // do not mint extra registrations at OpenAI. Never leak hints from the active account.
            registration = ChatGPTRegistration(hostID: registration.hostID, clientID: registration.pendingClientID)
        }

        var fields: [(String, String)] = [
            ("client_id", registration.clientID ?? Self.registrationClientID),
            ("ext_agent_host_id", registration.hostID),
            ("response_type", "code"),
            ("redirect_uri", redirectURI),
            ("scope", Self.scope),
            ("resource", ChatGPTEndpoints.resource),
            ("state", secrets.state.reveal()),
            ("nonce", secrets.nonce.reveal()),
            ("code_challenge_method", "S256"),
            ("code_challenge", secrets.challenge),
        ]
        if registration.clientID == nil {
            fields.append(("agent_name_hint", Self.agentName))
        } else {
            if let email = registration.email { fields.append(("login_hint", email)) }
            if let tokens = try await session.tokens() { fields.append(("id_token_hint", tokens.identity.reveal())) }
            if registration.needsConsent { fields.append(("prompt", "consent")) }
        }
        var components = URLComponents(url: client.endpoints.authorize, resolvingAgainstBaseURL: false)
        components?.percentEncodedQuery = ChatGPTTokenClient.formEncoded(fields)
        guard let url = components?.url else { throw ChatGPTSignInError.invalidResponse }
        return ChatGPTSignInAttempt(
            authorizationURL: url, redirectURI: redirectURI, secrets: secrets, registration: registration,
            isNewAccount: newAccount
        )
    }

    /// Validates the callback, exchanges the code, verifies the identity and saves the session.
    @discardableResult
    public func finish(
        _ attempt: ChatGPTSignInAttempt, callback: [URLQueryItem]
    ) async throws -> ChatGPTAccountState {
        guard attempt.accepts(callback) else { throw ChatGPTSignInError.invalidResponse }
        let fields = Dictionary(callback.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        guard fields["iss"] == nil || fields["iss"] == ChatGPTEndpoints.issuer else {
            throw ChatGPTSignInError.invalidResponse
        }
        var registration = attempt.registration
        if let error = fields["error"] {
            guard error == "access_denied" else { throw ChatGPTSignInError.exchangeFailed }
            if registration.clientID != nil {
                registration.needsConsent = true
                try await session.save(registration)
            }
            throw ChatGPTSignInError.declined
        }
        guard let code = fields["code"], !code.isEmpty else { throw ChatGPTSignInError.invalidResponse }

        let clientID = try Self.clientID(saved: registration.clientID, returned: fields["client_id"])
        if registration.clientID == nil {
            registration.clientID = clientID
            // Saved before the exchange, because the code can fail after OpenAI already registered
            // the app. When switching accounts, save it in `pendingClientID` so the active account
            // stays intact until the new identity is verified.
            if attempt.isNewAccount {
                var current = try await session.registration() ?? ChatGPTRegistration(hostID: registration.hostID)
                current.pendingClientID = clientID
                try await session.save(current)
            } else if try await session.registration()?.clientID == nil {
                try await session.save(registration)
            }
        }

        let response: ChatGPTTokenResponse
        do {
            response = try await client.requestToken([
                ("grant_type", "authorization_code"),
                ("client_id", clientID),
                ("code", code),
                ("code_verifier", attempt.secrets.verifier.reveal()),
                ("redirect_uri", attempt.redirectURI),
                ("resource", ChatGPTEndpoints.resource),
            ])
        } catch {
            if Task.isCancelled { throw ChatGPTSignInError.cancelled }
            throw ChatGPTSignInError.exchangeFailed
        }
        guard let refresh = response.refresh, let idToken = response.identity else {
            throw ChatGPTSignInError.invalidResponse
        }
        do {
            let identity = try await verifier.verify(idToken, clientID: clientID, nonce: attempt.secrets.nonce)
            guard registration.subject == nil || registration.subject == identity.subject else {
                throw ChatGPTSignInError.wrongAccount
            }
            // RFC 6749 §5.1: an omitted scope means everything requested was granted.
            let scopes = response.scopes ?? Set(Self.scope.split(separator: " ").map(String.init))
            registration.subject = identity.subject
            registration.email = identity.email
            registration.needsConsent = !scopes.contains(ChatGPTEndpoints.planUseScope)
            registration.pendingClientID = nil
            try await session.save(registration)
            guard !registration.needsConsent else { throw ChatGPTSignInError.planUseNotGranted }
            try Task.checkCancellation()
            try await session.save(ChatGPTTokens(
                clientID: clientID, access: response.access, refresh: refresh, identity: idToken,
                scopes: scopes, expiresAt: verifier.now() + response.lifetime
            ))
            return .connected(email: identity.email)
        } catch {
            // These tokens will not be kept, so do not leave a live session behind. In its own task
            // because the revocation must still go out when the person cancelled.
            let session = self.session
            _ = await Task { await session.revoke(refresh, clientID: clientID) }.value
            throw error
        }
    }

    private static func clientID(saved: String?, returned: String?) throws -> String {
        if let saved {
            guard returned == nil || returned == saved else { throw ChatGPTSignInError.invalidResponse }
            return saved
        }
        guard let returned, !returned.isEmpty, returned != registrationClientID else {
            throw ChatGPTSignInError.invalidResponse
        }
        return returned
    }
}
