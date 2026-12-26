import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

// The services the person chose, or none of them.
extension WindowsSessionAssembly {
    /// The person has no service yet and never said to do without one. Who chose to stay on this computer is not asked again.
    public var needsWelcome: Bool {
        let configuration = (try? configurationStore.load()) ?? ProvidersConfiguration()
        return !isLocalMode && !configuration.providers.contains { $0.enabled }
    }

    /// `keyProblem`: why the key of who decides could not be read.
    func buildRegistry() async -> (registry: ProviderRegistry, keyProblem: SecretAccessProblem?) {
        // Nobody outside is there to be asked: not to decide, write, hear or speak, and not ahead of time either.
        guard !isLocalMode else { return (ProviderRegistry(), nil) }
        let factory = ProviderFactory(secretStore: secrets, transport: transport, platformFactories: .decisions)
        var configuration = (try? configurationStore.load()) ?? ProvidersConfiguration()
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
        let deciders = Set(configuration.providers.filter { $0.effectiveKind == .decision }.map(\.id))
        return (result.registry, result.issues.filter { deciders.contains($0.providerID) }.compactMap(\.secretAccessProblem).first)
    }

    /// The models a request may reach.
    struct Models {
        var decision: (any DecisionProvider)?
        /// In the order they are tried.
        var generators: [any GeneratorProvider] = []
        /// Why nobody decides, for what the person reads.
        var missingDecision = SpokenMessages.DecisionProblem.notConfigured
    }

    func models(in registry: ProviderRegistry, keyProblem: SecretAccessProblem? = nil) async -> Models {
        // Who chose local mode is not missing a key.
        guard !isLocalMode else { return Models(missingDecision: .localMode) }
        // As on the Mac, a text model is offered only when somebody can decide. Without one, no request goes out.
        guard let decision = await registry.decisionProvider(requiring: [.decisionChoice, .decisionNoul]) else {
            return Models(missingDecision: keyProblem.map { .unreadableKey($0) } ?? .notConfigured)
        }
        return Models(decision: decision, generators: await registry.generatorProviders(requiring: [.textGeneration, .streamingOutput]))
    }

    /// The person's own choice, kept beside `providers.json` with the rest of the welcome. One that cannot be read may have
    /// been a yes: then nothing leaves this computer either.
    static func isLocalOnly(beside providers: ConfigurationStore) -> Bool {
        do {
            return try LocalOnlyChoice.isOn(in: OnboardingStateStore(beside: providers))
        } catch {
            WindowsTrace.log("router: local mode, the welcome cannot be read")
            return true
        }
    }

    var isLocalMode: Bool { Self.isLocalOnly(beside: configurationStore) }
}

extension OnboardingStateStore {
    /// The welcome of who has these providers: in the same folder.
    init(beside providers: ConfigurationStore) {
        self.init(fileURL: providers.fileURL.deletingLastPathComponent().appendingPathComponent(Self.defaultURL.lastPathComponent))
    }
}
