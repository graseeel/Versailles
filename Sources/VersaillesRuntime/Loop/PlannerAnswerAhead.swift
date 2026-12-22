import Foundation
import VersaillesCore

/// A planner's answer read ahead of the loop, so that while a step runs the loop can tell whether anything comes after
/// it. The steps, their order and the error at the end are those of the stream it was made from.
final class PlannerAnswerAhead: @unchecked Sendable {
    let steps: AsyncThrowingStream<PlannedStep, Error>
    private let relay: AsyncThrowingStream<PlannedStep, Error>.Continuation
    private let lock = NSLock()
    private var received = 0
    private var isOver = false

    init(_ answer: AsyncThrowingStream<PlannedStep, Error>) {
        (steps, relay) = AsyncThrowingStream<PlannedStep, Error>.makeStream(bufferingPolicy: .unbounded)
        let reading = Task { [weak self, relay] in
            do {
                for try await step in answer {
                    self?.lock.withLock { self?.received += 1 }
                    relay.yield(step)
                }
                if !Task.isCancelled { self?.lock.withLock { self?.isOver = true } }
                relay.finish()
            } catch {
                relay.finish(throwing: error)
            }
        }
        relay.onTermination = { _ in reading.cancel() }
    }

    /// Whether the answer ended well and had only the `taken` steps the loop already has.
    func endedAfter(_ taken: Int) -> Bool {
        lock.withLock { isOver && received == taken }
    }

    /// Ends the call behind the answer, when the loop is done with it before its end.
    func stop() { relay.finish() }
}

/// What the round after a step needs to be asked for while the step's effect is still settling.
struct NextRoundAhead: Sendable {
    let transcript: Transcript
    let step: ActionStep
    let round: Int
    let executedSteps: Int
    let turnDeadline: ContinuousClock.Instant
    /// The turn it belongs to.
    let generation: UInt64
    let answer: PlannerAnswerAhead
    /// How many steps of `answer` the loop already has, this one included.
    let taken: Int
}
