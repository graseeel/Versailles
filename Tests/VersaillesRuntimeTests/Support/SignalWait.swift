import Foundation

/// How long a Runtime test waits for something that must happen (an event, a state, a call).
///
/// It is only a ceiling: the wait ends as soon as the condition holds. A CI machine can stall for seconds (all
/// cooperative threads busy with other tests), so there the ceiling is high; the checks after the wait do not
/// change. A wait that expects NOTHING to happen is a window, not a ceiling, and keeps its own short time.
enum SignalWait {
    /// `CI` or `GITHUB_ACTIONS` defined (same rule as `TestEnvironment` in the Mac tests).
    static let onCI: Bool = {
        let environment = ProcessInfo.processInfo.environment
        return environment["CI"] != nil || environment["GITHUB_ACTIONS"] != nil
    }()

    /// Only a ceiling for a test that hangs: a wait ends as soon as the condition holds. With every test starting at once on a machine
    /// of few cores, one step of a test has waited over a minute for its turn, so it is the same on a developer's Mac as on CI.
    static let limit: Duration = .seconds(240)

    /// Polls `condition` until it holds or `limit` passes (by the clock, not by a count of turns). Every wait like this one also stops when
    /// its task is cancelled (a test past its time limit): from then on `Task.sleep` throws at once, and a loop that went on would hold its
    /// thread until its own limit. A few of those, and a machine of three cores runs nothing else.
    static func poll(
        limit: Duration = SignalWait.limit,
        every interval: Duration = .milliseconds(5),
        _ condition: () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: limit)
        while ContinuousClock.now < deadline, !Task.isCancelled {
            if await condition() { return true }
            try? await Task.sleep(for: interval)
        }
        return await condition()
    }
}

extension Duration {
    /// This limit as a ceiling for a wait that must succeed: on CI it is at least `SignalWait.limit`.
    var ceilingOnCI: Duration { SignalWait.onCI ? Swift.max(self, SignalWait.limit) : self }
}
