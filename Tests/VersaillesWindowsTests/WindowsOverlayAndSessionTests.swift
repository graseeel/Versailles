import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
@testable import VersaillesWindows

/// In-memory `SecretStore` stub for `ChainedSecretStore` tests.
private final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Secret] = [:]

    func secret(for ref: SecretRef) async throws -> Secret? {
        lock.withLock { values[ref.name] }
    }

    func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        lock.withLock { values[ref.name] = secret }
    }

    func removeSecret(for ref: SecretRef) async throws {
        lock.withLock { values[ref.name] = nil }
    }
}

@Suite("WindowsOverlay confirmations")
struct WindowsOverlayConfirmationTests {
    private func makeRequest(expiresIn interval: TimeInterval = 30) -> ConfirmationRequest {
        ConfirmationRequest(
            id: UUID(),
            summary: "test confirmation",
            risk: .medium,
            step: ActionStep(id: UUID(), action: .wait(milliseconds: 1), origin: .planner),
            expiresAt: Date().addingTimeInterval(interval)
        )
    }

    /// Waits until the request has registered its continuation (or ~1s
    /// elapses), so resolve/cancel never race the registration.
    private func waitForPending(_ overlay: WindowsOverlay) async {
        for _ in 0..<100 where overlay.pendingConfirmationCount == 0 {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    @Test("approved resolution returns true")
    func approved() async {
        let overlay = WindowsOverlay(headless: true)
        let request = makeRequest()
        let task = Task { await overlay.requestConfirmation(request) }
        await waitForPending(overlay)
        overlay.resolveConfirmation(id: request.id.uuidString, approved: true)
        #expect(await task.value == true)
    }

    @Test("denied resolution returns false")
    func denied() async {
        let overlay = WindowsOverlay(headless: true)
        let request = makeRequest()
        let task = Task { await overlay.requestConfirmation(request) }
        await waitForPending(overlay)
        overlay.resolveConfirmation(id: request.id.uuidString, approved: false)
        #expect(await task.value == false)
    }

    @Test("expiry resolves false automatically")
    func expires() async {
        let overlay = WindowsOverlay(headless: true)
        #expect(await overlay.requestConfirmation(makeRequest(expiresIn: 0.08)) == false)
    }

    @Test("task cancellation resolves false")
    func cancelled() async {
        let overlay = WindowsOverlay(headless: true)
        let task = Task { await overlay.requestConfirmation(makeRequest()) }
        await waitForPending(overlay)
        task.cancel()
        #expect(await task.value == false)
    }
}

@Suite("ChainedSecretStore")
struct ChainedSecretStoreTests {
    /// `provider.openai.apiKey` maps to `OPENAI_API_KEY` in EnvironmentSecretStore.
    private let ref = SecretRef(name: "provider.openai.apiKey")

    @Test("primary wins over fallback")
    func primaryWins() async throws {
        let primary = InMemorySecretStore()
        let fallback = EnvironmentSecretStore(environment: ["OPENAI_API_KEY": "env-secret"])
        let store = ChainedSecretStore(primary: primary, fallback: fallback)
        try await primary.setSecret(Secret("primary-secret"), for: ref)
        #expect(try await store.secret(for: ref)?.reveal() == "primary-secret")
    }

    @Test("falls back when primary has no value")
    func fallsBack() async throws {
        let primary = InMemorySecretStore()
        let fallback = EnvironmentSecretStore(environment: ["OPENAI_API_KEY": "env-secret"])
        let store = ChainedSecretStore(primary: primary, fallback: fallback)
        #expect(try await store.secret(for: ref)?.reveal() == "env-secret")
    }

    @Test("writes always go to the primary store")
    func writesGoToPrimary() async throws {
        let primary = InMemorySecretStore()
        let fallback = EnvironmentSecretStore(environment: ["OPENAI_API_KEY": "env-secret"])
        let store = ChainedSecretStore(primary: primary, fallback: fallback)
        try await store.setSecret(Secret("written"), for: ref)
        #expect(try await primary.secret(for: ref)?.reveal() == "written")
        // Primary now shadows the fallback value.
        #expect(try await store.secret(for: ref)?.reveal() == "written")
    }

    @Test("removeSecret succeeds even with a read-only fallback")
    func removeWithReadOnlyFallback() async throws {
        let primary = InMemorySecretStore()
        let fallback = EnvironmentSecretStore(environment: ["OPENAI_API_KEY": "env-secret"])
        let store = ChainedSecretStore(primary: primary, fallback: fallback)
        try await primary.setSecret(Secret("temporary"), for: ref)
        try await store.removeSecret(for: ref)
        #expect(try await primary.secret(for: ref) == nil)
        // The env fallback still answers for its own mapped variable.
        #expect(try await store.secret(for: ref)?.reveal() == "env-secret")
    }
}

@Suite("WindowsSessionAssembly")
struct WindowsSessionAssemblyTests {
    @Test("headless assembly starts and stops cleanly", .timeLimit(.minutes(2)))
    func startAndStop() async {
        let assembly = WindowsSessionAssembly()
        await assembly.start()
        await assembly.stop()
    }
}
