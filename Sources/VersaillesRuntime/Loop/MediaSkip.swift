import VersaillesCore

/// "Pula 10 segundos" in the hands of a model, which sends keys without knowing how far each goes: where the media was
/// when it took over, so that the request ends as soon as the bar has gone as far as asked.
struct MediaSkip: Sendable {
    private let start: Int
    private let seconds: Int
    private let began: ContinuousClock.Instant
    private let playing: Bool

    /// Nil for any other request, and when the screen does not say where the media is.
    init?(_ transcript: Transcript, on snapshot: AccessibilitySnapshot?, at now: ContinuousClock.Instant, playing: Bool?) {
        guard case let .skip(seconds)? = FastPathEngine().evaluate(
            transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil).intent, seconds != 0,
            let start = ScreenIntentResolver.mediaPosition(in: snapshot) else { return nil }
        (self.start, self.seconds, self.began, self.playing) = (start, seconds, now, playing ?? true)
    }

    /// What the media played by itself meanwhile is not part of the way. A second or two of doubt is left.
    func isDone(on snapshot: AccessibilitySnapshot?, at now: ContinuousClock.Instant) -> Bool {
        guard let position = ScreenIntentResolver.mediaPosition(in: snapshot) else { return false }
        let played = playing ? Int(began.duration(to: now) / .seconds(1)) : 0
        let moved = position - start - played
        return seconds > 0 ? moved >= seconds - 2 : moved <= seconds + 2
    }
}
