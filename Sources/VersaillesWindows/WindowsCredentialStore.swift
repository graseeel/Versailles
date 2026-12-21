import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform

/// Secret storage backed by the Windows Credential Manager (`wincred`).
///
/// Each `SecretRef` maps to a generic credential named
/// `"<service>/<ref.name>"`; the blob holds the UTF-8 secret. Secret values
/// never appear in errors or descriptions.
public struct WindowsCredentialStore: SecretStore, Sendable {
    /// Credential target prefix; keeps Versailles secrets grouped and
    /// distinguishable from other Credential Manager entries.
    public let service: String

    public init(service: String = "dev.versailles.secrets") {
        self.service = service
    }

    private func targetName(for ref: SecretRef) -> String {
        "\(service)/\(ref.name)"
    }

    public func secret(for ref: SecretRef) async throws -> Secret? {
        var target = wideString(targetName(for: ref))
        var credential: UnsafeMutablePointer<CREDENTIALW>?
        let found = target.withUnsafeMutableBufferPointer { buffer in
            CredReadW(buffer.baseAddress, DWORD(CRED_TYPE_GENERIC), 0, &credential)
        }
        guard found, let credential else {
            let code = GetLastError()
            if code == DWORD(ERROR_NOT_FOUND) { return nil }
            throw VersaillesError.system(operation: "credential.read", code: Int32(code))
        }
        defer { CredFree(credential) }
        let record = credential.pointee
        guard record.CredentialBlobSize > 0, let blob = record.CredentialBlob else { return nil }
        let bytes = UnsafeBufferPointer(start: blob, count: Int(record.CredentialBlobSize))
        guard let text = String(bytes: bytes, encoding: .utf8), !text.isEmpty else { return nil }
        return Secret(text)
    }

    public func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        let utf8 = Array(secret.reveal().utf8)
        var target = wideString(targetName(for: ref))
        var userName = wideString(service)
        try target.withUnsafeMutableBufferPointer { targetBuffer in
            try userName.withUnsafeMutableBufferPointer { userBuffer in
                try utf8.withUnsafeBufferPointer { blobBuffer in
                    var record = CREDENTIALW()
                    record.Type = DWORD(CRED_TYPE_GENERIC)
                    record.Persist = DWORD(CRED_PERSIST_LOCAL_MACHINE)
                    record.TargetName = targetBuffer.baseAddress
                    record.UserName = userBuffer.baseAddress
                    record.CredentialBlobSize = DWORD(blobBuffer.count)
                    record.CredentialBlob = UnsafeMutablePointer<BYTE>(mutating: blobBuffer.baseAddress)
                    let written = withUnsafeMutablePointer(to: &record) { CredWriteW($0, 0) }
                    guard written else {
                        throw VersaillesError.system(operation: "credential.write", code: Int32(GetLastError()))
                    }
                }
            }
        }
    }

    public func removeSecret(for ref: SecretRef) async throws {
        var target = wideString(targetName(for: ref))
        let deleted = target.withUnsafeMutableBufferPointer { buffer in
            CredDeleteW(buffer.baseAddress, DWORD(CRED_TYPE_GENERIC), 0)
        }
        if !deleted {
            let code = GetLastError()
            if code != DWORD(ERROR_NOT_FOUND) {
                throw VersaillesError.system(operation: "credential.delete", code: Int32(code))
            }
        }
    }
}
