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
        // Asked first: without a usable keychain `security` opens a dialog and waits for a click.
        guard Self.hasUnlockedDefaultKeychain(),
              try Self.security(["add-generic-password", "-s", service, "-a", ref.name, "-w", "test-only-foreign"]) == 0 else {
            try Test.cancel("Login keychain unavailable in this session")
        }
        defer {
            do {
                _ = try Self.security(["delete-generic-password", "-s", service, "-a", ref.name])
            } catch {
                Issue.record(error, "the fake item of \(service) may have been left behind")
            }
        }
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

    @Test func aCommandThatNeverAnswersIsKilledAndReportedAsAnError() {
        // Ignores SIGTERM, so only the forced kill ends it.
        #expect(throws: CommandTimedOut.self) {
            try Self.run("/bin/sh", ["-c", "trap '' TERM; exec /bin/sleep 60"], limit: .seconds(1))
        }
    }

    // MARK: - Helpers

    private struct CommandTimedOut: Error {
        var executable: String
    }

    /// Whether the default keychain exists and is unlocked, asked without any UI.
    #if compiler(>=6.4)
    @diagnose(DeprecatedDeclaration, as: ignored)
    #endif
    private static func hasUnlockedDefaultKeychain() -> Bool {
        LegacyUserInteraction.disabled {
            var keychain: SecKeychain?
            var status = SecKeychainStatus()
            guard SecKeychainCopyDefault(&keychain) == errSecSuccess, let keychain,
                  SecKeychainGetStatus(keychain, &status) == errSecSuccess else { return false }
            return status & kSecUnlockStateStatus != 0
        }
    }

    /// Runs `/usr/bin/security` with fake test values only. Output is discarded.
    private static func security(_ arguments: [String]) throws -> Int32 {
        try run("/usr/bin/security", arguments, limit: .seconds(10))
    }

    /// The exit status, or -1 when the command cannot start. A command still running after `limit`
    /// is killed and thrown: it is most likely waiting on a dialog that nobody will answer.
    private static func run(_ executable: String, _ arguments: [String], limit: DispatchTimeInterval) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return -1 }
        guard exited.wait(timeout: .now() + limit) == .success else {
            process.terminate()
            if exited.wait(timeout: .now() + .seconds(1)) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
            throw CommandTimedOut(executable: executable)
        }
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
