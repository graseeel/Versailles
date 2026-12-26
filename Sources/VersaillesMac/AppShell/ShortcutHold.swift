import Foundation

/// Where a press of the shortcut is. Hold to talk follows all three; a plain action only `released`.
public enum ShortcutPhase: Equatable, Sendable {
    /// Every key of the shortcut is down.
    case pressed
    /// They are all up again after a press (or the system says so after a release was lost).
    case released
    /// Another key, click or modifier joined in: the keys belonged to something else.
    case cancelled
}

/// Hold the shortcut to talk, tap it to type (product decision of 20/12/2026).
///
/// - Pressing opens the pill and the microphone at once, so the first words are not lost.
/// - Releasing after more than `tapLimit` ends the speech and sends it.
/// - Releasing sooner was a tap: the audio is thrown away and the pill turns into the typing field.
/// - Escape, or another key joining the shortcut, cancels.
/// - Over a question on the screen, a hold answers it and cancels nothing; a tap keeps the plain shortcut action.
/// - Over the typing field with nothing written, a hold listens in its place, and a tap closes it as it always did.
/// - Pressed again while what was said before still becomes text, it cancels nothing: a request leaves the press without
///   effect, an answer lets the next one wait for it.
///
/// Opening takes a moment (permissions, recognizer, session), and the keys can come up before the pill is open:
/// the release is kept and applied when it opens. A press that began a hold also owns its release when the pill
/// already closed (Escape, an error): that release does nothing, instead of reaching the plain shortcut action.
/// Pure and clock-free, so the timing cases are tested without a keyboard.
public struct ShortcutHold: Sendable {
    public enum Release: Equatable, Sendable { case tap, talk }

    public enum Action: Equatable, Sendable {
        /// Nothing to do now.
        case none
        /// Open the pill in hold mode, microphone first.
        case open
        /// End the hold that is open: as a tap (typing) or as talk (send the speech).
        case end(Release)
        /// Close the hold quietly, audio discarded.
        case cancel
        /// Listen to the answer to the question on the screen.
        case answer
        /// The answer was said: hand it over.
        case endAnswer
        /// Another key joined while answering: forget what was said, the question stays.
        case dropAnswer
        /// The press did not start a hold: the release is the plain shortcut action (toggle, close, stop).
        case passThrough
    }

    /// The brief's starting value. The only real hold logged so far lasted 27.8 s; no tap was measured yet.
    /// Every release now logs its duration (`hold released after …`), so the first test on the real keyboard
    /// tells whether a deliberate tap stays well under this.
    public static let tapLimit: Duration = .milliseconds(300)

    private enum Phase: Equatable {
        case idle
        /// The pill is being prepared. A release or cancel that came meanwhile waits for it.
        /// `again`: pressed again after that release, and still down.
        case opening(pressedAt: ContinuousClock.Instant, pending: Action, again: Bool = false)
        case open(pressedAt: ContinuousClock.Instant)
        /// Answering a question. What happens to the pill meanwhile does not change what the release means.
        /// `waits`: for the answer before it, which a tap must not cancel.
        case answering(pressedAt: ContinuousClock.Instant, waits: Bool)
        /// The pill closed while the keys were still down, or the press had no effect: their release does nothing.
        case closedWhileHeld
    }

    private var phase: Phase = .idle
    /// The press took the place of a typing field: a tap leaves nothing on the screen.
    private var tapCloses = false
    private let tapLimit: Duration

    public init(tapLimit: Duration = ShortcutHold.tapLimit) {
        self.tapLimit = tapLimit
    }

    /// A hold is being prepared or is open.
    public var isHolding: Bool {
        switch phase {
        case .opening, .open, .answering: true
        case .idle, .closedWhileHeld: false
        }
    }

    /// `canHold` is false when the press must keep its old meaning (no voice, a run or a pill already going).
    /// `tapCloses`: the press is over a typing field with nothing written.
    /// `canAnswer`: a question waits on the screen and can be answered by voice.
    /// `requestWaits`, `answerWaits`: the request, or the answer, said before still becomes text. Asked at the press: the
    /// text may come with the keys down.
    public mutating func press(at now: ContinuousClock.Instant, canHold: Bool, tapCloses: Bool = false, canAnswer: Bool = false,
                               requestWaits: Bool = false, answerWaits: Bool = false) -> Action {
        if case let .opening(pressedAt, .end(.talk), _) = phase {
            phase = .opening(pressedAt: pressedAt, pending: .end(.talk), again: true)
        }
        // A repeated press (a hot key repeating) belongs to the hold already going.
        guard !isHolding else { return .none }
        // Before a question: answering it closes the microphone of the request.
        if requestWaits {
            phase = .closedWhileHeld
            return .none
        }
        if canAnswer {
            phase = .answering(pressedAt: now, waits: answerWaits)
            return .answer
        }
        guard canHold else {
            phase = .idle
            return .none
        }
        phase = .opening(pressedAt: now, pending: .none)
        self.tapCloses = tapCloses
        return .open
    }

    /// Somebody else took the press: neither it nor its release does anything.
    public mutating func pressedForNothing() {
        phase = .closedWhileHeld
    }

    /// Called off while it opened: there is no pill to open any more.
    public var isCalledOff: Bool {
        if case .opening(_, .cancel, _) = phase { true } else { false }
    }

    /// How long the keys have been down. Nil when no hold is being prepared or open, or it was let go already.
    public func heldFor(at now: ContinuousClock.Instant) -> Duration? {
        switch phase {
        case let .opening(pressedAt, .none, _), let .open(pressedAt), let .answering(pressedAt, _): pressedAt.duration(to: now)
        case .idle, .closedWhileHeld, .opening: nil
        }
    }

    public mutating func release(at now: ContinuousClock.Instant) -> Action {
        switch phase {
        case .idle:
            return .passThrough
        case .closedWhileHeld:
            phase = .idle
            return .none
        case let .opening(pressedAt, pending, _):
            phase = .opening(pressedAt: pressedAt, pending: pending == .none ? ending(pressedAt, now) : pending)
            return .none
        case let .open(pressedAt):
            phase = .idle
            return ending(pressedAt, now)
        case let .answering(pressedAt, waits):
            phase = .idle
            return kind(pressedAt, now) == .talk ? .endAnswer : waits ? .dropAnswer : .passThrough
        }
    }

    public mutating func cancel() -> Action {
        switch phase {
        case .idle, .closedWhileHeld:
            phase = .idle
            return .none
        // Another key with the second press: the request before it goes on.
        case let .opening(pressedAt, pending, true):
            phase = .opening(pressedAt: pressedAt, pending: pending)
            return .none
        case let .opening(pressedAt, _, false):
            phase = .opening(pressedAt: pressedAt, pending: .cancel)
            return .none
        case .open:
            phase = .closedWhileHeld
            return .cancel
        case .answering:
            phase = .closedWhileHeld
            return .dropAnswer
        }
    }

    /// The pill is open. Returns what came in while it opened: an end or a cancel to apply right away.
    public mutating func opened() -> Action {
        guard case let .opening(pressedAt, pending, again) = phase else { return .none }
        switch pending {
        case .end:
            phase = again ? .closedWhileHeld : .idle
        case .cancel:
            phase = .idle
        default:
            phase = .open(pressedAt: pressedAt)
        }
        return pending
    }

    /// The pill closed or could not open (Escape, an error, a discarded preparation). Idempotent: several paths
    /// may report the same close, and a second report must not hand the coming release to the plain action.
    public mutating func closed() {
        switch phase {
        case .open, .closedWhileHeld:
            phase = .closedWhileHeld
        case let .opening(_, pending, again):
            // Already released: nothing more will come. Otherwise the keys are still down.
            if case .end = pending, !again { phase = .idle } else { phase = .closedWhileHeld }
        case .idle, .answering:
            break
        }
    }

    private func ending(_ pressedAt: ContinuousClock.Instant, _ now: ContinuousClock.Instant) -> Action {
        let kind = kind(pressedAt, now)
        return kind == .tap && tapCloses ? .cancel : .end(kind)
    }

    private func kind(_ pressedAt: ContinuousClock.Instant, _ now: ContinuousClock.Instant) -> Release {
        pressedAt.duration(to: now) <= tapLimit ? .tap : .talk
    }
}
