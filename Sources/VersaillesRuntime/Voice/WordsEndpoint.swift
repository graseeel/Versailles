import Foundation
import VersaillesCore

/// The end of an utterance as its words tell it, for when the level of the microphone cannot: music keeps it up after the
/// person stopped, and a voice under the fixed floor never brings it up.
///
/// All times are audio time (what the chunks carry), so the outcome does not depend on how loaded the Mac is.
struct WordsEndpoint: Sendable {
    /// From the mark of a pause to the end, for a voice under the floor: about the silence that ends a normal one.
    static let afterPauseOfLowVoice: Duration = .milliseconds(600)
    /// The same with sound behind. The words had already stood still when the mark came.
    static let afterPauseOverSound: Duration = .milliseconds(400)
    /// The sentence visibly goes on: whoever is thinking gets this much more, and the utterance still ends.
    static let afterPauseMidSentence: Duration = .milliseconds(1_200)
    /// A recognizer that marks no pause: its words, unchanged for this long. Its partials come about a second apart.
    static let unmarked: Duration = .milliseconds(1_500)
    static let unmarkedMidSentence: Duration = .milliseconds(2_500)

    private let marksPauses: Bool
    private var words: [String] = []
    private var isMarked = false
    private var isComplete = false
    /// Audio since the words last changed or the pause was marked.
    private var standing: Duration = .zero
    /// The same, silences included: what comes and goes behind (a television, somebody typing) is no news of the person.
    private var unchanged: Duration = .zero
    /// `unchanged` when the person may have gone on after a pause: their next words take about a second to be written. Any
    /// sound tells after a silence that began with the last words; later ("er…", and a pause), only one as loud as they are.
    private var backAt: Duration?
    private var silentAt: Duration?
    private static let withTheLastWords: Duration = .milliseconds(500)
    private static let lessOnceBack: Duration = .milliseconds(400)
    /// Sound since the first silence. The first syllables of whoever goes on may be low: it takes this much to tell.
    private var soundAfterSilence: Duration = .zero
    private static let toTell: Duration = .milliseconds(300)
    /// The words a silence was already taken back for.
    private var waitedFor: [String]?

    init(marksPauses: Bool) {
        self.marksPauses = marksPauses
    }

    var hasWords: Bool { !words.isEmpty }

    mutating func reset() {
        self = WordsEndpoint(marksPauses: marksPauses)
    }

    mutating func hear(_ transcript: Transcript) {
        guard !transcript.isFinal else { return }
        let heard = TextNormalizer.words(TextNormalizer.normalize(transcript.text))
        guard heard != words || transcript.endsSegment != isMarked else { return }
        if heard != words { isComplete = SpokenSentence.isComplete(transcript.text) }
        words = heard
        isMarked = transcript.endsSegment
        standing = .zero
        unchanged = .zero
        (backAt, silentAt) = (nil, nil)
        soundAfterSilence = .zero
    }

    /// What the microphone hears while the words stand still. `voiceAgain`: sound after a silence, as loud as the person.
    enum Background { case sound, lowVoice, silence, voiceAgain }

    /// Notes `audio` more of the utterance. True when its words ended it. A silence the level can hear is the detector's
    /// to time, never this.
    mutating func ends(after audio: Duration, in background: Background) -> Bool {
        guard hasWords else { return false }
        standing += audio
        if background == .silence {
            silentAt = silentAt ?? unchanged
        } else if let silentAt {
            soundAfterSilence += audio
            if backAt == nil, silentAt <= Self.withTheLastWords || background == .voiceAgain { backAt = unchanged }
        }
        unchanged += audio
        guard background != .silence else {
            // What stood still in the silence says nothing about the sound that comes after it: the person may be back.
            standing = .zero
            return false
        }
        // One that marks pauses may find none in what plays behind.
        guard marksPauses, isMarked else {
            if silentAt != nil, backAt == nil, soundAfterSilence < Self.toTell { return false }
            let limit = isComplete ? Self.unmarked : Self.unmarkedMidSentence
            return unchanged >= max(limit, backAt.map { $0 + limit - Self.lessOnceBack } ?? .zero)
        }
        if !isComplete { return standing >= Self.afterPauseMidSentence }
        return standing >= (background == .lowVoice ? Self.afterPauseOfLowVoice : Self.afterPauseOverSound)
    }

    /// The microphone went silent. True, once for the same words, when they visibly go on: the silence is a pause.
    mutating func areStillComing() -> Bool {
        guard hasWords, !isComplete, waitedFor != words else { return false }
        waitedFor = words
        return true
    }
}
