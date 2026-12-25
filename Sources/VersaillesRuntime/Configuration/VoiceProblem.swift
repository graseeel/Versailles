import Foundation
import VersaillesCore

/// Why the voice the person chose cannot be used right now.
///
/// Each case names the one thing to fix, so the pill can say it in a short sentence instead of listing
/// every suspect. `message(preferredLanguages:)` is the sentence (Portuguese when the system language is
/// Portuguese, English otherwise); `logReason` is the fixed token written to the log. Neither carries a key,
/// a path or anything the person said.
public enum VoiceProblem: Error, Hashable, Sendable {
    /// No voice was picked in the onboarding or in the settings, or the voice step was skipped.
    case noVoiceChosen
    /// A system permission is off. The one to turn on is named.
    case permissionMissing(Permission)
    /// Apple Speech (SpeechAnalyzer) needs macOS 26.
    case appleRequiresNewerMacOS
    /// The system recognizer does not offer this language (BCP-47, for example `pt-BR`).
    case appleLanguageUnsupported(String)
    /// The Apple model for this language is not installed yet.
    case appleModelNotDownloaded(String)
    /// The system refused or failed the download of the model for this language.
    case appleModelDownloadFailed(String)
    /// The local Parakeet model is not downloaded or not ready.
    case parakeetNotReady
    /// The chosen cloud provider has no key (or it could not be read). The provider's display name.
    case providerKeyMissing(String)
    /// The chosen cloud provider is switched off in Provedores. The provider's display name.
    case providerDisabled(String)
    /// Nothing more specific is known. The log line carries what the app does know.
    case preparationFailed

    /// A problem this error already is, or the neutral one for any other failure.
    public static func describing(_ error: any Error) -> VoiceProblem {
        (error as? VoiceProblem) ?? .preparationFailed
    }

    /// Short, fixed token for the log line `voice provider selected=… available=… reason=…`.
    public var logReason: String {
        switch self {
        case .noVoiceChosen: "no-voice-chosen"
        case let .permissionMissing(permission): "permission-missing:\(permission.rawValue)"
        case .appleRequiresNewerMacOS: "apple-needs-macos-26"
        case let .appleLanguageUnsupported(locale): "apple-language-unsupported:\(locale)"
        case let .appleModelNotDownloaded(locale): "apple-model-not-downloaded:\(locale)"
        case let .appleModelDownloadFailed(locale): "apple-model-download-failed:\(locale)"
        case .parakeetNotReady: "parakeet-not-ready"
        case .providerKeyMissing: "provider-key-missing"
        case .providerDisabled: "provider-disabled"
        case .preparationFailed: "preparation-failed"
        }
    }

    /// What the person reads: the problem and what to do, in one or two short sentences.
    /// `appleVoice`: this macOS has the Apple voice, and the choice that needs the model is called "Apple + Parakeet".
    /// Windows has no Apple voice, whatever `appleVoice` says, and none of the sentences about it apply there.
    public func message(preferredLanguages: [String] = Locale.preferredLanguages,
                        appleVoice: Bool = SpeechRecommendation.appleVoiceIsHere,
                        on system: HostSystem = .current) -> String {
        let portuguese = SpokenMessages.isPortuguese(preferredLanguages)
        let locale: OnboardingLocale = portuguese ? .ptBR : .en
        let names = SystemNames.on(system)
        let appleVoice = appleVoice && system == .mac
        switch self {
        case .noVoiceChosen:
            return portuguese
                ? "Nenhuma voz escolhida. Escolha uma em \(names.settings)."
                : "No voice chosen. Pick one in Settings."
        case let .permissionMissing(permission):
            let name = OnboardingStrings.permissionTitle(permission, locale: locale)
            let privacy = system == .mac
                ? (pt: "Privacidade e Segurança", en: "Privacy & Security")
                : (pt: "Privacidade e segurança", en: "Privacy & security")
            if permission == .microphone {
                return portuguese
                    ? "Falta a permissão de microfone. Ative em \(names.systemSettings) › \(privacy.pt) › \(name)."
                    : "Microphone permission is off. Turn it on in \(names.englishSystemSettings) › \(privacy.en) › \(name)."
            }
            return portuguese
                ? "Falta a permissão de \(name). Ative em \(names.systemSettings) › \(privacy.pt)."
                : "\(name) permission is off. Turn it on in \(names.englishSystemSettings) › \(privacy.en)."
        case .appleRequiresNewerMacOS where system == .windows,
             .appleLanguageUnsupported where system == .windows,
             .appleModelNotDownloaded where system == .windows,
             .appleModelDownloadFailed where system == .windows:
            // There is no Apple voice to talk about: only a choice brought from a Mac can lead here.
            return portuguese
                ? "A voz escolhida não funciona neste PC. Escolha outra em Configurações."
                : "The chosen voice doesn't work on this PC. Pick another one in Settings."
        case .appleRequiresNewerMacOS:
            return portuguese
                ? "A voz da Apple precisa do macOS 26 ou mais novo. Escolha outra voz em Ajustes."
                : "Apple voice needs macOS 26 or later. Pick another voice in Settings."
        case let .appleLanguageUnsupported(language):
            return portuguese
                ? "A voz da Apple não oferece \(language) neste Mac. Escolha outra voz em Ajustes."
                : "Apple voice does not offer \(language) on this Mac. Pick another voice in Settings."
        case let .appleModelNotDownloaded(language):
            return portuguese
                ? "O modelo da Apple para \(language) ainda não foi baixado. Escolha a voz da Apple de novo em Ajustes para baixar."
                : "The Apple model for \(language) is not downloaded yet. Pick the Apple voice again in Settings to download it."
        case let .appleModelDownloadFailed(language):
            return portuguese
                ? "Não consegui baixar o modelo da Apple para \(language). Confira a internet e escolha a voz de novo em Ajustes."
                : "Could not download the Apple model for \(language). Check your connection and pick the voice again in Settings."
        case .parakeetNotReady where appleVoice:
            return portuguese
                ? "“Apple + Parakeet” precisa do modelo Parakeet. Baixe-o em Ajustes ou escolha outra voz."
                : "“Apple + Parakeet” needs the Parakeet model. Download it in Settings or pick another voice."
        case .parakeetNotReady:
            return portuguese
                ? "O modelo Parakeet não está pronto neste \(names.computer). Baixe-o em \(names.settings) ou escolha outra voz."
                : "The Parakeet model is not ready on this \(names.computer). Download it in Settings or pick another voice."
        case let .providerKeyMissing(provider):
            return portuguese
                ? "Falta a chave do provedor \(provider). Adicione em \(names.settings) › Provedores."
                : "The \(provider) key is missing. Add it in Settings › Providers."
        case let .providerDisabled(provider):
            return portuguese
                ? "O provedor \(provider) está desligado. Ative em \(names.settings) › Provedores."
                : "The \(provider) provider is switched off. Turn it on in Settings › Providers."
        case .preparationFailed:
            return portuguese
                ? "Não foi possível preparar a escuta. Tente de novo."
                : "Could not get listening ready. Try again."
        }
    }
}
