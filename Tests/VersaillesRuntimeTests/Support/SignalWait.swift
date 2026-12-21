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

    static let limit: Duration = onCI ? .seconds(60) : .seconds(10)

    /// Polls `condition` until it holds or `limit` passes (by the clock, not by a count of turns).
    static func poll(
        limit: Duration = SignalWait.limit,
        every interval: Duration = .milliseconds(5),
        _ condition: () async -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: limit)
        while ContinuousClock.now < deadline {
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
