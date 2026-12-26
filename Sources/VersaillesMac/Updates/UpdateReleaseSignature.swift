import Foundation
#if canImport(CryptoKit)
import CryptoKit
#elseif canImport(CWinNative)
import CWinNative
#endif

/// Who publishes a Windows version: ECDSA P-256 over the `.sha256` file. The Mac does not use it: there Apple's signature
/// says who published.
enum UpdateReleaseSignature {
    /// Uncompressed X||Y, 64 bytes, on one line: `scripts/update-public-key.sh` reads it from here. Its private pair is only
    /// with who publishes, never here. An app already installed accepts no other, so changing it leaves those without updates.
    static let publicKey: [UInt8] = key(from: "e4f80d515da7b815b610bbd7cbe0b3273b7d41ccd6db0d22a0a06baf323c08e92ce1dd9a5dafb1bdce5cfee1ea0bfeac77f3070c4264b70628a86fd052a810ea") ?? []

    /// A public key as text: the one above, or the one of a test. Never a private key.
    static func key(from text: String) -> [UInt8]? {
        let hex = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard hex.utf8.count == 128, hex.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return stride(from: 0, to: 128, by: 2).map { index in
            UInt8(hex.dropFirst(index).prefix(2), radix: 16)!
        }
    }

    static func verify(message: Data, signature: Data, publicKey: [UInt8] = publicKey) -> Bool {
        guard publicKey.count == 64, let raw = raw(signature) else { return false }
        #if canImport(CryptoKit)
        var x963 = Data([0x04])
        x963.append(contentsOf: publicKey)
        guard let key = try? P256.Signing.PublicKey(x963Representation: x963),
              let parsed = try? P256.Signing.ECDSASignature(rawRepresentation: raw) else { return false }
        return key.isValidSignature(parsed, for: message)
        #elseif canImport(CWinNative)
        return message.withUnsafeBytes { messageBytes in
            raw.withUnsafeBytes { signatureBytes in
                publicKey.withUnsafeBytes { keyBytes in
                    versailles_win_ecdsa_p256_verify(
                        keyBytes.baseAddress?.assumingMemoryBound(to: UInt8.self),
                        messageBytes.baseAddress?.assumingMemoryBound(to: UInt8.self), message.count,
                        signatureBytes.baseAddress?.assumingMemoryBound(to: UInt8.self)) == 1
                }
            }
        }
        #else
        return false
        #endif
    }

    /// OpenSSL writes the signature as DER. Windows wants the 64 raw bytes. Both are accepted.
    static func raw(_ signature: Data) -> Data? {
        if signature.count == 64 { return signature }
        return derToRaw(signature)
    }

    /// SEQUENCE of two INTEGERs, each at most 32 bytes once the leading zeros of DER are gone.
    static func derToRaw(_ der: Data) -> Data? {
        var outside = der[...]
        guard var rest = take(&outside, 0x30), outside.isEmpty, rest.count >= 2 else { return nil }
        guard let r = integer(&rest), let s = integer(&rest), rest.isEmpty else { return nil }
        return r + s
    }

    private static func take(_ rest: inout Data.SubSequence, _ tag: UInt8) -> Data.SubSequence? {
        guard rest.first == tag else { return nil }
        rest = rest.dropFirst()
        guard let length = length(of: &rest), rest.count >= length else { return nil }
        let body = rest.prefix(length)
        rest = rest.dropFirst(length)
        return body
    }

    private static func length(of rest: inout Data.SubSequence) -> Int? {
        guard let first = rest.first else { return nil }
        rest = rest.dropFirst()
        if first < 0x80 { return Int(first) }
        let count = Int(first & 0x7f)
        guard (1...2).contains(count), rest.count >= count else { return nil }
        var value = 0
        for _ in 0..<count {
            value = (value << 8) | Int(rest.first!)
            rest = rest.dropFirst()
        }
        return value
    }

    private static func integer(_ rest: inout Data.SubSequence) -> Data? {
        guard var body = take(&rest, 0x02), !body.isEmpty else { return nil }
        while body.count > 1, body.first == 0 { body = body.dropFirst() }
        guard body.count <= 32 else { return nil }
        return Data(repeating: 0, count: 32 - body.count) + body
    }
}
