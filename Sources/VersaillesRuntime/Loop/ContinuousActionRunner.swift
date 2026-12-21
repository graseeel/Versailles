import Foundation
import VersaillesCore

/// One step repeated until the person stops it ("continua rolando pra baixo até eu falar pare", "keep scrolling
/// down until I say stop").
///
/// The loop ends on the first of: a stop phrase heard by the stop-only microphone, the kill switch (Esc, the
/// person's own mouse or keyboard), the screen left unchanged by `unchangedStepsToStop` steps in a row (the end
/// of the page), or `timeLimit`.
public struct ContinuousActionRequest: Hashable, Sendable {
    /// Distance of one scroll step, in points. As in the grammar, a negative `dy` scrolls down.
    public static let scrollStepDistance: Double = 300
    /// Pause between two steps.
    public static let defaultStepInterval: Duration = .milliseconds(500)
    /// The longest a loop runs, and the longest the stop-only microphone stays open.
    public static let defaultTimeLimit: Duration = .seconds(60)
    /// Steps in a row that leave the screen as it was before the loop takes it for the end of the content.
    public static let defaultUnchangedStepsToStop = 2

    /// The step repeated, the same on every round.
    public var action: Action
    public var stepInterval: Duration
    public var timeLimit: Duration
    public var unchangedStepsToStop: Int

    public init(
        action: Action,
        stepInterval: Duration = ContinuousActionRequest.defaultStepInterval,
        timeLimit: Duration = ContinuousActionRequest.defaultTimeLimit,
        unchangedStepsToStop: Int = ContinuousActionRequest.defaultUnchangedStepsToStop
    ) {
        self.action = action
        self.stepInterval = max(stepInterval, .zero)
        // Never past the limit the owner set, whatever a caller asks for.
        self.timeLimit = min(max(timeLimit, .zero), Self.defaultTimeLimit)
        self.unchangedStepsToStop = max(1, unchangedStepsToStop)
    }

    /// The loop a screen command asks for; nil for every command that is not continuous.
    public init?(intent: ScreenIntent) {
        guard case let .scrollContinuously(up) = intent else { return nil }
        self.init(action: .scroll(target: .focused, dx: 0, dy: up ? Self.scrollStepDistance : -Self.scrollStepDistance))
    }
}

/// Why a continuous loop ended (one log tag each).
public enum ContinuousStopReason: String, Hashable, Sendable, CaseIterable {
    /// The stop-only microphone heard a stop phrase.
    case stopPhrase
    /// The turn was cancelled: Esc, the person's mouse or keyboard, a new request, the session closing.
    case interrupted
    /// The screen did not change for `unchangedStepsToStop` steps in a row.
    case endOfContent
    /// `timeLimit` passed.
    case timeLimit
    /// A step was refused or failed; the loop never retries it.
    case stepFailed
}

/// What one step of the loop did.
public enum ContinuousStepOutcome: Hashable, Sendable {
    /// The step ran; `screenChanged` says whether the screen after it differs from the one before.
    case done(screenChanged: Bool)
    /// The step did not run or did not finish (refused, failed, interrupted): the loop ends.
    case stopped
}

/// Whether a step changed the screen, from the observations before and after it.
public enum ContinuousScreenChange {
    /// The image's own change ratio when the observer measured one; otherwise what the accessibility tree shows
    /// (roles, names, values and frames, never element ids or capture times, which change on every reading).
    /// Unknown counts as changed: the loop never stops early on a guess.
    public static func changed(before: ObservationUpdate?, after: ObservationUpdate?) -> Bool {
        guard let after else { return true }
        if let ratio = after.changeRatio { return ratio > 0 }
        guard let before else { return true }
        return fingerprint(before.snapshot) != fingerprint(after.snapshot)
    }

    static func fingerprint(_ snapshot: AccessibilitySnapshot) -> Int {
        var hasher = Hasher()
        hasher.combine(snapshot.app.bundleID)
        hasher.combine(snapshot.app.pid)
        hasher.combine(snapshot.windowTitle)
        hasher.combine(snapshot.elements.count)
        for element in snapshot.elements {
            hasher.combine(element.rawRole)
            hasher.combine(element.title)
            hasher.combine(element.label)
            hasher.combine(element.value)
            hasher.combine(element.frame)
        }
        return hasher.finalize()
    }
}

/// What the pill and the app shell can read about a continuous loop while it runs.
public struct ContinuousRunStatus: Hashable, Sendable {
    /// The repeated step.
    public var action: Action
    /// The words the pill shows ("Rolando… diga pare").
    public var detail: String
    /// Whether the stop-only microphone is open.
    public var listeningForStop: Bool
    /// Steps run so far.
    public var stepsRun: Int

    public init(action: Action, detail: String, listeningForStop: Bool, stepsRun: Int = 0) {
        self.action = action
        self.detail = detail
        self.listeningForStop = listeningForStop
        self.stepsRun = stepsRun
    }
}

extension SpokenMessages {
    /// The pill while a continuous scroll runs.
    public static func continuousScrolling(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Rolando… diga pare" : "Scrolling… say stop"
    }
}

/// Repeats one step at a fixed pace until something ends the loop (`ContinuousStopReason`).
///
/// Pure scheduling: the step itself (gate, executor, re-observation) is the caller's, and so is the microphone.
/// Every wait is on `clock`, so tests move time by hand. Only one step runs at a time, and never two loops: the
/// caller runs this inside its turn, and a new turn cancels the old one first.
struct ContinuousActionRunner: Sendable {
    let clock: TextModelWaitClock

    init(clock: TextModelWaitClock = .continuous) {
        self.clock = clock
    }

    /// Runs `request` until it ends, and says why.
    ///
    /// - Parameters:
    ///   - step: runs one step and reports what it did.
    ///   - stopHeard: yields when a stop phrase is heard. A stream that finishes without yielding (no microphone)
    ///     leaves the loop to its other limits.
    func run(
        _ request: ContinuousActionRequest,
        step: @escaping @Sendable () async -> ContinuousStepOutcome,
        stopHeard: AsyncStream<Void>
    ) async -> ContinuousStopReason {
        let deadline = clock.now().advanced(by: request.timeLimit)
        return await withTaskGroup(of: ContinuousStopReason?.self) { group in
            group.addTask {
                for await _ in stopHeard { return .stopPhrase }
                return nil
            }
            group.addTask {
                await loop(request, deadline: deadline, step: step)
            }
            var reason = ContinuousStopReason.interrupted
            while let next = await group.next() {
                guard let next else { continue }
                reason = next
                break
            }
            group.cancelAll()
            // Cancelled from outside while the other child was ending: the turn's cancellation is the cause.
            return Task.isCancelled ? .interrupted : reason
        }
    }

    private func loop(
        _ request: ContinuousActionRequest,
        deadline: ContinuousClock.Instant,
        step: @Sendable () async -> ContinuousStepOutcome
    ) async -> ContinuousStopReason {
        var unchangedInARow = 0
        while true {
            if Task.isCancelled { return .interrupted }
            if clock.now() >= deadline { return .timeLimit }
            switch await step() {
            case .stopped:
                return Task.isCancelled ? .interrupted : .stepFailed
            case let .done(screenChanged):
                unchangedInARow = screenChanged ? 0 : unchangedInARow + 1
                if unchangedInARow >= request.unchangedStepsToStop { return .endOfContent }
            }
            let next = clock.now().advanced(by: request.stepInterval)
            do {
                try await clock.sleep(next < deadline ? next : deadline)
            } catch {
                return .interrupted
            }
        }
    }
}
