import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private let notes = AppRef(bundleID: "com.example.notes", name: "Notas", pid: 9)

private func screen(_ label: String, title: String = "Tudo") -> AccessibilitySnapshot {
    AccessibilitySnapshot(app: notes, windowTitle: title, elements: [
        ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow",
                      frame: Rect(x: 0, y: 0, width: 600, height: 400), app: notes),
        ScreenElement(id: ElementID(rawValue: "b"), role: .button, rawRole: "AXButton", label: label,
                      frame: Rect(x: 0, y: 0, width: 100, height: 30), depth: 1, app: notes),
    ], capturedAt: Date())
}

/// The screen read while the person speaks serves the request only while nothing says that it changed.
@Suite("Screen read while the person speaks", .timeLimit(.minutes(5)))
struct SpeechReadingTests {
    private struct Stage {
        let reader: FakeAccessibilityReader
        let observer: ScreenObserver
        /// Whole-tree readings; a glance asks for two elements.
        var readings: Int { reader.recordedQueries().filter { $0.maxElements > 2 }.count }
        func label() async throws -> String? {
            try await observer.currentDetailedObservation().update.snapshot.elements.last?.label
        }
    }

    /// Nothing is reused for being recent (`snapshotReuseWindow` of zero): what is reused is the reading of the speech.
    private func stage(announces: Bool?, window: Duration = SignalWait.limit,
                       clock: any ObservationClock = ContinuousObservationClock()) async throws -> Stage {
        let reader = FakeAccessibilityReader(snapshots: [screen("Antes")], frontmost: notes)
        reader.setAnnouncesChanges(announces)
        var configuration = ScreenObserverConfiguration(snapshotReuseWindow: .zero, ownProcessID: -1)
        configuration.notificationsEndWait = false
        configuration.speechReuseWindow = window
        let observer = ScreenObserver(accessibilityReader: reader, screenSource: FakeScreenSource(), configuration: configuration,
                                      observationClock: clock)
        await observer.beginActiveObservation()
        _ = try await observer.currentDetailedObservation()
        // The reading of the opening may still be the recent one: a change makes the next one needed.
        let stage = Stage(reader: reader, observer: observer)
        try await announce(stage)
        #expect(await observer.readWhileSpeaking())
        return stage
    }

    private func announce(_ stage: Stage) async throws {
        let before = await stage.observer.testingSignalsHeard()
        stage.reader.emitChange(AccessibilityChange(kind: .treeChanged, app: notes, at: Date()))
        #expect(await SignalWait.poll(every: .milliseconds(1)) { await stage.observer.testingSignalsHeard() > before })
    }

    @Test func theRequestFindsTheScreenRead() async throws {
        // A stalled machine must not make the screen read here an old one.
        let stage = try await stage(announces: true, clock: TickingClock())
        let before = stage.readings
        #expect(try await stage.label() == "Antes")
        #expect(stage.readings == before, "no other reading")
        #expect(await !stage.observer.readWhileSpeaking(), "just read, and nothing changed")
        await stage.observer.stop()
    }

    @Test func aChangeAnnouncedAfterItReadsAgain() async throws {
        let stage = try await stage(announces: true)
        stage.reader.setSnapshots([screen("Depois")], frontmost: notes)
        try await announce(stage)
        #expect(try await stage.label() == "Depois")
        await stage.observer.stop()
    }

    @Test("An application that announces nothing may have changed in silence", arguments: [false, nil] as [Bool?])
    func silentApplications(announces: Bool?) async throws {
        let stage = try await stage(announces: announces)
        stage.reader.setSnapshots([screen("Depois")], frontmost: notes)
        #expect(try await stage.label() == "Depois")
        await stage.observer.stop()
    }

    @Test func anotherWindowOrApplicationInFrontReadsAgain() async throws {
        let window = try await stage(announces: true)
        window.reader.setSnapshots([screen("Depois", title: "Outra")], frontmost: notes)
        #expect(try await window.label() == "Depois")
        await window.observer.stop()

        let application = try await stage(announces: true)
        let other = AppRef(bundleID: "com.example.other", name: "Outro", pid: 10)
        var snapshot = screen("Outro app")
        snapshot.app = other
        application.reader.setSnapshots([snapshot], frontmost: other)
        #expect(try await application.label() == "Outro app")
        await application.observer.stop()
    }

    @Test func aPasswordFieldInFocusReadsAgain() async throws {
        let stage = try await stage(announces: true)
        var snapshot = screen("Depois")
        snapshot.elements.append(ScreenElement(
            id: ElementID(rawValue: "p"), role: .textField, rawRole: "AXTextField", subrole: "AXSecureTextField",
            frame: Rect(x: 0, y: 50, width: 100, height: 30), isFocused: true, depth: 1, app: notes))
        snapshot.focusedElement = ElementID(rawValue: "p")
        stage.reader.setSnapshots([snapshot], frontmost: notes)
        let before = stage.readings
        _ = try await stage.observer.currentDetailedObservation()
        #expect(stage.readings == before + 1)
        await stage.observer.stop()
    }

    @Test func tooOldReadsAgain() async throws {
        let stage = try await stage(announces: true, window: .zero)
        stage.reader.setSnapshots([screen("Depois")], frontmost: notes)
        #expect(try await stage.label() == "Depois")
        await stage.observer.stop()
    }

    @Test("What was read while the bar had the keyboard does not say where the person writes, and serves no request")
    func theBarHadTheKeyboard() async throws {
        let reader = FakeAccessibilityReader(snapshots: [screen("Antes")], frontmost: notes)
        reader.setAnnouncesChanges(true)
        // As recent as can be: only being told of it makes the screen be read again.
        let observer = ScreenObserver(accessibilityReader: reader, screenSource: FakeScreenSource(),
                                      configuration: ScreenObserverConfiguration(snapshotReuseWindow: SignalWait.limit, ownProcessID: -1))
        await observer.beginActiveObservation()
        let stage = Stage(reader: reader, observer: observer)
        #expect(try await stage.label() == "Antes")
        reader.setSnapshots([screen("Depois")], frontmost: notes)
        #expect(try await stage.label() == "Antes")
        await observer.forgetReading()
        #expect(try await stage.label() == "Depois")
        await observer.stop()
    }

    // MARK: When it is read

    private func speech(_ observer: FakeObserver) async -> LoopTestHarness {
        let harness = LoopTestHarness(observer: observer, router: FakeTurnRouter(routeHandler: { _, _ in .local(steps: [], spokenReply: nil) }))
        await harness.coordinator.beginPanelSpeech(handsOverPartials: true)
        #expect(await SignalWait.poll { await observer.currentCount == 1 })
        return harness
    }

    private func say(_ text: String, ends: Bool = false, to harness: LoopTestHarness) async {
        var partial = LoopTestFixtures.transcript(text)
        partial.isFinal = false
        partial.endsSegment = ends
        await harness.coordinator.speculate(partial: partial)
    }

    @Test func readAtThePauseAndNeverWhileTheWordsStillChange() async throws {
        let observer = FakeObserver()
        let harness = await speech(observer)
        for text in ["clica", "clica no", "clica no primeiro"] {
            await say(text, to: harness)
            harness.time.advance(by: .milliseconds(100))
        }
        #expect(await observer.speechReadings == 0)
        #expect(await SignalWait.poll {
            harness.time.advance(by: .milliseconds(200))
            return await observer.speechReadings == 1
        })
        await say("clica no primeiro", ends: true, to: harness)
        #expect(await SignalWait.poll { await observer.speechReadings == 1 }, "the same words are not read for again")
        await harness.coordinator.stop()
    }

    @Test func atMostTwiceAPhraseAndNoneAfterThePanelCloses() async throws {
        let observer = FakeObserver()
        let harness = await speech(observer)
        for (index, text) in ["um", "um dois", "um dois tres", "um dois tres quatro"].enumerated() {
            await say(text, ends: true, to: harness)
            #expect(await SignalWait.poll { await observer.speechReadings == min(index + 1, 2) })
        }
        await harness.coordinator.cancelPanelSpeech()
        await say("depois de fechar", ends: true, to: harness)
        #expect(await observer.speechReadings == 2)
        await harness.coordinator.stop()
    }
}

/// Moves a microsecond each time it is read: what happens in order has ordered instants, and next to nothing gets old.
private final class TickingClock: ObservationClock, @unchecked Sendable {
    private let lock = NSLock()
    private var instant = ContinuousClock.now

    var now: ContinuousClock.Instant {
        lock.withLock {
            instant = instant.advanced(by: .microseconds(1))
            return instant
        }
    }

    /// Every sleep here is a guard against something stuck, the lookup of the application in front among them: on a
    /// busy machine one ran out, and the screen was read again with nothing changed.
    func sleep(for duration: Duration) async throws { try await Task.sleep(for: max(duration, .seconds(60))) }
}
