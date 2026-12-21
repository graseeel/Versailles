import Foundation
import Security
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesMac

/// Regression tests for "the API key has to be entered again every time the app opens".
///
/// Every test uses its own `dev.versailles.tests.<uuid>` service and removes what it creates.
/// Values are fake. No test reads, prints or touches a real secret.
@Suite("Keychain persistence across launches and builds", .serialized)
struct KeychainPersistenceTests {
    private static func testService() -> String {
        "dev.versailles.tests.\(UUID().uuidString)"
    }

    /// A fresh `.automatic` store is what the app creates on every launch.
    @Test func freshAutomaticStoreReadsTheKeySavedByAnEarlierLaunch() async throws {
        let service = Self.testService()
        let ref = SecretRef(name: "provider.jev.apiKey")
        let earlierLaunch = KeychainSecretStore(service: service, backend: .legacyLogin)
        do {
            try await earlierLaunch.setSecret(Secret("test-only-secret-jev"), for: ref)
        } catch {
            try Test.cancel("Login keychain unavailable in this session: \(error)")
        }

        let nextLaunch = KeychainSecretStore(service: service)
        let read = try await nextLaunch.secret(for: ref)

        #expect(read == Secret("test-only-secret-jev"))
        try await earlierLaunch.removeSecret(for: ref)
    }

    /// An item saved by another build (here `/usr/bin/security`, another code identity) is bound to
    /// that build's cdhash. Reading it must fail loudly and without a dialog, never look absent, and
    /// saving again must not touch it.
    @Test func anotherBuildsItemIsReportedAsUnreadableAndSavingAgainKeepsIt() async throws {
        let service = Self.testService()
        let ref = SecretRef(name: "provider.quebragalho.apiKey")
        guard Self.security(["add-generic-password", "-s", service, "-a", ref.name, "-w", "test-only-foreign"]) == 0 else {
            try Test.cancel("Login keychain unavailable in this session")
        }
        defer { _ = Self.security(["delete-generic-password", "-s", service, "-a", ref.name]) }
        let store = KeychainSecretStore(service: service)
        let interactionAllowedBefore = LegacyUserInteraction.currentlyAllowed()

        let started = Date()
        await #expect(throws: VersaillesError.system(operation: "keychain.read", code: errSecAuthFailed)) {
            _ = try await store.secret(for: ref)
        }
        #expect(Date().timeIntervalSince(started) < 5, "a keychain dialog would block here")

        try await store.setSecret(Secret("test-only-secret-own"), for: ref)
        #expect(try await store.secret(for: ref) == Secret("test-only-secret-own"))
        try await store.setSecret(Secret("test-only-secret-own-2"), for: ref)
        #expect(try await store.secret(for: ref) == Secret("test-only-secret-own-2"))

        let accounts = try LegacyUserInteraction.disabled { try store.legacyItems.candidates(for: ref) }.map(\.account)
        #expect(accounts.count == 2)
        #expect(accounts.contains(ref.name))
        #expect(accounts.contains("\(ref.name)#\(LegacyKeychainItems.buildToken)"))

        // The foreign copy cannot be deleted by this build: removal says so after deleting its own.
        await #expect(throws: VersaillesError.self) { try await store.removeSecret(for: ref) }
        let left = try LegacyUserInteraction.disabled { try store.legacyItems.candidates(for: ref) }.map(\.account)
        #expect(left == [ref.name])
        #expect(LegacyUserInteraction.currentlyAllowed() == interactionAllowedBefore)
    }

    @Test func automaticStoreWithoutEntitlementGoesStraightToTheLoginKeychainAndLogsOnce() async throws {
        let sink = RecordingSink()
        let service = Self.testService()
        let store = KeychainSecretStore(service: service, logSink: sink, hasDataProtectionEntitlement: { false })
        #expect(await store.resolvedImplementation() == nil)
        do {
            _ = try await store.secret(for: SecretRef(name: "provider.jev.apiKey"))
        } catch {
            try Test.cancel("Login keychain unavailable in this session: \(error)")
        }
        _ = try await store.secret(for: SecretRef(name: "provider.gemini.apiKey"))
        #expect(await store.resolvedImplementation() == .legacyLogin)
        let messages = sink.messages()
        #expect(messages.count == 1)
        #expect(messages.first?.contains("legacy login keychain") == true)
    }

    @Test func accountNamesMapBackToTheirReference() {
        #expect(LegacyKeychainItems.referenceName(ofAccount: "provider.jev.apiKey") == "provider.jev.apiKey")
        #expect(LegacyKeychainItems.referenceName(ofAccount: "provider.jev.apiKey#0a1b2c3d4e5f") == "provider.jev.apiKey")
        #expect(!LegacyKeychainItems.buildToken.isEmpty)
        #expect(!LegacyKeychainItems.buildToken.contains("#"))
    }

    // MARK: - Helpers

    /// Runs `/usr/bin/security` with fake test values only. Output is discarded.
    private static func security(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}

private final class RecordingSink: LogSink, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [String] = []

    func log(_ level: LogLevel, category: String, _ message: String) {
        lock.withLock { recorded.append(message) }
    }

    func messages() -> [String] { lock.withLock { recorded } }
}
