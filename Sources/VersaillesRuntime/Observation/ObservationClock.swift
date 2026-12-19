import Foundation

/// Time source used by observer coordination. Production uses the continuous clock, while tests can
/// advance a deterministic implementation without relying on fixed real-time sleeps.
protocol ObservationClock: Sendable {
    var now: ContinuousClock.Instant { get }
    func sleep(for duration: Duration) async throws
}

/// Continuous-clock implementation used by the production observer.
struct ContinuousObservationClock: ObservationClock {
    private let clock = ContinuousClock()

    var now: ContinuousClock.Instant {
        clock.now
    }

    func sleep(for duration: Duration) async throws {
        if duration > .zero {
            try await clock.sleep(for: duration)
        } else {
            await Task.yield()
        }
    }
}

private enum ObserverValueBox<Value> {
    case value(Value)
}

/// One-shot value box used when a caller must abandon an await without completing the shared work.
final class ObserverValueWaiter<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?
    private var storedBox: ObserverValueBox<Value>?
    private var hasStoredBox = false

    func wait() async -> Value {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let storedBox {
                lock.unlock()
                switch storedBox {
                case let .value(value):
                    continuation.resume(returning: value)
                }
                return
            }
            self.continuation = continuation
            lock.unlock()
        }
    }

    func complete(_ value: Value) {
        lock.lock()
        guard !hasStoredBox else {
            lock.unlock()
            return
        }
        hasStoredBox = true
        storedBox = .value(value)
        let attachedContinuation = continuation
        continuation = nil
        lock.unlock()
        attachedContinuation?.resume(returning: value)
    }
}
