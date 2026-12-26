import Foundation
import Testing
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

@Suite("ChatGPT sign-in protocol", .timeLimit(.minutes(5)))
struct ChatGPTSignInTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let redirect = "http://127.0.0.1:54321/auth/callback"
    private static let secrets = ChatGPTSignInSecrets(
        state: Secret("state-1"), nonce: Secret("nonce-1"), verifier: Secret("verifier-1"), challenge: "challenge-1"
    )
    private let store = MemoryChatGPTStore()

    /// Plays the OpenAI endpoints. The signature check is a stand-in: the real RSA check is tested on the Mac side.
    private func makeSignIn(
        claims: [String: Any] = [:], scope: String? = nil, tokenStatus: Int = 200, signatureIsValid: Bool = true
    ) throws -> (ChatGPTSignIn, ScriptedSSEHTTPTransport) {
        var payload: [String: Any] = [
            "iss": "https://auth.openai.com", "aud": "oaiapp_new", "sub": "user-1", "email": "ana@example.com",
            "nonce": "nonce-1", "iat": 1_800_000_000, "exp": 1_800_003_600,
        ]
        payload.merge(claims) { $1 }
        let identity = try Self.unsignedToken(payload)
        let scope = scope ?? planScopes.sorted().joined(separator: " ")
        let transport = ScriptedSSEHTTPTransport(sendHandler: { request in
            switch request.url.path {
            case "/.well-known/jwks.json":
                return try jsonResponse(200, ["keys": [
                    ["kty": "RSA", "kid": "k1", "use": "sig", "alg": "RS256", "n": "AQAB", "e": "AQAB"],
                ]])
            case "/api/accounts/oauth/token":
                guard tokenStatus == 200 else { return try jsonResponse(tokenStatus, ["error": "invalid_grant"]) }
                return try jsonResponse(200, [
                    "access_token": "access-1", "refresh_token": "refresh-1", "id_token": identity,
                    "expires_in": 3600, "scope": scope, "token_type": "Bearer",
                ])
            default:
                return HTTPResponse(statusCode: 200)
            }
        })
        let session = ChatGPTSession(
            store: store, transport: transport, gate: ChatGPTSessionGate(), now: { Self.now }
        )
        return (ChatGPTSignIn(
            session: session, transport: transport, checkSignature: { _, _, _ in signatureIsValid }, now: { Self.now }
        ), transport)
    }

    private static func unsignedToken(_ payload: [String: Any], header: [String: Any] = ["alg": "RS256", "kid": "k1"]) throws -> String {
        func encode(_ object: [String: Any]) throws -> String {
            try JSONSerialization.data(withJSONObject: object).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
        return "\(try encode(header)).\(try encode(payload)).AQAB"
    }

    private func query(_ url: URL) -> [String: String] {
        // Decoded the way a form-decoding server does, where a raw "+" means a space.
        let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQuery ?? ""
        return Dictionary(uniqueKeysWithValues: raw.split(separator: "&").map { pair in
            let parts = pair.split(separator: "=", maxSplits: 1).map {
                $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? ""
            }
            return (parts[0], parts.count > 1 ? parts[1] : "")
        })
    }

    private func callback(_ fields: [String: String]) -> [URLQueryItem] {
        fields.map { URLQueryItem(name: $0.key, value: $0.value) }
    }

    @Test func firstSignInAsksForANewRegistration() async throws {
        let (signIn, _) = try makeSignIn()
        let attempt = try await signIn.prepare(redirectURI: Self.redirect, secrets: Self.secrets)
        #expect(attempt.authorizationURL.absoluteString.hasPrefix("https://auth.openai.com/api/accounts/authorize?"))
        var fields = query(attempt.authorizationURL)
        let host = try #require(fields["ext_agent_host_id"])
        fields["ext_agent_host_id"] = nil
        #expect(host.hasPrefix("urn:uuid:"))
        #expect(UUID(uuidString: String(host.dropFirst(9))) != nil)
        // Table in "Registration and sign-in", step 2.
        #expect(fields == [
            "client_id": "dynamic_agent_client", "agent_name_hint": "Versailles", "response_type": "code",
            "redirect_uri": Self.redirect, "resource": "https://api.openai.com/v1",
            "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
            "state": "state-1", "nonce": "nonce-1",
            "code_challenge": "challenge-1", "code_challenge_method": "S256",
        ])
        // The host id survives an abandoned attempt.
        let again = try await signIn.prepare(redirectURI: Self.redirect, secrets: Self.secrets)
        #expect(query(again.authorizationURL)["ext_agent_host_id"] == host)
    }

    @Test func returningSignInReusesTheClientAndSendsHints() async throws {
        let (signIn, _) = try makeSignIn()
        try await signIn.session.save(ChatGPTRegistration(
            hostID: "urn:uuid:h", clientID: "oaiapp_old", subject: "user-1", email: "ana+x@example.com"
        ))
        var tokens = makeTokens(expiresAt: Self.now)
        tokens.identity = Secret("old-id-token")
        try await signIn.session.save(tokens)
        let returning = query(try await signIn.prepare(redirectURI: Self.redirect, secrets: Self.secrets).authorizationURL)
        #expect(returning["client_id"] == "oaiapp_old")
        #expect(returning["ext_agent_host_id"] == "urn:uuid:h")
        #expect(returning["login_hint"] == "ana+x@example.com")
        #expect(returning["id_token_hint"] == "old-id-token")
        #expect(returning["agent_name_hint"] == nil)
        #expect(returning["prompt"] == nil)

        let other = query(try await signIn.prepare(
            redirectURI: Self.redirect, secrets: Self.secrets, newAccount: true
        ).authorizationURL)
        #expect(other["client_id"] == "dynamic_agent_client")
        #expect(other["ext_agent_host_id"] == "urn:uuid:h")
        #expect(other["login_hint"] == nil)
        #expect(other["id_token_hint"] == nil)
    }

    @Test func onlyTheMatchingStateIsAccepted() async throws {
        let (signIn, transport) = try makeSignIn()
        let attempt = try await signIn.prepare(redirectURI: Self.redirect, secrets: Self.secrets)
        #expect(!attempt.accepts(callback(["code": "c", "client_id": "oaiapp_new"])))
        #expect(!attempt.accepts(callback(["code": "c", "state": "other"])))
        #expect(!attempt.accepts(callback(["code": "c", "state": "state-1"]) + [URLQueryItem(name: "state", value: "other")]))
        #expect(attempt.accepts(callback(["code": "c", "state": "state-1"])))
        // `finish` does not trust the caller to have checked.
        await #expect(throws: ChatGPTSignInError.invalidResponse) {
            try await signIn.finish(attempt, callback: callback(["code": "c", "state": "other", "client_id": "oaiapp_new"]))
        }
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func exchangesTheCodeAndSavesTheAccount() async throws {
        let (signIn, transport) = try makeSignIn()
        let attempt = try await signIn.prepare(redirectURI: Self.redirect, secrets: Self.secrets)
        let state = try await signIn.finish(attempt, callback: callback([
            "code": "code/1+", "state": "state-1", "client_id": "oaiapp_new", "iss": "https://auth.openai.com",
        ]))
        #expect(state == .connected(email: "ana@example.com"))
        #expect(transport.recordedRequests().first.map(formFields) == [
            "grant_type": "authorization_code", "client_id": "oaiapp_new", "code": "code/1+",
            "code_verifier": "verifier-1", "redirect_uri": Self.redirect, "resource": "https://api.openai.com/v1",
        ])
        #expect(try await signIn.session.accessToken() == Secret("access-1"))
        let registration = try #require(try await signIn.session.registration())
        #expect(registration.clientID == "oaiapp_new")
        #expect(registration.subject == "user-1")
    }

    @Test func registrationSurvivesAFailedExchange() async throws {
        let (signIn, _) = try makeSignIn(tokenStatus: 400)
        let attempt = try await signIn.prepare(redirectURI: Self.redirect, secrets: Self.secrets)
        await #expect(throws: ChatGPTSignInError.exchangeFailed) {
            try await signIn.finish(attempt, callback: callback(["code": "c", "state": "state-1", "client_id": "oaiapp_new"]))
        }
        #expect(try await signIn.session.registration()?.clientID == "oaiapp_new")
        #expect(try await signIn.session.tokens() == nil)
    }

    @Test func failedSwitchToAnotherAccountKeepsTheSavedOneAndPersistsPendingClientID() async throws {
        let (signIn, _) = try makeSignIn(tokenStatus: 400)
        let saved = ChatGPTRegistration(hostID: "urn:uuid:h", clientID: "oaiapp_old", subject: "a", email: "a@example.com")
        try await signIn.session.save(saved)
        let attempt = try await signIn.prepare(redirectURI: Self.redirect, secrets: Self.secrets, newAccount: true)
        await #expect(throws: ChatGPTSignInError.exchangeFailed) {
            try await signIn.finish(attempt, callback: callback(["code": "c", "state": "state-1", "client_id": "oaiapp_new"]))
        }
        let afterFailure = try #require(try await signIn.session.registration())
        #expect(afterFailure.clientID == "oaiapp_old")
        #expect(afterFailure.subject == "a")
        #expect(afterFailure.email == "a@example.com")
        #expect(afterFailure.pendingClientID == "oaiapp_new")

        // A retry must reuse the persisted pending client ID instead of minting a second one.
        let retry = try await signIn.prepare(redirectURI: Self.redirect, secrets: Self.secrets, newAccount: true)
        let retryFields = query(retry.authorizationURL)
        #expect(retryFields["client_id"] == "oaiapp_new")
        #expect(retryFields["ext_agent_host_id"] == "urn:uuid:h")
        #expect(retryFields["login_hint"] == nil)
        #expect(retryFields["id_token_hint"] == nil)
        #expect(retryFields["agent_name_hint"] == nil)

        // When a switch finally succeeds, the pending client ID is promoted and cleared.
        let (succeeding, _) = try makeSignIn(claims: ["sub": "b", "email": "b@example.com"])
        let state = try await succeeding.finish(retry, callback: callback(["code": "c2", "state": "state-1", "client_id": "oaiapp_new"]))
        #expect(state == .connected(email: "b@example.com"))
        let promoted = try #require(try await succeeding.session.registration())
        #expect(promoted.clientID == "oaiapp_new")
        #expect(promoted.subject == "b")
        #expect(promoted.email == "b@example.com")
        #expect(promoted.pendingClientID == nil)
    }

    @Test func legacyRegistrationJSONWithoutPendingClientIDDecodes() throws {
        let json = Data(#"{"hostID":"urn:uuid:h","clientID":"oaiapp_old","subject":"a","email":"a@example.com","needsConsent":false}"#.utf8)
        let decoded = try JSONDecoder().decode(ChatGPTRegistration.self, from: json)
        #expect(decoded == ChatGPTRegistration(hostID: "urn:uuid:h", clientID: "oaiapp_old", subject: "a", email: "a@example.com"))
        #expect(decoded.pendingClientID == nil)
    }

    @Test(arguments: [
        ["state": "state-1", "code": "c"], // new registration without an issued client
        ["state": "state-1", "code": "c", "client_id": "dynamic_agent_client"],
        ["state": "state-1", "client_id": "oaiapp_new"], // no code
        ["state": "state-1", "code": "c", "client_id": "oaiapp_new", "iss": "https://evil.example"],
    ])
    func incompleteCallbacksStopBeforeTheNetwork(fields: [String: String]) async throws {
        let (signIn, transport) = try makeSignIn()
        let attempt = try await signIn.prepare(redirectURI: Self.redirect, secrets: Self.secrets)
        await #expect(throws: ChatGPTSignInError.invalidResponse) {
            try await signIn.finish(attempt, callback: callback(fields))
        }
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func returningSignInRejectsAnotherClientOrAccount() async throws {
        let (signIn, transport) = try makeSignIn()
        let saved = ChatGPTRegistration(hostID: "urn:uuid:h", clientID: "oaiapp_new", subject: "someone-else")
        try await signIn.session.save(saved)
        let attempt = try await signIn.prepare(redirectURI: Self.redirect, secrets: Self.secrets)
        await #expect(throws: ChatGPTSignInError.invalidResponse) {
            try await signIn.finish(attempt, callback: callback(["code": "c", "state": "state-1", "client_id": "oaiapp_x"]))
        }
        #expect(transport.recordedRequests().isEmpty)
        await #expect(throws: ChatGPTSignInError.wrongAccount) {
            try await signIn.finish(attempt, callback: callback(["code": "c", "state": "state-1"]))
        }
        #expect(try await signIn.session.tokens() == nil)
        #expect(try await signIn.session.registration() == saved)
    }

    @Test func wrongAccountPointsToTheButtonOnScreenAndNeverToSigningOut() {
        let pt = ChatGPTSignInError.wrongAccount.message(preferredLanguages: ["pt-BR"])
        let en = ChatGPTSignInError.wrongAccount.message(preferredLanguages: ["en-US"])
        #expect(pt.contains("“Usar outra conta”") && !pt.lowercased().contains("saia"))
        #expect(en.contains("“Use Another Account”") && !en.lowercased().contains("sign out"))
        #expect(ChatGPTSignInError.wrongAccount.messagePtBR == pt || ChatGPTSignInError.wrongAccount.messagePtBR == en)
    }

    @Test func decliningAsksForConsentNextTime() async throws {
        let (signIn, transport) = try makeSignIn(scope: "openid profile email")
        let attempt = try await signIn.prepare(redirectURI: Self.redirect, secrets: Self.secrets)
        await #expect(throws: ChatGPTSignInError.declined) {
            try await signIn.finish(attempt, callback: callback(["error": "access_denied", "state": "state-1"]))
        }
        #expect(transport.recordedRequests().isEmpty)
        await #expect(throws: ChatGPTSignInError.planUseNotGranted) {
            try await signIn.finish(attempt, callback: callback(["code": "c", "state": "state-1", "client_id": "oaiapp_new"]))
        }
        #expect(try await signIn.session.tokens() == nil)
        #expect(transport.recordedRequests().last?.url.path == "/api/accounts/oauth/revoke")
        let next = query(try await signIn.prepare(redirectURI: Self.redirect, secrets: Self.secrets).authorizationURL)
        #expect(next["client_id"] == "oaiapp_new")
        #expect(next["prompt"] == "consent")
    }

    @Test func identityClaimsAreAllChecked() async throws {
        let broken: [[String: Any]] = [
            ["iss": "https://evil.example"], ["aud": "oaiapp_other"], ["aud": ["oaiapp_new", "oaiapp_other"]],
            ["nonce": "other"], ["exp": 1_799_999_000], ["iat": 1_800_009_000], ["sub": ""],
        ]
        for claims in broken {
            let (signIn, _) = try makeSignIn(claims: claims)
            let attempt = try await signIn.prepare(redirectURI: Self.redirect, secrets: Self.secrets, newAccount: true)
            await #expect(throws: ChatGPTSignInError.invalidResponse, "\(claims)") {
                try await signIn.finish(attempt, callback: callback(["code": "c", "state": "state-1", "client_id": "oaiapp_new"]))
            }
            #expect(try await signIn.session.tokens() == nil)
        }
        let (forged, _) = try makeSignIn(signatureIsValid: false)
        let attempt = try await forged.prepare(redirectURI: Self.redirect, secrets: Self.secrets, newAccount: true)
        await #expect(throws: ChatGPTSignInError.invalidResponse) {
            try await forged.finish(attempt, callback: callback(["code": "c", "state": "state-1", "client_id": "oaiapp_new"]))
        }
    }
}
