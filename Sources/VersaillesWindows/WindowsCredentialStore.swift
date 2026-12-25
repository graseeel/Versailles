import Foundation
import WinSDK
import VersaillesCore
import VersaillesPlatform

/// Secret storage backed by the Windows Credential Manager (`wincred`).
///
/// Each `SecretRef` maps to a generic credential named
/// `"<service>/<ref.name>"`; the blob holds the UTF-8 secret. Secret values
/// never appear in errors or descriptions.
///
/// Windows keeps at most `pieceBytes` in one credential, and a signed-in session
/// is longer. The rest of a long secret goes to `"<name>#<stamp>.<n>"`, and the
/// comment of the main credential says which stamp and how many. The main one
/// is written last, so a secret is read whole, the old one or the new one.
public struct WindowsCredentialStore: SecretStore, WindowsKeyRemoving, Sendable {
    /// Credential target prefix; keeps Versailles secrets grouped and
    /// distinguishable from other Credential Manager entries.
    public let service: String

    /// `CRED_MAX_CREDENTIAL_BLOB_SIZE`.
    static let pieceBytes = 2560
    private static let splitMark = "versailles-pieces "
    /// One reader or writer at a time: a read between the two halves of a change would find pieces already gone.
    private static let lock = NSLock()

    public init(service: String = "dev.versailles.secrets") {
        self.service = service
    }

    private func targetName(for ref: SecretRef) -> String {
        "\(service)/\(ref.name)"
    }

    public func secret(for ref: SecretRef) async throws -> Secret? {
        let target = targetName(for: ref)
        return try Self.lock.withLock {
            guard let main = try read(target) else { return nil }
            var bytes = main.bytes
            for name in Self.pieces(of: target, comment: main.comment) {
                // A piece that is gone leaves nothing usable: the same as none saved.
                guard let piece = try read(name) else { return nil }
                bytes += piece.bytes
            }
            guard let text = String(bytes: bytes, encoding: .utf8), !text.isEmpty else { return nil }
            return Secret(text)
        }
    }

    public func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        let utf8 = Array(secret.reveal().utf8), target = targetName(for: ref)
        let parts = stride(from: 0, to: max(utf8.count, 1), by: Self.pieceBytes).map {
            Array(utf8[$0..<min($0 + Self.pieceBytes, utf8.count)])
        }
        try Self.lock.withLock {
            let before = Self.pieces(of: target, comment: try read(target)?.comment)
            var comment: String?
            var names: [String] = []
            if parts.count > 1 {
                let stamp = UUID().uuidString
                comment = "\(Self.splitMark)\(stamp) \(parts.count)"
                names = Self.pieces(of: target, comment: comment)
            }
            do {
                for (name, part) in zip(names, parts.dropFirst()) { try write(part, to: name) }
                try write(parts[0], to: target, comment: comment)
            } catch {
                names.forEach { try? delete($0) }
                throw error
            }
            before.forEach { try? delete($0) }
        }
    }

    public func removeSecret(for ref: SecretRef) async throws {
        let target = targetName(for: ref)
        try Self.lock.withLock {
            let pieces = Self.pieces(of: target, comment: try read(target)?.comment)
            try delete(target)
            for name in pieces { try delete(name) }
        }
    }

    /// The names of the further pieces that the comment of `target` speaks of.
    private static func pieces(of target: String, comment: String?) -> [String] {
        guard let comment, comment.hasPrefix(splitMark) else { return [] }
        let said = comment.dropFirst(splitMark.count).split(separator: " ")
        // Far more than any secret here needs; a damaged number must not make a long loop.
        guard said.count == 2, let count = Int(said[1]), (2...64).contains(count) else { return [] }
        return (1..<count).map { "\(target)#\(said[0]).\($0)" }
    }

    private func read(_ name: String) throws -> (bytes: [UInt8], comment: String?)? {
        var target = wideString(name)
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
        let bytes = Array(UnsafeBufferPointer(start: blob, count: Int(record.CredentialBlobSize)))
        return (bytes, record.Comment.map { String(decodingCString: $0, as: UTF16.self) })
    }

    private func write(_ bytes: [UInt8], to name: String, comment: String? = nil) throws {
        var target = wideString(name)
        var userName = wideString(service)
        var note = wideString(comment ?? "")
        try target.withUnsafeMutableBufferPointer { targetBuffer in
            try userName.withUnsafeMutableBufferPointer { userBuffer in
                try note.withUnsafeMutableBufferPointer { noteBuffer in
                    try bytes.withUnsafeBufferPointer { blobBuffer in
                        var record = CREDENTIALW()
                        record.Type = DWORD(CRED_TYPE_GENERIC)
                        record.Persist = DWORD(CRED_PERSIST_LOCAL_MACHINE)
                        record.TargetName = targetBuffer.baseAddress
                        record.UserName = userBuffer.baseAddress
                        record.Comment = comment == nil ? nil : noteBuffer.baseAddress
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
    }

    private func delete(_ name: String) throws {
        var target = wideString(name)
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

    /// Every secret of this service, whatever its name. It goes on past one that Windows refuses, and then says so.
    func removeAll() throws {
        var filter = wideString("\(service)/*")
        var count: DWORD = 0, found: UnsafeMutablePointer<PCREDENTIALW?>?
        guard filter.withUnsafeMutableBufferPointer({ CredEnumerateW($0.baseAddress, 0, &count, &found) }), let found else {
            let code = GetLastError()
            if code == DWORD(ERROR_NOT_FOUND) { return }
            throw VersaillesError.system(operation: "credential.list", code: Int32(code))
        }
        defer { CredFree(found) }
        var refusal: DWORD?
        for credential in UnsafeBufferPointer(start: found, count: Int(count)).compactMap({ $0?.pointee })
        where !CredDeleteW(credential.TargetName, credential.Type, 0) {
            refusal = GetLastError()
        }
        if let refusal { throw VersaillesError.system(operation: "credential.delete", code: Int32(refusal)) }
    }
}
