/// Moving the media by the progress bar's own steps (its increment, or an arrow key), when no click can reach the place
/// asked for. The size of a step is not known before the first one: it is read from the bar.
enum ProgressBarSteps {
    /// The most steps one request sends, the first included.
    static let most = 12
    /// Farther than this, in seconds, the bar is clicked at its nearest free place first.
    static let far = 60

    enum Next: Equatable {
        /// So many more in the same direction, all at once; zero: it is there.
        case go(Int)
        /// The first step went past what was asked, or the way is too long: it is taken back.
        case takeBack
    }

    /// How far one step went. The media goes on playing meanwhile, so a reading may be a second off the usual steps.
    /// Nil: it did not move, or not more than it does by itself.
    static func size(from start: Int, to now: Int, forward: Bool) -> Int? {
        let moved = forward ? now - start : start - now
        guard moved >= 2 else { return nil }
        return [5, 10, 15, 30].first { abs($0 - moved) <= 1 } ?? moved
    }

    static func next(at now: Int, goal: Int, step: Int, forward: Bool) -> Next {
        // A second of the media playing on is not going past.
        let left = (forward ? goal - now : now - goal) + 1
        if left < 0 { return .takeBack }
        let steps = left / max(step, 1)
        return steps < most ? .go(steps) : .takeBack
    }
}
