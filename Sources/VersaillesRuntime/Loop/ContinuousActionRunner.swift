import Foundation
import VersaillesCore

/// One step repeated until the person stops it ("continua rolando pra baixo até eu falar pare", "keep scrolling
/// down until I say stop").
///
/// The loop ends on the first of: a stop phrase heard by the stop-only microphone, that microphone lost for good,
/// the kill switch (Esc, the person's own mouse or keyboard), the screen left unchanged by `unchangedStepsToStop`
/// steps in a row (the end of the page), or `timeLimit`. "role para cima" / "desce" heard by the same microphone turns a scroll round
/// without ending it (`turned(up:)`).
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

    /// The same scroll the other way: `up` scrolls up (a positive `dy`), as in the grammar. Nil for a step that is
    /// not a vertical scroll, which has no direction to turn.
    public func turned(up: Bool) -> Action? {
        guard case let .scroll(target, dx, dy) = action, dy != 0 else { return nil }
        return .scroll(target: target, dx: dx, dy: up ? abs(dy) : -abs(dy))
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
    /// The stop-only microphone was open and stopped hearing, and did not come back: nobody would hear "pare".
    case listeningLost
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
    /// The words the pill shows ("Rolando… diga pare", or how to stop with the keyboard when nothing listens).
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

    /// The pill while a continuous scroll runs and no microphone could open: one Esc stops it.
    public static func continuousScrollingUnheard(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages) ? "Rolando… aperte Esc para parar" : "Scrolling… press Esc to stop"
    }

    /// The scroll ended because the microphone that waits for "pare" stopped hearing.
    public static func continuousListeningLost(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        isPortuguese(preferredLanguages)
            ? "Parei de rolar: a escuta caiu e eu não ouviria você dizer pare."
            : "I stopped scrolling: listening failed, so I would not hear you say stop."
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
    ///   - step: runs one step, the one given (the request's own, or the same scroll turned round), and reports
    ///     what it did.
    ///   - commands: what the stop-only microphone heard. A stop ends the loop; a direction turns a scroll for the
    ///     next steps.
    ///   - listening: whether somebody hears those commands. When true, the end of `commands` is the microphone lost
    ///     and ends the loop; when false (no microphone could open), the loop is left to its other limits.
    ///   - turned: told when a direction heard turned the scroll (for the log and the pill).
    func run(
        _ request: ContinuousActionRequest,
        step: @escaping @Sendable (Action) async -> ContinuousStepOutcome,
        commands: AsyncStream<ContinuousVoiceCommand>,
        listening: Bool = false,
        turned: (@Sendable (Bool) -> Void)? = nil
    ) async -> ContinuousStopReason {
        let deadline = clock.now().advanced(by: request.timeLimit)
        let current = CurrentContinuousAction(request.action)
        return await withTaskGroup(of: ContinuousStopReason?.self) { group in
            group.addTask {
                for await command in commands {
                    switch command {
                    case .stop:
                        return .stopPhrase
                    case let .direction(up):
                        guard let action = request.turned(up: up) else { continue }
                        if await current.replace(with: action) { turned?(up) }
                    case .answer:
                        continue
                    }
                }
                return listening ? .listeningLost : nil
            }
            group.addTask {
                await loop(request, current: current, deadline: deadline, step: step)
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

    /// The same loop with only stop phrases to hear (`stopHeard` yields once per stop).
    func run(
        _ request: ContinuousActionRequest,
        step: @escaping @Sendable () async -> ContinuousStepOutcome,
        stopHeard: AsyncStream<Void>
    ) async -> ContinuousStopReason {
        let (commands, continuation) = AsyncStream.makeStream(of: ContinuousVoiceCommand.self)
        let relay = Task {
            for await _ in stopHeard { continuation.yield(.stop) }
            continuation.finish()
        }
        defer { relay.cancel() }
        return await run(request, step: { _ in await step() }, commands: commands)
    }

    private func loop(
        _ request: ContinuousActionRequest,
        current: CurrentContinuousAction,
        deadline: ContinuousClock.Instant,
        step: @Sendable (Action) async -> ContinuousStepOutcome
    ) async -> ContinuousStopReason {
        var unchangedInARow = 0
        var lastAction = request.action
        while true {
            if Task.isCancelled { return .interrupted }
            if clock.now() >= deadline { return .timeLimit }
            let action = await current.action
            // A turned scroll starts over from where the page is: the end of the page it left is no end now.
            if action != lastAction { unchangedInARow = 0 }
            lastAction = action
            switch await step(action) {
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

/// The step a loop repeats now: the request's own until a direction heard turns it.
private actor CurrentContinuousAction {
    private(set) var action: Action

    init(_ action: Action) {
        self.action = action
    }

    /// Whether `action` is a change.
    func replace(with action: Action) -> Bool {
        guard action != self.action else { return false }
        self.action = action
        return true
    }
}
