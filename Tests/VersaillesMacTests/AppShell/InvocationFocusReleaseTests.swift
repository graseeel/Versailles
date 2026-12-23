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
        await waitWhile(every: .milliseconds(1)) { await log.entries.isEmpty }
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

private struct NoMicrophone: InvocationVoiceControlling {
    let events = AsyncStream<VoiceEvent> { _ in }
    let errors = AsyncStream<VersaillesError> { _ in }
    let level = AsyncStream<Float> { _ in }
    func startListening(locale: String, format: AudioFormat) async throws {
        throw VersaillesError.providerUnavailable("microphone")
    }
    func stopListening() async {}
}

/// Whoever dictates with another app talks for longer than 10 s before the words are pasted: the empty typing field
/// waits 2 minutes while its window has the keyboard, and 10 s from when it loses it.
@Suite(.timeLimit(.minutes(2))) @MainActor
struct EmptyFieldWaitTests {
    /// The app's own window and controller, joined as the app joins them. The window is never shown: AppKit's
    /// `becomeKey` and `resignKey` are called on it, so nothing depends on what is in front on this Mac.
    @MainActor private final class Bench {
        let model = InvocationPanelModel()
        let window: InvocationPanelWindow
        let controller: InvocationPanelController

        init(voice: any InvocationVoiceControlling = SilentVoice(),
             idleTimeout: Duration = InvocationConfiguration.defaultIdleTimeout,
             typingTimeout: Duration = InvocationConfiguration.defaultTypingTimeout) {
            let window = InvocationPanelWindow(model: model)
            self.window = window
            controller = InvocationPanelController(
                model: model, voice: voice, coordinator: LoggingCoordinator(log: OrderLog()),
                idleTimeout: idleTimeout, typingTimeout: typingTimeout,
                failureSleep: { _ in try await Task.sleep(for: .seconds(86_400)) },
                watchdogSleep: UnexercisedClocks.watchdogSleep,
                present: {}, dismiss: {}, announce: { _ in },
                focusForTyping: { window.panelForTesting.becomeKey() },
                hasKeyboardFocus: { window.hasKeyboard })
            window.keyboardMoved = { [weak controller] in controller?.keyboardMoved() }
        }

        /// The timer runs on the real clock: how much is left says which of the two waits is armed.
        var wait: String {
            guard controller.hasIdleTimer, let left = controller.remainingTimeoutForTesting else { return "none" }
            return left > .seconds(10) ? "long" : "short"
        }
    }

    enum Way: CaseIterable { case menu, tap, shownError }

    @Test("every way into the typing field has the same wait", arguments: Way.allCases)
    func theWindowMovesTheWait(way: Way) async {
        let bench = Bench(voice: way == .shownError ? NoMicrophone() : SilentVoice())
        switch way {
        case .menu:
            bench.controller.open(voiceSkippedInOnboarding: true)
            #expect(bench.wait == "short", "it does not have the keyboard yet")
            bench.window.panelForTesting.becomeKey()
        case .tap:
            bench.controller.open(hold: true)
            bench.controller.endHold(.tap)
        case .shownError:
            bench.controller.open(hold: true)
            await waitWhile { !bench.controller.isShowingFailure }
            bench.controller.shortcutPressed()
        }
        #expect(bench.model.phase == .typing)
        #expect(bench.wait == "long")
        bench.window.panelForTesting.resignKey()
        #expect(bench.wait == "short")
        #expect(bench.model.phase == .typing, "another app for a moment closes nothing")
        bench.window.panelForTesting.becomeKey()
        #expect(bench.wait == "long")
        bench.model.draft = "abre o Finder"
        #expect(bench.wait == "none")
        bench.window.panelForTesting.resignKey()
        #expect(bench.wait == "none")
        bench.controller.cancel()
        #expect(bench.model.phase == .hidden)
    }

    @Test("a window that already has the keyboard gives the long wait from the start")
    func aWindowAlreadyWithTheKeyboard() {
        let bench = Bench()
        bench.window.panelForTesting.becomeKey()
        bench.controller.open(voiceSkippedInOnboarding: true)
        #expect(bench.wait == "long")
        bench.controller.cancel()
    }

    @Test("losing the keyboard arms the timer again, and that timer closes the field")
    func theTimerOfTheLossCloses() async {
        let bench = Bench(idleTimeout: .milliseconds(1), typingTimeout: .seconds(86_400))
        bench.window.panelForTesting.becomeKey()
        bench.controller.open(voiceSkippedInOnboarding: true)
        #expect(bench.model.phase == .typing)
        bench.window.panelForTesting.resignKey()
        await waitWhile { bench.model.phase != .hidden }
        #expect(bench.model.phase == .hidden && !bench.controller.hasIdleTimer)
    }

    @Test("the open microphone keeps the short wait, with the keyboard too")
    func theOpenMicrophoneKeepsTheShortWait() {
        let bench = Bench()
        bench.controller.open()
        bench.window.panelForTesting.becomeKey()
        #expect(bench.model.phase == .ready && bench.wait == "short")
        bench.controller.cancel()
    }

    /// Shows the real panel, and another window that takes the keyboard from it.
    @Test(.enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
    func theShownWindowSaysWhenTheKeyboardMoves() throws {
        let window = InvocationPanelWindow(model: InvocationPanelModel())
        var moves: [Bool] = []
        window.keyboardMoved = { moves.append(window.hasKeyboard) }
        window.show(onKey: {}, onCancel: {})
        try #require(window.isKeyForTesting)
        #expect(moves.last == true)
        let other = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40),
                            styleMask: [.titled, .nonactivatingPanel], backing: .buffered, defer: true)
        other.isReleasedWhenClosed = false
        other.makeKeyAndOrderFront(nil)
        #expect(!window.isKeyForTesting && moves.last == false)
        window.panelForTesting.makeKey()
        #expect(window.isKeyForTesting && moves.last == true)
        other.orderOut(nil)
        window.hide()
        #expect(moves.last == false)
        window.keyboardMoved = {}
    }
}
