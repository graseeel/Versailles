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
@Suite("Action pill release", .serialized, .tags(.requiresAqua), .enabled(if: pillTestsInAqua, "Run via VersaillesTestHost in Aqua."),
       .enabled(if: TestEnvironment.realDesktop, TestEnvironment.realDesktopOnly))
@MainActor
struct ActionPillReleaseTests {
    init() {
        _ = NSApplication.shared
    }

    private var currentPill: DobraPill? {
        NSApp.windows.compactMap { $0 as? OverlayPanel }.filter(\.isVisible)
            .compactMap { ($0.contentView as? NSHostingView<DobraPill>)?.rootView }.first
    }

    /// Simulates the measured calculator timeline: the action starts, the window shows up `windowAfter`
    /// later, and the session reports idle `idleAfterWindow` after that. Returns how long after the window
    /// the pill started to retract.
    private func retractionDelay(windowAfter: Duration, idleAfterWindow: Duration) async throws -> Duration {
        let overlay = NotchOverlay(reduceMotion: { false })
        let began = ContinuousClock.now
        await overlay.show(state: .acting, detail: "Abrindo Calculadora")
        try await Task.sleep(for: windowAfter)
        let windowAt = ContinuousClock.now
        try await Task.sleep(for: idleAfterWindow)
        await overlay.show(state: .idle, detail: nil)
        await overlay.hide()

        var turns = 0
        while currentPill?.motion.closing != true, turns < 400 {
            try await Task.sleep(for: .milliseconds(5))
            turns += 1
        }
        let closedAt = ContinuousClock.now
        print("PILL began->window \(windowAt - began), window->retract \(closedAt - windowAt)")
        var gone = 0
        while NSApp.windows.contains(where: { ($0 as? OverlayPanel)?.isVisible == true }), gone < 600 {
            try await Task.sleep(for: .milliseconds(10))
            gone += 1
        }
        return closedAt - windowAt
    }

    @Test func pillRetractsWithinHalfASecondAfterTheWindowAppears() async throws {
        // Measured on the calculator test: window ~0.6 s after "acting" starts, idle ~0.22 s after the window.
        let delay = try await retractionDelay(windowAfter: .milliseconds(600), idleAfterWindow: .milliseconds(220))
        #expect(delay < .milliseconds(500))
    }

    @Test func aVeryFastActionStillShowsItsTextBeforeRetracting() async throws {
        let overlay = NotchOverlay(reduceMotion: { false })
        let began = ContinuousClock.now
        await overlay.show(state: .acting, detail: "Abrindo Calculadora")
        await overlay.show(state: .idle, detail: nil)
        await overlay.hide()
        try await Task.sleep(for: .milliseconds(200))
        #expect(currentPill?.state == .acting)
        #expect(currentPill?.motion.closing == false)
        var turns = 0
        while currentPill?.motion.closing != true, turns < 400 {
            try await Task.sleep(for: .milliseconds(5))
            turns += 1
        }
        // The text is fully readable after the opening animation (0.62 s); the hold adds a short beat.
        #expect(ContinuousClock.now - began >= .milliseconds(800))
    }
}
