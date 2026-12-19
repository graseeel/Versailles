import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Minimal loopback HTTP server for connection-tester tests. The handler decides
/// status/body/delay per request path; the listener binds 127.0.0.1 on an ephemeral port.
final class LocalHTTPServer: @unchecked Sendable {
    struct StubResponse: Sendable {
        var status: Int
        var body: String
        var delaySeconds: Double

        init(status: Int, body: String, delaySeconds: Double = 0) {
            self.status = status
            self.body = body
            self.delaySeconds = delaySeconds
        }
    }

    private struct SocketError: Error, CustomStringConvertible {
        var description: String
    }

    private static let streamType: Int32 = {
        #if canImport(Darwin)
        return SOCK_STREAM
        #else
        return Int32(SOCK_STREAM.rawValue)
        #endif
    }()

    private let listenSocket: Int32
    private let lock = NSLock()
    private var stopping = false
    private var acceptThread: Thread?
    private let handler: @Sendable (String) -> StubResponse
    let port: UInt16

    init(handler: @escaping @Sendable (String) -> StubResponse) throws {
        self.handler = handler
        let socketFD = socket(AF_INET, Self.streamType, 0)
        guard socketFD >= 0 else { throw SocketError(description: "socket() failed") }
        listenSocket = socketFD

        var yes: Int32 = 1
        _ = setsockopt(socketFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)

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

        let thread = Thread { [self] in self.acceptLoop() }
        acceptThread = thread
        thread.start()
    }

    deinit { stop() }

    func url(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:\(port)\(path)")!
    }

    /// Base URL suitable for an `openAICompatible` entry (loopback HTTP is allowed there).
    var baseURL: URL { url("/v1") }

    func stop() {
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

    private func wakeListener() {
        let wakeSocket = socket(AF_INET, Self.streamType, 0)
        guard wakeSocket >= 0 else { return }
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: UInt32(0x7f00_0001).bigEndian)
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

    private func isStopping() -> Bool { locked { stopping } }

    private func acceptLoop() {
        while !isStopping() {
            var clientAddress = sockaddr()
            var clientLength = socklen_t(MemoryLayout<sockaddr>.size)
            let client = accept(listenSocket, &clientAddress, &clientLength)
            guard client >= 0 else {
                if isStopping() { break }
                continue
            }
            handle(client)
            close(client)
        }
    }

    private func handle(_ client: Int32) {
        #if canImport(Darwin)
        var yes: Int32 = 1
        _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif
        guard let request = receiveRequest(from: client),
              let firstLine = request.components(separatedBy: "\r\n").first else { return }
        let parts = firstLine.split(separator: " ")
        let path = parts.count >= 2 ? String(parts[1]) : "/"
        let stub = handler(path)
        if stub.delaySeconds > 0 {
            Thread.sleep(forTimeInterval: stub.delaySeconds)
        }
        guard !isStopping() else { return }
        let reason = switch stub.status {
        case 200: "OK"
        case 401: "Unauthorized"
        case 402: "Payment Required"
        case 403: "Forbidden"
        case 404: "Not Found"
        default: "Error"
        }
        let response = "HTTP/1.1 \(stub.status) \(reason)\r\nContent-Type: application/json\r\nContent-Length: \(stub.body.utf8.count)\r\nConnection: close\r\n\r\n\(stub.body)"
        _ = sendAll(Data(response.utf8), to: client)
    }

    private func receiveRequest(from client: Int32) -> String? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < 65_536 {
            let received = recv(client, &buffer, buffer.count, 0)
            guard received > 0 else { return nil }
            data.append(contentsOf: buffer[..<received])
            if String(data: data, encoding: .utf8)?.contains("\r\n\r\n") == true {
                break
            }
        }
        return String(data: data, encoding: .utf8)
    }

    private func sendAll(_ data: Data, to client: Int32) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return true }
            var offset = 0
            while offset < data.count {
                #if canImport(Darwin)
                let flags = Int32(0)
                #else
                let flags = Int32(MSG_NOSIGNAL)
                #endif
                let sent = send(client, baseAddress.advanced(by: offset), data.count - offset, flags)
                guard sent > 0 else { return false }
                offset += sent
            }
            return true
        }
    }
}
