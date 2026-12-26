import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Network)
import Network
#endif
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
#if canImport(VersaillesMac)
@testable import VersaillesMac
#else
@testable import VersaillesWindows
#endif

/// The sign-in of the app, on either system. What talks to the system for the tests is in `SignInTestSupport.swift` and in
/// `WindowsSignInTestSupport.swift`.
@Suite("Sign in with ChatGPT in the app", .timeLimit(.minutes(5)))
@MainActor
struct ChatGPTSignInFlowTests {
    private let secrets = InMemorySecretStore()
    private let gate = ChatGPTSessionGate()

    // MARK: - Independent vectors

    @Test func pkceMatchesRFC7636AppendixB() {
        #expect(PKCE.challenge(for: Secret("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"))
            == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let values = Set((0..<50).map { _ in PKCE.randomToken().reveal() })
        #expect(values.count == 50)
        // RFC 7636 §4.1: 43 to 128 unreserved characters.
        #expect(values.allSatisfy { $0.wholeMatch(of: /[A-Za-z0-9\-_]{43,128}/) != nil })
    }

    @Test func rs256MatchesRFC7515AppendixA2() throws {
        let key = ChatGPTSigningKey(
            modulus: try #require(Data(base64URLText: "ofgWCuLjybRlzo0tZWJjNiuSfb4p4fAkd_wWJcyQoTbji9k0l8W26mPddxHmfHQp-Vaw-4qPCJrcS2mJPMEzP1Pt0Bm4d4QlL-yRT-SFd2lZS-pCgNMsD1W_YpRPEwOWvG6b32690r2jZ47soMZo9wGzjb_7OMg0LOL-bSf63kpaSHSXndS5z5rexMdbBYUsLA9e-KXBdQOS-UTo7WTBEMa2R2CapHg665xsmtdVMTBQY4uDZlxvb3qCo5ZwKh9kG4LT6_I5IhlJH7aGhyxXFvUK-DWNmoudF8NAco9_h9iaGNj8q2ethFkMLs91kzk2PAcDTW9gb54h4FRWyuXpoQ")),
            exponent: try #require(Data(base64URLText: "AQAB"))
        )
        let message = Data("eyJhbGciOiJSUzI1NiJ9.eyJpc3MiOiJqb2UiLA0KICJleHAiOjEzMDA4MTkzODAsDQogImh0dHA6Ly9leGFtcGxlLmNvbS9pc19yb290Ijp0cnVlfQ".utf8)
        var signature = try #require(Data(base64URLText: "cC4hiUPoj9Eetdgtv3hF80EGrhuB__dzERat0XF9g2VtQgr9PJbu3XOiZj5RZmh7AAuHIm4Bh-0Qc_lF5YKt_O8W2Fp5jujGbds9uJdbF9CUAr7t1dnZcAcQjbKBYNX4BAynRFdiuB--f_nZLgrnbyTyWzO75vRK5h6xBArLIARNPvkSjtQBMHlb1L07Qe7K0GarZRmB_eSN9383LcOLn6_dO--xi12jzDwusC-eOkHWEsqtFZESc6BfI7noOPqvhJ1phCnvWh6IeYI2w9QOYEUipUTI8np6LbgGY9Fs98rqVt5AXLIhWkWywlVmtVrBp0igcN_IoypGlUPQGe77Rw"))
        #expect(RS256.isValid(message, signature, key))
        #expect(!RS256.isValid(message + Data([0]), signature, key))
        signature[10] ^= 1
        #expect(!RS256.isValid(message, signature, key))
        let weak = ChatGPTSigningKey(modulus: Data(repeating: 0xff, count: 128), exponent: key.exponent)
        #expect(!RS256.isValid(message, signature, weak))
    }

    @Test func rsaKeysBelow2048BitsAreRejectedEvenWithAValidSignature() throws {
        // A real 1024-bit keypair whose signature the system itself accepts, so only the RFC 7518 §3.3
        // 2048-bit floor makes RS256.isValid reject it.
        let weak = try TestRSAKey(bits: 1024)
        #expect(weak.modulus.drop { $0 == 0 }.count == 128)
        let message = Data("header.payload".utf8)
        let weakSignature = try weak.sign(message)
        #expect(SignInSystem.isRS256Signature(
            weakSignature, of: message, modulus: Data(weak.modulus.drop { $0 == 0 }), exponent: weak.exponent))
        #expect(!RS256.isValid(message, weakSignature, ChatGPTSigningKey(modulus: weak.modulus, exponent: weak.exponent)))

        // A real 2048-bit key (including a leading zero byte) is accepted.
        let strong = try TestRSAKey(bits: 2048)
        #expect(strong.modulus.drop { $0 == 0 }.count == 256)
        let padded = Data([0x00]) + strong.modulus
        #expect(RS256.isValid(message, try strong.sign(message), ChatGPTSigningKey(modulus: padded, exponent: strong.exponent)))
    }

    @Test func listenerOnlyAcceptsLoopbackConnections() async throws {
        let listener = try LoopbackCallbackListener(path: "/auth/callback")
        defer { Task { await listener.close() } }
        let redirect = try #require(URL(string: try await listener.start()))
        #if canImport(Network)
        #expect(listener.requiredLocalEndpoint == .hostPort(host: .ipv4(.loopback), port: .any))
        #endif
        #expect(isListening(redirect))

        let port = try #require(listener.port)
        let nonLoopbackIPs = nonLoopbackIPv4Addresses()
        for ip in nonLoopbackIPs {
            #expect(!canConnect(ipv4: ip, port: port), "Listener accepted non-loopback connection on \(ip):\(port)")
        }
        await listener.close()
    }

    @Test func signInExpiresAtTheFiveMinuteDeadlineUsingInjectedClock() async throws {
        let openAI = try await FakeOpenAI()
        let browser = FakeBrowser()
        let clock = ManualClock()
        let flow = ChatGPTSignInFlow(
            session: ChatGPTSession(secretStore: secrets, transport: openAI.transport, gate: gate),
            transport: openAI.transport,
            clock: clock,
            openBrowser: { url in browser.visit(url, steps: []) }
        )
        let attempt = Task { try await flow.signIn() }
        defer { attempt.cancel() }
        // Wait until the timeout task has registered its sleep with the clock.
        await pollWhile { await clock.pendingCount == 0 }
        try #require(await clock.requestedDurations == [.seconds(300)])

        await clock.advance(by: .seconds(299))
        try await Task.sleep(for: .milliseconds(20))
        #expect(browser.redirectURI.map(isListening) == true)

        await clock.advance(by: .seconds(1))
        _ = await withTaskCancellationHandler {
            await #expect(throws: ChatGPTSignInError.timedOut) { try await attempt.value }
        } onCancel: {
            attempt.cancel()
        }
        #expect(!isListening(try #require(browser.redirectURI)))
    }

    // MARK: - Whole flow

    @Test func signsInThroughTheBrowserAndClosesThePort() async throws {
        let openAI = try await FakeOpenAI()
        let browser = FakeBrowser()
        let flow = makeFlow(openAI) { url in
            openAI.remember(url)
            return browser.visit(url) { $0 + "&code=c1&client_id=oaiapp_new&scope=openid+profile" }
        }
        #expect(try await flow.signIn() == .connected(email: "ana@example.com"))
        #expect(await browser.results() == [200])

        let redirect = try #require(browser.redirectURI)
        #expect(redirect.host == "127.0.0.1")
        #expect(redirect.path == "/auth/callback")
        #expect(!isListening(redirect))
        // The verifier sent to the token endpoint is the one whose challenge the browser carried.
        #expect(PKCE.challenge(for: Secret(try #require(openAI.tokenFields["code_verifier"]))) == browser.query["code_challenge"])
        #expect(openAI.tokenFields["redirect_uri"] == redirect.absoluteString)
        #expect(try await ChatGPTSession(secretStore: secrets, transport: openAI.transport, gate: gate).accessToken() == Secret("access-1"))
    }

    @Test func foreignRequestsAreRefusedAndTheRealOneStillWorks() async throws {
        let openAI = try await FakeOpenAI()
        let browser = FakeBrowser()
        let flow = makeFlow(openAI) { url in
            openAI.remember(url)
            return browser.visit(url, steps: [
                { _ in "/favicon.ico" },
                { _ in "/auth/callback?state=forged&code=evil&client_id=oaiapp_evil" },
                { _ in "/auth/callback?code=evil&client_id=oaiapp_evil" },
                { "/auth/callback?" + $0 + "&code=good&client_id=oaiapp_new" },
            ])
        }
        _ = try await flow.signIn()
        #expect(await browser.results() == [404, 400, 400, 200])
        #expect(openAI.tokenFields["code"] == "good")
    }

    @Test func onlyAForgedStateNeverExchangesACode() async throws {
        let openAI = try await FakeOpenAI()
        let browser = FakeBrowser()
        let flow = makeFlow(openAI, timeout: .milliseconds(400)) { url in
            browser.visit(url, steps: [{ _ in "/auth/callback?state=forged&code=evil&client_id=oaiapp_evil" }])
        }
        await #expect(throws: ChatGPTSignInError.timedOut) { try await flow.signIn() }
        #expect(openAI.transport.recordedRequests().isEmpty)
        #expect(!isListening(try #require(browser.redirectURI)))
    }

    @Test func cancellingClosesThePort() async throws {
        let openAI = try await FakeOpenAI()
        let browser = FakeBrowser()
        let flow = makeFlow(openAI) { url in browser.visit(url, steps: []) }
        let attempt = Task { try await flow.signIn() }
        await pollWhile { browser.redirectURI == nil }
        let redirect = try #require(browser.redirectURI)
        #expect(isListening(redirect))
        attempt.cancel()
        await #expect(throws: ChatGPTSignInError.cancelled) { try await attempt.value }
        #expect(!isListening(redirect))
    }

    @Test func closeWaitsForThePortEvenIfStartWasCancelled() async throws {
        for _ in 0..<30 {
            let listener = try LoopbackCallbackListener(path: "/auth/callback")
            let start = Task { try await listener.start() }
            start.cancel()
            let uri = try? await start.value
            await listener.close()
            if let port = listener.port {
                #expect(!isListening(try #require(URL(string: "http://127.0.0.1:\(port)"))))
            }
            #expect(uri == nil)
        }
    }

    @Test func failuresCloseThePortToo() async throws {
        // Browser that does not open.
        let openAI = try await FakeOpenAI()
        let closed = FakeBrowser()
        let noBrowser = makeFlow(openAI) { url in
            _ = closed.visit(url, steps: [])
            return false
        }
        await #expect(throws: ChatGPTSignInError.browserUnavailable) { try await noBrowser.signIn() }
        #expect(!isListening(try #require(closed.redirectURI)))

        // Refusal in the browser.
        let refusing = FakeBrowser()
        let declined = makeFlow(openAI) { url in refusing.visit(url) { $0 + "&error=access_denied" } }
        await #expect(throws: ChatGPTSignInError.declined) { try await declined.signIn() }
        #expect(!isListening(try #require(refusing.redirectURI)))

        // Token endpoint failing after the callback.
        let broken = FakeBrowser()
        let failing = makeFlow(try await FakeOpenAI(tokenStatus: 500)) { url in
            broken.visit(url) { $0 + "&code=c1&client_id=oaiapp_new" }
        }
        await #expect(throws: ChatGPTSignInError.exchangeFailed) { try await failing.signIn() }
        #expect(!isListening(try #require(broken.redirectURI)))
    }

    @Test func anIdleConnectionDoesNotBlockTheCallback() async throws {
        let openAI = try await FakeOpenAI()
        let browser = FakeBrowser()
        var idle = -1
        let flow = makeFlow(openAI) { url in
            openAI.remember(url)
            // Browsers open spare connections that never send a request.
            idle = connectSocket(to: FakeBrowser.redirect(in: url))
            return browser.visit(url) { $0 + "&code=c1&client_id=oaiapp_new" }
        }
        _ = try await flow.signIn()
        try #require(idle >= 0)
        closeSocket(idle)
    }

    @Test func theSecondReturnIsNotTaken() async throws {
        let openAI = try await FakeOpenAI()
        let browser = FakeBrowser()
        let flow = makeFlow(openAI) { url in
            openAI.remember(url)
            return browser.visit(url, steps: [
                { "/auth/callback?" + $0 + "&code=first&client_id=oaiapp_new" },
                { "/auth/callback?" + $0 + "&code=second&client_id=oaiapp_new" },
            ])
        }
        _ = try await flow.signIn()
        let statuses = await browser.results()
        #expect(statuses.first == 200)
        #expect(statuses.count == 2 && statuses.last != 200)
        let exchanges = openAI.transport.recordedRequests().filter { $0.url.path == "/api/accounts/oauth/token" }
        #expect(exchanges.count == 1)
        #expect(openAI.tokenFields["code"] == "first")
    }

    @Test(arguments: FakeOpenAI.Flaw.allCases)
    func anIDTokenThatDoesNotCheckOutSignsNobodyIn(_ flaw: FakeOpenAI.Flaw) async throws {
        let openAI = try await FakeOpenAI(flaw: flaw)
        let browser = FakeBrowser()
        let flow = makeFlow(openAI) { url in
            openAI.remember(url)
            return browser.visit(url) { $0 + "&code=c1&client_id=oaiapp_new" }
        }
        await #expect(throws: ChatGPTSignInError.invalidResponse) { try await flow.signIn() }
        let session = ChatGPTSession(secretStore: secrets, transport: openAI.transport, gate: gate)
        #expect(try await session.tokens() == nil)
        #expect(try await session.account() == .signedOut(lastEmail: nil))
        // The tokens that came are not left alive.
        #expect(openAI.transport.recordedRequests().contains { $0.url.path == "/api/accounts/oauth/revoke" })
    }

    @Test func theReturnIsAGetOfTheCallbackPath() {
        func read(_ line: String) -> CallbackHTTP.Reading {
            CallbackHTTP.read(Data("\(line)\r\nHost: 127.0.0.1\r\n\r\n".utf8), path: "/auth/callback")
        }
        #expect(read("GET /auth/callback?state=a+b&code=c%2Bd HTTP/1.1")
            == .callback([URLQueryItem(name: "state", value: "a b"), URLQueryItem(name: "code", value: "c+d")]))
        for other in ["POST /auth/callback?state=a HTTP/1.1", "GET /auth/callback/x?state=a HTTP/1.1",
                      "GET /other?state=a HTTP/1.1", "GET /auth/callback?state=a", "GET  HTTP/1.1"] {
            #expect(read(other) == .notFound, "\(other)")
        }
        #expect(CallbackHTTP.read(Data("GET /auth/callback HTTP/1.1\r\n".utf8), path: "/auth/callback") == .incomplete)
        // The address carries the one-time code: the answer keeps it out of caches and referrers.
        let answer = String(decoding: CallbackHTTP.response(200, "ok"), as: UTF8.self)
        #expect(answer.contains("\r\nCache-Control: no-store\r\n") && answer.contains("\r\nReferrer-Policy: no-referrer\r\n"))
    }

    @Test func aRequestLargerThanAnyReturnIsDropped() async throws {
        let listener = try LoopbackCallbackListener(path: "/auth/callback")
        let redirect = try #require(URL(string: try await listener.start()))
        let connection = connectSocket(to: redirect)
        try #require(connection >= 0)
        // Headers that never end.
        let endless = Data("GET /auth/callback HTTP/1.1\r\nX: ".utf8) + Data(repeating: 0x61, count: 20_000)
        #expect(serverEnds(connection, after: endless))
        closeSocket(connection)
        await listener.close()
    }

    @Test func theReturnPageUsesTheFontOfTheSystem() {
        #if canImport(Network)
        let font = "-apple-system,sans-serif"
        #else
        let font = "'Segoe UI',sans-serif"
        #endif
        #expect(String(decoding: CallbackHTTP.response(200, ""), as: UTF8.self).contains("font:17px \(font);"))
    }

    @Test func theSignOutMessageNamesTheComputer() {
        #expect(ChatGPTSignInModel.unconfirmedSignOut(on: .mac).contains("Mac"))
        let windows = ChatGPTSignInModel.unconfirmedSignOut(on: .windows)
        #expect(windows.contains("PC") && !windows.contains("Mac"))
    }

    // MARK: - Screen model

    @Test func modelGoesThroughSignInAndSignOut() async throws {
        let openAI = try await FakeOpenAI()
        let browser = FakeBrowser()
        var changes: [ChatGPTAccountState] = []
        let model = ChatGPTSignInModel(
            secretStore: secrets, transport: openAI.transport, gate: gate,
            openBrowser: { url in
                openAI.remember(url)
                return browser.visit(url) { $0 + "&code=c1&client_id=oaiapp_new" }
            },
            onChange: { changes.append($0) }
        )
        await model.load()
        #expect(model.phase == .signedOut(lastEmail: nil))
        model.signIn()
        #expect(model.phase == .waiting)
        await model.settle()
        #expect(model.phase == .connected(email: "ana@example.com"))
        model.signOut()
        await model.settle()
        #expect(model.phase == .signedOut(lastEmail: "ana@example.com"))
        #expect(changes == [.connected(email: "ana@example.com"), .signedOut(lastEmail: "ana@example.com")])
        #expect(await secrets.allRefs().map(\.name) == ["provider.chatgpt.registration"])
        #expect(model.message == nil)
    }

    /// The person shuts the browser: nothing ever comes back, and only the deadline ends the wait.
    @Test func aBrowserThatNeverComesBackEndsInAMessageAndTheButton() async throws {
        let browser = FakeBrowser()
        let clock = ManualClock()
        let model = ChatGPTSignInModel(
            secretStore: secrets, transport: try await FakeOpenAI().transport, gate: gate,
            openBrowser: { url in browser.visit(url, steps: []) }, clock: clock
        )
        await model.load()
        model.signIn()
        await pollWhile { await clock.pendingCount == 0 }
        await clock.advance(by: .seconds(300))
        await model.settle()
        #expect(model.phase == .signedOut(lastEmail: nil))
        #expect(model.message == ChatGPTSignInError.timedOut.messagePtBR)
        #expect(!isListening(try #require(browser.redirectURI)))
    }

    @Test func modelReturnsToTheButtonAfterCancelling() async throws {
        let model = ChatGPTSignInModel(
            secretStore: secrets, transport: try await FakeOpenAI().transport, gate: gate, openBrowser: { _ in true }
        )
        await model.load()
        model.signIn()
        model.cancel()
        await model.settle()
        #expect(model.phase == .signedOut(lastEmail: nil))
        #expect(model.message == appText("Login cancelado.", "Sign-in canceled."))
    }

    @Test func wrongAccountKeepsAnotherAccountOfferedEvenWithoutASavedEmail() async throws {
        let openAI = try await FakeOpenAI()
        let browser = FakeBrowser()
        let session = ChatGPTSession(secretStore: secrets, transport: openAI.transport, gate: gate)
        try await session.save(ChatGPTRegistration(hostID: "urn:uuid:saved", clientID: "oaiapp_new", subject: "someone-else"))
        let model = ChatGPTSignInModel(
            secretStore: secrets, transport: openAI.transport, gate: gate,
            openBrowser: { url in
                openAI.remember(url)
                return browser.visit(url) { $0 + "&code=c1&client_id=oaiapp_new" }
            }
        )
        await model.load()
        #expect(model.phase == .signedOut(lastEmail: nil))
        #expect(!model.showsAnotherAccount)

        model.signIn(newAccount: false)
        await model.settle()
        #expect(model.phase == .signedOut(lastEmail: nil))
        #expect(model.showsAnotherAccount)
        let shown = model.message ?? ""
        #expect(shown.contains("Usar outra conta") || shown.contains("Use Another Account"))
        #expect(!shown.lowercased().contains("saia") && !shown.lowercased().contains("sign out"))

        let clock = ManualClock()
        let cancelling = ChatGPTSignInModel(
            secretStore: InMemorySecretStore(), transport: openAI.transport, gate: ChatGPTSessionGate(),
            openBrowser: { _ in true }, clock: clock
        )
        await cancelling.load()
        cancelling.signIn()
        await pollWhile { await clock.pendingCount == 0 }
        cancelling.cancel()
        await cancelling.settle()
        #expect(!cancelling.showsAnotherAccount)

        model.signIn(newAccount: true)
        await model.settle()
        #expect(model.phase == .connected(email: "ana@example.com"))
        #expect(!model.showsAnotherAccount)
    }

    @Test func wrongAccountWithASavedEmailAlsoNamesTheVisibleButton() async throws {
        let openAI = try await FakeOpenAI()
        let browser = FakeBrowser()
        let session = ChatGPTSession(secretStore: secrets, transport: openAI.transport, gate: gate)
        try await session.save(ChatGPTRegistration(hostID: "urn:uuid:saved", clientID: "oaiapp_new", subject: "someone-else", email: "old@example.com"))
        let model = ChatGPTSignInModel(
            secretStore: secrets, transport: openAI.transport, gate: gate,
            openBrowser: { url in
                openAI.remember(url)
                return browser.visit(url) { $0 + "&code=c1&client_id=oaiapp_new" }
            }
        )
        await model.load()
        #expect(model.showsAnotherAccount)
        model.signIn(newAccount: false)
        await model.settle()
        #expect(model.phase == .signedOut(lastEmail: "old@example.com"))
        #expect(model.showsAnotherAccount)
        let shown = model.message ?? ""
        #expect(shown.contains("Usar outra conta") || shown.contains("Use Another Account"))
        #expect(!shown.lowercased().contains("saia") && !shown.lowercased().contains("sign out"))
    }

    private func makeFlow(
        _ openAI: FakeOpenAI, timeout: Duration = .seconds(20), open: @escaping @MainActor (URL) -> Bool
    ) -> ChatGPTSignInFlow {
        ChatGPTSignInFlow(
            session: ChatGPTSession(secretStore: secrets, transport: openAI.transport, gate: gate),
            transport: openAI.transport, timeout: timeout, openBrowser: open
        )
    }
}

// MARK: - Fakes

/// Follows the redirect like a browser would, over a real loopback socket.
@MainActor
final class FakeBrowser {
    private(set) var query: [String: String] = [:]
    private(set) var redirectURI: URL?
    private var visits: Task<[Int], Never>?

    static func redirect(in url: URL) -> URL {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return URL(string: items.first { $0.name == "redirect_uri" }?.value ?? "") ?? url
    }

    func visit(_ url: URL, answer: @escaping @Sendable (String) -> String) -> Bool {
        visit(url, steps: [{ "/auth/callback?" + answer($0) }])
    }

    /// Each step receives `state=<real state>` and returns the path and query to request.
    @discardableResult
    func visit(_ url: URL, steps: [@Sendable (String) -> String]) -> Bool {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        query = Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
        let redirect = Self.redirect(in: url)
        redirectURI = redirect
        let state = "state=" + (query["state"] ?? "")
        visits = Task.detached {
            var statuses: [Int] = []
            for step in steps {
                guard let target = URL(string: step(state), relativeTo: redirect) else { continue }
                // A closed port is refused at once on the Mac; on Windows the client waits until this runs out.
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = 15
                let response = try? await URLSession(configuration: configuration).data(from: target).1
                statuses.append((response as? HTTPURLResponse)?.statusCode ?? -1)
            }
            return statuses
        }
        return true
    }

    func results() async -> [Int] { await visits?.value ?? [] }
}

/// Plays `auth.openai.com`, signing ID tokens with a real RSA key made for the test.
final class FakeOpenAI: Sendable {
    /// What is wrong with the ID token. Each one alone must be enough to refuse it.
    enum Flaw: CaseIterable, Sendable {
        case alteredSignature, alteredClaims, signedByAnotherKey, otherAlgorithm, expired, otherIssuer, otherAudience, otherNonce
    }

    let transport: ScriptedSSEHTTPTransport
    private let nonce: Box

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var stored = ""
        var value: String {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    /// The test RSA key, made once per process and off the main thread. A 2048-bit generation takes from under
    /// a second to many seconds; made inside `init` on the main actor, it froze every other main-actor test
    /// that was waiting on a real-time deadline.
    private static let generatedKey = Task.detached(priority: .userInitiated) { try TestRSAKey(bits: 2048) }
    private static let strangerKey = Task.detached(priority: .userInitiated) { try TestRSAKey(bits: 2048) }

    init(tokenStatus: Int = 200, flaw: Flaw? = nil, access: String = "access-1", revokeStatus: Int = 200) async throws {
        let published = try await Self.generatedKey.value
        let signer = flaw == .signedByAnotherKey ? try await Self.strangerKey.value : published
        let nonce = Box()
        self.nonce = nonce
        transport = ScriptedSSEHTTPTransport(sendHandler: { request in
            func json(_ object: [String: Any], _ status: Int = 200) throws -> HTTPResponse {
                HTTPResponse(statusCode: status, body: try JSONSerialization.data(withJSONObject: object))
            }
            switch request.url.path {
            case "/.well-known/jwks.json":
                return try json(["keys": [[
                    "kty": "RSA", "use": "sig", "alg": "RS256", "kid": "test",
                    "n": published.modulus.base64URLText, "e": published.exponent.base64URLText,
                ]]])
            case "/api/accounts/oauth/token":
                guard tokenStatus == 200 else { return HTTPResponse(statusCode: tokenStatus) }
                let time = Int(Date().timeIntervalSince1970)
                let header = try JSONSerialization.data(withJSONObject: [
                    "alg": flaw == .otherAlgorithm ? "HS256" : "RS256", "kid": "test",
                ])
                var values: [String: Any] = [
                    "iss": flaw == .otherIssuer ? "https://auth.example.com" : "https://auth.openai.com",
                    "aud": [flaw == .otherAudience ? "oaiapp_other" : "oaiapp_new"],
                    "sub": "user-1", "email": "ana@example.com", "iat": time,
                    "exp": flaw == .expired ? time - 3600 : time + 3600,
                    "nonce": flaw == .otherNonce ? "another" : nonce.value,
                ]
                var claims = try JSONSerialization.data(withJSONObject: values)
                var signature = try signer.sign(Data("\(header.base64URLText).\(claims.base64URLText)".utf8))
                if flaw == .alteredSignature { signature[10] ^= 1 }
                if flaw == .alteredClaims {
                    values["email"] = "eve@example.com"
                    claims = try JSONSerialization.data(withJSONObject: values)
                }
                return try json([
                    "access_token": access, "refresh_token": "refresh-1", "expires_in": 3600,
                    "id_token": "\(header.base64URLText).\(claims.base64URLText).\(signature.base64URLText)",
                    "scope": "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct",
                ])
            case "/api/accounts/oauth/revoke":
                return HTTPResponse(statusCode: revokeStatus)
            default:
                return HTTPResponse(statusCode: 404)
            }
        })
    }

    func remember(_ url: URL) {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        nonce.value = items?.first { $0.name == "nonce" }?.value ?? ""
    }

    var tokenFields: [String: String] {
        let request = transport.recordedRequests().first { $0.url.path == "/api/accounts/oauth/token" }
        var components = URLComponents()
        components.percentEncodedQuery = request?.body.map { String(decoding: $0, as: UTF8.self) }
        return Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { $1 })
    }
}

private func connectSocket(to url: URL) -> Int {
    connectSocket(ipv4: "127.0.0.1", port: UInt16(url.port ?? 0))
}

private func canConnect(ipv4: String, port: UInt16) -> Bool {
    let descriptor = connectSocket(ipv4: ipv4, port: port)
    if descriptor >= 0 { closeSocket(descriptor) }
    return descriptor >= 0
}

/// Deterministic clock for testing `Clock.sleep(for:)` deadlines without real waiting.
private final class ManualClock: Clock, @unchecked Sendable {
    typealias Duration = Swift.Duration
    struct Instant: InstantProtocol, Hashable, Sendable {
        var offset: Duration
        func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        func duration(to other: Instant) -> Duration { other.offset - offset }
        static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
    }

    private struct Waiter {
        var id: UUID
        var deadline: Instant
        var continuation: CheckedContinuation<Void, Error>
    }

    private actor State {
        var current = Instant(offset: .zero)
        var requested: [Duration] = []
        var waiters: [Waiter] = []
        var cancelled: Set<UUID> = []

        func register(duration: Duration, id: UUID, continuation: CheckedContinuation<Void, Error>) {
            requested.append(duration)
            if cancelled.remove(id) != nil {
                continuation.resume(throwing: CancellationError())
                return
            }
            let deadline = current.advanced(by: duration)
            if deadline <= current {
                continuation.resume()
            } else {
                waiters.append(Waiter(id: id, deadline: deadline, continuation: continuation))
            }
        }

        func cancel(id: UUID) {
            if let index = waiters.firstIndex(where: { $0.id == id }) {
                let waiter = waiters.remove(at: index)
                waiter.continuation.resume(throwing: CancellationError())
            } else {
                cancelled.insert(id)
            }
        }

        func advance(by duration: Duration) {
            current = current.advanced(by: duration)
            let due = waiters.filter { $0.deadline <= current }
            waiters.removeAll { $0.deadline <= current }
            for waiter in due { waiter.continuation.resume() }
        }
    }

    private let state = State()
    var now: Instant { Instant(offset: .zero) }
    var minimumResolution: Duration { .zero }

    var pendingCount: Int { get async { await state.waiters.count } }
    var requestedDurations: [Duration] { get async { await state.requested } }

    func advance(by duration: Duration) async { await state.advance(by: duration) }

    func sleep(until deadline: Instant, tolerance: Duration?) async throws {
        try await sleep(for: deadline.offset, tolerance: tolerance)
    }

    func sleep(for duration: Duration, tolerance: Duration? = nil) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Task {
                    await state.register(
                        duration: duration,
                        id: id,
                        continuation: continuation
                    )
                }
            }
        } onCancel: {
            Task { await state.cancel(id: id) }
        }
    }
}

private func isListening(_ url: URL) -> Bool {
    let descriptor = connectSocket(to: url)
    if descriptor >= 0 { closeSocket(descriptor) }
    return descriptor >= 0
}

private extension Data {
    var base64URLText: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    init?(base64URLText text: String) {
        let base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4))
    }
}
