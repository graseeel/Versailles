import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private let sums = AppRef(bundleID: "com.example.sums", name: "Somas", pid: 21)
private let desk = AppRef(bundleID: "com.example.desk", name: "Mesa", pid: 20)

private func element(_ id: String, _ role: ElementRole, _ raw: String, value: String? = nil, focused: Bool = false) -> ScreenElement {
    ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, value: value,
                  frame: Rect(x: 0, y: 0, width: 100, height: 30), isFocused: focused, app: sums)
}

private func screen(_ value: String, focused: Bool = false, _ extra: ScreenElement...) -> AccessibilitySnapshot {
    AccessibilitySnapshot(app: sums, elements: [
        element("display", .staticText, "AXStaticText", value: value), element("seven", .button, "AXButton", focused: focused),
    ] + extra, capturedAt: Date())
}

private let click = Action.click(target: .element(ElementID(rawValue: "seven")), button: .left, count: 1)

/// The observer as the app sets it, with a screen read before a model was asked and `thought` later a step on it.
private struct Stage {
    let reader = FakeAccessibilityReader(snapshots: [screen("0")], frontmost: sums)
    let time = SteppedObservationClock()
    let observer: ScreenObserver

    init(announces: Bool? = true) {
        reader.setAnnouncesChanges(announces)
        var configuration = ScreenObserverConfiguration(ownProcessID: -1, frontmostLookupTimeout: .seconds(60))
        configuration.notificationsEndWait = false
        configuration.pageScanQuery = nil
        observer = ScreenObserver(accessibilityReader: reader, screenSource: FakeScreenSource(), configuration: configuration,
                                  observationClock: time)
    }

    func show(_ snapshot: AccessibilitySnapshot) { reader.setSnapshots([snapshot], frontmost: snapshot.app) }

    func announce(_ kind: AccessibilityChange.Kind = .valueChanged) async {
        let heard = await observer.testingSignalsHeard()
        reader.emitChange(AccessibilityChange(kind: kind, app: sums, at: Date()))
        #expect(await SignalWait.poll(every: .milliseconds(1)) { await observer.testingSignalsHeard() > heard })
    }

    /// Active, with the application listened to before it is read, as it is when a request finds it open.
    func readBeforeAsking(_ snapshot: AccessibilitySnapshot = screen("0")) async throws {
        show(snapshot)
        await observer.beginActiveObservation(readingAhead: false)
        _ = try await time.run { try await observer.reobserveDetailed(after: .openApplication(name: "Somas")) }
    }

    func think(_ thought: Duration = .milliseconds(1_500)) async throws {
        try await time.run { try await time.sleep(for: thought) }
    }

    /// The step, and what the screen does `delay` milliseconds after it.
    func act(_ action: Action = click, _ changes: (delay: Int, happens: @Sendable (Stage) async -> Void)...) async throws -> ScreenObservation {
        await observer.listenBeforeAction()
        for change in changes { time.after(.milliseconds(change.delay)) { await change.happens(self) } }
        return try await time.run { try await observer.reobserveDetailed(after: action) }
    }
}

private func shown(_ observation: ScreenObservation) -> String? { observation.update.snapshot.elements.first?.value }

/// A model takes longer to answer than a screen counts as recent. The first step of its answer is still listened to when
/// the application, which announces its changes, announced none meanwhile.
@Suite("The wait after a step a model took its time to choose", .timeLimit(.minutes(5)))
struct AfterAThoughtTests {
    @Test("the first step ends its wait on its own effect, as the next ones do", arguments: [
        (click, 28), (.press(try! KeyCombo(key: "7")), 74), (.typeText(text: "7", into: .focused), 28),
    ])
    func endsOnItsEffect(action: Action, delay: Int) async throws {
        let stage = Stage()
        try await stage.readBeforeAsking()
        try await stage.think()
        let observation = try await stage.act(action, (delay, { stage in
            stage.show(screen("7", element("clear", .button, "AXButton")))
            await stage.announce()
        }))
        #expect(shown(observation) == "7")
        #expect(observation.measurement.settleEvidence == .quietAfterChange)
        let waited = try #require(observation.measurement.settleDuration)
        #expect(waited <= .milliseconds(delay + 80), "\(waited)")
        try await stage.observer.validateElementReferences(in: click, generation: observation.generation)
        await stage.observer.stop()
    }

    @Test("what comes late is still waited for", arguments: [
        "focusFirst", "sheet", "loading", "saving", "loadingForAButton", "savingForAButton", "page", "slow",
    ])
    func late(what: String) async throws {
        let stage = Stage()
        // Its name ends as the words that say something is under way do.
        let export = element("export", .button, "AXButton", value: "Exportar…")
        try await stage.readBeforeAsking(what.hasSuffix("ForAButton") ? screen("0", export) : screen("0"))
        try await stage.think()
        let observation = try await stage.act(click, (20, { stage in
            switch what {
            case "focusFirst": stage.show(screen("0", focused: true)); await stage.announce(.focusChanged)
            case "sheet": stage.show(screen("1")); await stage.announce(.windowCreated)
            case "loading", "loadingForAButton": stage.show(screen("0", element("wait", .other, "AXProgressIndicator"))); await stage.announce(.treeChanged)
            // Said in words alone, and the sheet comes after them.
            case "saving", "savingForAButton": stage.show(screen("0", element("note", .staticText, "AXStaticText", value: "Salvando…"))); await stage.announce(.treeChanged)
            case "page": stage.show(screen("0", element("page", .other, "AXWebArea"))); await stage.announce(.treeChanged)
            default: break
            }
        }), (300, { stage in
            stage.show(screen("whole"))
            await stage.announce(what.hasPrefix("saving") ? .windowCreated : .treeChanged)
        }))
        #expect(shown(observation) == "whole")
        await stage.observer.stop()
    }

    @Test("an old screen that may have changed in silence keeps the whole wait", arguments: [
        "announcesNothing", "listenedToTooLate", "announcedSince", "page", "tooOld",
    ])
    func inDoubt(why: String) async throws {
        let stage = Stage(announces: why == "announcesNothing" ? nil : why != "listenedToTooLate")
        let page = element("page", .other, "AXWebArea")
        try await stage.readBeforeAsking(why == "page" ? screen("0", page) : screen("0"))
        if why == "listenedToTooLate" { stage.reader.setAnnouncesChanges(true) }
        try await stage.think(why == "tooOld" ? .seconds(4) : .milliseconds(1_500))
        if why == "announcedSince" { await stage.announce() }
        let observation = try await stage.act(click, (28, { stage in
            stage.show(why == "page" ? screen("7", page) : screen("7"))
            await stage.announce()
        }))
        #expect(shown(observation) == "7")
        #expect(observation.measurement.settleEvidence == .timeout)
        await stage.observer.stop()
    }

    @Test("an application the request opened is listened to before its first reading")
    func justOpened() async throws {
        let stage = Stage()
        stage.show(AccessibilitySnapshot(app: desk, elements: [], capturedAt: Date()))
        await stage.observer.beginActiveObservation()
        _ = try await stage.time.run { try await stage.observer.currentDetailedObservation() }
        try await stage.readBeforeAsking()
        try await stage.think()
        let observation = try await stage.act(click, (28, { stage in
            stage.show(screen("7"))
            await stage.announce()
        }))
        #expect(shown(observation) == "7")
        #expect(observation.measurement.settleEvidence == .heardDuringAction)
        await stage.observer.stop()
    }

    @Test("an application still starting, which refused to be listened to, is asked again once it was read")
    func stillStarting() async throws {
        let stage = Stage()
        stage.reader.refuseNextSubscription()
        try await stage.readBeforeAsking()
        try #require(stage.reader.observesChanges(of: sums) == true)
        await stage.announce()
        await stage.observer.stop()
    }

    @Test("a reading that outlived its request is not trusted by the next one: nobody listened in between", arguments: [true, false])
    func outlivedItsRequest(ends: Bool) async throws {
        let time = SteppedObservationClock()
        let window = Rect(x: 0, y: 0, width: 400, height: 300)
        let reader = StagedReader(.init(front: sums, title: "Somas", identity: 1, window: window, isPage: false), clock: time)
        var configuration = ScreenObserverConfiguration(ownProcessID: -1, frontmostLookupTimeout: .seconds(60))
        configuration.notificationsEndWait = false
        configuration.pageScanQuery = nil
        let observer = ScreenObserver(accessibilityReader: reader, screenSource: FakeScreenSource(), configuration: configuration,
                                      observationClock: time)
        await observer.beginActiveObservation(readingAhead: false)
        #expect(await SignalWait.poll(every: .milliseconds(1)) { reader.listenerCount == 1 })
        time.after(.milliseconds(20)) { if ends { await observer.endActiveObservation() } }
        _ = try await time.run { try await observer.currentDetailedObservation() }
        try await time.run { try await time.sleep(for: .seconds(1)) }
        await observer.beginActiveObservation(readingAhead: false)
        try await time.run { try await time.sleep(for: .milliseconds(500)) }
        await observer.listenBeforeAction()
        time.after(.milliseconds(28)) {
            reader.change { $0.value = "7" }
            reader.announce(.valueChanged)
            #expect(await SignalWait.poll(every: .milliseconds(1)) { await observer.testingSignalsHeard() > 0 })
        }
        let observation = try await time.run { try await observer.reobserveDetailed(after: .press(try! KeyCombo(key: "7"))) }
        #expect((observation.measurement.settleEvidence == .timeout) == ends)
        await observer.stop()
    }
}
