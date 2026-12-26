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
    /// The application the step opened, once it ran.
    var opened: AppRef?

    func opening(_ app: AppRef?) -> Self {
        var next = self
        next.opened = app
        return next
    }

    /// Whether `screen`, read while the wait after the step still runs, may already be what the step leaves. An application on its way
    /// has the one from before in front, and then a window with nothing in it yet: the one call of the round is not spent on those.
    func mayBeAsked(on screen: AccessibilitySnapshot) -> Bool {
        guard case .openApplication = step.action else { return true }
        guard let opened, SessionCoordinator.sameApplication(screen.app, opened) else { return false }
        return screen.elements.contains { Self.isInside($0, ofWindowNamed: screen.windowTitle) } && !WaitingAnswers.isLoading(screen, since: nil)
    }

    /// Something to act on or to read that the application put in its window. The buttons, the name and the menus of the window are there
    /// before anything else is, and stay alone where the application draws all of the rest by itself.
    private static func isInside(_ element: ScreenElement, ofWindowNamed title: String?) -> Bool {
        switch element.role {
        case .menu, .menuBar, .menuItem: return false
        case .button: return !PlayerOnScreen.windowButtonSubroles.contains(element.subrole ?? "")
        case .staticText: return [element.value, element.title, element.label].contains { $0?.isEmpty == false && $0 != title }
        default: return element.role.isControl
        }
    }
}
