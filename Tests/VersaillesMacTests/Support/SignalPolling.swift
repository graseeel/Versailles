import Foundation

/// Waits while `keepWaiting` is true, up to `TestEnvironment.signalWaitLimit`; returns as soon as it is false.
///
/// It replaces `for _ in 0..<N where condition { sleep }`: a count of turns is not a deadline. On a stalled
/// machine every sleep can take far longer than asked, so the count ran out in a fraction of the time it was
/// meant to cover. The check after the wait decides pass or fail; this only waits.
func pollWhile(
    every interval: Duration = .milliseconds(5),
    isolation: isolated (any Actor)? = #isolation,
    _ keepWaiting: () async throws -> Bool
) async rethrows {
    let deadline = ContinuousClock.now.advanced(by: TestEnvironment.signalWaitLimit)
    while try await keepWaiting(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: interval)
    }
}

/// Like `pollWhile`, with no deadline of its own: for a signal that has to come. In a full run, hundreds of main-actor
/// tests share one queue, and any ceiling can run out before the signal arrives, with nothing wrong. Only the suite's
/// `.timeLimit` ends a wait for a signal that never comes, and the check after the wait then fails.
func waitWhile(
    every interval: Duration = .milliseconds(5),
    isolation: isolated (any Actor)? = #isolation,
    _ keepWaiting: () async throws -> Bool
) async rethrows {
    while try await keepWaiting(), !Task.isCancelled {
        try? await Task.sleep(for: interval)
    }
}
