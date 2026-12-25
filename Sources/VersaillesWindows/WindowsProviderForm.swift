import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// The voice over the internet behind the one on this computer.
/// The one Settings makes borrows the address and key of the primary text provider.
enum WindowsProviderForm {
    enum Problem: Error { case noModel, model, address }

    static let speechModel = "whisper-1"
    private static let borrower = ProviderID(rawValue: "primary-stt")

    /// The text provider the app uses first, or the one for decisions when there is only that.
    static func current(in configuration: ProvidersConfiguration) -> ConfiguredProvider? {
        let on = configuration.providers.filter(\.enabled)
        let texts = on.filter { $0.functionGroup == .text }
        return texts.first { entry in texts.allSatisfy { $0.priority <= entry.priority } }
            ?? on.first { $0.functionGroup == .decision && $0.sharedKeyService == nil }
    }

    private static func hears(_ entry: ConfiguredProvider) -> Bool {
        entry.type == .openAISpeech && entry.effectiveKind == .speechToText
    }

    /// The one in use, or one that is off.
    static func speech(in configuration: ProvidersConfiguration) -> ConfiguredProvider? {
        configuration.providers.first { hears($0) && $0.enabled } ?? configuration.providers.first(where: hears)
    }

    /// Without an address, the key of another company would go to OpenAI's.
    static func lends(_ entry: ConfiguredProvider) -> Bool {
        entry.baseURL != nil || entry.type == .openAICompatible
    }

    static func lend(_ entry: ConfiguredProvider, in configuration: inout ProvidersConfiguration) {
        guard lends(entry), let index = configuration.providers.firstIndex(where: { $0.id == borrower }) else { return }
        configuration.providers[index].baseURL = entry.baseURL
        configuration.providers[index].secretRef = entry.secretRef
    }

    /// The list with it on or off, or with another model.
    static func speech(on: Bool? = nil, model: String? = nil, in configuration: ProvidersConfiguration) throws(Problem) -> ProvidersConfiguration {
        var next = configuration
        if speech(in: next) == nil {
            next.providers.append(ConfiguredProvider(
                id: borrower, type: .openAISpeech, capabilities: [.speechToText, .audioInput],
                priority: 1, enabled: false, model: speechModel))
        }
        if let provider = current(in: next) { lend(provider, in: &next) }
        guard let index = speech(in: next).flatMap(next.providers.firstIndex) else { return next }
        if let model {
            let typed = model.trimmingCharacters(in: .whitespacesAndNewlines)
            next.providers[index].model = typed.isEmpty ? speechModel : typed
            if ConfigurationValidator.validate(next.providers[index]) != nil { throw .model }
        }
        if on == true { next.providers[index].enabled = true }
        // Every one: with another still on, the sound would go on leaving this computer.
        if on == false {
            for index in next.providers.indices where hears(next.providers[index]) {
                next.providers[index].enabled = false
            }
        }
        return next
    }
}
