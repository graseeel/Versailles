import Foundation
import VersaillesPlatform

/// Speech-to-text options presented during Soto-style voice onboarding.
public enum SpeechEngineOption: String, CaseIterable, Hashable, Codable, Sendable {
    case appleSpeech
    case parakeetLocal
    case cloudBYOK
}

/// Display metadata for one selectable STT option.
public struct SpeechOptionDescriptor: Hashable, Codable, Sendable {
    public var option: SpeechEngineOption
    public var title: String
    public var summary: String
    public var isRecommended: Bool
    public var isAvailableNow: Bool
    public var badge: String?
    public var note: String?

    public init(
        option: SpeechEngineOption,
        title: String,
        summary: String,
        isRecommended: Bool,
        isAvailableNow: Bool,
        badge: String? = nil,
        note: String? = nil
    ) {
        self.option = option
        self.title = title
        self.summary = summary
        self.isRecommended = isRecommended
        self.isAvailableNow = isAvailableNow
        self.badge = badge
        self.note = note
    }
}

/// Result of evaluating host hardware and OS version for voice onboarding.
public struct SpeechRecommendation: Hashable, Codable, Sendable {
    public var recommended: SpeechEngineOption
    public var reason: String
    public var options: [SpeechOptionDescriptor]
    public var hardwareSummary: String

    public init(
        recommended: SpeechEngineOption,
        reason: String,
        options: [SpeechOptionDescriptor],
        hardwareSummary: String
    ) {
        self.recommended = recommended
        self.reason = reason
        self.options = options
        self.hardwareSummary = hardwareSummary
    }

    /// Computes a deterministic Soto-style STT recommendation from `HardwareInfo`.
    ///
    /// Rules:
    /// - Apple Speech is recommended when running macOS 26+ (on-device SpeechAnalyzer, no key/download).
    ///   It stays the default recommendation until pt-BR quality numbers for Parakeet exist.
    /// - Otherwise, Cloud BYOK is recommended as the available option today.
    /// - Parakeet local is available (`isAvailableNow`) on Apple Silicon with a Neural Engine,
    ///   annotated with whether the chip and RAM (≥16 GiB ideal, ≥7.5 GiB compact to match
    ///   rounded 8 GB displays, <7.5 GiB not recommended) fit it. Hardware availability is not
    ///   the whole story: `OnboardingFlow` additionally requires the downloaded model
    ///   (see `ParakeetModelAvailabilityProvider`) before the user can select it.
    public static func recommend(
        for hardware: HardwareInfo,
        locale: OnboardingLocale = .ptBR
    ) -> SpeechRecommendation {
        let memoryGB = Double(hardware.physicalMemoryBytes) / 1_073_741_824.0
        let roundedGB = Int(memoryGB.rounded())
        let osNameLower = hardware.osName.lowercased()
        let isMacOS = osNameLower.contains("mac") || osNameLower.contains("darwin")
        let supportsAppleSpeech = isMacOS && hardware.osVersion.major >= 26
        let isAppleSiliconWithANE = hardware.hasNeuralEngine && hardware.architecture.lowercased().contains("arm64")

        let recommended: SpeechEngineOption = supportsAppleSpeech ? .appleSpeech : .cloudBYOK
        let reason: String
        switch (supportsAppleSpeech, locale) {
        case (true, .ptBR):
            reason = "Seu macOS \(hardware.osVersion.major).\(hardware.osVersion.minor) já traz o Apple Speech integrado, sem chave e sem download."
        case (true, .en):
            reason = "macOS \(hardware.osVersion.major).\(hardware.osVersion.minor) includes Apple Speech on-device with no API key or download."
        case (false, .ptBR):
            reason = "O Apple Speech requer macOS 26+. Enquanto isso, recomendamos nuvem com sua própria chave."
        case (false, .en):
            reason = "Apple Speech requires macOS 26+. For now, cloud BYOK is recommended."
        }

        let parakeetNote: String
        if isAppleSiliconWithANE && memoryGB >= 16 {
            parakeetNote = locale == .ptBR
                ? "Ótimo para este \(hardware.chip) (\(roundedGB) GB)."
                : "Great fit for this \(hardware.chip) (\(roundedGB) GB)."
        } else if isAppleSiliconWithANE && memoryGB >= 7.5 {
            parakeetNote = locale == .ptBR
                ? "Compatível com \(roundedGB) GB, melhor no modo compacto."
                : "Supported on \(roundedGB) GB, best in compact mode."
        } else {
            parakeetNote = locale == .ptBR
                ? "Exige Apple Silicon com Neural Engine e pelo menos 8 GB de memória."
                : "Requires Apple Silicon with Neural Engine and at least 8 GB of memory."
        }

        let appleNote: String? = supportsAppleSpeech ? nil : (
            locale == .ptBR ? "Requer macOS 26 ou mais novo." : "Requires macOS 26 or newer."
        )

        let options: [SpeechOptionDescriptor] = [
            SpeechOptionDescriptor(
                option: .appleSpeech,
                title: OnboardingStrings.speechOptionTitle(.appleSpeech, locale: locale),
                summary: OnboardingStrings.speechOptionSummary(.appleSpeech, locale: locale),
                isRecommended: recommended == .appleSpeech,
                isAvailableNow: supportsAppleSpeech,
                badge: recommended == .appleSpeech ? OnboardingStrings.recommendedBadge(locale: locale) : nil,
                note: appleNote
            ),
            SpeechOptionDescriptor(
                option: .parakeetLocal,
                title: OnboardingStrings.speechOptionTitle(.parakeetLocal, locale: locale),
                summary: OnboardingStrings.speechOptionSummary(.parakeetLocal, locale: locale),
                isRecommended: false,
                isAvailableNow: isAppleSiliconWithANE,
                badge: isAppleSiliconWithANE ? nil : OnboardingStrings.comingSoonBadge(locale: locale),
                note: parakeetNote
            ),
            SpeechOptionDescriptor(
                option: .cloudBYOK,
                title: OnboardingStrings.speechOptionTitle(.cloudBYOK, locale: locale),
                summary: OnboardingStrings.speechOptionSummary(.cloudBYOK, locale: locale),
                isRecommended: recommended == .cloudBYOK,
                isAvailableNow: true,
                badge: recommended == .cloudBYOK ? OnboardingStrings.recommendedBadge(locale: locale) : nil,
                note: nil
            ),
        ]

        let hardwareSummary = "\(hardware.chip) · \(hardware.architecture) · \(roundedGB) GB · \(hardware.osName) \(hardware.osVersion.major).\(hardware.osVersion.minor).\(hardware.osVersion.patch)"
        return SpeechRecommendation(
            recommended: recommended,
            reason: reason,
            options: options,
            hardwareSummary: hardwareSummary
        )
    }
}
