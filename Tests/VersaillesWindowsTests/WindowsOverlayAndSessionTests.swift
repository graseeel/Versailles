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

    @Test("inviteSpokenAnswer buffers before confirmation, yields to hint, and clears")
    func spokenAnswerInvitation() async {
        let overlay = WindowsOverlay(headless: true)
        let request = makeRequest()
        await overlay.inviteSpokenAnswer("Diga confirmar ou cancelar", to: request.id)
        #expect(overlay.presentedHint == nil)

        let task = Task { await overlay.requestConfirmation(request) }
        await waitForPending(overlay)
        #expect(overlay.presentedHint == "Diga confirmar ou cancelar")

        await overlay.showConfirmationHint("Segure o atalho e diga pode mandar")
        #expect(overlay.presentedHint == "Segure o atalho e diga pode mandar")

        await overlay.inviteSpokenAnswer(nil, to: request.id)
        overlay.resolveConfirmation(id: request.id.uuidString, approved: true)
        #expect(await task.value == true)
        #expect(overlay.presentedHint == nil)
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

@Suite("WindowsSessionAssembly settings")
struct WindowsSessionAssemblySettingsTests {
    /// Isolated assembly: temporary providers.json + in-memory secrets, so
    /// tests never touch the real user config or Credential Manager.
    private func makeAssembly() throws -> (WindowsSessionAssembly, ConfigurationStore, InMemorySecretStore, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("versailles-win-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = ConfigurationStore(fileURL: dir.appendingPathComponent("providers.json"))
        let secrets = InMemorySecretStore()
        let assembly = WindowsSessionAssembly(secrets: secrets, configurationStore: store)
        return (assembly, store, secrets, dir)
    }

    private func settingsObject(_ json: String) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
    }

    private func settingsJSON(
        providerType: String,
        baseURL: String,
        model: String,
        apiKey: String = "",
        shareForDecision: Bool? = nil,
        personalWords: String? = nil
    ) -> String {
        var object: [String: Any] = [
            "providerType": providerType,
            "baseURL": baseURL,
            "model": model,
            "apiKey": apiKey,
            "sttEnabled": false,
            "sttModel": "",
            "silentMode": false,
        ]
        if let shareForDecision { object["shareForDecision"] = shareForDecision }
        if let personalWords { object["personalWords"] = personalWords }
        let data = try! JSONSerialization.data(withJSONObject: object)
        return String(data: data, encoding: .utf8)!
    }

    @Test("empty config defaults the settings form to QuebraGalho")
    func emptyConfigDefaultsToQuebraGalho() async throws {
        let (assembly, _, _, dir) = try makeAssembly()
        defer { try? FileManager.default.removeItem(at: dir) }
        let state = settingsObject(await assembly.settingsStateJSON())
        #expect(state["providerType"] as? String == "QuebraGalho")
        #expect(state["baseURL"] as? String == "https://api.quebragalho.dev/v1")
        #expect(state["model"] as? String == "muse-ember-1.1")
        #expect(state["hasApiKey"] as? Bool == false)
    }

    @Test("applySettings persists the QuebraGalho preset and its key")
    func applyQuebraGalho() async throws {
        let (assembly, store, secrets, dir) = try makeAssembly()
        defer { try? FileManager.default.removeItem(at: dir) }
        await assembly.applySettings(json: settingsJSON(
            providerType: "QuebraGalho",
            baseURL: "https://api.quebragalho.dev/v1",
            model: "muse-ember-1.1",
            apiKey: "qg-test-key"
        ))
        let configuration = try store.load()
        let provider = configuration.providers.first { $0.id.rawValue == "quebragalho" }
        #expect(provider != nil)
        #expect(provider?.type == .openAICompatible)
        #expect(provider?.baseURL?.absoluteString == "https://api.quebragalho.dev/v1")
        #expect(provider?.secretRef?.name == "provider.quebragalho.apiKey")
        #expect(try await secrets.secret(for: SecretRef(name: "provider.quebragalho.apiKey"))?.reveal() == "qg-test-key")
        // No leftover generic "primary" entry next to the preset.
        #expect(configuration.providers.first { $0.id.rawValue == "primary" } == nil)

        let state = settingsObject(await assembly.settingsStateJSON())
        #expect(state["providerType"] as? String == "QuebraGalho")
        #expect(state["hasApiKey"] as? Bool == true)
    }

    @Test("applySettings switches from QuebraGalho to QuebraGalho (Anthropic) cleanly")
    func applyQuebraGalhoAnthropic() async throws {
        let (assembly, store, _, dir) = try makeAssembly()
        defer { try? FileManager.default.removeItem(at: dir) }
        await assembly.applySettings(json: settingsJSON(
            providerType: "QuebraGalho",
            baseURL: "https://api.quebragalho.dev/v1",
            model: "muse-ember-1.1",
            apiKey: "qg-test-key"
        ))
        await assembly.applySettings(json: settingsJSON(
            providerType: "QuebraGalho (Anthropic)",
            baseURL: "https://api.quebragalho.dev",
            model: "muse-ember-1.1",
            apiKey: "qg-anthropic-key"
        ))
        let configuration = try store.load()
        #expect(configuration.providers.first { $0.id.rawValue == "quebragalho" } == nil)
        let provider = configuration.providers.first { $0.id.rawValue == "quebragalho-anthropic" }
        #expect(provider != nil)
        #expect(provider?.type == .anthropic)
        #expect(provider?.baseURL?.absoluteString == "https://api.quebragalho.dev")
        #expect(provider?.secretRef?.name == "provider.quebragalho-anthropic.apiKey")

        let state = settingsObject(await assembly.settingsStateJSON())
        #expect(state["providerType"] as? String == "QuebraGalho (Anthropic)")
        #expect(state["hasApiKey"] as? Bool == true)
    }

    @Test("applySettings supports OpenCode balance and Go plans with shared decision entry")
    func applyOpenCodeAndSharedDecision() async throws {
        let (assembly, store, secrets, dir) = try makeAssembly()
        defer { try? FileManager.default.removeItem(at: dir) }
        await assembly.applySettings(json: settingsJSON(
            providerType: "OpenCode",
            baseURL: "https://opencode.ai/inference/anthropic",
            model: "claude-haiku-5-5",
            apiKey: "oc-test-key",
            shareForDecision: true
        ))
        var configuration = try store.load()
        let text = configuration.providers.first { $0.id.rawValue == "opencode" }
        let decision = configuration.providers.first { $0.id.rawValue == "opencode-decision" }
        #expect(text?.openCodePlan == .balance)
        #expect(text?.type == .anthropic)
        #expect(decision?.openCodePlan == .balance)
        #expect(decision?.secretRef?.name == "provider.opencode.apiKey")
        #expect(try await secrets.secret(for: SecretRef(name: "provider.opencode.apiKey"))?.reveal() == "oc-test-key")

        // Switch to Go plan with a non-Claude model: `fitted()` moves text to chat completions.
        await assembly.applySettings(json: settingsJSON(
            providerType: "OpenCode (Plano Go)",
            baseURL: "https://opencode.ai/inference/go/anthropic",
            model: "gpt-5-mini",
            shareForDecision: true
        ))
        configuration = try store.load()
        let goText = configuration.providers.first { $0.id.rawValue == "opencode" }
        let goDecision = configuration.providers.first { $0.id.rawValue == "opencode-decision" }
        #expect(goText?.openCodePlan == .go)
        #expect(goText?.type == .openAICompatible)
        #expect(goText?.baseURL?.absoluteString == "https://opencode.ai/inference/go/openai/v1")
        #expect(goDecision?.openCodePlan == .go)

        let state = settingsObject(await assembly.settingsStateJSON())
        #expect(state["providerType"] as? String == "OpenCode (Plano Go)")
        #expect(state["shareForDecision"] as? Bool == true)
        #expect(state["hasApiKey"] as? Bool == true)

        // Turning off `shareForDecision` removes the paired decision entry.
        await assembly.applySettings(json: settingsJSON(
            providerType: "OpenCode (Plano Go)",
            baseURL: "https://opencode.ai/inference/go/anthropic",
            model: "gpt-5-mini",
            shareForDecision: false
        ))
        configuration = try store.load()
        #expect(configuration.providers.first { $0.id.rawValue == "opencode-decision" } == nil)
    }

    @Test("applySettings persists personal words via shared PersonalWords store")
    func applyPersonalWords() async throws {
        let defaults = UserDefaults.standard
        let previous = defaults.stringArray(forKey: PersonalWords.defaultsKey)
        defer {
            if let previous { defaults.set(previous, forKey: PersonalWords.defaultsKey) }
            else { defaults.removeObject(forKey: PersonalWords.defaultsKey) }
        }
        let (assembly, _, _, dir) = try makeAssembly()
        defer { try? FileManager.default.removeItem(at: dir) }
        await assembly.applySettings(json: settingsJSON(
            providerType: "QuebraGalho",
            baseURL: "https://api.quebragalho.dev/v1",
            model: "muse-ember-1.1",
            personalWords: "GitHub, Versailles, github"
        ))
        #expect(PersonalWords.load().words == ["GitHub", "Versailles"])
        let state = settingsObject(await assembly.settingsStateJSON())
        #expect(state["personalWords"] as? String == "GitHub, Versailles")
    }
}

@Suite("OpenAISpeechConfiguration prompt")
struct OpenAISpeechPromptTests {
    @Test("config options prompt feeds sttPrompt and empty stays nil")
    func promptFromConfig() {
        let withPrompt = ProviderConfig(
            id: ProviderID(rawValue: "stt"),
            kind: .speechToText,
            vendor: "openai",
            model: "whisper-1",
            priority: 1,
            options: ["prompt": "GitHub, Versailles"]
        )
        #expect(OpenAISpeechConfiguration(config: withPrompt).sttPrompt == "GitHub, Versailles")
        let blank = ProviderConfig(
            id: ProviderID(rawValue: "stt"),
            kind: .speechToText,
            vendor: "openai",
            model: "whisper-1",
            priority: 1,
            options: ["prompt": "   "]
        )
        #expect(OpenAISpeechConfiguration(config: blank).sttPrompt == nil)
    }
}
