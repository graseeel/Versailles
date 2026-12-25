import Foundation
import Testing
import VersaillesCore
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
}
