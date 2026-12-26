import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

// The services the person chose, or none of them.
extension WindowsSessionAssembly {
    /// True when the saved configuration has at least one enabled provider.
    public func hasEnabledProviders() async -> Bool {
        let configuration = (try? configurationStore.load()) ?? ProvidersConfiguration()
        return configuration.providers.contains { $0.enabled }
    }

    func buildRegistry() async -> ProviderRegistry {
        // Nobody outside is there to be asked: not to decide, write, hear or speak, and not ahead of time either.
        guard !isLocalMode else { return ProviderRegistry() }
        let factory = ProviderFactory(secretStore: secrets, transport: transport)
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
        return result.registry
    }

    /// The person's own choice, kept beside `providers.json` with the rest of the welcome. One that cannot be read may have
    /// been a yes: then nothing leaves this computer either.
    static func isLocalOnly(beside providers: ConfigurationStore) -> Bool {
        let file = providers.fileURL.deletingLastPathComponent().appendingPathComponent(OnboardingStateStore.defaultURL.lastPathComponent)
        do {
            return try LocalOnlyChoice.isOn(in: OnboardingStateStore(fileURL: file))
        } catch {
            WindowsTrace.log("router: local mode, the welcome cannot be read")
            return true
        }
    }

    var isLocalMode: Bool { Self.isLocalOnly(beside: configurationStore) }
}
