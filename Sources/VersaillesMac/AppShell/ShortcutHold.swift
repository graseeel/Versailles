import Foundation

/// Hold the shortcut to talk, tap it to type (product decision of 20/12/2026).
///
/// - Pressing opens the pill and the microphone at once, so the first words are not lost.
/// - Releasing after more than `tapLimit` ends the speech and sends it.
/// - Releasing sooner was a tap: the audio is thrown away and the pill turns into the typing field.
/// - Escape, or another key joining the shortcut, cancels.
/// - Over a question on the screen, a hold answers it and cancels nothing; a tap keeps the plain shortcut action.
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
        case opening(pressedAt: ContinuousClock.Instant, pending: Action)
        case open(pressedAt: ContinuousClock.Instant)
        /// Answering a question. What happens to the pill meanwhile does not change what the release means.
        case answering(pressedAt: ContinuousClock.Instant)
        /// The pill closed while the keys were still down: their release belongs to this hold.
        case closedWhileHeld
    }

    private var phase: Phase = .idle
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
    /// `canAnswer`: a question waits on the screen and can be answered by voice.
    public mutating func press(at now: ContinuousClock.Instant, canHold: Bool, canAnswer: Bool = false) -> Action {
        // A repeated press (a hot key repeating) belongs to the hold already going.
        guard !isHolding else { return .none }
        if canAnswer {
            phase = .answering(pressedAt: now)
            return .answer
        }
        guard canHold else {
            phase = .idle
            return .none
        }
        phase = .opening(pressedAt: now, pending: .none)
        return .open
    }

    /// How long the keys have been down, for the log. Nil when no hold is being prepared or open.
    public func heldFor(at now: ContinuousClock.Instant) -> Duration? {
        switch phase {
        case let .opening(pressedAt, _), let .open(pressedAt), let .answering(pressedAt): pressedAt.duration(to: now)
        case .idle, .closedWhileHeld: nil
        }
    }

    public mutating func release(at now: ContinuousClock.Instant) -> Action {
        switch phase {
        case .idle:
            return .passThrough
        case .closedWhileHeld:
            phase = .idle
            return .none
        case let .opening(pressedAt, pending):
            if pending == .none { phase = .opening(pressedAt: pressedAt, pending: .end(kind(pressedAt, now))) }
            return .none
        case let .open(pressedAt):
            phase = .idle
            return .end(kind(pressedAt, now))
        case let .answering(pressedAt):
            phase = .idle
            return kind(pressedAt, now) == .tap ? .passThrough : .endAnswer
        }
    }

    public mutating func cancel() -> Action {
        switch phase {
        case .idle, .closedWhileHeld:
            phase = .idle
            return .none
        case let .opening(pressedAt, _):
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
        guard case let .opening(pressedAt, pending) = phase else { return .none }
        switch pending {
        case .end:
            phase = .idle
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
        case let .opening(_, pending):
            // Already released: nothing more will come. Otherwise the keys are still down.
            if case .end = pending { phase = .idle } else { phase = .closedWhileHeld }
        case .idle, .answering:
            break
        }
    }

    private func kind(_ pressedAt: ContinuousClock.Instant, _ now: ContinuousClock.Instant) -> Release {
        pressedAt.duration(to: now) <= tapLimit ? .tap : .talk
    }
}
