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
    private var acceptThread: Thread?
    private let handler: @Sendable (String) -> StubResponse
    let port: UInt16

    init(handler: @escaping @Sendable (String) -> StubResponse) throws {
        self.handler = handler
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

    private func isStopping() -> Bool { locked { stopping } }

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

    private func receiveRequest(from client: SocketFD) -> String? {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < 65_536 {
            #if os(Windows)
            let received = recvBytes(client, &buffer, buffer.count)
            #else
            let received = recv(client, &buffer, buffer.count, 0)
            #endif
            guard received > 0 else { return nil }
            data.append(contentsOf: buffer[..<received])
            if String(data: data, encoding: .utf8)?.contains("\r\n\r\n") == true {
                break
            }
        }
        return String(data: data, encoding: .utf8)
    }

    private func sendAll(_ data: Data, to client: SocketFD) -> Bool {
        data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return true }
            var offset = 0
            while offset < data.count {
                #if os(Windows) || canImport(Darwin)
                let flags = Int32(0)
                #else
                let flags = Int32(MSG_NOSIGNAL)
                #endif
                #if os(Windows)
                let sent = sendBytes(client, baseAddress.advanced(by: offset), data.count - offset, flags)
                #else
                let sent = send(client, baseAddress.advanced(by: offset), data.count - offset, flags)
                #endif
                guard sent > 0 else { return false }
                offset += sent
            }
            return true
        }
    }
}
