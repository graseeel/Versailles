import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private let before = AppRef(bundleID: "com.example.before", name: "Antes", pid: 5)
private let app = AppRef(bundleID: "com.example.app", name: "App", pid: 7)
private let frame = Rect(x: 0, y: 0, width: 400, height: 600)
private let otherFrame = Rect(x: 300, y: 90, width: 700, height: 500)

private func focus(_ rawRole: String, y: Double = 10) -> ScreenElement {
    ScreenElement(id: ElementID(rawValue: "focus"), role: .group, rawRole: rawRole,
                  frame: Rect(x: 10, y: y, width: 100, height: 40), isFocused: true, app: app)
}

private func scene(_ title: String = "Principal") -> StagedReader.Scene {
    StagedReader.Scene(front: app, title: title, window: frame, focus: focus("AXGroup"),
                       page: ElementSigns(address: 1, isLoaded: true, name: 1), target: ElementSigns(isSelected: false, name: 2))
}

private struct Stage {
    let time = SteppedObservationClock()
    let reader: StagedReader
    let observer: ScreenObserver

    init(_ scene: StagedReader.Scene) {
        reader = StagedReader(scene, clock: time)
        // As the app sets it.
        var configuration = ScreenObserverConfiguration(ownProcessID: -1, frontmostLookupTimeout: .seconds(60))
        configuration.notificationsEndWait = false
        // Read in the background, beside everything: here it would only move the clock.
        configuration.pageScanQuery = nil
        observer = ScreenObserver(accessibilityReader: reader, screenSource: FakeScreenSource(), configuration: configuration,
                                  observationClock: time)
    }

    /// Announces `kind` and comes back once the observer has it.
    func announce(_ kind: AccessibilityChange.Kind) async {
        let heard = await observer.testingSignalsHeard()
        reader.announce(kind)
        #expect(await SignalWait.poll(every: .milliseconds(1)) { await observer.testingSignalsHeard() > heard })
    }

    /// The reading after `app` was opened, and how long it took on the stage's clock.
    func open(bringing: Bool = true) async throws -> (ScreenObservation, Duration) {
        let started = time.now
        let action = Action.openApplication(name: "App")
        let observation = try await time.run {
            bringing ? try await observer.reobserveDetailed(
                after: action, picture: false, bringing: BroughtApplication(app: app, wasRunning: true, needsOnlyFocus: true))
                : try await observer.reobserveDetailed(after: action, picture: false)
        }
        return (observation, started.duration(to: time.now))
    }
}

@Suite("After an application is brought forward", .timeLimit(.minutes(5)))
struct ReadyAfterOpeningTests {
    @Test("already open: read as soon as it is ready")
    func alreadyOpen() async throws {
        let stage = Stage(scene())
        let (full, whole) = try await stage.open(bringing: false)
        let (observation, spent) = try await stage.open()
        #expect(full.measurement.settleEvidence == .timeout && whole >= .milliseconds(450))
        #expect(observation.measurement.settleEvidence == .ready)
        #expect(observation.update.snapshot.app == app)
        #expect(spent < .milliseconds(120), "\(spent)")
        #expect(SettleListening.logLine(.openApplication(name: "App"), observation.measurement).contains(" end=ready "))
        // Its elements may be acted on.
        try await stage.observer.validateElementReferences(
            in: .performElementAction(ElementID(rawValue: "link"), name: "AXPress"), generation: observation.generation)
        await stage.observer.stop()
    }

    @Test("its window is there but another application is still in front")
    func comesForwardLate() async throws {
        var late = scene()
        late.front = before
        let stage = Stage(late)
        stage.time.after(.milliseconds(90)) { stage.reader.change { $0.front = app } }
        let (observation, spent) = try await stage.open()
        #expect(observation.measurement.settleEvidence == .ready)
        #expect(observation.update.snapshot.app == app)
        #expect(spent > .milliseconds(90) && spent < .milliseconds(220), "\(spent)")
        await stage.observer.stop()
    }

    @Test("a window that takes its time is waited for as before", arguments: [60, 200, 400])
    func windowTakesItsTime(delay: Int) async throws {
        var empty = scene("Restaurada")
        (empty.window, empty.focus) = (nil, nil)
        let stage = Stage(empty)
        stage.time.after(.milliseconds(delay)) {
            stage.reader.change { ($0.window, $0.focus) = (frame, focus("AXGroup")) }
        }
        let (observation, spent) = try await stage.open()
        #expect(observation.measurement.settleEvidence == .timeout)
        #expect(observation.update.snapshot.windowTitle == "Restaurada")
        #expect(spent >= .milliseconds(450))
        await stage.observer.stop()
    }

    @Test("an application that swaps its window as it opens is never read in the old one", arguments: [1, 5, 30, 55, 60, 79], [true, false])
    func swapsItsWindow(delay: Int, says: Bool) async throws {
        let stage = Stage(scene("Primeira"))
        await stage.observer.beginActiveObservation()
        _ = try await stage.time.run { try await stage.observer.currentDetailedObservation() }
        stage.time.after(.milliseconds(delay)) {
            stage.reader.change { ($0.title, $0.window) = ("Segunda", otherFrame) }
            if says { await stage.announce(.windowCreated) }
        }
        let (observation, _) = try await stage.open()
        #expect(observation.update.snapshot.windowTitle == "Segunda")
        #expect(observation.measurement.settleEvidence == .timeout)
        await stage.observer.stop()
    }

    @Test("a window heard to come keeps the whole wait even when the first is still in front")
    func aWindowIsHeard() async throws {
        let stage = Stage(scene("Primeira"))
        await stage.observer.beginActiveObservation()
        // Listened to before the application is opened, so that the notification has who hears it.
        _ = try await stage.time.run { try await stage.observer.currentDetailedObservation() }
        stage.time.after(.milliseconds(30)) { await stage.announce(.windowCreated) }
        stage.time.after(.milliseconds(300)) { stage.reader.change { $0.title = "Segunda" } }
        let (observation, _) = try await stage.open()
        #expect(observation.update.snapshot.windowTitle == "Segunda")
        #expect(observation.measurement.settleEvidence == .timeout)
        await stage.observer.stop()
    }

    @Test("a focus that moves in the same window is read where it stops")
    func focusMoves() async throws {
        let stage = Stage(scene())
        stage.time.after(.milliseconds(30)) { stage.reader.change { $0.focus = focus("AXScrollArea", y: 90) } }
        let (observation, spent) = try await stage.open()
        #expect(observation.measurement.settleEvidence == .ready)
        #expect(observation.update.snapshot.elements.first(where: \.isFocused)?.rawRole == "AXScrollArea")
        #expect(spent < .milliseconds(250), "\(spent)")
        await stage.observer.stop()
    }

    @Test("without a focus to be read, or never in front, the ceiling holds")
    func neverReady() async throws {
        var noFocus = scene()
        noFocus.focus = nil
        var behind = scene()
        behind.front = before
        for scene in [noFocus, behind] {
            let stage = Stage(scene)
            let (observation, spent) = try await stage.open()
            #expect(observation.measurement.settleEvidence == .timeout)
            #expect(spent >= .milliseconds(450) && spent < .milliseconds(560), "\(spent)")
            await stage.observer.stop()
        }
    }
}

@Suite("The first sign of a change", .timeLimit(.minutes(5)))
struct FirstChangeTests {
    private func sign(
        after delay: Int, _ change: @escaping @Sendable (Stage) async -> Void
    ) async throws -> (ScreenChangeSign?, Duration) {
        let stage = Stage(scene())
        await stage.observer.beginActiveObservation()
        _ = try await stage.time.run { try await stage.observer.currentDetailedObservation() }
        let watch = try #require(await stage.time.run { await stage.observer.watchBeforeAction(on: ElementID(rawValue: "link")) })
        stage.time.after(.milliseconds(delay)) { await change(stage) }
        let started = stage.time.now
        let sign = await stage.time.run { await stage.observer.firstChange(since: watch) }
        let spent = started.duration(to: stage.time.now)
        await stage.observer.stop()
        return (sign, spent)
    }

    @Test("title, address, loading, a new page, selection and focus", arguments: [
        ScreenChangeSign.title, .page, .target, .focus, .window, .application,
    ])
    func eachSign(expected: ScreenChangeSign) async throws {
        let (sign, spent) = try await sign(after: 60) { stage in
            stage.reader.change { scene in
                switch expected {
                case .title: scene.title = "Outra"
                case .page: scene.page?.address = 2
                case .target: scene.target?.isSelected = true
                case .focus: scene.focus = focus("AXTextField", y: 300)
                case .window: scene.window = otherFrame
                case .application: scene.front = before
                }
            }
        }
        #expect(sign == expected)
        #expect(spent < .milliseconds(150), "\(spent)")
    }

    @Test("a page that starts loading, or is gone, is a sign; one that ends loading is not")
    func loading() {
        let loaded = ElementSigns(address: 1, isLoaded: true)
        #expect(loaded.changed(to: ElementSigns(address: 1, isLoaded: false)))
        #expect(loaded.changed(to: ElementSigns(isGone: true)))
        #expect(!ElementSigns(address: 1, isLoaded: false).changed(to: loaded))
        #expect(!loaded.changed(to: ElementSigns()), "no answer is no change")
        #expect(ElementSigns(state: 0).changed(to: ElementSigns(state: 1)))
    }

    @Test("a change heard before it can be seen ends the wait by itself", arguments: [AccessibilityChange.Kind.focusChanged, .windowCreated])
    func heard(kind: AccessibilityChange.Kind) async throws {
        let (sign, spent) = try await sign(after: 40) { await $0.announce(kind) }
        #expect(sign == (kind == .focusChanged ? .focus : .window))
        #expect(spent < .milliseconds(100), "\(spent)")
    }

    @Test("a click that changes nothing waits to the ceiling, whatever a clock on the page announces")
    func nothingChanges() async throws {
        let quiet = try await sign(after: 60) { _ in }
        #expect(quiet.0 == nil && quiet.1 >= .milliseconds(450) && quiet.1 < .milliseconds(500), "\(quiet.1)")
        let ticking = try await sign(after: 60) { stage in
            await stage.announce(.valueChanged)
            await stage.announce(.treeChanged)
        }
        #expect(ticking.0 == nil && ticking.1 >= .milliseconds(450), "\(ticking.1)")
    }

    @Test("an application that stops answering did not change for that")
    func unanswered() async throws {
        let (sign, _) = try await sign(after: 60) { stage in
            stage.reader.change { ($0.title, $0.focus, $0.page, $0.target) = (nil, nil, nil, nil) }
        }
        #expect(sign == nil)
    }

    @Test("nobody looks or listens once the request is over")
    func idle() async throws {
        let stage = Stage(scene())
        await stage.observer.beginActiveObservation()
        _ = try await stage.open()
        let watch = try #require(await stage.time.run { await stage.observer.watchBeforeAction(on: nil) })
        _ = await stage.time.run { await stage.observer.firstChange(since: watch) }
        #expect(stage.reader.listenerCount > 0)
        await stage.observer.endActiveObservation()
        #expect(await SignalWait.poll(every: .milliseconds(1)) { stage.reader.listenerCount == 0 })
        let asked = stage.reader.questionCount
        try await stage.time.run { try await stage.time.sleep(for: .seconds(2)) }
        #expect(stage.reader.questionCount == asked)
        await stage.observer.stop()
    }
}
