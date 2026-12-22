import Foundation

/// When the words being heard began to be said, told by the voice events of whoever holds the microphone. A yes that began
/// before a question was on the screen answers something else.
struct SpeechStart {
    typealias Instant = ContinuousClock.Instant
    /// A voice is only told apart from a noise after it has lasted a little.
    static let recognitionOfAVoice: Duration = .milliseconds(300)
    /// The first words come at most this long after they are said: a sound from before that was a noise.
    static let slowestWords: Duration = .seconds(2)
    /// Nothing heard for this long: what was being said is over, even if nobody said so.
    static let forgotten: Duration = .seconds(5)

    private(set) var began: Instant?
    private var hasWords = false
    private var last: Instant?

    mutating func heardVoice(at now: Instant) {
        forgetOld(at: now)
        if !hasWords { began = now - Self.recognitionOfAVoice }
        last = now
    }

    mutating func heardWords(at now: Instant) {
        forgetOld(at: now)
        if !hasWords { began = began.map { max($0, now - Self.slowestWords) } ?? now }
        hasWords = true
        last = now
    }

    /// The utterance is over: when it began, and the next one starts afresh.
    mutating func end() -> Instant? {
        defer { self = SpeechStart() }
        return began
    }

    private mutating func forgetOld(at now: Instant) {
        if let last, now - last > Self.forgotten { self = SpeechStart() }
    }
}
