/// How long an answer stays: enough to read it, stopped while the pointer is over the pill.
struct AnswerReadingTime {
    /// 3 s and 60 ms a letter, up to 12 s.
    static func total(characters: Int) -> Duration { min(.seconds(12), .seconds(3) + .milliseconds(60) * characters) }
    /// What is left at least once the pointer goes away: the pill never leaves under a hand still moving.
    static let afterPointer: Duration = .milliseconds(1500)
    /// "De nada!": seen at a glance.
    static let courtesy: Duration = .milliseconds(1500)

    private let total: Duration
    private var left: Duration
    /// Since when it counts; nil while the pointer holds it.
    private var since: ContinuousClock.Instant?

    init(characters: Int = 0, now: ContinuousClock.Instant = .now) {
        self.init(lasting: Self.total(characters: characters), now: now)
    }

    init(lasting total: Duration, now: ContinuousClock.Instant = .now) {
        self.total = total
        left = total
        since = now
    }

    mutating func pause(now: ContinuousClock.Instant = .now) {
        guard let since else { return }
        left -= since.duration(to: now)
        self.since = nil
    }

    mutating func resume(now: ContinuousClock.Instant = .now) {
        guard since == nil else { return }
        left = max(left, Self.afterPointer)
        since = now
    }

    mutating func restart(now: ContinuousClock.Instant = .now) {
        left = total
        if since != nil { since = now }
    }

    /// Nil while the pointer holds it.
    func remaining(now: ContinuousClock.Instant = .now) -> Duration? {
        since.map { max(.zero, left - $0.duration(to: now)) }
    }
}
