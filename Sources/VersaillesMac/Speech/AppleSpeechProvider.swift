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
public final class AppleSpeechProvider: SpeechToTextProvider, SpeechPrewarming, @unchecked Sendable {
    public let id: ProviderID
    public let kind = ProviderKind.speechToText
    public let displayName: String
    public let capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText, .audioInput]
    /// Backwards-compatible alias for `id.rawValue`.
    public var rawID: String { id.rawValue }
    public let supportedLocaleIdentifiers: [String]
    private let personalWords: @Sendable () -> PersonalWords

    /// `personalWords`: read when each listening starts.
    public init(id: ProviderID = ProviderID(rawValue: "apple-speech"), displayName: String = "Apple Speech (on-device)",
                personalWords: @escaping @Sendable () -> PersonalWords = { .load() }) {
        self.personalWords = personalWords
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
        return try await AppleSpeechSession(locale: normalized, format: format, providerRawID: rawID,
                                            contextualStrings: personalWords().words)
    }

    /// Loads the system recognizer's assets ahead of the first audio. The analyzer built here is
    /// discarded (a session creates its own); what stays warm is the system speech service.
    public func prepareForListening(locale: String) async {
        guard #available(macOS 26, *) else { return }
        let normalized = AppleSpeechLocales.normalized(locale)
        guard supportedLocaleIdentifiers.contains(normalized) else { return }
        await Self.prewarm(locale: Locale(identifier: AppleSpeechLocales.speechIdentifier(forBCP47: normalized)))
    }

    @available(macOS 26, *)
    static func prewarm(locale: Locale) async {
        let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return }
        try? await analyzer.prepareToAnalyze(in: PCMBufferDecoder.safeAnalyzerFormat(for: format))
        await analyzer.cancelAndFinishNow()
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

/// Whether the Apple recognizer can serve a language on this Mac right now.
public enum AppleSpeechReadiness: Equatable, Sendable {
    case ready
    /// Supported, but the language model is not installed yet.
    case needsDownload
    /// The system recognizer does not offer this language.
    case languageUnsupported
    /// Apple Speech (SpeechAnalyzer) needs macOS 26.
    case requiresNewerMacOS
    /// The system did not say. Treated as usable: a session reports the real error if there is one.
    case unknown
}

/// What the app asks the system about the Apple language model, so a test can answer without touching it.
public struct AppleSpeechAssets: Sendable {
    public var readiness: @Sendable (_ bcp47: String) async -> AppleSpeechReadiness
    /// Asks the system to download and install the model, the normal way (`AssetInventory`). Only the app's
    /// own explicit moment calls it: when the person picks the Apple voice.
    public var install: @Sendable (_ bcp47: String) async throws -> AppleSpeechReadiness

    public init(readiness: @escaping @Sendable (String) async -> AppleSpeechReadiness,
                install: @escaping @Sendable (String) async throws -> AppleSpeechReadiness) {
        self.readiness = readiness
        self.install = install
    }

    public static let system = AppleSpeechAssets(
        readiness: { await AppleSpeechProvider.readiness(forBCP47: $0) },
        install: { locale in
            guard #available(macOS 26, *) else { return .requiresNewerMacOS }
            _ = try await AppleSpeechProvider.installAssets(forBCP47: locale)
            return await AppleSpeechProvider.readiness(forBCP47: locale)
        })
}

extension AppleSpeechProvider {
    /// Language and model state of the system recognizer for a locale.
    public static func readiness(forBCP47 locale: String) async -> AppleSpeechReadiness {
        guard #available(macOS 26, *) else { return .requiresNewerMacOS }
        switch await assetStatus(forBCP47: locale) {
        case .installed: return .ready
        case .needsDownload: return .needsDownload
        case .unsupported: return .languageUnsupported
        case .unknown: return .unknown
        }
    }
}

/// Turns `SpeechTranscriber` results into the utterance-wide text the rest of the app expects.
///
/// Each result covers a range of audio: a volatile result replaces the range not yet finalized, and a
/// finalized one is appended to the text before it and never changes. Over a pause (about 2.5 s on
/// 20/12/2026) the transcriber finalizes a range in the middle of the utterance, and the next results carry
/// only the new range (" crie uma nova nota"). Published as is, that looked like the end of the speech and
/// wiped every earlier word. This keeps one growing text per utterance: every result becomes a partial of
/// the whole utterance, and the final is emitted once, when the utterance really ends (`finishInput`).
struct AppleTranscriptAccumulator: Sendable {
    private var finalized = ""
    private var volatile = ""
    /// The words of the same two parts, in seconds from the start of the utterance.
    private var finalizedWords: [Range<Double>] = []
    private var volatileWords: [Range<Double>] = []

    /// When each word of ``current`` starts, and then when the last one ends.
    var wordMarks: [Double] {
        let words = finalizedWords + volatileWords
        return words.map(\.lowerBound) + (words.last.map { [$0.upperBound] } ?? [])
    }

    /// The whole utterance so far after `text` (one result's range) arrives.
    mutating func ingest(_ text: String, isFinal: Bool, words: [Range<Double>] = []) -> String {
        if isFinal {
            finalized = Self.join(finalized, text)
            finalizedWords += words
            volatile = ""
            volatileWords = []
        } else {
            volatile = text
            volatileWords = words
        }
        return current
    }

    /// Seconds a word is taken to last at most: these, and as many more for each letter. Measured with voices whose pauses
    /// were known: "no" took 0.4, "confirmar" 0.8 and "Versailles" 0.9.
    private static let shortestWord = 0.2
    private static let letter = 0.08

    /// When a word was said, from the range the transcriber gives it. The range begins where the word before ended, with
    /// the pause between them, so its end is what can be trusted: taken as it is, a pause before "não" would seem to come
    /// after it. With a mark after the word the silence that made the mark is in the range too, and a volatile result has
    /// one range for all its words: of those only the start is known. Nil for a mark alone, which is no word.
    static func word(_ text: String, from start: Double, to end: Double) -> Range<Double>? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let letters = text.count { $0.isLetter || $0.isNumber }
        guard start.isFinite, end.isFinite, letters > 0 else { return nil }
        let end = max(start, end)
        if text.last?.isPunctuation == true || text.contains(where: \.isWhitespace) { return start..<end }
        return max(start, end - shortestWord - Double(letters) * letter)..<end
    }

    /// Finalized text plus the volatile range, trimmed.
    var current: String {
        Self.join(finalized, volatile).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    mutating func reset() {
        finalized = ""
        volatile = ""
        finalizedWords = []
        volatileWords = []
    }

    private static func join(_ head: String, _ tail: String) -> String {
        guard !head.isEmpty, !tail.isEmpty else { return head + tail }
        // The transcriber starts a later range with its own space (" crie"); add one only when it does not.
        if head.last?.isWhitespace == true || tail.first?.isWhitespace == true { return head + tail }
        return head + " " + tail
    }
}
