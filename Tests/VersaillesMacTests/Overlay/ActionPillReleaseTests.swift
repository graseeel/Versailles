import AppKit
import SwiftUI
import Testing
@testable import VersaillesMac
import VersaillesCore

private let pillTestsInAqua: Bool = {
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

/// The pill must leave "Agindo" soon after the action is done, not seconds later (calculator test).
@Suite("Action pill release", .serialized, .tags(.requiresAqua), .timeLimit(.minutes(5)), .enabled(if: pillTestsInAqua, "Run via VersaillesTestHost in Aqua."),
       .enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
@MainActor
struct ActionPillReleaseTests {
    init() {
        _ = NSApplication.shared
    }

    /// An overlay and the windows it made. Other suites show pills at the same time, a refusal that stays 3 s among
    /// them: looking at any pill on screen, these tests timed somebody else's.
    private struct OwnOverlay {
        let overlay: NotchOverlay
        private let panels: [OverlayPanel]

        @MainActor init(reduceMotion: Bool) {
            let before = Set(NSApp.windows.map(ObjectIdentifier.init))
            overlay = NotchOverlay(reduceMotion: { reduceMotion })
            panels = NSApp.windows.compactMap { $0 as? OverlayPanel }.filter { !before.contains(ObjectIdentifier($0)) }
        }

        @MainActor var pill: DobraPill? {
            panels.filter(\.isVisible).compactMap { ($0.contentView as? NSHostingView<DobraPill>)?.rootView }.first
        }

        @MainActor var isOnScreen: Bool { panels.contains(where: \.isVisible) }
    }

    /// Simulates the measured calculator timeline: the action starts, the window shows up `windowAfter`
    /// later, and the session reports idle `idleAfterWindow` after that. Returns how long after the window
    /// the pill started to retract.
    private func retractionDelay(windowAfter: Duration, idleAfterWindow: Duration) async throws -> Duration {
        let own = OwnOverlay(reduceMotion: false)
        let overlay = own.overlay
        let began = ContinuousClock.now
        await overlay.show(state: .acting, detail: "Abrindo Calculadora")
        try #require(own.pill != nil, "the overlay's own pill is on screen")
        try await Task.sleep(for: windowAfter)
        let windowAt = ContinuousClock.now
        try await Task.sleep(for: idleAfterWindow)
        await overlay.show(state: .idle, detail: nil)
        await overlay.hide()

        await waitWhile { own.pill?.motion.closing != true }
        let closedAt = ContinuousClock.now
        print("PILL began->window \(windowAt - began), window->retract \(closedAt - windowAt)")
        await waitWhile(every: .milliseconds(10)) { own.isOnScreen }
        return closedAt - windowAt
    }

    @Test func pillRetractsWithinHalfASecondAfterTheWindowAppears() async throws {
        // Measured on the calculator test: window ~0.6 s after "acting" starts, idle ~0.22 s after the window.
        let lag = MainActorLag()
        let delay = try await retractionDelay(windowAfter: .milliseconds(600), idleAfterWindow: .milliseconds(220))
        try expectWithin(delay, .milliseconds(500), machineWasLate: lag.stop(),
                         lateLimit: .milliseconds(100), "the pill's retraction")
    }

    @Test func aVeryFastActionStillShowsItsTextBeforeRetracting() async throws {
        let own = OwnOverlay(reduceMotion: false)
        let overlay = own.overlay
        let began = ContinuousClock.now
        await overlay.show(state: .acting, detail: "Abrindo Calculadora")
        await overlay.show(state: .idle, detail: nil)
        await overlay.hide()
        try await Task.sleep(for: .milliseconds(200))
        // A sleep this late finds the pill already past its hold: the check after the wait still holds.
        if ContinuousClock.now - began < .milliseconds(800) {
            #expect(own.pill?.state == .acting)
            #expect(own.pill?.motion.closing == false)
        }
        await waitWhile { own.pill?.motion.closing != true }
        // The text is fully readable after the opening animation (0.62 s); the hold adds a short beat.
        #expect(ContinuousClock.now - began >= .milliseconds(800))
    }
}
