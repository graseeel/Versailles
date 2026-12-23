import Foundation

/// What the pill of the open window shows of what the microphone hears.
///
/// - **The microphone always answers.** Any voice moves it, so nobody wonders whether it is muted.
/// - **Words, while they may be a request.** After ``patience`` utterances that were none, people are talking to each
///   other: the words stay out of the pill, and only the microphone goes on.
/// - **Why, twice at most.** Short words left alone get their reason for ``readingTime``. Long ones are talk.
public struct OpenWindowHearing: Equatable, Sendable {
    public enum Face: Hashable, Sendable {
        case ready
        case words(String)
        case explanation(String)
    }

    public static let maximumExplanations = 2
    public static let patience = 2
    /// Longer than this, nobody was asking for something in a hurry.
    public static let maximumWordsExplained = 6
    public static let readingTime: Duration = .milliseconds(2_500)
    /// How the microphone looks while words come, which bring no level.
    static let levelOfWords = 0.45

    public private(set) var face = Face.ready
    /// How much the microphone moves, 0...1, in steps: a level that changed nothing to be seen redraws nothing.
    public private(set) var level = 0.0
    private var window: ContinuousClock.Instant?
    private var words = ""
    private var explanations = 0
    private var utterancesSetAside = 0

    public init() {}

    /// The window opened, or came back after words that were no request: then `until` is the same, and so is the count.
    public mutating func windowOpened(until: ContinuousClock.Instant) {
        guard until != window else { return }
        self = Self()
        window = until
    }

    /// `name`: the phrase that calls, for the reason that asks for it. Returns whether a reason began to be shown.
    public mutating func hear(_ hearing: WakeHearing, name: String?,
                              preferredLanguages: [String] = Locale.preferredLanguages) -> Bool {
        switch hearing {
        case .quiet:
            level = 0
            wordsAre("")
        case .voice(let heard):
            level = Self.shown(heard)
            wordsAre("")
        case .words(let text):
            level = Self.levelOfWords
            wordsAre(text)
        case .setAside(let text, let reason):
            level = 0
            let count = text.split(whereSeparator: \.isWhitespace).count
            if count > 0 { utterancesSetAside += 1 }
            wordsAre("")
            guard (1...Self.maximumWordsExplained).contains(count), explanations < Self.maximumExplanations,
                  let line = WakeSettingsText.setAside(reason, name: name, preferredLanguages: preferredLanguages) else { return false }
            explanations += 1
            face = .explanation(line)
            return true
        }
        return false
    }

    /// The reason was on screen for ``readingTime``. What is being said since then takes its place.
    public mutating func explanationRead() {
        guard case .explanation = face else { return }
        face = .ready
        wordsAre(words)
    }

    private mutating func wordsAre(_ text: String) {
        words = utterancesSetAside < Self.patience ? text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if case .explanation = face { return }
        face = words.isEmpty ? .ready : .words(words)
    }

    /// A voice is far below the full scale: 0.01 to 0.15 becomes a movement that can be seen.
    public static func shown(_ level: Float) -> Double {
        guard level.isFinite, level > 0 else { return 0 }
        return (min(1, sqrt(Double(level) * 6)) * 20).rounded() / 20
    }
}
