import Foundation
import Observation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// What "Sign in with ChatGPT" does on either system: the model behind the screen, the flow of one sign-in and the rules of
/// the browser's return. Each system brings `SignInSystem` (random numbers, digest, RSA check, browser) and
/// `LoopbackCallbackListener`, with the same names.

// MARK: - Screen model

/// State behind the sign-in control. Runs one operation at a time.
@MainActor @Observable
final class ChatGPTSignInModel {
    enum Phase: Equatable {
        case loading
        case signedOut(lastEmail: String?)
        case waiting
        case connected(email: String?)
    }

    private(set) var phase: Phase = .loading
    var isConnected: Bool {
        if case .connected = phase { return true }
        return false
    }

    /// Outcome worth telling the person, in their language. Never contains codes or tokens.
    private(set) var message: String?

    private let defaults: UserDefaults
    private let session: ChatGPTSession
    private let flow: ChatGPTSignInFlow
    private let onChange: @MainActor (ChatGPTAccountState) -> Void
    private var work: Task<Void, Never>?
    private(set) var retryNewAccount = false
    private var wrongAccountShown = false

    var showsAnotherAccount: Bool {
        if case let .signedOut(lastEmail) = phase { return lastEmail != nil || wrongAccountShown }
        return false
    }

    /// `onChange` fires after a sign-in or sign-out, so the settings can refresh the provider.
    init(
        secretStore: any SecretStore,
        transport: any HTTPTransport,
        gate: ChatGPTSessionGate = .shared,
        defaults: UserDefaults = .standard,
        openBrowser: @escaping @MainActor @Sendable (URL) -> Bool = { SignInSystem.openBrowser($0) },
        clock: any Clock<Duration> = ContinuousClock(),
        onChange: @escaping @MainActor (ChatGPTAccountState) -> Void = { _ in }
    ) {
        self.defaults = defaults
        session = ChatGPTSession(secretStore: secretStore, transport: transport, gate: gate)
        flow = ChatGPTSignInFlow(session: session, transport: transport, clock: clock, openBrowser: openBrowser)
        self.onChange = onChange
    }

    /// Reads the saved account. Does nothing during a sign-in or sign-out.
    func load() async {
        guard work == nil else { return }
        do {
            let account = try await session.account()
            guard work == nil else { return }
            if case .connected = account { message = nil }
            wrongAccountShown = false
            show(account)
        } catch {
            guard work == nil else { return }
            wrongAccountShown = false
            phase = .signedOut(lastEmail: nil)
            message = Self.text(for: error)
        }
    }

    // Consume only when a connected control is visible, even if login finished on another tab.
    func takePlanNotice() -> Bool {
        let key = "Versailles.chatGPT.planNoticeShown"
        guard case .connected = phase, !defaults.bool(forKey: key) else { return false }
        defaults.set(true, forKey: key)
        return true
    }

    func signIn(newAccount: Bool = false) {
        guard work == nil else { return }
        retryNewAccount = newAccount
        start(phase: .waiting) { [flow] in try await flow.signIn(newAccount: newAccount) }
    }

    func cancel() { work?.cancel() }

    func signOut() {
        retryNewAccount = false
        start(phase: .loading) { [session, weak self] in
            if try await !session.signOut() { self?.message = Self.unconfirmedSignOut() }
            return try await session.account()
        }
    }

    static func unconfirmedSignOut(on system: HostSystem = .current) -> String {
        let computer = SystemNames.on(system).computer
        return appText("Você saiu neste \(computer), mas o ChatGPT não confirmou o encerramento. Se quiser garantir, desconecte o Versailles nos ajustes do ChatGPT.", "You signed out on this \(computer), but ChatGPT didn't confirm it. To be sure, disconnect Versailles in ChatGPT's settings.")
    }

    /// Waits for the current operation.
    func settle() async { await work?.value }

    private func start(phase: Phase, _ operation: @escaping @MainActor () async throws -> ChatGPTAccountState) {
        guard work == nil else { return }
        self.phase = phase
        message = nil
        wrongAccountShown = false
        work = Task {
            var changed: ChatGPTAccountState?
            do {
                let account = try await operation()
                show(account)
                changed = account
            } catch {
                wrongAccountShown = (error as? ChatGPTSignInError) == .wrongAccount
                message = Self.text(for: error)
                // The attempt failed, but an earlier session may still be there.
                if let account = try? await session.account() { show(account) } else { self.phase = .signedOut(lastEmail: nil) }
            }
            work = nil
            if let changed { onChange(changed) }
        }
    }

    private func show(_ account: ChatGPTAccountState) {
        switch account {
        case let .connected(email): phase = .connected(email: email)
        case let .signedOut(lastEmail): phase = .signedOut(lastEmail: lastEmail)
        }
    }

    private static func text(for error: any Error) -> String {
        (error as? ChatGPTSignInError)?.messagePtBR
            ?? (error as? ChatGPTSubscriptionError)?.messagePtBR
            ?? ChatGPTSignInError.exchangeFailed.messagePtBR
    }
}

// MARK: - Flow

/// Runs one sign-in: opens the loopback callback and the browser, waits, and finishes the exchange.
/// The port is closed before this returns or throws, whatever happened.
struct ChatGPTSignInFlow: Sendable {
    static let defaultTimeout: Duration = .seconds(300)

    private let signIn: ChatGPTSignIn
    private let timeout: Duration
    private let clock: any Clock<Duration>
    private let openBrowser: @MainActor @Sendable (URL) -> Bool

    init(
        session: ChatGPTSession,
        transport: any HTTPTransport,
        timeout: Duration = ChatGPTSignInFlow.defaultTimeout,
        clock: any Clock<Duration> = ContinuousClock(),
        openBrowser: @escaping @MainActor @Sendable (URL) -> Bool
    ) {
        signIn = ChatGPTSignIn(session: session, transport: transport, checkSignature: RS256.isValid)
        self.timeout = timeout
        self.clock = clock
        self.openBrowser = openBrowser
    }

    @discardableResult
    func signIn(newAccount: Bool = false) async throws -> ChatGPTAccountState {
        do {
            let (attempt, callback) = try await authorize(newAccount: newAccount)
            return try await signIn.finish(attempt, callback: callback)
        } catch {
            throw Task.isCancelled || error is CancellationError ? ChatGPTSignInError.cancelled : error
        }
    }

    private func authorize(newAccount: Bool) async throws -> (ChatGPTSignInAttempt, [URLQueryItem]) {
        let listener = try LoopbackCallbackListener(path: ChatGPTSignIn.callbackPath)
        do {
            let redirectURI = try await listener.start()
            let verifier = PKCE.randomToken()
            let attempt = try await signIn.prepare(
                redirectURI: redirectURI,
                secrets: ChatGPTSignInSecrets(
                    state: PKCE.randomToken(), nonce: PKCE.randomToken(),
                    verifier: verifier, challenge: PKCE.challenge(for: verifier)
                ),
                newAccount: newAccount
            )
            guard await openBrowser(attempt.authorizationURL) else { throw ChatGPTSignInError.browserUnavailable }
            let timeout = self.timeout
            let clock = self.clock
            let callback = try await withThrowingTaskGroup(of: [URLQueryItem].self) { group in
                group.addTask { try await listener.callback(where: attempt.accepts) }
                group.addTask {
                    try await clock.sleep(for: timeout)
                    throw ChatGPTSignInError.timedOut
                }
                defer { group.cancelAll() }
                guard let first = try await group.next() else { throw ChatGPTSignInError.cancelled }
                return first
            }
            await listener.close()
            return (attempt, callback)
        } catch {
            await listener.close()
            throw error
        }
    }
}

// MARK: - PKCE and RS256

enum PKCE {
    /// 256 random bits as 43 unreserved characters; serves as verifier, state and nonce.
    static func randomToken() -> Secret { Secret(base64URL(SignInSystem.randomBytes(32))) }

    /// RFC 7636 §4.2, method S256.
    static func challenge(for verifier: Secret) -> String {
        base64URL(SignInSystem.sha256(Data(verifier.reveal().utf8)))
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// RSASSA-PKCS1-v1_5 with SHA-256, by the system's own RSA.
enum RS256 {
    static func isValid(_ message: Data, _ signature: Data, _ key: ChatGPTSigningKey) -> Bool {
        let modulus = key.modulus.drop { $0 == 0 }
        guard modulus.count >= 256 else { return false } // 2048 bits, the RFC 7518 §3.3 minimum.
        return SignInSystem.isRS256Signature(
            signature, of: message, modulus: Data(modulus), exponent: Data(key.exponent.drop { $0 == 0 })
        )
    }
}

// MARK: - Browser return

/// What the loopback listener takes and what it answers, whatever carries the bytes.
enum CallbackHTTP {
    static let maximumRequestBytes = 16_384

    enum Reading: Equatable {
        /// The request has not arrived whole yet.
        case incomplete
        /// Larger than any sign-in return: the connection is dropped.
        case tooLong
        /// Not a `GET` of the callback path.
        case notFound
        /// The query of a callback, still to be matched against the attempt.
        case callback([URLQueryItem])
    }

    static func read(_ head: Data, path: String) -> Reading {
        guard head.range(of: Data("\r\n\r\n".utf8)) != nil else {
            return head.count > maximumRequestBytes ? .tooLong : .incomplete
        }
        let line = String(decoding: head.prefix { $0 != 0x0D }, as: UTF8.self).split(separator: " ")
        guard line.count == 3, line[0] == "GET",
              // In a form-encoded query "+" is a space; an encoded plus arrives as %2B.
              let target = URLComponents(string: line[1].replacingOccurrences(of: "+", with: "%20")),
              target.path == path else { return .notFound }
        return .callback(target.queryItems ?? [])
    }

    static var accepted: String {
        appText("Tudo certo. Pode fechar esta página e voltar ao Versailles.", "All set. You can close this page and return to Versailles.")
    }
    static var refused: String { appText("Este pedido de login não é válido.", "This sign-in request isn't valid.") }
    static var missing: String { appText("Página não encontrada.", "Page not found.") }

    /// The whole response, with the page that says `text`.
    static func response(_ status: Int, _ text: String) -> Data {
        let page = """
        <!doctype html><html lang="\(appText("pt-BR", "en"))"><meta charset="utf-8"><title>Versailles</title>\
        <body style="font:17px \(SignInSystem.pageFont);margin:20vh auto;max-width:28em;text-align:center">\
        <p>\(text)</p></body></html>
        """
        let reason = [200: "OK", 400: "Bad Request"][status] ?? "Not Found"
        let response = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Type: text/html; charset=utf-8",
            "Content-Length: \(page.utf8.count)",
            // The address carries the one-time code: keep it out of caches and referrers.
            "Cache-Control: no-store",
            "Referrer-Policy: no-referrer",
            "Connection: close",
        ].joined(separator: "\r\n") + "\r\n\r\n" + page
        return Data(response.utf8)
    }
}
