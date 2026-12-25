import VersaillesCore
import VersaillesRuntime

/// Subscribe before invoking the coordinator. Idle alone is also reached on ignored turns
/// and after an interruption. Each subscription belongs to a single invocation.
public struct TurnCompletion: Sendable {
    private let timing: AsyncStream<LoopTimingEvent>

    public init(session: SessionCoordinator) async {
        timing = await session.subscribeTiming()
    }

    public static func run(_ transcript: Transcript, using session: SessionCoordinator) async -> Bool {
        let completion = await TurnCompletion(session: session)
        await session.runTurn(transcript: transcript)
        guard await session.state == .idle else { return false }
        return await completion.succeeded()
    }

    /// Whether the router ruled the turn not addressed to the assistant and nothing ran (`turnFinished`
    /// "ignored"). Call only after the turn returns, as `succeeded`; false when no end was buffered in time.
    public func endedIgnored() async -> Bool {
        await finishDetail() == "ignored"
    }

    #if canImport(AppKit)
    /// How a request said or typed in the panel ended: asking the person something (the planner's `ask`), set aside, or done with.
    /// Call only after the turn returns, as `succeeded`.
    func submittedEnding() async -> InvocationTurnEnding {
        switch await finishDetail() {
        case "ask": .asked
        case "ignored": .ignored
        default: .finished
        }
    }
    #endif

    /// The detail of the first `turnFinished` buffered for this turn; nil when none came in time.
    private func finishDetail() async -> String? {
        guard !Task.isCancelled else { return nil }
        return await withTaskGroup(of: String?.self) { group in
            group.addTask {
                for await event in timing where event.stage == .turnFinished {
                    return event.detail
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(250))
                return nil
            }
            defer { group.cancelAll() }
            return await group.next() ?? nil
        }
    }

    /// Call only after the turn returns or the listening session settles. At this point
    /// turnFinished is already buffered. A stop command can return without emitting one.
    public func succeeded() async -> Bool {
        guard !Task.isCancelled else { return false }
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                var lastSuccess: LoopTimingEvent?
                for await event in timing {
                    switch event.stage {
                    case .actionFinished:
                        guard event.detail == "success" else { return false }
                        lastSuccess = event
                    case .turnFinished:
                        // An ask can reopen the microphone before the final answer.
                        if event.detail == "ask" { continue }
                        // A question ends with its answer on the pill, and most of them act on nothing.
                        if event.detail == "answered" { return true }
                        return event.detail == "done" && lastSuccess?.turnID == event.turnID
                    default: break
                    }
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(250))
                return false
            }
            defer { group.cancelAll() }
            return await group.next() ?? false
        }
    }
}
