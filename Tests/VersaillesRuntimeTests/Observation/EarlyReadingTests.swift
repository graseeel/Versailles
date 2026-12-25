import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private let notes = AppRef(bundleID: "com.example.notes", name: "Notas", pid: 9)

private func element(_ id: String, _ role: ElementRole, _ raw: String, label: String? = nil, value: String? = nil) -> ScreenElement {
    ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, label: label, value: value,
                  frame: Rect(x: 0, y: 0, width: 100, height: 30), app: notes)
}

private func screen(_ extra: ScreenElement...) -> AccessibilitySnapshot {
    AccessibilitySnapshot(app: notes, elements: [element("add", .button, "AXButton", label: "Adicionar")] + extra,
                          capturedAt: Date())
}

private let item = element("item", .staticText, "AXStaticText", value: "Ligar para a escola")
private let press = Action.click(target: .element(ElementID(rawValue: "add")), button: .left, count: 1)

/// What the wait handed out, in order.
private final class HandedOut: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    /// Called as each reading is handed out, before the wait sleeps again: stops the stepped time there. Only
    /// while a test looks at the handing-out itself (`freezeOnNote`): a wait driven to its ceiling must go past it.
    var onNote: (@Sendable () -> Void)?
    var freezeOnNote = false
    var all: [String] { lock.withLock { stored } }
    func note(_ reading: EarlyReading) {
        lock.withLock {
            switch reading {
            case let .screen(observation): stored.append("screen:\(observation.update.snapshot.elements.count)")
            case .changed: stored.append("changed")
            }
        }
        if freezeOnNote { onNote?() }
    }
}

/// The observer set as the app sets it: a notification alone never ends the wait.
private struct Stage {
    let reader: FakeAccessibilityReader
    let observer: ScreenObserver
    let time: SteppedObservationClock
    let handedOut = HandedOut()

    /// The observer's time stands still unless the test lets it run (`time.run`): however slow the machine, the screen read
    /// here is a recent one when the action comes, and the wait has the ceiling it has in the application.
    static func make(announces: Bool?) async throws -> Stage {
        let reader = FakeAccessibilityReader(snapshots: [screen()], frontmost: notes)
        reader.setAnnouncesChanges(announces)
        var configuration = ScreenObserverConfiguration(ownProcessID: -1, frontmostLookupTimeout: .seconds(60))
        configuration.notificationsEndWait = false
        let time = SteppedObservationClock()
        let observer = ScreenObserver(accessibilityReader: reader, screenSource: FakeScreenSource(), configuration: configuration,
                                      observationClock: time)
        await observer.beginActiveObservation()
        _ = try await observer.currentDetailedObservation()
        let stage = Stage(reader: reader, observer: observer, time: time)
        // The moment a reading is handed out is the moment the test looks at: freeze the wait's time there, so a
        // stall afterwards cannot let the wait end behind the test's back.
        stage.handedOut.onNote = { time.freeze() }
        return stage
    }

    func show(_ snapshot: AccessibilitySnapshot) { reader.setSnapshots([snapshot], frontmost: notes) }

    func announce(_ kind: AccessibilityChange.Kind = .treeChanged) async {
        let before = await observer.testingSignalsHeard()
        reader.emitChange(AccessibilityChange(kind: kind, app: notes, at: Date()))
        #expect(await SignalWait.poll(every: .milliseconds(1)) { await observer.testingSignalsHeard() > before })
    }

    func wait(after action: Action = press) -> Task<ScreenObservation, Error> {
        Task { [observer, handedOut] in try await observer.reobserveDetailed(after: action) { handedOut.note($0) } }
    }

    /// Time runs until something is handed out, and stops there.
    func untilHandedOut() async {
        handedOut.freezeOnNote = true
        defer { handedOut.freezeOnNote = false }
        #expect(await time.run { await SignalWait.poll(every: .milliseconds(1)) { !handedOut.all.isEmpty } })
    }

    /// Time runs until the wait ends by itself.
    func end(of waiting: Task<ScreenObservation, Error>) async throws -> ScreenObservation {
        try await time.run { try await waiting.value }
    }
}

@Suite("Readings handed out while the wait after an action runs", .timeLimit(.minutes(5)))
struct EarlyReadingTests {
    @Test("a silent application: the screen that shows the effect is handed out, once")
    func silentApplication() async throws {
        let stage = try await Stage.make(announces: false)
        await stage.observer.listenBeforeAction()
        stage.show(screen(item))
        let waiting = stage.wait()
        await stage.untilHandedOut()
        #expect(stage.handedOut.all == ["screen:2"])
        waiting.cancel()
        await stage.observer.stop()
    }

    @Test("handing it out does not shorten the wait: it still goes to the ceiling and reads again")
    func silentToTheCeiling() async throws {
        let ceiling = ScreenObserverConfiguration().settleTimeout
        let stage = try await Stage.make(announces: false)
        stage.show(screen(item))
        let measurement = try await stage.end(of: stage.wait()).measurement
        #expect(measurement.settleEvidence == .timeout)
        #expect(try #require(measurement.settleDuration) >= ceiling)
        await stage.observer.stop()
    }

    @Test("nothing on the handed out screen may be acted on while the wait runs")
    func notToBeActedOn() async throws {
        let stage = try await Stage.make(announces: false)
        stage.show(screen(item))
        let waiting = stage.wait()
        await stage.untilHandedOut()
        let generation = await stage.observer.currentGeneration()
        await #expect(throws: ScreenObserverError.self) {
            try await stage.observer.validateElementReferences(in: press, generation: generation)
        }
        waiting.cancel()
        await stage.observer.stop()
    }

    @Test("a screen that shows nothing yet is looked at twice before it is handed out")
    func unchangedScreen() async throws {
        let stage = try await Stage.make(announces: false)
        let before = stage.reader.recordedQueries().count
        let waiting = stage.wait()
        await stage.untilHandedOut()
        #expect(stage.reader.recordedQueries().count - before >= 2)
        #expect(stage.handedOut.all == ["screen:1"])
        waiting.cancel()
        await stage.observer.stop()
    }

    @Test("an application that announces its changes and goes quiet ends the wait: no early reading is needed")
    func quietEndsTheWait() async throws {
        let stage = try await Stage.make(announces: true)
        await stage.observer.listenBeforeAction()
        stage.show(screen(item))
        await stage.announce()
        let observation = try await stage.end(of: stage.wait())
        #expect(observation.measurement.settleEvidence == .quietAfterChange)
        #expect(observation.update.snapshot.elements.count == 2)
        #expect(stage.handedOut.all.isEmpty)
        // This one is the screen now: its elements may be acted on.
        try await stage.observer.validateElementReferences(in: press, generation: observation.generation)
        await stage.observer.stop()
    }

    @Test("quiet does not end it when nobody listened, a window came, or the application may not announce",
          arguments: ["notListening", "window", "unknown"])
    func quietIsNotEnough(why: String) async throws {
        let stage = try await Stage.make(announces: why == "unknown" ? nil : true)
        if why != "notListening" { await stage.observer.listenBeforeAction() }
        stage.show(screen(item))
        await stage.announce(why == "window" ? .windowCreated : .treeChanged)
        #expect(try await stage.end(of: stage.wait()).measurement.settleEvidence == .timeout)
        await stage.observer.stop()
    }

    @Test("a change after the early reading voids it, and two equal readings then end the wait")
    func changedAfterwards() async throws {
        let stage = try await Stage.make(announces: false)
        await stage.observer.listenBeforeAction()
        stage.show(screen(item))
        let waiting = stage.wait()
        await stage.untilHandedOut()
        stage.show(screen(item, element("b", .staticText, "AXStaticText", value: "Comprar pão")))
        await stage.announce()
        #expect(stage.handedOut.all == ["screen:2", "changed"])
        let observation = try await stage.end(of: waiting)
        #expect(observation.measurement.settleEvidence == .sameTwice)
        #expect(observation.update.snapshot.elements.count == 3)
        #expect(stage.handedOut.all == ["screen:2", "changed"], "no second early reading")
        await stage.observer.stop()
    }

    @Test("a wait nobody reads ahead of hands out nothing, and quiet ends it just the same")
    func withoutReader() async throws {
        let stage = try await Stage.make(announces: true)
        await stage.observer.listenBeforeAction()
        stage.show(screen(item))
        await stage.announce()
        let observation = try await stage.time.run { try await stage.observer.reobserveDetailed(after: press) }
        #expect(observation.measurement.settleEvidence == .quietAfterChange)
        await stage.observer.stop()
    }

    @Test("a cancelled wait ends at once")
    func cancelled() async throws {
        let stage = try await Stage.make(announces: false)
        let waiting = stage.wait()
        await stage.untilHandedOut()
        waiting.cancel()
        await #expect(throws: CancellationError.self) { _ = try await waiting.value }
        await stage.observer.stop()
    }

    @Test("what counts as new content: not focus, a busy indicator, a scroll, nor a press on a tab or a row")
    func newContent() throws {
        func brings(_ after: AccessibilitySnapshot, _ action: Action = press) -> Bool {
            ScreenObserver.showsNewContent(from: screen(), to: after, after: action)
        }
        #expect(brings(screen(item)))
        #expect(brings(screen(item), try #require(Action(line: "press down"))))
        #expect(!brings(screen()))
        #expect(!brings(screen(element("w", .other, "AXBusyIndicator"))))
        #expect(!brings(screen(item), .scroll(target: .focused, dx: 0, dy: 300)))
        for role in [ElementRole.tab, .radio, .row, .cell, .link] {
            let row = element("add", role, "AX")
            let before = AccessibilitySnapshot(app: notes, elements: [row], capturedAt: Date())
            let after = AccessibilitySnapshot(app: notes, elements: [row, item], capturedAt: Date())
            #expect(!ScreenObserver.showsNewContent(from: before, to: after, after: press), "\(role)")
        }
        var focused = screen()
        focused.elements[0].isFocused = true
        #expect(!brings(focused))
        var elsewhere = screen(item)
        elsewhere.windowTitle = "Outra"
        #expect(!brings(elsewhere))
    }
}
