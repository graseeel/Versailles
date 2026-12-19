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
