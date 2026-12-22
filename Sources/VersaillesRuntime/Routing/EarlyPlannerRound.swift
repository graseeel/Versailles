import Foundation
import VersaillesCore
import VersaillesProviders

/// Asks for the next round before the wait after an action is over, on a screen that may still change.
///
/// Discovered on the turn router, like `DirectTextWriting`. The answer goes back to the router in
/// `RoutingContext.earlyRound`, and only `continuePlanner` can turn it into steps.
public protocol EarlyRoundPlanning: Sendable {
    /// Nil when there is no text model, or no screen, to ask with.
    func earlyRound(transcript: Transcript, context: RoutingContext) async -> EarlyPlannerRound?
}

/// A call made on the screen as it was right after an action. Its answer is held, unread, until the wait is over: the
/// round takes it only when it would have asked the very same thing of the screen it then finds.
public final class EarlyPlannerRound: @unchecked Sendable {
    private let request: GenerationRequest
    private let snapshot: AccessibilitySnapshot
    private let events: AsyncThrowingStream<GenerationEvent, Error>
    private let relay: AsyncThrowingStream<GenerationEvent, Error>.Continuation
    private let startedAt = ContinuousClock.now
    private let lock = NSLock()
    private var firstTextAt: ContinuousClock.Instant?
    private var hasFailed = false
    private var forwarder: Task<Void, Never>?
    private var ending: Ending?

    /// How the call ended, for the log.
    enum Ending: Equatable {
        case used(saved: Duration)
        case dropped(Reason)
    }

    enum Reason: String {
        /// Something on the screen announced a change after it was read.
        case changed
        /// The request on the final screen says something else.
        case request
        /// Same words, but the picture is of another screen, or only one of the two has one.
        case picture
        /// Refused, cut or empty before it was needed.
        case failed
        /// The turn ended, was interrupted or went another way.
        case turnEnded
    }

    init(request: GenerationRequest, snapshot: AccessibilitySnapshot, answer: AsyncThrowingStream<GenerationEvent, Error>) {
        self.request = request
        self.snapshot = snapshot
        (events, relay) = AsyncThrowingStream<GenerationEvent, Error>.makeStream(bufferingPolicy: .unbounded)
        let forwarder = Task { [weak self, relay] in
            do {
                for try await event in answer {
                    if case let .textDelta(text) = event, !text.isEmpty { self?.noteFirstText() }
                    relay.yield(event)
                }
                self?.noteEnd(failed: false)
                relay.finish()
            } catch {
                self?.noteEnd(failed: true)
                relay.finish(throwing: error)
            }
        }
        lock.withLock { self.forwarder = forwarder }
        // The round that took the answer and stopped reading it ends the call too.
        relay.onTermination = { _ in forwarder.cancel() }
    }

    deinit { forwarder?.cancel() }

    var ended: Ending? { lock.withLock { ending } }
    /// The call ended without a word: refused, cut or empty.
    var isFailed: Bool { lock.withLock { hasFailed } }

    private func noteFirstText() {
        lock.withLock { if firstTextAt == nil { firstTextAt = .now } }
    }

    private func noteEnd(failed: Bool) {
        lock.withLock { hasFailed = failed || firstTextAt == nil }
    }

    /// The answer, once, if `request` on `snapshot` is what was asked; otherwise the call is dropped.
    ///
    /// Refused only after it was taken, and before its first text, it is asked again (`orElse`): its error says nothing
    /// about a call made now. A late one is thrown as it is, since the loop has its own new try (`TextModelRetry`).
    func take(
        for request: GenerationRequest, on snapshot: AccessibilitySnapshot,
        orElse again: @escaping @Sendable () -> AsyncThrowingStream<GenerationEvent, Error>
    ) -> AsyncThrowingStream<GenerationEvent, Error>? {
        guard claim(for: request, on: snapshot) else { return nil }
        let (answer, continuation) = AsyncThrowingStream<GenerationEvent, Error>.makeStream(bufferingPolicy: .unbounded)
        let reading = Task { [events] in
            var wrote = false
            do {
                do {
                    for try await event in events {
                        if case .textDelta = event { wrote = true }
                        continuation.yield(event)
                    }
                } catch where !wrote && !TextModelRetry.isLate(error) && !Task.isCancelled {
                    for try await event in again() { continuation.yield(event) }
                }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in reading.cancel() }
        return answer
    }

    private func claim(for request: GenerationRequest, on snapshot: AccessibilitySnapshot) -> Bool {
        let mismatch = Self.mismatch(asked: self.request, on: self.snapshot, now: request, on: snapshot)
        let refused: Reason? = lock.withLock {
            if case let .dropped(reason)? = ending { return reason }
            guard ending == nil else { return .turnEnded }
            if let reason = mismatch ?? (hasFailed ? .failed : nil) { return reason }
            let now = ContinuousClock.now
            ending = .used(saved: startedAt.duration(to: min(firstTextAt ?? now, now)))
            return nil
        }
        guard let refused else { return true }
        drop(refused)
        return false
    }

    /// Ends a call that was not taken, and the request with it. The first reason stays.
    func drop(_ reason: Reason) {
        let mine = lock.withLock {
            guard ending == nil else { return false }
            ending = .dropped(reason)
            return true
        }
        guard mine else { return }
        forwarder?.cancel()
        relay.finish(throwing: CancellationError())
    }

    private static func mismatch(
        asked: GenerationRequest, on before: AccessibilitySnapshot, now: GenerationRequest, on after: AccessibilitySnapshot
    ) -> Reason? {
        guard asked != now else { return nil }
        guard withoutPictures(asked) == withoutPictures(now) else { return .request }
        // A cursor blinked or a clock moved: the picture may differ, as long as it is of the same screen.
        let pictures = (TurnRouterEngine.images(in: asked).count, TurnRouterEngine.images(in: now).count)
        return pictures.0 == pictures.1 && DraftScreen.isStillInFront(before, now: after) ? nil : .picture
    }

    private static func withoutPictures(_ request: GenerationRequest) -> GenerationRequest {
        var request = request
        for index in request.messages.indices {
            request.messages[index].content.removeAll { if case .image = $0 { true } else { false } }
        }
        return request
    }

    /// `early round= used=yes/no reason= savedMs= wastedCalls=`: no screen text.
    func logLine(round: Int) -> String {
        switch ended {
        case let .used(saved)?:
            "early round=\(round) used=yes reason=same savedMs=\(TextModelCallReport.milliseconds(saved)) wastedCalls=0"
        case let .dropped(reason)?:
            "early round=\(round) used=no reason=\(reason.rawValue) savedMs=0 wastedCalls=1"
        case nil:
            "early round=\(round) used=no reason=open savedMs=0 wastedCalls=1"
        }
    }
}
