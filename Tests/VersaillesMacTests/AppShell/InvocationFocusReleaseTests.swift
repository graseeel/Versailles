import AppKit
import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesMac

private actor OrderLog {
    private(set) var entries: [String] = []
    func add(_ entry: String) { entries.append(entry) }
}

/// Holds `wait()` callers until `open()`. Opening first is also fine.
private actor ReleaseGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}

private struct SilentVoice: InvocationVoiceControlling {
    let events = AsyncStream<VoiceEvent> { _ in }
    let errors = AsyncStream<VersaillesError> { _ in }
    let level = AsyncStream<Float> { _ in }
    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
}

private struct LoggingCoordinator: InvocationTurnCoordinating {
    let log: OrderLog
    func runTurn(transcript: Transcript) async { await log.add("turn:\(transcript.text)") }
    func interrupt() async { await log.add("interrupt") }
}

/// Bug 1549 (modo texto): the turn ran while Versailles was still the front app, so it read its own window and the
/// safety gate refused to act on it ("Bloquear clicar em Versailles").
@Suite(.timeLimit(.minutes(2))) @MainActor
struct InvocationFocusReleaseTests {
    private func settle() async {
        for _ in 0..<30 { await Task.yield() }
    }

    @Test func screenIsGivenBackBeforeTheTurnStartsAndTheTurnRunsOnce() async {
        let log = OrderLog()
        let model = InvocationPanelModel()
        let controller = InvocationPanelController(
            model: model, voice: SilentVoice(), coordinator: LoggingCoordinator(log: log),
            idleTimeout: UnexercisedClocks.idleTimeout, watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: {}, announce: { _ in },
            releaseFocus: { await log.add("release") })
        controller.open(voiceSkippedInOnboarding: true)
        model.draft = "Abre o Elyra pra mim"
        // Return reaches the panel as a key press and as the field's submit; one request is still one turn.
        controller.keyPressed()
        model.submit()
        model.submit()
        controller.keyPressed()
        await settle()
        #expect(await log.entries == ["release", "turn:Abre o Elyra pra mim"])
        #expect(model.phase == .hidden)
    }

    @Test func cancelDuringTheReleaseNeverStartsTheTurn() async {
        let log = OrderLog()
        let gate = ReleaseGate()
        let model = InvocationPanelModel()
        let controller = InvocationPanelController(
            model: model, voice: SilentVoice(), coordinator: LoggingCoordinator(log: log),
            idleTimeout: UnexercisedClocks.idleTimeout, watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: {}, announce: { _ in },
            releaseFocus: {
                await log.add("release")
                // Held until the test says so: the cancel always lands while the focus is still being released,
                // however busy the machine is. (It used to sleep 100 ms and race a cancel on a loaded machine.)
                await gate.wait()
            })
        controller.open(voiceSkippedInOnboarding: true)
        model.draft = "abre o Finder"
        model.submit()
        // Wait until the release has really started, with a ceiling so a bug fails instead of hanging.
        await pollWhile(every: .milliseconds(1)) { await log.entries.isEmpty }
        #expect(await log.entries == ["release"])
        controller.cancel()
        await gate.open()
        // The submission task ends right after the release: no fixed delay, just its own completion.
        await controller.submissionTaskForTesting?.value
        // Cancelling also tells the coordinator to interrupt; what must never appear is the turn.
        #expect(await log.entries.filter { $0.hasPrefix("turn:") }.isEmpty)
    }

    /// Shows the real panel.
    @Test(.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
    func windowReleaseWithoutAPreviousAppReturnsAtOnceAndClearsMonitors() async {
        let window = InvocationPanelWindow(model: InvocationPanelModel())
        window.show(onKey: {}, onCancel: {})
        await window.releaseFocus(timeout: .milliseconds(50))
        #expect(!window.hasMonitorsForTesting)
        #expect(!window.isKeyForTesting)
    }
}
