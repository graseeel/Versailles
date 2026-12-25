import Foundation
import Testing
import VersaillesCore
@testable import VersaillesProviders
import VersaillesTestSupport

@Suite("ChatGPT session", .timeLimit(.minutes(5)))
struct ChatGPTSessionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let store = MemoryChatGPTStore()

    private func session(_ transport: any HTTPTransport) -> ChatGPTSession {
        let now = self.now
        return ChatGPTSession(
            store: store, transport: transport, gate: ChatGPTSessionGate(),
            retryDelay: .milliseconds(1), now: { now }
        )
    }

    private func renewing(status: Int = 200, _ object: [String: String]) -> ScriptedSSEHTTPTransport {
        ScriptedSSEHTTPTransport(sendHandler: { _ in
            try await Task.sleep(for: .milliseconds(20))
            return try jsonResponse(status, object)
        })
    }

    @Test func freshTokenIsUsedWithoutNetwork() async throws {
        let transport = ScriptedSSEHTTPTransport()
        let session = session(transport)
        try await session.save(makeTokens(expiresAt: now + 3600))
        #expect(try await session.accessToken() == Secret("access-1"))
        #expect(transport.recordedRequests().isEmpty)
    }

    @Test func renewsBeforeExpiryAndRotatesTheRefreshToken() async throws {
        let transport = renewing(["access_token": "access-2", "refresh_token": "refresh-2", "expires_in": "3600"])
        let session = session(transport)
        try await session.save(makeTokens(expiresAt: now + 60)) // still valid, but about to expire
        #expect(try await session.accessToken() == Secret("access-2"))

        let request = try #require(transport.recordedRequests().first)
        #expect(request.url.absoluteString == "https://auth.openai.com/api/accounts/oauth/token")
        #expect(request.method == "POST")
        #expect(request.headers["Content-Type"] == "application/x-www-form-urlencoded")
        #expect(formFields(request) == [
            "grant_type": "refresh_token", "client_id": "oaiapp_test",
            "refresh_token": "refresh-1", "resource": "https://api.openai.com/v1",
        ])
        let saved = try #require(await store.values[.session]).reveal()
        #expect(saved.contains("refresh-2"))
        #expect(!saved.contains("refresh-1"))
    }

    @Test func concurrentCallersShareOneRenewal() async throws {
        let transport = renewing(["access_token": "access-2", "refresh_token": "refresh-2"])
        let gate = ChatGPTSessionGate()
        let now = self.now, store = self.store
        // Different instances, as the app has: the generator, the tester and the settings screen.
        let sessions = (0..<12).map { _ in
            ChatGPTSession(store: store, transport: transport, gate: gate, now: { now })
        }
        try await sessions[0].save(makeTokens(expiresAt: now - 1))
        let tokens = try await withThrowingTaskGroup(of: Secret.self) { group in
            for session in sessions { group.addTask { try await session.accessToken() } }
            return try await group.reduce(into: Set<Secret>()) { $0.insert($1) }
        }
        #expect(tokens == [Secret("access-2")])
        #expect(transport.recordedRequests().count == 1)
    }

    @Test func gateKeepsNothingItHandedOut() async throws {
        final class Token: Sendable {}
        let gate = ChatGPTSessionGate()
        weak var leaked: Token?
        do {
            let token = try await gate.run { Token() }
            leaked = token
        }
        // The queue entry ends just after the caller gets its value.
        let deadline = ContinuousClock.now.advanced(by: .seconds(60))
        while leaked != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        #expect(leaked == nil)
    }

    @Test func cancelledCallerDoesNotLoseTheRotatedToken() async throws {
        let transport = renewing(["access_token": "access-2", "refresh_token": "refresh-2"])
        let session = session(transport)
        try await session.save(makeTokens(expiresAt: now - 1))
        let caller = Task { try await session.accessToken() }
        while transport.recordedRequests().isEmpty { await Task.yield() }
        caller.cancel()
        _ = await caller.result
        #expect(try await session.accessToken() == Secret("access-2"))
        #expect(transport.recordedRequests().count == 1)
    }

    @Test(arguments: [
        "invalid_grant", "invalid_refresh_token", "token_expired",
        "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused",
    ])
    func deadRefreshTokenAsksForSignInAndClearsTokens(code: String) async throws {
        let session = session(renewing(status: 400, ["error": code]))
        try await session.save(makeTokens(expiresAt: now - 1))
        await #expect(throws: ChatGPTSubscriptionError.signInRequired) { try await session.accessToken() }
        #expect(await store.values[.session] == nil)
    }

    @Test func temporaryFailureKeepsTheSession() async throws {
        let session = session(renewing(status: 503, [:]))
        try await session.save(makeTokens(expiresAt: now - 1))
        await #expect(throws: ChatGPTSubscriptionError.temporarilyUnavailable) { try await session.accessToken() }
        #expect(await store.values[.session] != nil)

        // While the current token is still valid, a failed early renewal is invisible.
        try await session.save(makeTokens(expiresAt: now + 60))
        #expect(try await session.accessToken() == Secret("access-1"))
    }

    @Test func missingPermissionAndMissingSessionAreDifferent() async throws {
        let session = session(ScriptedSSEHTTPTransport())
        await #expect(throws: ChatGPTSubscriptionError.signInRequired) { try await session.accessToken() }
        var tokens = makeTokens(expiresAt: now + 3600)
        tokens.scopes.remove("chatgpt.tokens.use.direct")
        try await session.save(tokens)
        await #expect(throws: ChatGPTSubscriptionError.planUseNotGranted) { try await session.accessToken() }
        await store.setFailing(true)
        await #expect(throws: ChatGPTSubscriptionError.storageFailed) { try await session.accessToken() }
    }

    @Test func signOutRevokesAndKeepsOnlyTheRegistration() async throws {
        let transport = ScriptedSSEHTTPTransport(sendHandler: { _ in HTTPResponse(statusCode: 200) })
        let session = session(transport)
        try await session.save(ChatGPTRegistration(
            hostID: "urn:uuid:1", clientID: "oaiapp_test", subject: "user", email: "ana@example.com"
        ))
        try await session.save(makeTokens(expiresAt: now + 3600))
        #expect(try await session.account() == .connected(email: "ana@example.com"))

        #expect(try await session.signOut())
        let request = try #require(transport.recordedRequests().first)
        #expect(request.url.absoluteString == "https://auth.openai.com/api/accounts/oauth/revoke")
        #expect(formFields(request) == [
            "token": "refresh-1", "token_type_hint": "refresh_token", "client_id": "oaiapp_test",
        ])
        #expect(await store.values[.session] == nil)
        #expect(try await session.account() == .signedOut(lastEmail: "ana@example.com"))
    }

    @Test func rejectedTokenAsksForSignInUntilANewOneIsSaved() async throws {
        let transport = ScriptedSSEHTTPTransport()
        let session = session(transport)
        try await session.save(ChatGPTRegistration(hostID: "urn:uuid:1", email: "ana@example.com"))
        try await session.save(makeTokens(expiresAt: now + 3600))

        await session.reject(Secret("an-older-token")) // already replaced: says nothing about this one
        #expect(try await session.accessToken() == Secret("access-1"))

        await session.reject(Secret("access-1"))
        #expect(try await session.account() == .signedOut(lastEmail: "ana@example.com"))
        await #expect(throws: ChatGPTSubscriptionError.signInRequired) { try await session.accessToken() }
        #expect(transport.recordedRequests().isEmpty)

        try await session.save(makeTokens(access: "access-9", expiresAt: now + 3600))
        #expect(try await session.accessToken() == Secret("access-9"))
    }

    @Test func losingThePlanPermissionOnRenewalAsksForConsent() async throws {
        let session = session(renewing(["access_token": "a", "refresh_token": "r", "scope": "openid email"]))
        try await session.save(ChatGPTRegistration(hostID: "urn:uuid:1", clientID: "oaiapp_test"))
        try await session.save(makeTokens(expiresAt: now - 1))
        await #expect(throws: ChatGPTSubscriptionError.planUseNotGranted) { try await session.accessToken() }
        #expect(try await session.account() == .signedOut(lastEmail: nil))
        #expect(try await session.registration()?.needsConsent == true)
    }

    @Test func signOutDeletesBeforeTalkingToTheNetwork() async throws {
        let store = self.store
        let transport = ScriptedSSEHTTPTransport(sendHandler: { _ in
            // Quitting the app during a stuck revocation must not leave tokens behind.
            HTTPResponse(statusCode: await store.values[.session] == nil ? 200 : 400)
        })
        let session = session(transport)
        try await session.save(makeTokens(expiresAt: now + 3600))
        #expect(try await session.signOut())
    }

    @Test func signOutDeletesTokensEvenWhenRevocationFails() async throws {
        let transport = ScriptedSSEHTTPTransport(sendHandler: { _ in HTTPResponse(statusCode: 503) })
        let session = session(transport)
        try await session.save(makeTokens(expiresAt: now + 3600))
        #expect(try await session.signOut() == false)
        #expect(transport.recordedRequests().count == 3)
        #expect(await store.values[.session] == nil)
    }

    @Test func signOutDuringARenewalDoesNotBringTheSessionBack() async throws {
        let transport = renewing(["access_token": "access-2", "refresh_token": "refresh-2"])
        let session = session(transport)
        try await session.save(makeTokens(expiresAt: now - 1))
        let caller = Task { try await session.accessToken() }
        while transport.recordedRequests().isEmpty { await Task.yield() }
        _ = try await session.signOut()
        _ = await caller.result
        #expect(await store.values[.session] == nil)
        // The token revoked is the replacement, not the one the renewal consumed.
        #expect(transport.recordedRequests().last.map(formFields)?["token"] == "refresh-2")
    }

    @Test func tokensNeverShowUpInDescriptions() {
        let tokens = makeTokens(access: "very-secret-a", refresh: "very-secret-r", expiresAt: now)
        var dumped = ""
        dump(tokens, to: &dumped)
        for text in ["\(tokens)", String(reflecting: tokens), dumped] { #expect(!text.contains("very-secret")) }
    }
}
