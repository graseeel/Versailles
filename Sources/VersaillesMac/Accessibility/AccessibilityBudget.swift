import Foundation

/// Shared limits for accessibility snapshot traversal.
enum AccessibilitySnapshotLimits {
    static let defaultTimeBudgetMilliseconds: Double = 150
    static let minimumTimeBudgetMilliseconds: Double = 10
    static let maximumTimeBudgetMilliseconds: Double = 150
    static let defaultMaximumScanNodes = 2_000
    static let minimumScanNodes = 100
    static let maximumScanNodes = 2_000
    static let postProcessingReserveNanoseconds: UInt64 = 5_000_000

    static func clampedTimeBudgetMilliseconds(_ proposed: Double) -> Double {
        guard proposed.isFinite else { return defaultTimeBudgetMilliseconds }
        return min(maximumTimeBudgetMilliseconds, max(minimumTimeBudgetMilliseconds, proposed))
    }

    static func clampedMaximumScanNodes(_ proposed: Int) -> Int {
        min(maximumScanNodes, max(minimumScanNodes, proposed))
    }
}

/// A wall-clock budget shared by every AX round trip in one snapshot.
struct AccessibilityTimeBudget: Sendable {
    /// Calls are not started when less than one millisecond remains; such a slice is
    /// more likely to consume the rest of the budget than to produce useful data.
    static let minimumUsefulSliceNanoseconds: UInt64 = 1_000_000

    let startedNanoseconds: UInt64
    let limitNanoseconds: UInt64
    private let nowNanoseconds: @Sendable () -> UInt64

    init(
        limitNanoseconds: UInt64,
        startedNanoseconds: UInt64? = nil,
        nowNanoseconds: @escaping @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    ) {
        self.nowNanoseconds = nowNanoseconds
        self.startedNanoseconds = startedNanoseconds ?? nowNanoseconds()
        self.limitNanoseconds = limitNanoseconds
    }

    var deadlineNanoseconds: UInt64 {
        let result = startedNanoseconds.addingReportingOverflow(limitNanoseconds)
        return result.overflow ? UInt64.max : result.partialValue
    }

    func elapsedNanoseconds() -> UInt64 {
        let now = nowNanoseconds()
        return now > startedNanoseconds ? now - startedNanoseconds : 0
    }

    func remainingNanoseconds(at now: UInt64? = nil) -> UInt64 {
        let current = now ?? nowNanoseconds()
        guard current < deadlineNanoseconds else { return 0 }
        return deadlineNanoseconds - current
    }

    func isExhausted(at now: UInt64? = nil) -> Bool {
        remainingNanoseconds(at: now) <= Self.minimumUsefulSliceNanoseconds
    }

    /// Returns the timeout for the next AX call, capped by both the configured per-call
    /// timeout and the time left in the snapshot budget. `nil` means no call should start.
    func timeoutSeconds(
        defaultTimeout: Float,
        at now: UInt64? = nil
    ) -> Float? {
        guard !isExhausted(at: now) else { return nil }
        let remainingSeconds = Float(remainingNanoseconds(at: now)) / 1_000_000_000
        return min(defaultTimeout, remainingSeconds)
    }
}

/// Serializes a synchronous critical section shared by otherwise concurrent readers.
final class SynchronousCriticalSection: @unchecked Sendable {
    private let lock = NSLock()

    func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
