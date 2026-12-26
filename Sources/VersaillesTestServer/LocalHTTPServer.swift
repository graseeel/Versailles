import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
#endif

#if os(Windows)
private typealias SocketFD = SOCKET
private typealias socklen_t = Int32
private typealias sa_family_t = UInt16

private func close(_ fd: SocketFD) {
    _ = closesocket(fd)
}

private func recvBytes(_ fd: SocketFD, _ buffer: UnsafeMutablePointer<UInt8>, _ length: Int) -> Int {
    buffer.withMemoryRebound(to: CChar.self, capacity: length) { pointer in
        Int(recv(fd, pointer, Int32(length), 0))
    }
}

private func sendBytes(_ fd: SocketFD, _ pointer: UnsafeRawPointer, _ length: Int, _ flags: Int32) -> Int {
    pointer.withMemoryRebound(to: CChar.self, capacity: length) { rebound in
        Int(send(fd, rebound, Int32(length), flags))
    }
}
#else
private typealias SocketFD = Int32
#endif

/// A tiny loopback HTTP server for the tests of the transport and of the updates. It has no TLS, virtual hosts,
/// or external network exposure; every listener is bound to 127.0.0.1 on an ephemeral port.
public final class LocalHTTPServer: @unchecked Sendable {
    /// One received request: the path from the request line and its headers
    /// keyed by lowercased name, so tests can prove what a redirect carried.
    public struct RecordedRequest: Sendable {
        public var path: String
        public var headers: [String: String]
    }

    /// A scripted response for one exact path (query excluded).
    public struct CannedResponse: Sendable {
        var status: Int
        var contentType: String
        var body: Data

        public init(status: Int, contentType: String, body: String) {
            self.init(status: status, contentType: contentType, body: Data(body.utf8))
        }

        public init(status: Int, contentType: String, body: Data) {
            self.status = status
            self.contentType = contentType
            self.body = body
        }
    }

    private struct SocketError: Error, CustomStringConvertible {
        var description: String
    }

    private static let streamType: Int32 = {
        #if os(Windows)
        return SOCK_STREAM
        #elseif canImport(Darwin)
        return SOCK_STREAM
        #else
        return Int32(SOCK_STREAM.rawValue)
        #endif
    }()

    private static let invalidFD: SocketFD = {
        #if os(Windows)
        return SocketFD.max
        #else
        return -1
        #endif
    }()

    /// Loopback address in network byte order; the IN_ADDR layout differs on Windows.
    private static func loopbackAddress(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port
        #if os(Windows)
        withUnsafeMutablePointer(to: &address.sin_addr) { pointer in
            pointer.withMemoryRebound(to: UInt32.self, capacity: 1) { $0.pointee = UInt32(0x7f00_0001).bigEndian }
        }
        #else
        address.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)
        #endif
        return address
    }

    private let listenSocket: SocketFD
    private let lock = NSLock()
    private var stopping = false
    private var requestLog: [RecordedRequest] = []
    private var redirectLocationValue: String?
    private var cannedResponses: [String: CannedResponse] = [:]
    private var writeFailureCount = 0
    private var acceptThread: Thread?
    public let port: UInt16

    private let signal: @Sendable () -> Void

    public init(signal: @escaping @Sendable () -> Void = {}) throws {
        self.signal = signal
        #if os(Windows)
        var wsaData = WSADATA()
        guard WSAStartup(0x0202, &wsaData) == 0 else { throw SocketError(description: "WSAStartup() failed") }
        #endif
        let socketFD = socket(AF_INET, Self.streamType, 0)
        guard socketFD != Self.invalidFD else { throw SocketError(description: "socket() failed") }
        listenSocket = socketFD

        var yes: Int32 = 1
        #if os(Windows)
        _ = withUnsafePointer(to: &yes) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: MemoryLayout<Int32>.size) { rebound in
                setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, rebound, socklen_t(MemoryLayout<Int32>.size))
            }
        }
        #else
        _ = setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif

        var address = Self.loopbackAddress(port: 0)

        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                bind(socketFD, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            close(socketFD)
            throw SocketError(description: "bind() failed")
        }
        guard listen(socketFD, 16) == 0 else {
            close(socketFD)
            throw SocketError(description: "listen() failed")
        }

        var boundAddress = sockaddr_in()
        var boundLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                getsockname(socketFD, socketAddress, &boundLength)
            }
        }
        guard nameResult == 0 else {
            close(socketFD)
            throw SocketError(description: "getsockname() failed")
        }
        port = UInt16(bigEndian: boundAddress.sin_port)

        let thread = Thread { [self] in
            self.acceptLoop()
        }
        acceptThread = thread
        thread.start()
    }

    deinit {
        stop()
    }

    public func url(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    public var observedWriteFailures: Int {
        locked { writeFailureCount }
    }

    public var recordedRequests: [RecordedRequest] {
        locked { requestLog }
    }

    /// Absolute Location used by the `/redirect-elsewhere` endpoint, so a test
    /// can point one loopback server at another (a different origin).
    public var redirectLocation: String? {
        get { locked { redirectLocationValue } }
        set { locked { redirectLocationValue = newValue } }
    }

    /// Scripts the response for `path`; it wins over the built-in endpoints.
    public func setResponse(_ response: CannedResponse, for path: String) {
        locked { cannedResponses[path] = response }
    }

    private func record(path: String, headers: [String: String]) {
        locked { requestLog.append(RecordedRequest(path: path, headers: headers)) }
    }

    public func stop() {
        let alreadyStopping = locked { () -> Bool in
            let current = stopping
            stopping = true
            return current
        }
        guard !alreadyStopping else { return }

        wakeListener()
        acceptThread?.cancel()
        if let thread = acceptThread {
            for _ in 0..<100 where thread.isExecuting {
                Thread.sleep(forTimeInterval: 0.001)
            }
        }
        close(listenSocket)
    }


    /// Connects once to the listener so a portable blocking `accept` can observe `stopping` and exit.
    private func wakeListener() {
        let wakeSocket = socket(AF_INET, Self.streamType, 0)
        guard wakeSocket != Self.invalidFD else { return }
        var address = Self.loopbackAddress(port: port.bigEndian)
        _ = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketAddress in
                connect(wakeSocket, socketAddress, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        close(wakeSocket)
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    private func isStopping() -> Bool {
        locked { stopping }
    }

    private func recordWriteFailure() {
        locked { writeFailureCount += 1 }
    }

    private func acceptLoop() {
        while !isStopping() {
            var clientAddress = sockaddr()
            var clientLength = socklen_t(MemoryLayout<sockaddr>.size)
            let client = accept(listenSocket, &clientAddress, &clientLength)
            guard client != Self.invalidFD else {
                if isStopping() { break }
#if os(Windows)
                // A persistent accept failure must not spin this loop at
                // 100% CPU; only EINTR/EWOULDBLOCK are transient retries.
                let wsaError = WSAGetLastError()
                if wsaError != 10004 && wsaError != 10035 { break }
#endif
                continue
            }
            handle(client)
            close(client)
        }
    }

    private func handle(_ client: SocketFD) {
        #if canImport(Darwin)
        var yes: Int32 = 1
        _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif
        guard let request = receiveRequest(from: client),
              let firstLine = request.components(separatedBy: "\r\n").first else { return }
        let parts = firstLine.split(separator: " ")
        let path = parts.count >= 2 ? String(parts[1]) : "/"
        record(path: path, headers: Self.parseHeaders(request))

        let plainPath = path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? path
        #if os(Windows)
        if path == "/again" || path == "/pause" || path == "/leaves" {
            // Bound a regression where the client waits for another chunk or opens a second connection.
            var timeout: UInt32 = 3000
            _ = withUnsafeBytes(of: &timeout) { bytes in
                setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, bytes.baseAddress?.assumingMemoryBound(to: CChar.self),
                           Int32(bytes.count))
            }
            if path == "/pause" {
                guard sendHeaders(to: client), sendChunk("first", to: client) else { return }
                var byte: UInt8 = 0
                let received = recvBytes(client, &byte, 1)
                if received == 0 || (received < 0 && WSAGetLastError() == 10054) { signal() }
                return
            }
            if path == "/leaves" {
                // Lets the client keep the connection, then leaves. The client closes its side once it has noticed.
                guard sendAll(Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok".utf8), to: client) else { return }
                _ = shutdown(client, SD_SEND)
                var byte: UInt8 = 0
                if recvBytes(client, &byte, 1) == 0 { signal() }
                return
            }
            let headers = "HTTP/1.1 200 OK\r\nContent-Length: 3\r\nCache-Control: max-age=60\r\nSet-Cookie: test=one\r\n\r\n"
            guard sendAll(Data((headers + "one").utf8), to: client),
                  let next = receiveRequest(from: client), next.hasPrefix("GET /again ") else { return }
            record(path: path, headers: Self.parseHeaders(next))
            sendFixedResponse(status: 200, reason: "OK", body: "two", to: client)
            return
        }
        #endif
        if let canned = locked({ cannedResponses[plainPath] }) {
            sendFixedResponse(
                status: canned.status, reason: "Scripted", body: canned.body,
                contentType: canned.contentType, to: client
            )
        } else if path.hasPrefix("/redirect-same") || path.hasPrefix("/redirect-file") {
            sendRedirect(location: "/ok", to: client)
        } else if path.hasPrefix("/redirect-elsewhere") {
            sendRedirect(location: redirectLocation ?? "/ok", to: client)
        } else if path.hasPrefix("/redirect-https") {
            sendRedirect(location: "https://127.0.0.1:\(port)/ok", to: client)
        } else if path == "/slow" {
            // Six pieces over three seconds, never quiet for more than half a second.
            guard sendHeaders(to: client) else { return }
            for piece in 1...6 {
                Thread.sleep(forTimeInterval: 0.5)
                guard sendChunk(String(piece), to: client) else { return }
            }
            _ = sendAll(Data("0\r\n\r\n".utf8), to: client)
        } else if path == "/size" {
            let count = request.components(separatedBy: "\r\n\r\n").last?.utf8.count ?? 0
            sendFixedResponse(status: 200, reason: "OK", body: String(count), to: client)
        } else if path == "/challenge" {
            sendFixedResponse(status: 401, reason: "Unauthorized", body: "no",
                              headers: ["WWW-Authenticate": "Basic realm=\"test\""], to: client)
            signal()
        } else if path.hasPrefix("/race/") {
            if path == "/race/start" { signal() }
            _ = sendHeaders(to: client)
            _ = sendChunk("a", to: client)
            if path == "/race/middle" { signal() }
            _ = sendChunk("b", to: client)
            _ = sendAll(Data("0\r\n\r\n".utf8), to: client)
            if path == "/race/end" { signal() }
        } else if path.hasPrefix("/stream-endless") {
            sendEndlessStream(to: client)
        } else if path.hasPrefix("/stream") {
            sendFiniteStream(to: client)
        } else if path.hasPrefix("/teapot") {
            sendFixedResponse(status: 418, reason: "I'm a Teapot", body: "failure api_key=urlsessionsecretvalue123", to: client)
        } else {
            sendFixedResponse(status: 200, reason: "OK", body: "ok", to: client)
        }
    }

    private func receiveRequest(from client: SocketFD) -> String? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < 256_000 {
            #if os(Windows)
            let received = recvBytes(client, &buffer, buffer.count)
            #else
            let received = recv(client, &buffer, buffer.count, 0)
            #endif
            guard received > 0 else { return nil }
            data.append(contentsOf: buffer[..<received])
            // Drain the body too: closing with unread bytes resets the connection.
            if let end = data.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(data: data[..<end.lowerBound], encoding: .utf8) ?? ""
                let length = Int(Self.parseHeaders(head)["content-length"] ?? "") ?? 0
                if data.count - end.upperBound >= length { break }
            }
        }
        return String(data: data, encoding: .utf8)
    }

    private static func parseHeaders(_ request: String) -> [String: String] {
        var headers: [String: String] = [:]
        for line in request.components(separatedBy: "\r\n").dropFirst() {
            guard !line.isEmpty, let separator = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<separator]).trimmingCharacters(in: .whitespaces).lowercased()
            let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }
        return headers
    }

    private func sendRedirect(location: String, to client: SocketFD) {
        sendFixedResponse(
            status: 302,
            reason: "Found",
            body: "redirecting",
            headers: ["Location": location],
            to: client
        )
    }

    private func sendFixedResponse(status: Int, reason: String, body: String, contentType: String = "text/plain", headers: [String: String] = [:], to client: SocketFD) {
        sendFixedResponse(status: status, reason: reason, body: Data(body.utf8), contentType: contentType, headers: headers, to: client)
    }

    private func sendFixedResponse(status: Int, reason: String, body: Data, contentType: String = "text/plain", headers: [String: String] = [:], to client: SocketFD) {
        let extraHeaders = headers.map { "\($0.key): \($0.value)\r\n" }.joined()
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(contentType)\r\n\(extraHeaders)Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        _ = sendAll(Data(head.utf8) + body, to: client)
    }

    private func sendFiniteStream(to client: SocketFD) {
        guard sendHeaders(to: client) else { return }
        for text in ["data: one\n\n", "data: two\n\n"] {
            guard sendChunk(text, to: client) else {
                recordWriteFailure()
                return
            }
        }
        _ = sendAll(Data("0\r\n\r\n".utf8), to: client)
    }

    private func sendEndlessStream(to client: SocketFD) {
        guard sendHeaders(to: client) else { return }
        while !isStopping() {
            guard sendChunk("data: tick\n\n", to: client) else {
                recordWriteFailure()
                return
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    private func sendHeaders(to client: SocketFD) -> Bool {
        let headers = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
        return sendAll(Data(headers.utf8), to: client)
    }

    private func sendChunk(_ text: String, to client: SocketFD) -> Bool {
        let chunk = String(text.utf8.count, radix: 16) + "\r\n" + text + "\r\n"
        return sendAll(Data(chunk.utf8), to: client)
    }

    private func sendAll(_ data: Data, to client: SocketFD) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return true }
            var offset = 0
            while offset < rawBuffer.count {
                #if os(Windows) || canImport(Darwin)
                let flags: Int32 = 0
                #else
                let flags = Int32(MSG_NOSIGNAL)
                #endif
                #if os(Windows)
                let sent = sendBytes(client, baseAddress.advanced(by: offset), rawBuffer.count - offset, flags)
                #else
                let sent = send(client, baseAddress.advanced(by: offset), rawBuffer.count - offset, flags)
                #endif
                guard sent > 0 else { return false }
                offset += sent
            }
            return true
        }
    }
}
