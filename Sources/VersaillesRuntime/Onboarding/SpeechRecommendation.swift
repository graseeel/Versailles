import Foundation
import VersaillesCore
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

/// Result of evaluating host hardware, OS version, and optional local model size for voice setup.
public struct SpeechRecommendation: Hashable, Codable, Sendable {
    /// Directory name where the local Parakeet Ultra CoreML model lives under `Models/`.
    public static let parakeetModelDirectoryName = "parakeet-ultra-coreml"
    /// Minimum macOS major version that ships the on-device Apple Speech analyzer.
    public static let appleSpeechMinimumMacOSMajor = 26
    /// Minimum RAM (GiB) to allow local Parakeet on macOS (7.5 GiB matches rounded 8 GB Macs).
    public static let parakeetMinimumMemoryGiB: Double = 7.5
    /// Minimum RAM (GiB) to allow local Parakeet on Windows (many 8 GB PCs expose 7.4 GiB or less once video reserves memory).
    public static let windowsParakeetMinimumMemoryGiB: Double = 5.5
    /// Minimum RAM (GiB) to allow local Parakeet on `system`.
    public static func parakeetMinimumMemoryGiB(on system: HostSystem = .current) -> Double {
        switch system {
        case .mac, .linux: parakeetMinimumMemoryGiB
        case .windows: windowsParakeetMinimumMemoryGiB
        }
    }
    /// RAM (GiB) threshold where Parakeet runs with comfortable headroom and becomes recommended.
    public static let parakeetRecommendedMemoryGiB: Double = 16.0

    public var recommended: SpeechEngineOption
    public var reason: String
    public var options: [SpeechOptionDescriptor]
    public var hardwareSummary: String
    /// Measured on-disk size (bytes) of the local Parakeet model directory, or `nil` if absent/empty.
    public var installedParakeetBytes: Int64?

    public init(
        recommended: SpeechEngineOption,
        reason: String,
        options: [SpeechOptionDescriptor],
        hardwareSummary: String,
        installedParakeetBytes: Int64? = nil
    ) {
        self.recommended = recommended
        self.reason = reason
        self.options = options
        self.hardwareSummary = hardwareSummary
        self.installedParakeetBytes = installedParakeetBytes
    }

    /// Default models directory (`~/Library/Application Support/Versailles/Models` on macOS).
    public static func defaultModelsDirectory() -> URL {
        PortableStorageDirectory.defaultVersaillesDirectory
            .appendingPathComponent("Models", isDirectory: true)
    }

    /// Default directory for the local Parakeet Ultra model.
    public static func defaultParakeetModelDirectory() -> URL {
        defaultModelsDirectory()
            .appendingPathComponent(parakeetModelDirectoryName, isDirectory: true)
    }

    /// Sums regular file sizes under `directory`, skipping symbolic links.
    /// Returns `nil` when the directory does not exist, is a symlink, or contains no bytes.
    public static func measureDirectoryBytes(at directory: URL) -> Int64? {
        let fileManager = FileManager.default
        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .fileSizeKey,
        ]
        guard let rootValues = try? directory.resourceValues(forKeys: keys),
              rootValues.isSymbolicLink != true,
              rootValues.isDirectory == true else {
            return nil
        }

        var stack: [URL] = [directory]
        var total: Int64 = 0
        while let current = stack.popLast() {
            guard let children = try? fileManager.contentsOfDirectory(
                at: current,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            ) else {
                continue
            }
            for child in children {
                guard let values = try? child.resourceValues(forKeys: keys),
                      values.isSymbolicLink != true else {
                    continue
                }
                if values.isDirectory == true {
                    stack.append(child)
                } else if values.isRegularFile == true, let size = values.fileSize, size > 0 {
                    total += Int64(size)
                }
            }
        }
        return total > 0 ? total : nil
    }

    /// Measures the on-disk size of the Parakeet model inside `modelsDirectory`, if present.
    public static func measureParakeetModelBytes(in modelsDirectory: URL = defaultModelsDirectory()) -> Int64? {
        let parakeetDirectory = modelsDirectory
            .appendingPathComponent(parakeetModelDirectoryName, isDirectory: true)
        return measureDirectoryBytes(at: parakeetDirectory)
    }

    /// Formats a byte count using decimal units (matching macOS Finder and `ParakeetCard`).
    public static func formatByteSize(_ bytes: Int64, locale: OnboardingLocale = .ptBR) -> String {
        let clamped = max(0, bytes)
        if clamped < 1_000 {
            return "\(clamped) B"
        }
        if clamped < 1_000_000 {
            let kb = Int((Double(clamped) / 1_000.0).rounded())
            return "\(kb) KB"
        }
        if clamped < 1_000_000_000 {
            let mb = Int((Double(clamped) / 1_000_000.0).rounded())
            return "\(mb) MB"
        }
        let tenths = (clamped + 50_000_000) / 100_000_000
        let whole = tenths / 10
        let fraction = tenths % 10
        let separator = locale == .ptBR ? "," : "."
        return "\(whole)\(separator)\(fraction) GB"
    }

    /// The memory a computer is sold with, for the texts: it shows a little less than that, and the least asked for is half a GB below.
    public static func formatMinimumMemoryGB(_ memoryGiB: Double) -> String { "\(Int(memoryGiB.rounded(.up))) GB" }

    /// Convenience overload that measures the Parakeet model directory inside `modelsDirectory`.
    public static func recommend(
        for hardware: HardwareInfo,
        locale: OnboardingLocale = .ptBR,
        modelsDirectory: URL
    ) -> SpeechRecommendation {
        recommend(
            for: hardware,
            locale: locale,
            installedParakeetBytes: measureParakeetModelBytes(in: modelsDirectory)
        )
    }

    /// Whether this macOS has the Apple voice, for the texts written away from the recommendation.
    public static var appleVoiceIsHere: Bool {
        ProcessInfo.processInfo.operatingSystemVersion.majorVersion >= appleSpeechMinimumMacOSMajor
    }

    /// Computes a deterministic Soto-style STT recommendation from `HardwareInfo` without
    /// preselecting any engine as a fixed default.
    ///
    /// Rules:
    /// - Apple Speech is available on macOS 26+ (built-in SpeechAnalyzer, no key or download).
    /// - Parakeet local is available on Apple Silicon (arm64) with a Neural Engine and ≥7.5 GiB
    ///   RAM (rounded 8 GB Macs). Selecting it still requires the verified downloaded model
    ///   (see `ParakeetModelAvailabilityProvider`).
    /// - Recommendation:
    ///   1. Apple Silicon + ANE + ≥16 GiB RAM -> Parakeet local (comfortable memory headroom).
    ///   2. Otherwise, if macOS 26+ -> Apple Speech (built-in, lighter on 8 GB / Intel / <8 GB Macs).
    ///   3. Otherwise, if Parakeet is supported (Apple Silicon + ANE + ≥7.5 GiB) -> Parakeet local.
    ///   4. Otherwise -> Cloud BYOK.
    /// On Windows there is no Apple voice and the local model runs on the processor: Parakeet with ≥5.5 GiB, else Cloud BYOK.
    public static func recommend(
        for hardware: HardwareInfo,
        locale: OnboardingLocale = .ptBR,
        installedParakeetBytes: Int64? = nil
    ) -> SpeechRecommendation {
        let memoryGB = Double(hardware.physicalMemoryBytes) / 1_073_741_824.0
        let roundedGB = Int(memoryGB.rounded())
        let osNameLower = hardware.osName.lowercased()
        let isMacOS = osNameLower.contains("mac") || osNameLower.contains("darwin")
        // PORT: Linux answers as a Mac without Apple Silicon. Its Settings do not ask here: they offer the models it has.
        let system: HostSystem = osNameLower.contains("windows") ? .windows : .mac
        let supportsAppleSpeech = isMacOS && hardware.osVersion.major >= appleSpeechMinimumMacOSMajor
        let isAppleSiliconWithANE = hardware.hasNeuralEngine && hardware.architecture.lowercased().contains("arm64")
        let hasSufficientMemoryForParakeet = memoryGB >= parakeetMinimumMemoryGiB(on: system)
        let hasComfortableMemoryForParakeet = memoryGB >= parakeetRecommendedMemoryGiB
        let supportsParakeet = (isAppleSiliconWithANE || system == .windows) && hasSufficientMemoryForParakeet

        let normalizedInstalledBytes = installedParakeetBytes.flatMap { $0 > 0 ? $0 : nil }
        let formattedInstalledSize = normalizedInstalledBytes.map { formatByteSize($0, locale: locale) }

        let recommended: SpeechEngineOption
        if supportsParakeet && (hasComfortableMemoryForParakeet || system == .windows) {
            recommended = .parakeetLocal
        } else if supportsAppleSpeech {
            recommended = .appleSpeech
        } else if supportsParakeet {
            recommended = .parakeetLocal
        } else {
            recommended = .cloudBYOK
        }

        let reason = OnboardingStrings.speechRecommendationReason(
            recommended: recommended,
            chip: hardware.chip,
            osVersion: hardware.osVersion,
            supportsAppleSpeech: supportsAppleSpeech,
            isAppleSiliconWithANE: isAppleSiliconWithANE,
            supportsParakeet: supportsParakeet,
            roundedGB: roundedGB,
            formattedInstalledSize: formattedInstalledSize,
            locale: locale,
            on: system
        )

        let parakeetNote = OnboardingStrings.parakeetHardwareNote(
            isAppleSiliconWithANE: isAppleSiliconWithANE,
            hasSufficientMemory: hasSufficientMemoryForParakeet,
            hasComfortableMemory: hasComfortableMemoryForParakeet,
            chip: hardware.chip,
            roundedGB: roundedGB,
            formattedInstalledSize: formattedInstalledSize,
            locale: locale,
            on: system
        )

        let appleNote: String? = supportsAppleSpeech
            ? nil
            : OnboardingStrings.appleSpeechUnavailableNote(locale: locale, on: system)

        func badge(for option: SpeechEngineOption, available: Bool) -> String? {
            if recommended == option {
                return OnboardingStrings.recommendedBadge(locale: locale, on: system)
            }
            return available ? nil : OnboardingStrings.unavailableBadge(locale: locale)
        }

        var options: [SpeechOptionDescriptor] = [
            SpeechOptionDescriptor(
                option: .appleSpeech,
                title: OnboardingStrings.speechOptionTitle(.appleSpeech, appleVoice: supportsAppleSpeech, locale: locale, on: system),
                summary: OnboardingStrings.speechOptionSummary(.appleSpeech, appleVoice: supportsAppleSpeech, locale: locale, on: system),
                isRecommended: recommended == .appleSpeech,
                isAvailableNow: supportsAppleSpeech,
                badge: badge(for: .appleSpeech, available: supportsAppleSpeech),
                note: appleNote
            ),
            SpeechOptionDescriptor(
                option: .parakeetLocal,
                title: OnboardingStrings.speechOptionTitle(.parakeetLocal, appleVoice: supportsAppleSpeech, locale: locale, on: system),
                summary: OnboardingStrings.speechOptionSummary(.parakeetLocal, appleVoice: supportsAppleSpeech, locale: locale, on: system),
                isRecommended: recommended == .parakeetLocal,
                isAvailableNow: supportsParakeet,
                badge: badge(for: .parakeetLocal, available: supportsParakeet),
                note: parakeetNote
            ),
            SpeechOptionDescriptor(
                option: .cloudBYOK,
                title: OnboardingStrings.speechOptionTitle(.cloudBYOK, appleVoice: supportsAppleSpeech, locale: locale, on: system),
                summary: OnboardingStrings.speechOptionSummary(.cloudBYOK, appleVoice: supportsAppleSpeech, locale: locale, on: system),
                isRecommended: recommended == .cloudBYOK,
                isAvailableNow: true,
                badge: badge(for: .cloudBYOK, available: true),
                note: nil
            ),
        ]
        // A choice that cannot exist there is not offered at all.
        if system == .windows { options.removeAll { $0.option == .appleSpeech } }

        let osLabel = system == .windows
            ? "Windows \(hardware.osVersion.major > 10 || hardware.osVersion.patch >= 22_000 ? 11 : 10)"
            : "\(hardware.osName) \(hardware.osVersion.major).\(hardware.osVersion.minor).\(hardware.osVersion.patch)"
        let hardwareSummary = "\(hardware.chip) · \(hardware.architecture) · \(roundedGB) GB · \(osLabel)"
        return SpeechRecommendation(
            recommended: recommended,
            reason: reason,
            options: options,
            hardwareSummary: hardwareSummary,
            installedParakeetBytes: normalizedInstalledBytes
        )
    }
}
