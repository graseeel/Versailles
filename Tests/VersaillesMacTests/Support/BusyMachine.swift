import Foundation
import Testing

/// For a test whose measure is real time itself: a busy machine only adds time. Inside the bound it passes. Past it,
/// the test says how busy the machine was when that was measured, and is cancelled instead of failed: it could not
/// measure. Past it on a machine that answers on time, it fails.
func expectWithin(
    _ measured: Duration,
    _ bound: Duration,
    machineWasLate late: Duration,
    lateLimit: Duration,
    _ what: String,
    sourceLocation: SourceLocation = #_sourceLocation
) throws {
    guard measured >= bound else { return }
    if late > lateLimit {
        try Test.cancel("Machine too busy to measure \(what): it took \(measured), with the machine late by \(late).",
                        sourceLocation: sourceLocation)
    }
    Issue.record("\(what) took \(measured), the bound is \(bound) (machine late by \(late))", sourceLocation: sourceLocation)
}

/// How late the main actor wakes, watched while something on it is timed: the worst delay past a 5 ms sleep.
@MainActor
final class MainActorLag {
    private var worst = Duration.zero
    private var watching: Task<Void, Never>?

    init() {
        watching = Task { [weak self] in
            let clock = ContinuousClock()
            let step = Duration.milliseconds(5)
            while !Task.isCancelled {
                let start = clock.now
                try? await Task.sleep(for: step)
                guard !Task.isCancelled else { return }
                let late = start.duration(to: clock.now) - step
                if let self, late > self.worst { self.worst = late }
            }
        }
    }

    func stop() -> Duration {
        watching?.cancel()
        return worst
    }
}
