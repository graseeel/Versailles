import Darwin
import Foundation
import Security
import Testing
import VersaillesProviders

/// What the sign-in tests ask of the system. Windows has the same names in `WindowsSignInTestSupport.swift`.
struct TestRSAKey: Sendable {
    let modulus: Data
    let exponent: Data
    private let privateKey: Data

    init(bits: Int) throws {
        var failure: Unmanaged<CFError>?
        let attributes = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: bits] as CFDictionary
        let key = try #require(SecKeyCreateRandomKey(attributes, &failure))
        let publicKey = try #require(SecKeyCopyPublicKey(key))
        let der = try #require(SecKeyCopyExternalRepresentation(publicKey, &failure)) as Data
        (modulus, exponent) = try parsePKCS1PublicKey(der)
        privateKey = try #require(SecKeyCopyExternalRepresentation(key, &failure)) as Data
    }

    /// RSASSA-PKCS1-v1_5 with SHA-256.
    func sign(_ message: Data) throws -> Data {
        let options = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate] as CFDictionary
        let signer = try #require(SecKeyCreateWithData(privateKey as CFData, options, nil))
        return try #require(SecKeyCreateSignature(signer, .rsaSignatureMessagePKCS1v15SHA256, message as CFData, nil)) as Data
    }
}

private func parsePKCS1PublicKey(_ der: Data) throws -> (modulus: Data, exponent: Data) {
    var index = der.startIndex
    func readLength() throws -> Int {
        guard index < der.endIndex else { throw ChatGPTSignInError.invalidResponse }
        let first = der[index]
        index = der.index(after: index)
        if first & 0x80 == 0 { return Int(first) }
        let count = Int(first & 0x7f)
        var length = 0
        for _ in 0..<count {
            length = (length << 8) | Int(der[index])
            index = der.index(after: index)
        }
        return length
    }
    func readInteger() throws -> Data {
        guard index < der.endIndex, der[index] == 0x02 else { throw ChatGPTSignInError.invalidResponse }
        index = der.index(after: index)
        let length = try readLength()
        let slice = Data(der[index..<(index + length)])
        index += length
        return slice
    }
    guard der[index] == 0x30 else { throw ChatGPTSignInError.invalidResponse }
    index = der.index(after: index)
    _ = try readLength()
    return (try readInteger(), try readInteger())
}

/// A connected socket, or -1.
func connectSocket(ipv4: String, port: UInt16) -> Int {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor >= 0 else { return -1 }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    guard ipv4.withCString({ inet_pton(AF_INET, $0, &address.sin_addr) }) == 1 else {
        close(descriptor)
        return -1
    }
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    if result == 0 { return Int(descriptor) }
    close(descriptor)
    return -1
}

func closeSocket(_ descriptor: Int) { close(Int32(descriptor)) }

/// Sends `data` and says whether the other side ends the connection within three seconds.
func serverEnds(_ descriptor: Int, after data: Data) -> Bool {
    let socket = Int32(descriptor)
    var on: Int32 = 1
    setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    _ = data.withUnsafeBytes { send(socket, $0.baseAddress, $0.count, 0) }
    var limit = timeval(tv_sec: 3, tv_usec: 0)
    setsockopt(socket, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    var byte: UInt8 = 0
    let count = recv(socket, &byte, 1, 0)
    return count == 0 || (count < 0 && errno != EAGAIN && errno != EWOULDBLOCK)
}

func nonLoopbackIPv4Addresses() -> [String] {
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return [] }
    defer { freeifaddrs(head) }
    var result: [String] = []
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let entry = cursor {
        defer { cursor = entry.pointee.ifa_next }
        guard let addr = entry.pointee.ifa_addr, addr.pointee.sa_family == sa_family_t(AF_INET) else { continue }
        let flags = Int32(entry.pointee.ifa_flags)
        guard (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
        var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        let sin = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
        var sinCopy = sin
        if inet_ntop(AF_INET, &sinCopy, &buffer, socklen_t(buffer.count)) != nil {
            let text = String(decoding: buffer.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self)
            if text != "127.0.0.1" && !result.contains(text) { result.append(text) }
        }
    }
    return result
}
