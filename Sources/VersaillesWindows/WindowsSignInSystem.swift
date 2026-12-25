import Foundation
import VersaillesCore
import VersaillesProviders
import WinSDK

/// The Windows side of "Sign in with ChatGPT": random numbers, SHA-256 and the RSA check by BCrypt, the person's browser, and
/// the listener the browser comes back to. The rules are in `ChatGPTSignInModel.swift`, the same file the Mac uses.
enum SignInSystem {
    static func randomBytes(_ count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = BCryptGenRandom(nil, &bytes, ULONG(count), ULONG(BCRYPT_USE_SYSTEM_PREFERRED_RNG))
        // Never go on with a value that can be guessed: it is what keeps another page from ending the sign-in.
        precondition(status == 0, "Windows gave no random bytes")
        return Data(bytes)
    }

    static let pageFont = "'Segoe UI',sans-serif"

    static func sha256(_ data: Data) -> Data {
        let digest: Data? = withAlgorithm("SHA256") { algorithm in
            var input = [UInt8](data), digest = [UInt8](repeating: 0, count: 32)
            let status = BCryptHash(algorithm, nil, 0, &input, ULONG(input.count), &digest, ULONG(digest.count))
            return status == 0 ? Data(digest) : nil
        }
        precondition(digest != nil, "Windows gave no SHA-256")
        return digest ?? Data()
    }

    static func isRS256Signature(_ signature: Data, of message: Data, modulus: Data, exponent: Data) -> Bool {
        guard let first = modulus.first, first != 0, !exponent.isEmpty, !signature.isEmpty else { return false }
        return withAlgorithm("RSA") { algorithm -> Bool? in
            // BCRYPT_RSAKEY_BLOB, then the exponent and the modulus, both big-endian.
            var header = BCRYPT_RSAKEY_BLOB()
            header.Magic = ULONG(BCRYPT_RSAPUBLIC_MAGIC)
            header.BitLength = ULONG(modulus.count * 8 - first.leadingZeroBitCount)
            header.cbPublicExp = ULONG(exponent.count)
            header.cbModulus = ULONG(modulus.count)
            var blob = withUnsafeBytes(of: &header) { [UInt8]($0) } + [UInt8](exponent) + [UInt8](modulus)
            var key: BCRYPT_KEY_HANDLE?
            let imported = wide("RSAPUBLICBLOB") { BCryptImportKeyPair(algorithm, nil, $0, &key, &blob, ULONG(blob.count), 0) }
            guard imported == 0, let key else { return false }
            defer { BCryptDestroyKey(key) }
            var digest = [UInt8](sha256(message)), signed = [UInt8](signature)
            return wide("SHA256") { name in
                var padding = BCRYPT_PKCS1_PADDING_INFO(pszAlgId: name)
                return BCryptVerifySignature(
                    key, &padding, &digest, ULONG(digest.count), &signed, ULONG(signed.count), ULONG(BCRYPT_PAD_PKCS1)
                ) == 0
            }
        } ?? false
    }

    /// In the person's browser. Only `https`, and the address is never written anywhere: it may carry the ID token hint.
    @MainActor static func openBrowser(_ url: URL, launch: @MainActor (URL) -> Bool = shellExecute) -> Bool {
        url.scheme?.lowercased() == "https" && launch(url)
    }

    @MainActor private static func shellExecute(_ url: URL) -> Bool {
        let opened = wideString(url.absoluteString).withUnsafeBufferPointer {
            ShellExecuteW(nil, nil, $0.baseAddress, nil, nil, Int32(SW_SHOWNORMAL))
        }
        // ShellExecute answers above 32 when it did it.
        return opened.map { Int(bitPattern: $0) > 32 } ?? false
    }

    static func withAlgorithm<Value>(_ name: String, _ body: (BCRYPT_ALG_HANDLE) -> Value?) -> Value? {
        var algorithm: BCRYPT_ALG_HANDLE?
        let status = wide(name) { BCryptOpenAlgorithmProvider(&algorithm, $0, nil, 0) }
        guard status == 0, let algorithm else { return nil }
        defer { BCryptCloseAlgorithmProvider(algorithm, 0) }
        return body(algorithm)
    }

    static func wide<Value>(_ text: String, _ body: (LPCWSTR) -> Value) -> Value {
        text.withCString(encodedAs: UTF16.self) { body($0) }
    }
}

// MARK: - Loopback callback

/// A one-purpose HTTP listener on a free port of 127.0.0.1. Answers the sign-in callback and refuses everything else.
/// One thread of its own holds every socket, from `start()` to `close()`; the others only leave it orders and wake it.
final class LoopbackCallbackListener: @unchecked Sendable {
    private struct Request: Sendable {
        var callback: [URLQueryItem]
        var connection: Int
    }

    private struct Orders {
        var replies: [(connection: Int, response: Data)] = []
        var stop = false
    }

    private struct Client {
        var socket: SOCKET
        var head = Data()
        /// The request is whole and waits for its answer: nothing more is read.
        var asked = false
    }

    /// Spare connections of a browser are a few; past this, the oldest one still silent makes room.
    static let maximumConnections = 32

    private let path: String
    private let wanted: UInt16
    private let requests: AsyncStream<Request>
    private let received: AsyncStream<Request>.Continuation
    private let serving = DispatchGroup()
    /// Guards `orders` and `waker`, which two threads touch.
    private let lock = NSLock()
    private var orders = Orders()
    private var waker = INVALID_SOCKET
    /// The chosen port, once listening.
    private(set) var port: UInt16?
    /// The address Windows bound it to.
    private(set) var boundAddress: String?
    /// Read back from the socket, so a test sees what Windows holds and not what was asked.
    private(set) var holdsThePortAlone = false

    /// `port` 0: any free one, as the app always asks.
    init(path: String, port: UInt16 = 0) throws {
        self.path = path
        wanted = port
        (requests, received) = AsyncStream<Request>.makeStream()
    }

    /// Starts listening and returns the redirect URI with the chosen port.
    func start() async throws -> String {
        var data = WSADATA()
        guard WSAStartup(0x0202, &data) == 0 else { throw ChatGPTSignInError.callbackUnavailable }
        guard let (server, host, port, alone) = Self.listening(on: wanted) else {
            WSACleanup()
            throw ChatGPTSignInError.callbackUnavailable
        }
        guard let wake = Self.wakeSocket() else {
            closesocket(server)
            WSACleanup()
            throw ChatGPTSignInError.callbackUnavailable
        }
        (self.boundAddress, self.port, holdsThePortAlone) = (host, port, alone)
        lock.withLock { waker = wake }
        serving.enter()
        Thread.detachNewThread { [self] in
            serve(server, wake)
            serving.leave()
        }
        try Task.checkCancellation()
        return "http://127.0.0.1:\(port)\(path)"
    }

    /// The first callback that satisfies `isExpected`. Others get a refusal and the wait goes on, so
    /// another local page cannot end the sign-in.
    func callback(where isExpected: @Sendable ([URLQueryItem]) -> Bool) async throws -> [URLQueryItem] {
        for await request in requests {
            if isExpected(request.callback) {
                reply(200, CallbackHTTP.accepted, to: request.connection)
                return request.callback
            }
            reply(400, CallbackHTTP.refused, to: request.connection)
        }
        throw ChatGPTSignInError.cancelled
    }

    /// Closes the port and every open connection, and returns once Windows released the port.
    func close() async {
        order { $0.stop = true }
        // Not cancellable: the caller is often already cancelled, and the port must be free when this returns.
        await withCheckedContinuation { done in
            serving.notify(queue: .global()) { done.resume() }
        }
    }

    private func reply(_ status: Int, _ text: String, to connection: Int) {
        order { $0.replies.append((connection, CallbackHTTP.response(status, text))) }
    }

    private func order(_ change: (inout Orders) -> Void) {
        lock.withLock {
            change(&orders)
            var byte: CChar = 0
            if waker != INVALID_SOCKET { _ = send(waker, &byte, 1, 0) }
        }
    }

    // MARK: The thread

    private func serve(_ server: SOCKET, _ wake: SOCKET) {
        var clients: [Int: Client] = [:], next = 0
        defer {
            clients.values.forEach { closesocket($0.socket) }
            closesocket(server)
            lock.withLock { waker = INVALID_SOCKET }
            closesocket(wake)
            received.finish()
            WSACleanup()
        }
        while true {
            let reading = clients.filter { !$0.value.asked }.map(\.key)
            var polled = ([wake, server] + reading.compactMap { clients[$0]?.socket })
                .map { WSAPOLLFD(fd: $0, events: SHORT(POLLRDNORM), revents: 0) }
            guard WSAPoll(&polled, ULONG(polled.count), -1) > 0 else { return }

            for (index, id) in reading.enumerated() where polled[index + 2].revents != 0 {
                read(id, &clients)
            }
            if polled[1].revents != 0 {
                let socket = accept(server, nil, nil)
                if socket != INVALID_SOCKET {
                    if clients.count >= Self.maximumConnections,
                       let oldest = clients.filter({ !$0.value.asked }).keys.min() {
                        clients.removeValue(forKey: oldest).map { _ = closesocket($0.socket) }
                    }
                    next += 1
                    clients[next] = Client(socket: socket)
                }
            }
            if polled[0].revents != 0 {
                var byte: CChar = 0
                _ = recv(wake, &byte, 1, 0)
                let taken = lock.withLock {
                    defer { orders.replies = [] }
                    return orders
                }
                for reply in taken.replies {
                    guard let client = clients.removeValue(forKey: reply.connection) else { continue }
                    Self.write(reply.response, to: client.socket)
                }
                if taken.stop { return }
            }
        }
    }

    private func read(_ id: Int, _ clients: inout [Int: Client]) {
        guard var client = clients[id] else { return }
        var buffer = [CChar](repeating: 0, count: 4096)
        let count = recv(client.socket, &buffer, Int32(buffer.count), 0)
        if count > 0 {
            client.head.append(contentsOf: buffer.prefix(Int(count)).map { UInt8(bitPattern: $0) })
            switch CallbackHTTP.read(client.head, path: path) {
            case .incomplete:
                clients[id] = client
                return
            case .tooLong:
                break
            case .notFound:
                Self.write(CallbackHTTP.response(404, CallbackHTTP.missing), to: client.socket)
                clients[id] = nil
                return
            case let .callback(items):
                client.head = Data()
                client.asked = true
                clients[id] = client
                received.yield(Request(callback: items, connection: id))
                return
            }
        }
        closesocket(client.socket)
        clients[id] = nil
    }

    /// Sends the whole answer and closes the connection.
    private static func write(_ response: Data, to socket: SOCKET) {
        response.withUnsafeBytes { bytes in
            guard let start = bytes.bindMemory(to: CChar.self).baseAddress else { return }
            var sent = 0
            while sent < bytes.count {
                let count = send(socket, start + sent, Int32(bytes.count - sent), 0)
                guard count > 0 else { return }
                sent += Int(count)
            }
        }
        shutdown(socket, SD_SEND)
        closesocket(socket)
    }

    // MARK: Sockets

    /// Overlapped, as `socket()` makes them: without it Windows queues the byte that wakes the thread behind the very
    /// wait it is meant to end. Not inherited: a program started during the sign-in must not keep the port open after it.
    private static var socketFlags: DWORD { DWORD(WSA_FLAG_OVERLAPPED | WSA_FLAG_NO_HANDLE_INHERIT) }

    /// Bound to 127.0.0.1 alone, so no other machine reaches it, and for this program alone.
    private static func listening(on wanted: UInt16) -> (SOCKET, String, UInt16, Bool)? {
        let server = WSASocketW(AF_INET, SOCK_STREAM, Int32(IPPROTO_TCP.rawValue), nil, 0, socketFlags)
        guard server != INVALID_SOCKET else { return nil }
        var taken = false
        defer { if !taken { closesocket(server) } }
        // SO_EXCLUSIVEADDRUSE: no other socket may be forced onto this address and port and take the one-time code.
        // The macro that defines it, ~SO_REUSEADDR, does not reach Swift.
        var alone: Int32 = 1
        let exclusive = withUnsafeBytes(of: &alone) {
            setsockopt(server, SOL_SOCKET, ~SO_REUSEADDR, $0.bindMemory(to: CChar.self).baseAddress, 4)
        }
        guard exclusive == 0, bind(server, to: wanted), listen(server, 16) == 0, let bound = address(of: server) else { return nil }
        var held: Int32 = 0, size = Int32(MemoryLayout<Int32>.size)
        _ = withUnsafeMutableBytes(of: &held) {
            getsockopt(server, SOL_SOCKET, ~SO_REUSEADDR, $0.bindMemory(to: CChar.self).baseAddress, &size)
        }
        taken = true
        return (server, bound.host, bound.port, held != 0)
    }

    /// A datagram socket connected to itself: a byte sent to it ends the thread's wait.
    private static func wakeSocket() -> SOCKET? {
        let wake = WSASocketW(AF_INET, SOCK_DGRAM, Int32(IPPROTO_UDP.rawValue), nil, 0, socketFlags)
        guard wake != INVALID_SOCKET else { return nil }
        guard bind(wake, to: 0), let port = address(of: wake)?.port, withLoopback(port, { connect(wake, $0, $1) }) == 0 else {
            closesocket(wake)
            return nil
        }
        return wake
    }

    private static func bind(_ socket: SOCKET, to port: UInt16) -> Bool {
        withLoopback(port) { WinSDK.bind(socket, $0, $1) } == 0
    }

    private static func withLoopback(_ port: UInt16, _ body: (UnsafePointer<sockaddr>, Int32) -> Int32) -> Int32 {
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_port = htons(port)
        guard inet_pton(AF_INET, "127.0.0.1", &address.sin_addr) == 1 else { return -1 }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, Int32(MemoryLayout<sockaddr_in>.size)) }
        }
    }

    private static func address(of socket: SOCKET) -> (host: String, port: UInt16)? {
        var address = sockaddr_in()
        var size = Int32(MemoryLayout<sockaddr_in>.size)
        let status = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket, $0, &size) }
        }
        var text = [CChar](repeating: 0, count: 46)
        guard status == 0, inet_ntop(AF_INET, &address.sin_addr, &text, text.count) != nil else { return nil }
        return (String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self), ntohs(address.sin_port))
    }
}
