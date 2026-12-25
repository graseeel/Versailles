import AppKit
import CryptoKit
import Network
import Security
import SwiftUI
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

// MARK: - Button

/// "Sign In with ChatGPT" / "Connected · Sign Out", for the ChatGPT provider in the Text group.
/// Place it where the other providers have the API key field.
struct ChatGPTSignInControl: View {
    let model: ChatGPTSignInModel
    private let planNotice = appText("Você está usando seu plano do ChatGPT", "You're using your ChatGPT plan")
    @State private var showPlanNotice = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            switch model.phase {
            case .loading:
                progress(appText("Verificando conta…", "Checking account…"))
            case .signedOut:
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { signInButtons(hasAccount: model.showsAnotherAccount) }
                    VStack(alignment: .leading, spacing: 6) { signInButtons(hasAccount: model.showsAnotherAccount) }
                }
                Text(appText("O login abre no navegador. Use seu plano para gerar texto sem chave de API.", "Sign-in opens in your browser. Use your plan to generate text without an API key."))
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
            case .waiting:
                HStack {
                    progress(appText("Continue no navegador…", "Continue in your browser…"))
                    Spacer(minLength: 4)
                    Button(appText("Cancelar login", "Cancel Sign-In")) { model.cancel() }
                        .accessibilityLabel(appText("Cancelar login do ChatGPT", "Cancel ChatGPT sign-in"))
                }
            case let .connected(email):
                HStack(spacing: 9) {
                    DobraIcon(systemName: "checkmark.circle.fill").font(.title2)
                        .foregroundStyle(Color(dobra: scheme == .dark ? 0x63e4a4 : 0x087542))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(appText("Conectado", "Connected")).font(.headline)
                        if let email {
                            Text(verbatim: email).lineLimit(1).truncationMode(.middle)
                                .help(email).privacySensitive()
                        }
                    }.accessibilityElement(children: .combine)
                    Spacer(minLength: 4)
                    Button(appText("Sair", "Sign Out")) { model.signOut() }.accessibilityLabel(appText("Sair do ChatGPT", "Sign out of ChatGPT"))
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { usage }
                    VStack(alignment: .leading, spacing: 5) { usage }
                }.font(.callout)
            }
            if let message = model.message {
                SetupWarning(message: message)
            }
            if case .signedOut = model.phase {
                Link(appText("Disponível para planos elegíveis do ChatGPT", "Available for eligible ChatGPT plans"), destination: ChatGPTSubscriptionError.eligibilityURL)
                    .font(.callout).buttonStyle(.link)
            }
        }
        .buttonStyle(SetupButtonStyle())
        .task { await model.load() }
        .onChange(of: announcement, initial: true) { _, text in
            showPlanNotice = model.takePlanNotice()
            let spoken = showPlanNotice ? text + " " + planNotice : text
            AccessibilityNotification.Announcement(spoken).post()
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            MareProgress().accessibilityHidden(true)
            Text(text).font(.callout.weight(.medium))
        }
    }

    @ViewBuilder private func signInButtons(hasAccount: Bool) -> some View {
        Button(model.message == nil ? appText("Entrar com ChatGPT", "Sign In with ChatGPT") : appText("Tente de novo", "Try Again")) {
            model.signIn(newAccount: model.retryNewAccount)
        }.buttonStyle(SetupButtonStyle(prominent: true))
        if hasAccount {
            Button(model.retryNewAccount ? appText("Usar conta anterior", "Use Previous Account") : appText("Usar outra conta", "Use Another Account")) {
                model.signIn(newAccount: !model.retryNewAccount)
            }
        }
    }

    @ViewBuilder private var usage: some View {
        if showPlanNotice {
            Text(planNotice).fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
        }
        Link(appText("Gerenciar uso", "Manage Usage"), destination: ChatGPTSubscriptionError.manageUsageURL).buttonStyle(.link)
    }

    private var announcement: String {
        if let message = model.message { return message }
        switch model.phase {
        case .loading: return appText("Verificando conta do ChatGPT.", "Checking ChatGPT account.")
        case .signedOut: return appText("ChatGPT desconectado. Entrar com ChatGPT.", "ChatGPT disconnected. Sign in with ChatGPT.")
        case .waiting: return appText("Continue o login do ChatGPT no navegador.", "Continue the ChatGPT sign-in in your browser.")
        case let .connected(email):
            return email.map { appText("ChatGPT conectado como \($0).", "ChatGPT connected as \($0).") }
                ?? appText("ChatGPT conectado.", "ChatGPT connected.")
        }
    }
}

// MARK: - System

/// What the sign-in asks of macOS.
enum SignInSystem {
    static func randomBytes(_ count: Int) -> Data {
        SymmetricKey(size: SymmetricKeySize(bitCount: count * 8)).withUnsafeBytes { Data($0) }
    }

    static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    static let pageFont = "-apple-system,sans-serif"

    /// Through Security.framework; CryptoKit has no RSA.
    static func isRS256Signature(_ signature: Data, of message: Data, modulus: Data, exponent: Data) -> Bool {
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
        let der = sequence(integer(modulus) + integer(exponent))
        guard let publicKey = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, nil) else { return false }
        return SecKeyVerifySignature(
            publicKey, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, signature as CFData, nil
        )
    }

    @MainActor static func openBrowser(_ url: URL) -> Bool { NSWorkspace.shared.open(url) }

    // DER for PKCS#1 `RSAPublicKey ::= SEQUENCE { modulus INTEGER, publicExponent INTEGER }`.
    private static func sequence(_ content: Data) -> Data { Data([0x30]) + length(content.count) + content }

    private static func integer(_ bytes: Data) -> Data {
        // A leading zero keeps a value with the high bit set positive.
        let body = (bytes.first ?? 0) >= 0x80 ? Data([0]) + bytes : bytes
        return Data([0x02]) + length(body.count) + body
    }

    private static func length(_ count: Int) -> Data {
        guard count >= 0x80 else { return Data([UInt8(count)]) }
        let bytes = withUnsafeBytes(of: count.bigEndian) { Data($0.drop { $0 == 0 }) }
        return Data([0x80 | UInt8(bytes.count)]) + bytes
    }
}

// MARK: - Loopback callback

/// A one-purpose HTTP listener on a free port of 127.0.0.1. Answers the sign-in callback and
/// refuses everything else. Mutable state is confined to `queue`.
final class LoopbackCallbackListener: @unchecked Sendable {
    private struct Request: Sendable {
        var callback: [URLQueryItem]
        var connection: NWConnection
    }

    private let path: String
    private let listener: NWListener
    private let queue = DispatchQueue(label: "dev.versailles.chatgpt-callback")
    private let states: AsyncStream<NWListener.State>
    private let requests: AsyncStream<Request>
    private let received: AsyncStream<Request>.Continuation
    private var connections: [ObjectIdentifier: NWConnection] = [:]

    init(path: String) throws {
        self.path = path
        let parameters = NWParameters.tcp
        // Binds to loopback only: no other machine can reach the port.
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        do { listener = try NWListener(using: parameters) } catch { throw ChatGPTSignInError.callbackUnavailable }
        let (states, stateChanged) = AsyncStream<NWListener.State>.makeStream()
        self.states = states
        (requests, received) = AsyncStream<Request>.makeStream()
        listener.stateUpdateHandler = { state in
            stateChanged.yield(state)
            if case .cancelled = state { stateChanged.finish() }
        }
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
    }

    /// Starts listening and returns the redirect URI with the chosen port.
    func start() async throws -> String {
        listener.start(queue: queue)
        // Own task: a cancelled consumer ends an `AsyncStream` for good, and `close()` still needs
        // this one to learn that the port was released.
        let isReady = await Task { [states] in
            for await state in states {
                switch state {
                case .ready: return true
                case .failed, .waiting, .cancelled: return false
                default: continue
                }
            }
            return false
        }.value
        try Task.checkCancellation()
        guard isReady, let port else { throw ChatGPTSignInError.callbackUnavailable }
        return "http://127.0.0.1:\(port)\(path)"
    }

    /// The chosen port, once listening.
    var port: UInt16? { listener.port?.rawValue }

    /// The local endpoint constraint enforced on the underlying `NWListener`.
    var requiredLocalEndpoint: NWEndpoint? { listener.parameters.requiredLocalEndpoint }

    /// The first callback that satisfies `isExpected`. Others get a refusal and the wait goes on, so
    /// another local page cannot end the sign-in.
    func callback(where isExpected: @Sendable ([URLQueryItem]) -> Bool) async throws -> [URLQueryItem] {
        for await request in requests {
            if isExpected(request.callback) {
                await respond(200, CallbackHTTP.accepted, on: request.connection)
                return request.callback
            }
            await respond(400, CallbackHTTP.refused, on: request.connection)
        }
        throw ChatGPTSignInError.cancelled
    }

    /// Closes the port and every open connection, and returns once the system released the port.
    func close() async {
        listener.cancel()
        queue.async { [self] in
            connections.values.forEach { $0.cancel() }
            connections = [:]
        }
        // Own task for the same reason as in `start()`: the caller is often already cancelled.
        await Task { [states] in
            for await state in states { if case .cancelled = state { break } }
        }.value
        received.finish()
    }

    private func accept(_ connection: NWConnection) {
        connections[ObjectIdentifier(connection)] = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            switch state {
            case .failed, .cancelled:
                connections[ObjectIdentifier(connection)] = nil
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(on: connection, after: Data())
    }

    private func receive(on connection: NWConnection, after head: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            let head = head + (data ?? Data())
            switch CallbackHTTP.read(head, path: path) {
            case .incomplete:
                if error != nil || isComplete { connection.cancel() } else { receive(on: connection, after: head) }
            case .tooLong:
                connection.cancel()
            case .notFound:
                Task { await self.respond(404, CallbackHTTP.missing, on: connection) }
            case let .callback(items):
                received.yield(Request(callback: items, connection: connection))
            }
        }
    }

    private func respond(_ status: Int, _ text: String, on connection: NWConnection) async {
        let response = CallbackHTTP.response(status, text)
        await withCheckedContinuation { continuation in
            connection.send(
                content: response, contentContext: .finalMessage, isComplete: true,
                completion: .contentProcessed { _ in continuation.resume() }
            )
        }
    }
}
