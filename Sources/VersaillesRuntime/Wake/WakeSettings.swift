import Foundation

/// How forgiving the wake phrase check is with recognizer mistakes in the name.
public enum WakeSensitivity: String, CaseIterable, Hashable, Codable, Sendable {
    /// Only the phrase as written (case and accents ignored).
    case strict
    /// Also the usual recognizer spellings of the name (the default).
    case balanced
    /// Also spellings a little further from the name. More false wakes in a noisy room.
    case lenient
}

/// Why a phrase typed in Ajustes cannot be a wake phrase.
public enum WakePhraseProblem: String, Hashable, Sendable {
    /// Nothing left after trimming spaces and punctuation.
    case empty
    /// Longer than ``WakeSettings/maximumPhraseLength`` characters.
    case tooLong
    /// More than ``WakeSettings/maximumPhraseWords`` words.
    case tooManyWords
    /// No word of at least ``WakeSettings/minimumNameLetters`` letters: a phrase made only of
    /// short words ("oi", "ok") would wake on ordinary speech.
    case noNameWord
    /// The list already has this phrase (case and accents ignored).
    case duplicate
}

/// The "Acionar pela voz" preferences: whether the app listens for its name while idle, which
/// phrases wake it, and how long the microphone stays open after a request.
///
/// Stored in `UserDefaults`, like ``VoiceInputSettings``, under the `Versailles.wake.*` keys.
/// The phrases are data, not code: the suggested phrases below are only the value the list
/// starts with, chosen by the system language, and the person may edit, add or remove any of
/// them. Every other part of the app reads the phrases from here.
///
/// Off by default: listening for the name keeps the microphone on (macOS shows the orange dot),
/// so the person turns it on knowingly.
public struct WakeSettings: Hashable, Sendable {
    // MARK: Keys

    public static let enabledKey = "Versailles.wake.enabled"
    public static let phrasesKey = "Versailles.wake.phrases"
    public static let followUpEnabledKey = "Versailles.wake.followUpEnabled"
    public static let followUpSecondsKey = "Versailles.wake.followUpSeconds"
    public static let sensitivityKey = "Versailles.wake.sensitivity"

    // MARK: Defaults and limits

    /// Listening for the name starts off.
    public static let defaultEnabled = false
    /// The open-microphone window after a request starts on.
    public static let defaultFollowUpEnabled = true
    /// About a minute, so the person can keep talking without saying the name again.
    public static let defaultFollowUpSeconds = 60
    public static let followUpSecondsRange: ClosedRange<Int> = 10...300
    public static let defaultSensitivity = WakeSensitivity.balanced

    public static let maximumPhrases = 8
    public static let maximumPhraseLength = 40
    public static let maximumPhraseWords = 4
    public static let minimumNameLetters = 4

    /// The phrases the list starts with, by language. The only place they are written.
    /// An unknown language gets the English list.
    static let suggestedPhrasesByLanguage: [String: [String]] = [
        "pt": ["Versailles", "Oi Versailles"],
        "en": ["Versailles", "Hey Versailles"],
    ]

    /// The suggested phrases for the system language: the initial value of the list.
    public static func suggestedPhrases(preferredLanguages: [String] = Locale.preferredLanguages) -> [String] {
        let code = languageCode(preferredLanguages)
        return suggestedPhrasesByLanguage[code] ?? suggestedPhrasesByLanguage["en"] ?? []
    }

    /// The recognizer locale for the wake check: the speech language, since the request may come in the same breath.
    public static func recognizerLocale(
        language: SpeechLanguage = .current(), preferredLanguages: [String] = Locale.preferredLanguages,
        region: String? = Locale.current.region?.identifier
    ) -> String {
        language.locale(preferredLanguages: preferredLanguages, region: region)
    }

    static func languageCode(_ preferredLanguages: [String]) -> String {
        let first = preferredLanguages.first?.lowercased() ?? "en"
        return first.hasPrefix("pt") ? "pt" : "en"
    }

    // MARK: Values

    /// Whether the app listens for its name while idle.
    public var isEnabled: Bool
    /// The wake phrases, already cleaned (see ``sanitized(_:)``).
    public private(set) var phrases: [String]
    /// Whether the microphone stays open for a while after each request.
    public var followUpEnabled: Bool
    /// How long the microphone stays open after a request, in seconds.
    public private(set) var followUpSeconds: Int
    public var sensitivity: WakeSensitivity

    public init(
        isEnabled: Bool = WakeSettings.defaultEnabled,
        phrases: [String]? = nil,
        followUpEnabled: Bool = WakeSettings.defaultFollowUpEnabled,
        followUpSeconds: Int = WakeSettings.defaultFollowUpSeconds,
        sensitivity: WakeSensitivity = WakeSettings.defaultSensitivity,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) {
        self.isEnabled = isEnabled
        self.phrases = Self.sanitized(phrases ?? Self.suggestedPhrases(preferredLanguages: preferredLanguages))
        self.followUpEnabled = followUpEnabled
        self.followUpSeconds = Self.clampedFollowUpSeconds(followUpSeconds)
        self.sensitivity = sensitivity
    }

    /// Replaces the phrase list, dropping the entries ``problem(with:in:)`` rejects.
    public mutating func setPhrases(_ newPhrases: [String]) {
        phrases = Self.sanitized(newPhrases)
    }

    public mutating func setFollowUpSeconds(_ seconds: Int) {
        followUpSeconds = Self.clampedFollowUpSeconds(seconds)
    }

    /// Whether anything should listen: on, with at least one phrase.
    public var isActive: Bool { isEnabled && !phrases.isEmpty }

    /// The open window length, or `nil` when the window is off.
    public var followUpDuration: Duration? {
        followUpEnabled ? .seconds(followUpSeconds) : nil
    }

    /// How long a listening asked for by hand ("Ativar escuta") lasts after the last request: the open window's
    /// time, whether or not the window itself is on.
    public var listeningDuration: Duration { .seconds(followUpSeconds) }

    // MARK: Phrase validation

    /// Why `phrase` cannot join `existing`, or `nil` when it can. Ajustes shows the reason.
    public static func problem(with phrase: String, in existing: [String] = []) -> WakePhraseProblem? {
        let cleaned = cleaned(phrase)
        if cleaned.isEmpty { return .empty }
        if cleaned.count > maximumPhraseLength { return .tooLong }
        let words = WakeText.tokens(in: cleaned).map(\.normalized)
        if words.isEmpty { return .empty }
        if words.count > maximumPhraseWords { return .tooManyWords }
        if !words.contains(where: { $0.count >= minimumNameLetters }) { return .noNameWord }
        let key = words.joined(separator: " ")
        let existingKeys = existing.map { WakeText.tokens(in: $0).map(\.normalized).joined(separator: " ") }
        if existingKeys.contains(key) { return .duplicate }
        return nil
    }

    /// Trims, collapses spaces and drops invalid or repeated phrases, keeping the order and at
    /// most ``maximumPhrases`` entries.
    public static func sanitized(_ list: [String]) -> [String] {
        var kept: [String] = []
        for phrase in list where kept.count < maximumPhrases {
            if problem(with: phrase, in: kept) == nil {
                kept.append(cleaned(phrase))
            }
        }
        return kept
    }

    static func cleaned(_ phrase: String) -> String {
        let edges = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters).union(.symbols)
        return phrase
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: edges)
    }

    static func clampedFollowUpSeconds(_ seconds: Int) -> Int {
        min(followUpSecondsRange.upperBound, max(followUpSecondsRange.lowerBound, seconds))
    }

    // MARK: Persistence

    /// Reads the saved choices; anything missing or unreadable falls back to its default.
    /// A list never saved starts as the suggested phrases for the system language.
    public static func load(
        from defaults: UserDefaults = .standard,
        preferredLanguages: [String] = Locale.preferredLanguages
    ) -> WakeSettings {
        // `object(forKey:)`, not `bool(forKey:)`: a missing key must read as the default.
        let enabled = defaults.object(forKey: enabledKey) as? Bool ?? defaultEnabled
        let phrases = defaults.object(forKey: phrasesKey) as? [String]
        let followUp = defaults.object(forKey: followUpEnabledKey) as? Bool ?? defaultFollowUpEnabled
        let seconds = defaults.object(forKey: followUpSecondsKey) as? Int ?? defaultFollowUpSeconds
        let sensitivity = (defaults.string(forKey: sensitivityKey)).flatMap(WakeSensitivity.init(rawValue:))
            ?? defaultSensitivity
        return WakeSettings(
            isEnabled: enabled,
            phrases: phrases,
            followUpEnabled: followUp,
            followUpSeconds: seconds,
            sensitivity: sensitivity,
            preferredLanguages: preferredLanguages
        )
    }

    /// Saves every choice, the phrase list included, so a later change of system language does
    /// not replace phrases the person already has.
    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(isEnabled, forKey: Self.enabledKey)
        defaults.set(phrases, forKey: Self.phrasesKey)
        defaults.set(followUpEnabled, forKey: Self.followUpEnabledKey)
        defaults.set(followUpSeconds, forKey: Self.followUpSecondsKey)
        defaults.set(sensitivity.rawValue, forKey: Self.sensitivityKey)
    }
}
