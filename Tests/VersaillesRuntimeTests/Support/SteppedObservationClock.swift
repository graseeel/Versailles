import Foundation
@testable import VersaillesRuntime

/// The observer's time, moved by the test alone: a stalled machine takes longer to get anywhere, and the observer never
/// sees it. A sleep longer than `guardsFrom` is a guard against something stuck (the lookup of the application in front, the
/// idle stop), not part of the wait under test: it never runs out here.
struct SteppedObservationClock: ObservationClock {
    private let time = ManualTimeSource()
    private let events = Events()
    private let gate = Gate()
    var guardsFrom = Duration.seconds(5)

    /// Stops time where it is until the next `run`: what the test is about to look at was true when it was handed
    /// out, and a machine that stalls between that moment and the look must not let the wait go past it.
    func freeze() { gate.freeze() }

    var now: ContinuousClock.Instant { time.source.now() }

    func sleep(for duration: Duration) async throws {
        guard duration < guardsFrom else { return try await Task.sleep(for: .seconds(3_600)) }
        try await time.source.sleep(now.advanced(by: duration))
    }

    /// Something that happens `delay` from now, while `run` lets time go. Time waits for it to be over: what comes after
    /// 300 ms comes before the ceiling at 450 ms on any machine.
    func after(_ delay: Duration, _ happens: @escaping @Sendable () async -> Void) { events.add(at: time.elapsed + delay, happens) }

    /// Lets time run, one wake-up at a time, while `work` runs. Only what sleeps moves it: never in the middle of a reading.
    func run<Value: Sendable>(_ work: @Sendable () async throws -> Value) async rethrows -> Value {
        gate.thaw()
        let running = Task {
            while !Task.isCancelled {
                if gate.isFrozen {
                    try? await Task.sleep(for: .milliseconds(1))
                    await Task.yield()
                    continue
                }
                // Asked once: who falls asleep after an empty answer would take time past an event nobody looked for.
                if let wake = time.nextWake {
                    if let event = events.next(until: wake) {
                        time.advance(by: max(event.at - time.elapsed, .zero))
                        await event.happens()
                    } else {
                        time.advanceToNextWake()
                    }
                } else {
                    try? await Task.sleep(for: .milliseconds(1))
                }
                await Task.yield()
            }
        }
        defer { running.cancel() }
        return try await work()
    }

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        var isFrozen: Bool { lock.withLock { stopped } }
        func freeze() { lock.withLock { stopped = true } }
        func thaw() { lock.withLock { stopped = false } }
    }

    private final class Events: @unchecked Sendable {
        typealias Event = (at: Duration, happens: @Sendable () async -> Void)
        private let lock = NSLock()
        private var waiting: [Event] = []

        func add(at: Duration, _ happens: @escaping @Sendable () async -> Void) { lock.withLock { waiting.append((at, happens)) } }
        /// The earliest one due by `wake`, taken out.
        func next(until wake: Duration) -> Event? {
            lock.withLock {
                guard let index = waiting.indices.min(by: { waiting[$0].at < waiting[$1].at }), waiting[index].at <= wake else { return nil }
                return waiting.remove(at: index)
            }
        }
    }
}
