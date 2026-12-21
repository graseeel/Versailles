import Foundation
import VersaillesCore
import VersaillesPlatform

/// A clock that never waits: `sleep` advances a virtual time and returns at once, recording each request.
///
/// Lets tests prove how long an action *would* take (the typing pace, the wait for the front application)
/// without spending that time.
public final class RecordingClock: Clock, @unchecked Sendable {
    public struct Instant: InstantProtocol {
        public var offset: Duration

        public static func < (lhs: Instant, rhs: Instant) -> Bool { lhs.offset < rhs.offset }
        public func advanced(by duration: Duration) -> Instant { Instant(offset: offset + duration) }
        public func duration(to other: Instant) -> Duration { other.offset - offset }
    }

    private let state = LockedState<(now: Instant, sleeps: [Duration])>((Instant(offset: .zero), []))

    public init() {}

    public var now: Instant { state.withValue { $0.now } }
    public var minimumResolution: Duration { .nanoseconds(1) }

    /// Every duration passed to `sleep`, in order.
    public var sleeps: [Duration] { state.withValue { $0.sleeps } }
    /// The sum of all sleeps.
    public var totalSlept: Duration { state.withValue { $0.sleeps.reduce(.zero, +) } }

    public func sleep(until deadline: Instant, tolerance: Duration? = nil) async throws {
        try Task.checkCancellation()
        state.withValue { value in
            let wait = value.now.duration(to: deadline)
            value.sleeps.append(wait > .zero ? wait : .zero)
            if deadline > value.now { value.now = deadline }
        }
    }
}

/// A text inserter that records what it was asked to insert, or fails as scripted.
public final class FakeTextInserter: TextInserter, @unchecked Sendable {
    public enum Behavior: Sendable {
        case succeed
        case failing(any Error)
    }

    private let state = LockedState<(inserted: [(text: String, app: AppRef?, field: ScreenElement)], behavior: Behavior)>(([], .succeed))

    public init(behavior: Behavior = .succeed) {
        state.withValue { $0.behavior = behavior }
    }

    public func recordedInsertions() -> [String] { state.withValue { $0.inserted.map(\.text) } }
    public func recordedApplications() -> [AppRef?] { state.withValue { $0.inserted.map(\.app) } }
    /// The approved element each insertion was asked to compare the focus with.
    public func recordedFields() -> [ScreenElement] { state.withValue { $0.inserted.map(\.field) } }

    public func insert(_ text: String, in app: AppRef?, into field: ScreenElement) async throws {
        let behavior = state.withValue { value -> Behavior in
            if case .succeed = value.behavior { value.inserted.append((text, app, field)) }
            return value.behavior
        }
        if case let .failing(error) = behavior { throw error }
    }
}

/// A visible-cursor fake that records the calls it gets and can hold `travel` until released.
public final class FakePointerGuide: PointerGuide, @unchecked Sendable {
    public enum Call: Hashable, Sendable {
        case travel(Point)
        case click
        case beginTyping(Point?)
        case finish
    }

    private struct State {
        var calls: [Call] = []
        var holdTravel = false
        var held: [CheckedContinuation<Void, Never>] = []
    }

    private let state = LockedState(State())

    public init(holdTravel: Bool = false) {
        state.withValue { $0.holdTravel = holdTravel }
    }

    public func recordedCalls() -> [Call] { state.withValue { $0.calls } }

    /// Lets every `travel` that is waiting arrive, and stops holding the next ones.
    public func releaseTravel() {
        let waiting = state.withValue { value -> [CheckedContinuation<Void, Never>] in
            value.holdTravel = false
            defer { value.held = [] }
            return value.held
        }
        waiting.forEach { $0.resume() }
    }

    public func travel(to point: Point) async {
        state.withValue { $0.calls.append(.travel(point)) }
        await withCheckedContinuation { continuation in
            let resumeNow = state.withValue { value -> Bool in
                if value.holdTravel {
                    value.held.append(continuation)
                    return false
                }
                return true
            }
            if resumeNow { continuation.resume() }
        }
    }

    public func click() async { state.withValue { $0.calls.append(.click) } }
    public func beginTyping(near point: Point?) async { state.withValue { $0.calls.append(.beginTyping(point)) } }
    public func finish() async { state.withValue { $0.calls.append(.finish) } }
}
