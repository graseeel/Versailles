import AppKit
import SwiftUI
import Testing
import VersaillesCore
@testable import VersaillesMac

// Tests 1.5 and 7.1 (21/12/2026): when safety refused a step, the pill went from "Pensando" to "Pronto", or
// showed "Interrompido · Não posso digitar em campos de senh…" for about 0.2 s. The text turn ends right after a
// refusal and the session sends "idle" then "hide"; an error already waited for them, an interruption did not.
// An interruption that explains itself now stays readable (3 s) and never turns into "Pronto".

private let refusal = "Não posso digitar em campos de senha."

private let overlayTestsInAqua: Bool = {
    let manager = Process()
    let output = Pipe()
    manager.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    manager.arguments = ["managername"]
    manager.standardOutput = output
    do { try manager.run() } catch { return false }
    manager.waitUntilExit()
    let name = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return manager.terminationStatus == 0 && name.trimmingCharacters(in: .whitespacesAndNewlines) == "Aqua"
}()

@Suite("A refusal stays readable")
struct RefusalReadableHoldTests {
    @Test func anInterruptionWithAnExplanationIsHeldAboutThreeSeconds() {
        let hold = NotchOverlay.readableHold(for: .interrupted, detail: refusal)
        #expect(hold == .seconds(3))
        #expect(NotchOverlay.readableHold(for: .error, detail: "Confira sua conexão.") != nil)
    }

    @Test func statesWithoutWordsOrThatAreNotEndingsAreNotHeld() {
        // A question asked back stays as long as an error, with the neutral icon.
        #expect(NotchOverlay.readableHold(for: .interrupted, detail: "Qual nota você quer apagar?") == NotchOverlay.errorReadableDuration)
        #expect(!NotchOverlay.isQuestion(.error, "Qual nota?") && !NotchOverlay.isQuestion(.interrupted, "Não posso."))
        #expect(NotchOverlay.readableHold(for: .interrupted, detail: nil) == nil)
        #expect(NotchOverlay.readableHold(for: .interrupted, detail: "  ") == nil)
        #expect(NotchOverlay.readableHold(for: .thinking, detail: "Aperte Esc de novo para parar") == nil)
        #expect(NotchOverlay.readableHold(for: .acting, detail: "Abrindo Calculadora") == nil)
    }
}

@Suite("A refusal never turns into Pronto", .serialized, .tags(.requiresAqua), .timeLimit(.minutes(5)),
       .enabled(if: overlayTestsInAqua, "Run via VersaillesTestHost in Aqua."), .enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
@MainActor
struct RefusalNeverTurnsIntoReadyTests {
    init() {
        _ = NSApplication.shared
    }

    @Test func idleAndHideRightAfterARefusalWaitUntilItWasReadable() async throws {
        let overlay = NotchOverlay(reduceMotion: { true })
        await overlay.show(state: .thinking, detail: nil)
        let shown = ContinuousClock.now
        await overlay.show(state: .interrupted, detail: refusal)
        // What the text turn sends about 0.2 s later.
        try await Task.sleep(for: .milliseconds(200))
        try cancelIfTheHoldIsOver(since: shown)
        await overlay.show(state: .idle, detail: nil)
        await overlay.hide()
        try await expectTheRefusalStays(overlay, shown: shown)
    }

    /// The 7.1 retest (build 04:09): the panel's close and the session watcher both stopped the session. The
    /// second stop found the session already idle and sent only a hide, which dropped the refusal.
    @Test func theHideOfASecondStopStillWaitsUntilItWasReadable() async throws {
        let overlay = NotchOverlay(reduceMotion: { true })
        await overlay.show(state: .thinking, detail: nil)
        let shown = ContinuousClock.now
        await overlay.show(state: .interrupted, detail: refusal)
        await overlay.show(state: .idle, detail: nil)
        await overlay.hide()
        try cancelIfTheHoldIsOver(since: shown)
        await overlay.hide()
        try await expectTheRefusalStays(overlay, shown: shown)
    }

    /// The end of the session has to arrive while the refusal is still held, or nothing is tried.
    private func cancelIfTheHoldIsOver(since shown: ContinuousClock.Instant) throws {
        let taken = shown.duration(to: .now)
        if taken >= .seconds(3) {
            try Test.cancel("Machine too busy: the end of the session came \(taken) after the refusal, past its 3 s.")
        }
    }

    /// Waits for the refusal to leave the pill and checks that it was not before its 3 s: a busy machine only makes it
    /// leave later.
    private func expectTheRefusalStays(_ overlay: NotchOverlay, shown: ContinuousClock.Instant) async throws {
        await waitWhile { overlay.presentedState == .interrupted && overlay.presentedDetail == refusal && overlay.isPresenting }
        let held = shown.duration(to: .now)
        #expect(held >= .seconds(3), "the refusal left the pill after \(held)")
    }

    @Test func aNewRequestStillReplacesTheRefusalAtOnce() async {
        let overlay = NotchOverlay(reduceMotion: { true })
        await overlay.show(state: .interrupted, detail: refusal)
        await overlay.show(state: .thinking, detail: nil)
        #expect(overlay.presentedState == .thinking)
    }
}
