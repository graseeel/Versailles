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
