import Foundation
import VersaillesCore
import VersaillesPlatform

/// One post-action settlement wait. Completion state lives in the waiter itself so a timeout or
/// cancellation that wins before the continuation is attached cannot lose the resume.
final class SettleWaiter: @unchecked Sendable {
    let id: UUID
    var baselineFrameReceptionSequence: UInt64?
    var baselineAccessibilityChangeAt: Date
    var lastUnstableFrameAt: ContinuousClock.Instant
    var settleVersion: UInt64 = 0

    private let lock = NSLock()
    private var continuation: CheckedContinuation<ObservationSettleEvidence, Never>?
    private var completion: ObservationSettleEvidence?
    private var quietTasks: [UUID: Task<Void, Never>] = [:]

    init(
        id: UUID,
        baselineFrameReceptionSequence: UInt64?,
        baselineAccessibilityChangeAt: Date,
        startedAt: ContinuousClock.Instant
    ) {
        self.id = id
        self.baselineFrameReceptionSequence = baselineFrameReceptionSequence
        self.baselineAccessibilityChangeAt = baselineAccessibilityChangeAt
        self.lastUnstableFrameAt = startedAt
    }

    func attach(_ continuation: CheckedContinuation<ObservationSettleEvidence, Never>) {
        lock.lock()
        if let completion {
            lock.unlock()
            continuation.resume(returning: completion)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func addQuietTask(_ task: Task<Void, Never>, id: UUID) {
        lock.lock()
        guard completion == nil else {
            lock.unlock()
            task.cancel()
            return
        }
        quietTasks[id] = task
        lock.unlock()
    }

    func removeQuietTask(id: UUID) {
        lock.lock()
        quietTasks.removeValue(forKey: id)
        lock.unlock()
    }

    @discardableResult
    func complete(evidence: ObservationSettleEvidence) -> Bool {
        lock.lock()
        guard completion == nil else {
            lock.unlock()
            return false
        }
        completion = evidence
        let attachedContinuation = continuation
        continuation = nil
        let tasks = Array(quietTasks.values)
        quietTasks.removeAll()
        lock.unlock()
        for task in tasks {
            task.cancel()
        }
        attachedContinuation?.resume(returning: evidence)
        return true
    }
}

/// Thread-safe waiter registry for settlement signals arriving from independent screen and AX tasks.
final class SettleSignalCenter: @unchecked Sendable {
    private let lock = NSLock()
    private let clock: any ObservationClock
    private var waiters: [UUID: SettleWaiter] = [:]

    init(clock: any ObservationClock = ContinuousObservationClock()) {
        self.clock = clock
    }

    var waiterCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return waiters.count
    }

    var waiterVersions: [UInt64] {
        lock.lock()
        defer { lock.unlock() }
        return waiters.values.map(\.settleVersion).sorted()
    }

    func addWaiter(_ waiter: SettleWaiter) {
        lock.lock()
        waiters[waiter.id] = waiter
        lock.unlock()
    }

    @discardableResult
    func complete(_ waiter: SettleWaiter, evidence: ObservationSettleEvidence) -> Bool {
        lock.lock()
        if waiters[waiter.id] === waiter {
            waiters.removeValue(forKey: waiter.id)
        }
        lock.unlock()
        return waiter.complete(evidence: evidence)
    }

    func handleFrame(_ frame: ScreenFrame, receptionSequence: UInt64, stableThreshold: Double, quietWindow: Duration) {
        let now = clock.now
        var completions: [(SettleWaiter, ObservationSettleEvidence)] = []

        lock.lock()
        for (id, waiter) in waiters {
            guard receptionSequence != waiter.baselineFrameReceptionSequence, let ratio = frame.changeRatio else { continue }
            if !ratio.isFinite || ratio > stableThreshold {
                waiter.lastUnstableFrameAt = now
                waiter.settleVersion += 1
            } else {
                let quietElapsed = waiter.lastUnstableFrameAt.duration(to: now)
                if quietElapsed >= quietWindow {
                    waiters.removeValue(forKey: id)
                    completions.append((waiter, .frameDiff(changeRatio: ratio)))
                } else {
                    scheduleQuietCompletion(
                        waiter: waiter,
                        version: waiter.settleVersion,
                        evidence: .frameDiff(changeRatio: ratio),
                        after: quietWindow - quietElapsed
                    )
                }
            }
        }
        lock.unlock()

        for (waiter, evidence) in completions {
            waiter.complete(evidence: evidence)
        }
    }

    private func scheduleQuietCompletion(
        waiter: SettleWaiter,
        version: UInt64,
        evidence: ObservationSettleEvidence,
        after delay: Duration
    ) {
        let taskID = UUID()
        let task = Task {
            do {
                if delay > .zero {
                    try await clock.sleep(for: delay)
                }
                completeIfVersion(waiter, version: version, evidence: evidence)
            } catch {
                // Cancellation means a newer unstable frame or another settlement signal won the race.
            }
            waiter.removeQuietTask(id: taskID)
        }
        waiter.addQuietTask(task, id: taskID)
    }

    @discardableResult
    private func completeIfVersion(
        _ waiter: SettleWaiter,
        version: UInt64,
        evidence: ObservationSettleEvidence
    ) -> Bool {
        lock.lock()
        guard waiters[waiter.id] === waiter, waiter.settleVersion == version else {
            lock.unlock()
            return false
        }
        waiters.removeValue(forKey: waiter.id)
        lock.unlock()
        return waiter.complete(evidence: evidence)
    }

    func handleAccessibilityChange(_ change: AccessibilityChange) {
        var completions: [SettleWaiter] = []
        lock.lock()
        for (id, waiter) in waiters where change.at >= waiter.baselineAccessibilityChangeAt {
            waiters.removeValue(forKey: id)
            completions.append(waiter)
        }
        lock.unlock()

        for waiter in completions {
            waiter.complete(evidence: .accessibilityChange(kind: change.kind))
        }
    }

    func completeAll(evidence: ObservationSettleEvidence) {
        lock.lock()
        let all = Array(waiters.values)
        waiters.removeAll()
        lock.unlock()

        for waiter in all {
            waiter.complete(evidence: evidence)
        }
    }
}
