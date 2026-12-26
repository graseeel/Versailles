import Foundation
import Testing
import WinSDK
@testable import VersaillesWindows

/// What the sign-in tests ask of the system. The Mac has the same names in `SignInTestSupport.swift`.
struct TestRSAKey: Sendable {
    let modulus: Data
    let exponent: Data
    private let privateKey: [UInt8]

    init(bits: Int) throws {
        let made: (blob: [UInt8], modulus: Data, exponent: Data)? = SignInSystem.withAlgorithm("RSA") { algorithm in
            var key: BCRYPT_KEY_HANDLE?
            guard BCryptGenerateKeyPair(algorithm, &key, ULONG(bits), 0) == 0, let key else { return nil }
            defer { BCryptDestroyKey(key) }
            guard BCryptFinalizeKeyPair(key, 0) == 0 else { return nil }
            var size: ULONG = 0
            var blob = [UInt8](repeating: 0, count: 4096)
            let exported = SignInSystem.wide("RSAPRIVATEBLOB") { BCryptExportKey(key, nil, $0, &blob, ULONG(blob.count), &size, 0) }
            guard exported == 0 else { return nil }
            blob.removeSubrange(Int(size)...)
            let header = blob.withUnsafeBytes { $0.loadUnaligned(as: BCRYPT_RSAKEY_BLOB.self) }
            let start = MemoryLayout<BCRYPT_RSAKEY_BLOB>.size, middle = start + Int(header.cbPublicExp)
            return (blob, Data(blob[middle..<(middle + Int(header.cbModulus))]), Data(blob[start..<middle]))
        }
        let key = try #require(made)
        (privateKey, modulus, exponent) = (key.blob, key.modulus, key.exponent)
    }

    /// RSASSA-PKCS1-v1_5 with SHA-256.
    func sign(_ message: Data) throws -> Data {
        let signed: Data? = SignInSystem.withAlgorithm("RSA") { algorithm in
            var key: BCRYPT_KEY_HANDLE?, blob = privateKey
            let imported = SignInSystem.wide("RSAPRIVATEBLOB") {
                BCryptImportKeyPair(algorithm, nil, $0, &key, &blob, ULONG(blob.count), 0)
            }
            guard imported == 0, let key else { return nil }
            defer { BCryptDestroyKey(key) }
            var digest = [UInt8](SignInSystem.sha256(message))
            var signature = [UInt8](repeating: 0, count: modulus.count), size: ULONG = 0
            let status = SignInSystem.wide("SHA256") { name in
                var padding = BCRYPT_PKCS1_PADDING_INFO(pszAlgId: name)
                return BCryptSignHash(key, &padding, &digest, ULONG(digest.count), &signature, ULONG(signature.count), &size,
                                      ULONG(BCRYPT_PAD_PKCS1))
            }
            return status == 0 ? Data(signature.prefix(Int(size))) : nil
        }
        return try #require(signed)
    }
}

private func startSockets() {
    var data = WSADATA()
    _ = WSAStartup(0x0202, &data)
}

/// A connected socket, or -1 after `patience` milliseconds.
func connectSocket(ipv4: String, port: UInt16, patience: Int32 = 500) -> Int {
    startSockets()
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor != INVALID_SOCKET else { return -1 }
    var address = sockaddr_in()
    address.sin_family = ADDRESS_FAMILY(AF_INET)
    address.sin_port = htons(port)
    guard inet_pton(AF_INET, ipv4, &address.sin_addr) == 1 else {
        closesocket(descriptor)
        return -1
    }
    // Windows tries a refused connection again for two seconds. Something that listens here answers at once, so half
    // a second is enough to say that nothing does. A crowd of connections at once may wait for its turn longer.
    let nonBlocking = Int32(bitPattern: 0x8004_667E) // FIONBIO, a macro that does not reach Swift.
    var on: u_long = 1, off: u_long = 0
    ioctlsocket(descriptor, nonBlocking, &on)
    _ = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(descriptor, $0, Int32(MemoryLayout<sockaddr_in>.size))
        }
    }
    var waited = WSAPOLLFD(fd: descriptor, events: SHORT(POLLWRNORM), revents: 0)
    if WSAPoll(&waited, 1, patience) == 1, Int32(waited.revents) & (POLLERR | POLLHUP) == 0 {
        ioctlsocket(descriptor, nonBlocking, &off)
        return Int(descriptor)
    }
    closesocket(descriptor)
    return -1
}

func closeSocket(_ descriptor: Int) { closesocket(SOCKET(descriptor)) }

/// Sends `data` and says whether the other side ends the connection within three seconds.
func serverEnds(_ descriptor: Int, after data: Data) -> Bool {
    let socket = SOCKET(descriptor)
    _ = data.withUnsafeBytes { send(socket, $0.bindMemory(to: CChar.self).baseAddress, Int32($0.count), 0) }
    var limit: DWORD = 3000
    _ = withUnsafeBytes(of: &limit) { setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, $0.bindMemory(to: CChar.self).baseAddress, 4) }
    var byte: CChar = 0
    let count = recv(socket, &byte, 1, 0)
    return count == 0 || (count < 0 && WSAGetLastError() != WSAETIMEDOUT)
}

/// The addresses of this computer that another one would reach it by.
func nonLoopbackIPv4Addresses() -> [String] {
    startSockets()
    var name = [CChar](repeating: 0, count: 256)
    guard gethostname(&name, Int32(name.count)) == 0 else { return [] }
    var hints = addrinfo(), found: UnsafeMutablePointer<addrinfo>?
    hints.ai_family = AF_INET
    guard getaddrinfo(name, nil, &hints, &found) == 0 else { return [] }
    defer { freeaddrinfo(found) }
    var result: [String] = [], next = found
    while let entry = next {
        defer { next = entry.pointee.ai_next }
        var address = entry.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
        var buffer = [CChar](repeating: 0, count: 46)
        guard inet_ntop(AF_INET, &address, &buffer, buffer.count) != nil else { continue }
        let text = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        if !text.hasPrefix("127."), !result.contains(text) { result.append(text) }
    }
    return result
}
