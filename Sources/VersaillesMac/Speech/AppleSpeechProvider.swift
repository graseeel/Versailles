import Foundation
import Speech
import VersaillesCore
import VersaillesProviders

/// Default on-device speech-to-text provider backed by `SpeechAnalyzer`.
///
/// Since `VersaillesMac` depends on `VersaillesProviders` (Package.swift),
/// this class conforms directly to the frozen `SpeechToTextProvider`
/// protocol; the former portable adapter in
/// `Sources/VersaillesProviders/Speech/AppleSpeechAdapters.swift` was absorbed
/// here in Phase 2 and removed.
public final class AppleSpeechProvider: SpeechToTextProvider, @unchecked Sendable {
    public let id: ProviderID
    public let kind = ProviderKind.speechToText
    public let displayName: String
    public let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText, .audioInput]
    /// Backwards-compatible alias for `id.rawValue`.
    public var rawID: String { id.rawValue }
    public let supportedLocaleIdentifiers: [String]

    public init(id: ProviderID = ProviderID(rawValue: "apple-speech"), displayName: String = "Apple Speech (on-device)") {
        self.id = id
        self.displayName = displayName
        self.supportedLocaleIdentifiers = AppleSpeechLocales.supported
    }

    public convenience init(rawID: String, displayName: String = "Apple Speech (on-device)") {
        self.init(id: ProviderID(rawValue: rawID), displayName: displayName)
    }

    /// Returns BCP-47 locales this provider is configured to serve.
    public func supportedLocales() async -> [String] {
        supportedLocaleIdentifiers
    }

    /// Creates a recognition session for a locale and input format.
    public func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        let normalized = AppleSpeechLocales.normalized(locale)
        guard supportedLocaleIdentifiers.contains(normalized) else {
            throw VersaillesError.unsupported("Locale \(locale) is not supported by AppleSpeechProvider; supported: \(supportedLocaleIdentifiers.joined(separator: ", "))")
        }
        guard #available(macOS 26, *) else {
            throw VersaillesError.unsupported("AppleSpeechProvider requires macOS 26")
        }
        return try await AppleSpeechSession(locale: normalized, format: format, providerRawID: rawID)
    }

    /// Checks whether the system transcriber can serve a locale at all.
    @available(macOS 26, *)
    public static func isSystemLocaleAvailable(_ bcp47: String) async -> Bool {
        let identifier = AppleSpeechLocales.speechIdentifier(forBCP47: bcp47)
        let supported = await SpeechTranscriber.supportedLocales
        return supported.contains { $0.identifier == identifier }
    }

    /// Returns the asset status for a locale (`installed` / `needsDownload` / `unsupported`).
    @available(macOS 26, *)
    public static func assetStatus(forBCP47 locale: String) async -> AppleSpeechAssetStatus {
        let speechLocale = Locale(identifier: AppleSpeechLocales.speechIdentifier(forBCP47: locale))
        let transcriber = SpeechTranscriber(locale: speechLocale, preset: .progressiveTranscription)
        let supported = await SpeechTranscriber.supportedLocales
        guard supported.contains(where: { $0.identifier == speechLocale.identifier }) else {
            return .unsupported
        }
        let status = await AssetInventory.status(forModules: [transcriber])
        return AppleSpeechAssetStatus.map(status)
    }

    /// Installs the language assets for a locale so the first session is not blocked.
    ///
    /// Downloads only happen when this is called explicitly (onboarding policy
    /// from the spike: never download silently on first use).
    @discardableResult
    @available(macOS 26, *)
    public static func installAssets(forBCP47 locale: String) async throws -> AppleSpeechAssetStatus {
        let speechLocale = Locale(identifier: AppleSpeechLocales.speechIdentifier(forBCP47: locale))
        let transcriber = SpeechTranscriber(locale: speechLocale, preset: .progressiveTranscription)
        let current = await assetStatus(forBCP47: locale)
        guard current == .needsDownload else { return current }
        guard let request = try? await AssetInventory.assetInstallationRequest(supporting: [transcriber]) else {
            return await assetStatus(forBCP47: locale)
        }
        do {
            try await request.downloadAndInstall()
        } catch {
            throw VersaillesError.providerUnavailable("Asset installation failed for \(locale): \(error.localizedDescription)")
        }
        return await assetStatus(forBCP47: locale)
    }
}
