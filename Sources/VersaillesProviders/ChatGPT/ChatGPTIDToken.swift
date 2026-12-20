import Foundation
import VersaillesCore

/// An RSA public key published by OpenAI, as big-endian integers.
public struct ChatGPTSigningKey: Hashable, Sendable {
    /// Checks an RS256 (RSASSA-PKCS1-v1_5 with SHA-256) signature over `message`.
    public typealias Check = @Sendable (_ message: Data, _ signature: Data, _ key: ChatGPTSigningKey) -> Bool

    public var modulus: Data
    public var exponent: Data

    public init(modulus: Data, exponent: Data) {
        self.modulus = modulus
        self.exponent = exponent
    }
}

/// Verifies an OpenAI ID token: signature against the published keys, issuer, audience, dates, nonce.
/// Every failure is `ChatGPTSignInError.invalidResponse`, except keys that could not be downloaded.
struct ChatGPTIDTokenVerifier: Sendable {
    struct Identity: Hashable, Sendable {
        var subject: String
        var email: String?
    }

    /// Tolerated clock difference, in seconds.
    private static let leeway: TimeInterval = 60

    var keysURL: URL
    var transport: any HTTPTransport
    var checkSignature: ChatGPTSigningKey.Check
    var now: @Sendable () -> Date

    func verify(_ token: Secret, clientID: String, nonce: Secret) async throws -> Identity {
        let parts = token.reveal().split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3,
              let header = Self.object(parts[0]), header["alg"] as? String == "RS256",
              let keyID = header["kid"] as? String, !keyID.isEmpty,
              let claims = Self.object(parts[1]),
              let signature = Data(base64URL: parts[2]) else { throw ChatGPTSignInError.invalidResponse }

        let key = try await signingKey(keyID)
        guard checkSignature(Data("\(parts[0]).\(parts[1])".utf8), signature, key) else {
            throw ChatGPTSignInError.invalidResponse
        }

        let time = now().timeIntervalSince1970
        // Exactly one audience: an ID token shared with another client is not for this app.
        let audience = claims["aud"] as? [String] ?? (claims["aud"] as? String).map { [$0] }
        guard claims["iss"] as? String == ChatGPTEndpoints.issuer,
              audience == [clientID],
              let expiry = (claims["exp"] as? NSNumber)?.doubleValue, expiry > time - Self.leeway,
              let issued = (claims["iat"] as? NSNumber)?.doubleValue, issued < time + Self.leeway,
              let returnedNonce = claims["nonce"] as? String, constantTimeEqual(returnedNonce, nonce.reveal()),
              let subject = claims["sub"] as? String, !subject.isEmpty else {
            throw ChatGPTSignInError.invalidResponse
        }
        return Identity(subject: subject, email: (claims["email"] as? String).flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Keys come only from the fixed address, never from a URL inside the token.
    private func signingKey(_ keyID: String) async throws -> ChatGPTSigningKey {
        let response: HTTPResponse
        do {
            response = try await transport.send(HTTPRequest(url: keysURL, timeout: ChatGPTTokenClient.timeout))
        } catch { throw ChatGPTSignInError.exchangeFailed }
        guard response.statusCode == 200 else { throw ChatGPTSignInError.exchangeFailed }
        let object = (try? JSONSerialization.jsonObject(with: response.body)) as? [String: Any]
        let matches = (object?["keys"] as? [[String: Any]] ?? []).filter { $0["kid"] as? String == keyID }
        guard matches.count == 1, let key = matches.first,
              key["kty"] as? String == "RSA",
              ["sig", nil].contains(key["use"] as? String),
              ["RS256", nil].contains(key["alg"] as? String),
              let modulus = (key["n"] as? String).flatMap({ Data(base64URL: $0) }),
              let exponent = (key["e"] as? String).flatMap({ Data(base64URL: $0) }) else {
            throw ChatGPTSignInError.invalidResponse
        }
        return ChatGPTSigningKey(modulus: modulus, exponent: exponent)
    }

    private static func object(_ part: String) -> [String: Any]? {
        Data(base64URL: part).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
    }
}

private extension Data {
    /// Decodes unpadded base64url (RFC 7515 §2).
    init?(base64URL text: String) {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        self.init(base64Encoded: base64)
    }
}

/// Compares without leaking, through timing, where two strings differ.
func constantTimeEqual(_ left: String, _ right: String) -> Bool {
    let left = Array(left.utf8), right = Array(right.utf8)
    guard left.count == right.count else { return false }
    return zip(left, right).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
}
