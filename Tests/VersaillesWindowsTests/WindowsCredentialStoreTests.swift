import Foundation
import Testing
import VersaillesCore
import WinSDK
@testable import VersaillesWindows

/// Round-trips secrets through Windows Credential Manager. Each test uses a
/// unique service name so parallel runs never collide; `defer` removes the
/// entries even when an assertion fails mid-test.
@Suite("WindowsCredentialStore")
struct WindowsCredentialStoreTests {
    private func makeStore() -> WindowsCredentialStore {
        WindowsCredentialStore(service: "dev.versailles.test.\(UUID().uuidString)")
    }

    @Test("set, read, overwrite, delete round-trip")
    func roundTrip() async throws {
        let store = makeStore()
        let ref = SecretRef(name: "key.\(UUID().uuidString)")
        defer { Task { try? await store.removeSecret(for: ref) } }

        #expect(try await store.secret(for: ref) == nil)

        try await store.setSecret(Secret("first-value"), for: ref)
        #expect(try await store.secret(for: ref)?.reveal() == "first-value")

        try await store.setSecret(Secret("second-value"), for: ref)
        #expect(try await store.secret(for: ref)?.reveal() == "second-value")

        try await store.removeSecret(for: ref)
        #expect(try await store.secret(for: ref) == nil)
    }

    @Test("missing key reads nil and deletes without throwing")
    func missingKey() async throws {
        let store = makeStore()
        let ref = SecretRef(name: "absent.\(UUID().uuidString)")
        #expect(try await store.secret(for: ref) == nil)
        try await store.removeSecret(for: ref)
    }

    @Test("UTF-8 secrets round-trip intact")
    func utf8Secret() async throws {
        let store = makeStore()
        let ref = SecretRef(name: "utf8.\(UUID().uuidString)")
        defer { Task { try? await store.removeSecret(for: ref) } }
        let value = "s3nh4-pãsswörd-🔐-ümlaut"
        try await store.setSecret(Secret(value), for: ref)
        #expect(try await store.secret(for: ref)?.reveal() == value)
    }

    /// Every credential of the service, by name.
    private func names(of store: WindowsCredentialStore) -> [String] {
        var count: DWORD = 0, found: UnsafeMutablePointer<PCREDENTIALW?>?
        let filter = "\(store.service)/*"
        guard filter.withCString(encodedAs: UTF16.self, { CredEnumerateW($0, 0, &count, &found) }), let found else { return [] }
        defer { CredFree(found) }
        return UnsafeBufferPointer(start: found, count: Int(count))
            .compactMap { $0?.pointee.TargetName.map { String(decodingCString: $0, as: UTF16.self) } }.sorted()
    }

    /// A signed-in session is longer than Windows keeps in one credential.
    @Test("a secret longer than one credential comes back whole")
    func longSecret() async throws {
        let store = makeStore()
        let ref = SecretRef(name: "long")
        defer { try? store.removeAll() }
        // Two bytes to a letter, so that a cut falls inside one of them.
        let long = "x" + String(repeating: "é", count: 4000)
        try await store.setSecret(Secret(long), for: ref)
        #expect(try await store.secret(for: ref)?.reveal() == long)
        #expect(names(of: store).count == 4)

        // Another long one leaves no piece of the one before.
        let other = String(repeating: "y", count: 6000)
        try await store.setSecret(Secret(other), for: ref)
        #expect(try await store.secret(for: ref)?.reveal() == other)
        #expect(names(of: store).count == 3)

        try await store.setSecret(Secret("short"), for: ref)
        #expect(try await store.secret(for: ref)?.reveal() == "short")
        #expect(names(of: store) == ["\(store.service)/long"])

        try await store.setSecret(Secret(long), for: ref)
        try await store.removeSecret(for: ref)
        #expect(try await store.secret(for: ref) == nil)
        #expect(names(of: store) == [])
    }

    @Test("a long secret with a piece gone reads as none, and erasing everything takes the pieces")
    func damagedLongSecret() async throws {
        let store = makeStore()
        let ref = SecretRef(name: "damaged")
        defer { try? store.removeAll() }
        try await store.setSecret(Secret(String(repeating: "z", count: 7000)), for: ref)
        let piece = try #require(names(of: store).first { $0.contains("#") })
        #expect(piece.withCString(encodedAs: UTF16.self) { CredDeleteW($0, DWORD(CRED_TYPE_GENERIC), 0) })
        #expect(try await store.secret(for: ref) == nil)
        try store.removeAll()
        #expect(names(of: store) == [])
    }
}
