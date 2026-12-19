import Foundation
import os
import VersaillesCore
import VersaillesPlatform

/// Thread-safe broadcast hub backing `InputDriver.userActivity` streams.
///
/// Tracks active subscriber count so callers can lazily start and stop an underlying `CGEventTap`.
final class UserActivityHub: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let onFirstSubscriber: @Sendable () -> Void
    private let onLastSubscriberRemoved: @Sendable () -> Void
    private struct State {
        var continuations: [UUID: AsyncStream<UserInputEvent>.Continuation] = [:]
    }

    /// Optional shared gate (item B): when set, every subscriber add/remove is reported so
    /// the driver's single tap lives while any subscriber of either hub exists.
    var tapGate: TapSubscriptionGate?
    /// Fired when this hub empties via `finishAll` (before per-stream terminations race in).
    var onFinishAll: (@Sendable () -> Void)?

    init(
        onFirstSubscriber: @escaping @Sendable () -> Void = {},
        onLastSubscriberRemoved: @escaping @Sendable () -> Void = {}
    ) {
        self.onFirstSubscriber = onFirstSubscriber
        self.onLastSubscriberRemoved = onLastSubscriberRemoved
    }

    var subscriberCount: Int {
        state.withLock { $0.continuations.count }
    }

    func makeStream(bufferSize: Int = 64) -> AsyncStream<UserInputEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: UserInputEvent.self,
            bufferingPolicy: .bufferingNewest(max(1, bufferSize))
        )

        let becameActive = state.withLock { current -> Bool in
            let wasEmpty = current.continuations.isEmpty
            current.continuations[id] = continuation
            return wasEmpty
        }

        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.removeSubscriber(id)
        }

        tapGate?.hubBecameNonEmpty(isMac: false)
        if becameActive {
            onFirstSubscriber()
        }
        return stream
    }

    func yield(_ event: UserInputEvent) {
        let targets = state.withLock { Array($0.continuations.values) }
        for continuation in targets {
            continuation.yield(event)
        }
    }

    func finishAll() {
        let (targets, shouldStop) = state.withLock { current -> ([AsyncStream<UserInputEvent>.Continuation], Bool) in
            let all = Array(current.continuations.values)
            let hadAny = !current.continuations.isEmpty
            current.continuations.removeAll()
            return (all, hadAny)
        }
        for continuation in targets {
            continuation.finish()
        }
        if shouldStop {
            onFinishAll?()
            onLastSubscriberRemoved()
        }
    }

    private func removeSubscriber(_ id: UUID) {
        // `hubBecameEmpty` runs OUTSIDE the lock (L-R5-5): it may stop the tap, and a stop
        // that waits on a condition/semaphore must never execute while this hub's
        // OSAllocatedUnfairLock is held. Only the removal/emptiness facts are read under it.
        let removed = state.withLock { current -> (removed: Bool, empty: Bool) in
            guard current.continuations.removeValue(forKey: id) != nil else { return (false, current.continuations.isEmpty) }
            return (true, current.continuations.isEmpty)
        }
        guard removed.removed else { return }
        tapGate?.hubBecameEmpty(isMac: false)
        if removed.empty {
            onLastSubscriberRemoved()
        }
    }
}

/// Thread-safe broadcast hub backing `CGEventInputDriver.userActivityWithMouseDownPoint`.
///
/// Mirrors `UserActivityHub`; the driver no longer wires each hub straight to
/// `startMonitoring`/`stopMonitoring` (that stopped the shared tap as soon as ONE hub emptied
/// while the other still had subscribers). Both hubs now report through a shared
/// `TapSubscriptionGate`, so the tap starts on the first subscriber of either hub and stops
/// only when the last subscriber of either hub leaves.
final class MacUserActivityHub: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let onFirstSubscriber: @Sendable () -> Void
    private let onLastSubscriberRemoved: @Sendable () -> Void
    private struct State {
        var continuations: [UUID: AsyncStream<MacUserInputEvent>.Continuation] = [:]
    }

    /// Optional shared gate (item B); see `UserActivityHub.tapGate`.
    var tapGate: TapSubscriptionGate?
    /// Fired when this hub empties via `finishAll`.
    var onFinishAll: (@Sendable () -> Void)?

    init(
        onFirstSubscriber: @escaping @Sendable () -> Void = {},
        onLastSubscriberRemoved: @escaping @Sendable () -> Void = {}
    ) {
        self.onFirstSubscriber = onFirstSubscriber
        self.onLastSubscriberRemoved = onLastSubscriberRemoved
    }

    var subscriberCount: Int {
        state.withLock { $0.continuations.count }
    }

    func makeStream(bufferSize: Int = 64) -> AsyncStream<MacUserInputEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: MacUserInputEvent.self,
            bufferingPolicy: .bufferingNewest(max(1, bufferSize))
        )

        let becameActive = state.withLock { current -> Bool in
            let wasEmpty = current.continuations.isEmpty
            current.continuations[id] = continuation
            return wasEmpty
        }

        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.removeSubscriber(id)
        }

        tapGate?.hubBecameNonEmpty(isMac: true)
        if becameActive {
            onFirstSubscriber()
        }
        return stream
    }

    func yield(_ event: MacUserInputEvent) {
        let targets = state.withLock { Array($0.continuations.values) }
        for continuation in targets {
            continuation.yield(event)
        }
    }

    func finishAll() {
        let (targets, shouldStop) = state.withLock { current -> ([AsyncStream<MacUserInputEvent>.Continuation], Bool) in
            let all = Array(current.continuations.values)
            let hadAny = !current.continuations.isEmpty
            current.continuations.removeAll()
            return (all, hadAny)
        }
        for continuation in targets {
            continuation.finish()
        }
        if shouldStop {
            onFinishAll?()
            onLastSubscriberRemoved()
        }
    }

    private func removeSubscriber(_ id: UUID) {
        // `hubBecameEmpty` runs OUTSIDE the lock (L-R5-5): it may stop the tap, and a stop
        // that waits on a condition/semaphore must never execute while this hub's
        // OSAllocatedUnfairLock is held. Only the removal/emptiness facts are read under it.
        let removed = state.withLock { current -> (removed: Bool, empty: Bool) in
            guard current.continuations.removeValue(forKey: id) != nil else { return (false, current.continuations.isEmpty) }
            return (true, current.continuations.isEmpty)
        }
        guard removed.removed else { return }
        tapGate?.hubBecameEmpty(isMac: true)
        if removed.empty {
            onLastSubscriberRemoved()
        }
    }
}

/// Combined subscriber gate shared by `UserActivityHub` and `MacUserActivityHub` (item B,
/// rodada 5): the single listen-only tap must live while ANY subscriber of EITHER hub exists.
/// Hubs report every add/remove individually; `onStart` fires on the combined 0 -> 1
/// transition and `onStop` only when the LAST subscriber of EITHER hub leaves. (The hubs also
/// keep their own first/last callbacks for standalone use; the driver routes both hubs here,
/// and `finishAll`'s wholesale emptying is reported as `hubBecameEmpty`.)
final class TapSubscriptionGate: @unchecked Sendable {
    private let state = OSAllocatedUnfairLock(initialState: State())
    private let onStart: @Sendable () -> Void
    private let onStop: @Sendable () -> Void

    private struct State {
        var portableSubscribers = 0
        var macSubscribers = 0
        var total: Int { portableSubscribers + macSubscribers }
    }

    init(
        onStart: @escaping @Sendable () -> Void,
        onStop: @escaping @Sendable () -> Void
    ) {
        self.onStart = onStart
        self.onStop = onStop
    }

    /// Whether any hub currently has subscribers.
    var hasSubscribers: Bool { state.withLock { $0.total > 0 } }

    /// Total subscribers across both hubs.
    var totalSubscribers: Int { state.withLock { $0.total } }

    /// One subscriber joined a hub. Fires `onStart` only on the combined 0 -> 1 transition.
    func hubBecameNonEmpty(isMac: Bool) {
        let becameActive = state.withLock { current -> Bool in
            if isMac { current.macSubscribers += 1 } else { current.portableSubscribers += 1 }
            return current.total == 1
        }
        if becameActive { onStart() }
    }

    /// One subscriber left a hub. Fires `onStop` only when the combined count reaches zero.
    func hubBecameEmpty(isMac: Bool) {
        let becameEmpty = state.withLock { current -> Bool in
            if isMac { current.macSubscribers = max(0, current.macSubscribers - 1) }
            else { current.portableSubscribers = max(0, current.portableSubscribers - 1) }
            return current.total == 0
        }
        if becameEmpty { onStop() }
    }

    /// A hub emptied wholesale (`finishAll`): drop its whole count, then re-evaluate.
    func hubEmptied(isMac: Bool) {
        let becameEmpty = state.withLock { current -> Bool in
            if isMac { current.macSubscribers = 0 } else { current.portableSubscribers = 0 }
            return current.total == 0
        }
        if becameEmpty { onStop() }
    }

    /// Current per-hub subscriber counts, for tests/diagnostics.
    func counts() -> (portable: Int, mac: Int) {
        state.withLock { ($0.portableSubscribers, $0.macSubscribers) }
    }
}
