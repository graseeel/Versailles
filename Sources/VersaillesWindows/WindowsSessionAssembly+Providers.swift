import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime

/// Reads through `primary` first and falls back to `secondary` when the
/// primary has no value. Writes always go to `primary`; removes hit both so
/// a stale fallback copy cannot resurrect a deleted secret.
public struct ChainedSecretStore: SecretStore {
    private let primary: any SecretStore
    private let fallback: any SecretStore

    public init(primary: any SecretStore, fallback: any SecretStore) {
        self.primary = primary
        self.fallback = fallback
    }

    public func secret(for ref: SecretRef) async throws -> Secret? {
        if let secret = try await primary.secret(for: ref) {
            return secret
        }
        return try await fallback.secret(for: ref)
    }

    public func setSecret(_ secret: Secret, for ref: SecretRef) async throws {
        try await primary.setSecret(secret, for: ref)
    }

    public func removeSecret(for ref: SecretRef) async throws {
        try await primary.removeSecret(for: ref)
        // EnvironmentSecretStore is read-only and throws `.unsupported`;
        // a missing env entry is already the desired end state there.
        try? await fallback.removeSecret(for: ref)
    }
}

// The models the person chose, and what to say when there is none.
extension WindowsSessionAssembly {
    /// True when the saved configuration has at least one enabled provider.
    public func hasEnabledProviders() async -> Bool {
        let configuration = (try? configurationStore.load()) ?? ProvidersConfiguration()
        return configuration.providers.contains { $0.enabled }
    }

    /// True when a text model may be asked, matching `ShellModel.hasTextModel` on the Mac.
    var hasTextModel: Bool {
        guard !isLocalMode else { return false }
        let configuration = stateLock.withLock { test.configuration } ?? (try? configurationStore.load()) ?? ProvidersConfiguration()
        return configuration.providers.contains { $0.effectiveKind == .generator && $0.enabled }
    }

    func buildRegistry() async -> ProviderRegistry {
        let factory = ProviderFactory(secretStore: secrets, transport: transport, platformFactories: .decisions)
        var configuration = stateLock.withLock { test.configuration } ?? (try? configurationStore.load()) ?? ProvidersConfiguration()
        // Pass the user's personal words to OpenAI-compatible STT via `prompt` without mutating saved config or logging them.
        let words = PersonalWords.load().words
        if !words.isEmpty {
            let hint = words.joined(separator: ", ")
            for index in configuration.providers.indices
                where configuration.providers[index].type == .openAISpeech
                && configuration.providers[index].effectiveKind == .speechToText
                && (configuration.providers[index].options["prompt"]?.isEmpty ?? true) {
                configuration.providers[index].options["prompt"] = hint
            }
        }
        let result = await factory.build(configuration: configuration)
        for issue in result.issues {
            WindowsTrace.log("provider \(issue.providerID.rawValue): \(issue.kind.rawValue) \(issue.message)")
        }
        return result.registry
    }

    /// The models a request may reach.
    struct Models {
        var decision: (any DecisionProvider)?
        /// In the order they are tried.
        var generators: [any GeneratorProvider] = []
        /// Why nobody decides, for what the person reads.
        var missingDecision = SpokenMessages.DecisionProblem.notConfigured
    }

    func models(in registry: ProviderRegistry) async -> Models {
        let decision = await registry.decisionProvider(requiring: [.decisionChoice, .decisionNoul])
        // As on the Mac, a text model is offered only when somebody can decide. Without one, no request goes out.
        guard let decision else { return Models() }
        // Who chose local mode is not missing a key, and no request leaves this computer.
        guard !isLocalMode else { return Models(missingDecision: .localMode) }
        return Models(decision: decision, generators: await registry.generatorProviders(requiring: [.textGeneration, .streamingOutput]))
    }

    /// The person's own choice, kept beside `providers.json` with the rest of the welcome. One that cannot be read may have
    /// been a yes: then nothing leaves this computer either.
    private var isLocalMode: Bool {
        let folder = configurationStore.fileURL.deletingLastPathComponent()
        let welcome = OnboardingStateStore(fileURL: folder.appendingPathComponent(OnboardingStateStore.defaultURL.lastPathComponent))
        do {
            return try LocalOnlyChoice.isOn(in: welcome)
        } catch {
            WindowsTrace.log("router: local mode, the welcome cannot be read")
            return true
        }
    }
}
