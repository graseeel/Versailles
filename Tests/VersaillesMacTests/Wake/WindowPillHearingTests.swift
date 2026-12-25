import AppKit
import SwiftUI
import Testing
import VersaillesRuntime
@testable import VersaillesMac

/// The pill of the open window, as the microphone hears.
@Suite("Wake: the pill of the open window shows that it hears", .timeLimit(.minutes(5)))
@MainActor
struct WindowPillHearingTests {
    /// The time a reason is read, ended by the test.
    private actor Reading {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private(set) var asked: [Duration] = []
        func wait(_ duration: Duration) async {
            asked.append(duration)
            await withCheckedContinuation { waiting.append($0) }
        }
        func end() {
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    @MainActor private final class Bench {
        let status = WakeStatusModel(), reading = Reading()
        let until = ContinuousClock.now + .seconds(60)
        let pill: OpenMicrophoneIndicator
        var face: OpenWindowHearing.Face { pill.content.hearing.face }

        init() {
            pill = OpenMicrophoneIndicator(status: status, name: { "Versailles" },
                                           sleep: { [reading] in await reading.wait($0) }, end: {})
        }

        func open(until: ContinuousClock.Instant? = nil) {
            pill.show(until: until ?? self.until, total: 60, belowPill: false)
        }

        /// As the listener says it, with time for it to reach the pill.
        func hear(_ hearing: WakeHearing) async {
            status.hearing = hearing
            for _ in 0..<20 { await Task.yield() }
        }
    }

    @Test func theMicrophoneAndTheWordsFollowTheVoice() async {
        let bench = Bench()
        bench.open()
        defer { bench.pill.hide() }
        await bench.hear(.voice(level: 0.05))
        #expect(bench.pill.content.hearing.level > 0 && bench.face == .ready)
        await bench.hear(.words("que horas são"))
        #expect(bench.face == .words("que horas são"))
        await bench.hear(.quiet)
        #expect(bench.pill.content.hearing == { var quiet = OpenWindowHearing(); quiet.windowOpened(until: bench.until); return quiet }())
    }

    @Test func theReasonLeavesByItself() async {
        let bench = Bench()
        bench.open()
        defer { bench.pill.hide() }
        await bench.hear(.setAside("aquela lá", .soundPlaying))
        guard case .explanation = bench.face else { Issue.record("\(bench.face)"); return }
        await pollWhile { await bench.reading.asked.isEmpty }
        #expect(await bench.reading.asked == [OpenWindowHearing.readingTime])
        await bench.reading.end()
        await pollWhile { bench.face != .ready }
        #expect(bench.face == .ready)
    }

    /// The words are judged with the pill out of sight, and the window comes back with the same end.
    @Test func aReasonGivenWhileThePillWasAwayIsThereWhenItComesBack() async {
        let bench = Bench()
        bench.open()
        bench.pill.hide()
        await bench.hear(.setAside("aquela lá", .notARequest))
        bench.open()
        guard case .explanation = bench.face else { Issue.record("\(bench.face)"); return }
        bench.open(until: bench.until + .seconds(30))
        #expect(bench.face == .ready, "another window is another count")
        bench.pill.hide()
    }

    @Test func theTestOfAjustesSaysItInItsOwnPlace() async {
        let bench = Bench()
        bench.open()
        defer { bench.pill.hide() }
        bench.status.isTesting = true
        await bench.hear(.words("Versailles"))
        #expect(bench.face == .ready)
    }

    /// In silence only the second that passes draws. Counted over several redraws, never one against the next: a busy
    /// machine brings one late and the following one on time.
    @Test func inSilenceOnlyTheCountdownDraws() async throws {
        final class Count { var redraws = 0 }
        let count = Count(), shown = OpenMicrophoneIndicator.Shown()
        var view = OpenMicrophoneIndicator.Countdown(until: .now + .seconds(60), total: 60, pointer: .init(), shown: shown)
        view.redrawn = { count.redraws += 1 }
        let panel = OverlayPanel()
        panel.display(view, in: CGRect(x: 40, y: 40, width: 460, height: 120))
        defer { panel.dismiss() }
        // It draws twice as it appears; what comes after is the countdown.
        await waitWhile { count.redraws < 2 }
        count.redraws = 0
        var before = rusage(), after = rusage()
        getrusage(RUSAGE_SELF, &before)
        let began = ContinuousClock.now
        await waitWhile { count.redraws < 5 }
        let redraws = count.redraws, elapsed = began.duration(to: .now)
        getrusage(RUSAGE_SELF, &after)
        let parts = elapsed.components
        let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
        // One may be late from before the count began, and each of the others has its own second.
        #expect(Double(redraws) <= seconds + 2, "\(redraws) redraws in \(seconds) s")
        if ProcessInfo.processInfo.environment["VERSAILLES_SETTINGS_SNAPSHOTS"] != nil {
            func cpuSeconds(_ usage: rusage) -> Double {
                Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
            }
            print("CUSTO redesenhos=\(redraws) cpu=\(String(format: "%.1f", (cpuSeconds(after) - cpuSeconds(before)) * 1000)) ms em \(String(format: "%.1f", seconds)) s")
        }
    }

    @Test func theWidePillStaysOnTheAxisOfTheNotch() {
        let layout = DobraLayout(screen: CGRect(x: 0, y: 0, width: 1512, height: 982), topInset: 32, menuHeight: 24,
                                 left: nil, right: nil)
        let small = OpenMicrophoneIndicator.frame(in: layout, belowPill: false)
        let wide = OpenMicrophoneIndicator.frame(in: layout, belowPill: false, size: OpenMicrophonePill.size(for: .words("abre")))
        #expect(wide.width > small.width && wide.midX == small.midX && wide.maxY == small.maxY)
        #expect(OpenMicrophonePill.size(for: .ready) == small.size)
    }
}
