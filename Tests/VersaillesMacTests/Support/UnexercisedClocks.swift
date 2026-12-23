import Foundation

/// The real-time clocks of `InvocationPanelController` that a test does not exercise.
///
/// The microphone and audio watchdogs and the idle timer wait on real time. On a stalled CI machine (a busy
/// cooperative pool kept the fake microphone from returning for more than 5 s) they expired before the event the
/// test was waiting for, and the pill showed "O microfone não respondeu" instead of the typing field. A test that
/// checks one of these clocks passes its own limit or gate; every other test hands them these, which end only
/// when the controller cancels them.
enum UnexercisedClocks {
    /// For `watchdogSleep`: never expires; throws `CancellationError` when the watchdog is cancelled.
    static let watchdogSleep: @Sendable (Duration) async throws -> Void = { _ in
        try await Task.sleep(for: .seconds(86_400))
    }

    /// For `idleTimeout`: a timer that is armed (tests may check that) but never runs out during a test.
    static let idleTimeout: Duration = .seconds(86_400)

    /// For `voiceLimit`: how long the panel waits for the end of the speech before it says transcription failed.
    static let voiceLimit: Duration = .seconds(86_400)

    /// For `frontmostLimit`: how long the panel waits for an app to come to the front. A test that does not check
    /// the expiry gives it a day, so a stalled machine cannot make the wait give up before the test moves the app.
    static let frontmostLimit: Duration = .seconds(86_400)
}
