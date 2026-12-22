import Foundation
@testable import VersaillesRuntime

/// The observer's time, moved by the test alone: a stalled machine takes longer to get anywhere, and the observer never
/// sees it. A sleep longer than `guardsFrom` is a guard against something stuck (the lookup of the application in front, the
/// idle stop), not part of the wait under test: it never runs out here.
struct SteppedObservationClock: ObservationClock {
    private let time = ManualTimeSource()
    var guardsFrom = Duration.seconds(5)

    var now: ContinuousClock.Instant { time.source.now() }

    func sleep(for duration: Duration) async throws {
        guard duration < guardsFrom else { return try await Task.sleep(for: .seconds(3_600)) }
        try await time.source.sleep(now.advanced(by: duration))
    }

    /// Lets time run, one wake-up at a time, while `work` runs. Only what sleeps moves it: never in the middle of a reading.
    func run<Value: Sendable>(_ work: @Sendable () async throws -> Value) async rethrows -> Value {
        let running = Task {
            while !Task.isCancelled {
                if !time.advanceToNextWake() { try? await Task.sleep(for: .milliseconds(1)) }
                await Task.yield()
            }
        }
        defer { running.cancel() }
        return try await work()
    }
}
