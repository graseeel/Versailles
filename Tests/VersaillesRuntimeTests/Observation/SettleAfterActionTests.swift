import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

private let calc = AppRef(bundleID: "com.example.calc", name: "Calc", pid: 7)

private func screen(_ value: String, extra: [ScreenElement] = [], focused: Bool = false) -> AccessibilitySnapshot {
    let display = ScreenElement(id: ElementID(rawValue: "e1"), role: .staticText, rawRole: "AXStaticText", value: value,
                                frame: Rect(x: 0, y: 0, width: 200, height: 40), app: calc)
    let button = ScreenElement(id: ElementID(rawValue: "e2"), role: .button, rawRole: "AXButton", title: "7",
                               frame: Rect(x: 0, y: 50, width: 40, height: 40), isFocused: focused, app: calc)
    return AccessibilitySnapshot(app: calc, elements: [display, button] + extra, capturedAt: Date())
}

private func changedFrame() -> ScreenFrame {
    ScreenFrame(id: UInt64.random(in: 1 ... .max), display: DisplayID(rawValue: 1), capturedAt: Date(),
                frameInPoints: Rect(x: 0, y: 0, width: 1440, height: 900), scale: 1,
                image: ImagePayload(data: Data([1]), mimeType: "image/jpeg", pixelWidth: 8, pixelHeight: 8),
                changeRatio: 0.004)
}

/// The observer with a screen that can be changed at a chosen moment. Its time is the test's (`SteppedObservationClock`):
/// a change comes at its instant on any machine, and a ceiling that is waited out costs nothing.
private struct Stage {
    let reader: FakeAccessibilityReader
    let screenSource: FakeScreenSource
    let observer: ScreenObserver
    let time: SteppedObservationClock
    let ceiling: Duration

    /// Below the clock's `guardsFrom`, so that it is time the test moves.
    static let patientCeiling = Duration.seconds(3)

    /// `ceiling` is far above the real 450 ms where a test is about what ends the wait before it.
    static func make(ceiling: Duration = Stage.patientCeiling, listeningAge: Duration = .seconds(60)) async throws -> Stage {
        let reader = FakeAccessibilityReader(snapshots: [screen("0")], frontmost: calc)
        let source = FakeScreenSource()
        var configuration = ScreenObserverConfiguration(settleTimeout: ceiling, ownProcessID: -1, frontmostLookupTimeout: .seconds(60))
        configuration.streamsFrames = true
        configuration.listeningSnapshotAge = listeningAge
        let time = SteppedObservationClock()
        let observer = ScreenObserver(accessibilityReader: reader, screenSource: source, configuration: configuration, observationClock: time)
        await observer.beginActiveObservation()
        let stage = Stage(reader: reader, screenSource: source, observer: observer, time: time, ceiling: ceiling)
        try await stage.look()
        return stage
    }

    /// Time with nothing happening.
    func letPass(_ duration: Duration) async throws {
        try await time.run { try await time.sleep(for: duration) }
    }

    /// A reading of the screen, outside of any wait.
    func look() async throws {
        _ = try await time.run { try await observer.currentDetailedObservation() }
    }

    /// Something that announces itself, waited for until the observer has it.
    func untilHeard(_ announce: () -> Void) async {
        let before = await observer.testingSignalsHeard()
        announce()
        #expect(await SignalWait.poll(every: .milliseconds(1)) { await observer.testingSignalsHeard() > before })
    }

    func show(_ snapshot: AccessibilitySnapshot) { reader.setSnapshots([snapshot], frontmost: calc) }

    func notify(_ kind: AccessibilityChange.Kind = .valueChanged) {
        reader.emitChange(AccessibilityChange(kind: kind, app: calc, at: Date()))
    }

    /// Something heard while the action runs.
    func signalDuringAction(_ kind: AccessibilityChange.Kind = .valueChanged) async throws {
        await untilHeard { notify(kind) }
    }

    /// The observation the next step is judged against, with `change` happening `delay` after the action ended.
    func reobserve(after delay: Int? = nil, _ change: @escaping @Sendable (Stage) async -> Void = { _ in })
        async throws -> ScreenObservation {
        if let delay { time.after(.milliseconds(delay)) { await change(self) } }
        return try await time.run { try await observer.reobserveDetailed(after: .wait(milliseconds: 0)) }
    }

    /// The wait was ended by what was heard or seen, not by running out.
    func endedEarly(_ observation: ScreenObservation) throws {
        #expect(observation.measurement.settleEvidence != .timeout)
        let settle = try #require(observation.measurement.settleDuration)
        #expect(settle < ceiling, "\(settle), the ceiling")
    }

    static func shown(_ observation: ScreenObservation) -> String? { observation.update.snapshot.elements.first?.value }
}

/// The wait after an action ends early only when the change was heard while the action ran and the tree already shows
/// it. Whatever arrives later is still waited for, so the next step never acts on the old screen.
@Suite("The wait after an action", .serialized)
struct SettleAfterActionTests {
    @Test("a change that happened during the action is read without waiting out the ceiling")
    func heardDuringAction() async throws {
        let stage = try await Stage.make()
        await stage.observer.listenBeforeAction()
        stage.show(screen("7"))
        try await stage.signalDuringAction()
        let observation = try await stage.reobserve()
        #expect(Stage.shown(observation) == "7")
        #expect(observation.measurement.settleEvidence == .heardDuringAction)
        let settle = try #require(observation.measurement.settleDuration)
        #expect(settle < stage.ceiling, "\(settle), the ceiling")
        await stage.observer.stop()
    }

    @Test("a frame during the action counts too, and its picture goes with the tree")
    func heardFrame() async throws {
        let stage = try await Stage.make()
        await stage.observer.listenBeforeAction()
        stage.show(screen("7"))
        await stage.untilHeard { stage.screenSource.enqueueFrame(changedFrame()) }
        let observation = try await stage.reobserve()
        #expect(observation.measurement.settleEvidence == .heardDuringAction)
        #expect(observation.update.image != nil)
        await stage.observer.stop()
    }

    @Test("something else heard during the action never hides a change that comes later", arguments: [50, 200, 400])
    func lateChangeAfterAnUnrelatedSignal(delay: Int) async throws {
        let stage = try await Stage.make()
        await stage.observer.listenBeforeAction()
        // A pressed button takes the focus: heard, but the tree still says the same.
        stage.show(screen("0", focused: true))
        try await stage.signalDuringAction(.focusChanged)
        let observation = try await stage.reobserve(after: delay) { stage in
            stage.show(screen("7"))
            await stage.untilHeard { stage.notify() }
        }
        #expect(Stage.shown(observation) == "7", "change at \(delay) ms")
        try stage.endedEarly(observation)
        await stage.observer.stop()
    }

    @Test("with nothing heard during the action, the first signal after it is waited for", arguments: [50, 200, 400])
    func lateChangeInSilence(delay: Int) async throws {
        let stage = try await Stage.make()
        await stage.observer.listenBeforeAction()
        let observation = try await stage.reobserve(after: delay) { stage in
            stage.show(screen("7"))
            await stage.untilHeard { stage.notify() }
        }
        #expect(Stage.shown(observation) == "7", "change at \(delay) ms")
        try stage.endedEarly(observation)
        await stage.observer.stop()
    }

    @Test("a late change that only the picture announces is waited for as well", arguments: [50, 200, 400])
    func lateFrame(delay: Int) async throws {
        let stage = try await Stage.make()
        await stage.observer.listenBeforeAction()
        stage.show(screen("0", focused: true))
        try await stage.signalDuringAction(.focusChanged)
        let observation = try await stage.reobserve(after: delay) { stage in
            stage.show(screen("7"))
            await stage.untilHeard { stage.screenSource.enqueueFrame(changedFrame()) }
        }
        #expect(Stage.shown(observation) == "7", "change at \(delay) ms")
        try stage.endedEarly(observation)
        await stage.observer.stop()
    }

    @Test("a first stage that only adds or disables something is not the end of it", arguments: [50, 200, 400])
    func twoStages(delay: Int) async throws {
        let spinner = ScreenElement(id: ElementID(rawValue: "e3"), role: .other, rawRole: "AXProgressIndicator",
                                    frame: Rect(x: 0, y: 100, width: 20, height: 20), app: calc)
        let stage = try await Stage.make()
        await stage.observer.listenBeforeAction()
        stage.show(screen("0", extra: [spinner]))
        try await stage.signalDuringAction(.treeChanged)
        let observation = try await stage.reobserve(after: delay) { stage in
            stage.show(screen("done"))
            await stage.untilHeard { stage.notify(.treeChanged) }
        }
        #expect(Stage.shown(observation) == "done", "second stage at \(delay) ms")
        // At 50 ms the second stage is in the reading made for what was heard during the action. A word is not the whole
        // effect, so the ordinary wait runs out; later, the second stage's own signal ends it.
        if delay > 150 { try stage.endedEarly(observation) }
        await stage.observer.stop()
    }

    @Test("what counts as the whole effect")
    func settledChange() throws {
        let extra = ScreenElement(id: ElementID(rawValue: "e3"), role: .button, rawRole: "AXButton", app: calc)
        let scroll = try #require(Action(line: "scroll focused 0,-400"))
        let key = try #require(Action(line: "press 7"))
        func settled(_ after: AccessibilitySnapshot, _ action: Action) -> Bool {
            ScreenObserver.showsSettledChange(from: screen("0"), to: after, after: action)
        }
        #expect(settled(screen("7"), key))
        #expect(!settled(screen("0"), key), "nothing changed yet")
        #expect(!settled(screen("0", focused: true), key), "focus alone")
        #expect(!settled(screen("7", extra: [extra]), key), "something new may be a first stage")
        #expect(!settled(screen("0", extra: [extra]), scroll), "a scroll may still be gliding")
        #expect(!settled(screen("0"), scroll))
        var retitled = screen("7")
        retitled.windowTitle = "Another page"
        #expect(!settled(retitled, key), "a new window title is a new page")
        #expect(!settled(screen("0:42"), key), "a running time moves by itself")
        #expect(!settled(screen("42%"), key), "so does a percentage")
    }

    @Test("a sentence may only say that the work began, or change by itself", arguments: [
        ("Pronto", "Carregando…"), ("Pronto", "Loading…"), ("Pronto", "Atualizando 3 itens"),
        ("12 não lidas", "13 não lidas"), ("há 1 min", "há 2 min"),
    ])
    func aSentenceIsNotTheEffect(before: String, after: String) throws {
        let key = try #require(Action(line: "press 7"))
        #expect(!ScreenObserver.showsSettledChange(from: screen(before), to: screen(after), after: key))
    }

    @Test("a selection, a search or a press on a row announce content that is still coming")
    func contentStillToCome() throws {
        func snapshot(_ element: ScreenElement) -> AccessibilitySnapshot {
            AccessibilitySnapshot(app: calc, elements: [element], capturedAt: Date())
        }
        func element(_ role: ElementRole, value: String? = nil, label: String? = nil, subrole: String? = nil,
                     selected: Bool = false) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: "e1"), role: role, rawRole: "AX", subrole: subrole, label: label,
                          value: value, frame: Rect(x: 0, y: 0, width: 100, height: 30), isSelected: selected, app: calc)
        }
        func settled(_ old: ScreenElement, _ new: ScreenElement, _ action: Action) -> Bool {
            ScreenObserver.showsSettledChange(from: snapshot(old), to: snapshot(new), after: action)
        }
        let key = try #require(Action(line: "press down"))
        let type = Action.typeText(text: "a", into: .focused)
        let click = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)
        for role in [ElementRole.row, .cell, .radio, .tab, .button, .staticText] {
            #expect(!settled(element(role), element(role, selected: true), key), "selection of \(role)")
        }
        for role in [ElementRole.radio, .tab, .checkbox, .popUpButton, .comboBox, .row, .other] {
            #expect(!settled(element(role, value: "0"), element(role, value: "1"), key), "value of \(role)")
        }
        for label in ["Buscar", "Search mail", "Pesquisar mensagens", "Filtrar", "Endereço e busca"] {
            let empty = element(.textField, value: "", label: label)
            #expect(!settled(empty, element(.textField, value: "a", label: label), type), "\(label)")
        }
        #expect(!settled(element(.textField, value: "", subrole: "AXSearchField"),
                         element(.textField, value: "a", subrole: "AXSearchField"), type))
        for role in [ElementRole.row, .cell, .radio, .tab, .staticText, .group] {
            #expect(!settled(element(role, value: "1"), element(role, value: "2"), click), "press on \(role)")
        }
        // Still read at once: a field, a document, a display after a key or a button.
        #expect(settled(element(.textField, value: "", label: "Nome"), element(.textField, value: "a", label: "Nome"), type))
        #expect(settled(element(.textArea, value: ""), element(.textArea, value: "a"), type))
        #expect(settled(element(.staticText, value: "0"), element(.staticText, value: "7"), key))
        let button = element(.button)
        let display = element(.staticText, value: "0")
        var shown = display
        shown.value = "7"
        var pressed = button
        pressed.id = ElementID(rawValue: "b")
        var shownElement = shown
        shownElement.id = ElementID(rawValue: "d")
        var displayElement = display
        displayElement.id = ElementID(rawValue: "d")
        #expect(ScreenObserver.showsSettledChange(
            from: AccessibilitySnapshot(app: calc, elements: [displayElement, pressed], capturedAt: Date()),
            to: AccessibilitySnapshot(app: calc, elements: [shownElement, pressed], capturedAt: Date()),
            after: .click(target: .element(pressed.id), button: .left, count: 1)
        ))
    }

    @Test("the log says what the wait heard and found, with fixed values only")
    func logOfTheWait() async throws {
        let stage = try await Stage.make()
        await stage.observer.listenBeforeAction()
        stage.show(screen("7"))
        try await stage.signalDuringAction()
        let observation = try await stage.reobserve()
        let line = SettleListening.logLine(.press(try KeyCombo(key: "7")), observation.measurement)
        #expect(line.contains(" heard=1 frames=0 moved=0 changed=yes registered=unknown/unknown app=com.example.calc"),
                "\(line)")
        await stage.observer.stop()
    }

    @Test("an action planned on an old screen keeps the ordinary wait")
    func oldScreen() async throws {
        let stage = try await Stage.make(listeningAge: .seconds(1))
        try await stage.letPass(.milliseconds(1_100))
        await stage.observer.listenBeforeAction()
        stage.show(screen("7"))
        try await stage.signalDuringAction()
        let observation = try await stage.reobserve()
        #expect(observation.measurement.settleEvidence != .heardDuringAction)
        await stage.observer.stop()
    }

    @Test("a window or a sheet that came up keeps the ordinary wait, so what is still coming is read", arguments: [
        50, 200, 400,
    ])
    func newSurface(delay: Int) async throws {
        let stage = try await Stage.make()
        await stage.observer.listenBeforeAction()
        stage.show(screen("half"))
        try await stage.signalDuringAction(.windowCreated)
        let observation = try await stage.reobserve(after: delay) { stage in
            stage.show(screen("whole"))
            await stage.untilHeard { stage.notify(.treeChanged) }
        }
        #expect(Stage.shown(observation) == "whole", "change at \(delay) ms")
        try stage.endedEarly(observation)
        #expect(observation.measurement.settleEvidence != .heardDuringAction)
        await stage.observer.stop()
    }

    @Test("a screen that keeps signalling may still be changing: it keeps the ordinary wait")
    func continuousSignals() async throws {
        let stage = try await Stage.make()
        await stage.observer.listenBeforeAction()
        stage.show(screen("7"))
        try await stage.signalDuringAction()
        // A signal every 20 ms, for longer than the ceiling.
        for tick in 1 ... 200 {
            stage.time.after(.milliseconds(20 * tick)) { await stage.untilHeard { stage.notify(.treeChanged) } }
        }
        let observation = try await stage.reobserve()
        #expect(observation.measurement.settleEvidence != .heardDuringAction)
        let settle = try #require(observation.measurement.settleDuration)
        #expect(settle < stage.ceiling, "\(settle), the ceiling")
        await stage.observer.stop()
    }

    @Test("an action that was not listened to waits as before")
    func notListening() async throws {
        let stage = try await Stage.make(ceiling: .milliseconds(200))
        stage.show(screen("7"))
        try await stage.signalDuringAction()
        let observation = try await stage.reobserve()
        #expect(observation.measurement.settleEvidence == .timeout)
        await stage.observer.stop()
    }

    @Test("listening left over from an action that was never read does not speed up the next one")
    func leftover() async throws {
        let stage = try await Stage.make(ceiling: .milliseconds(200))
        await stage.observer.listenBeforeAction()
        stage.show(screen("7"))
        try await stage.signalDuringAction()
        // The action was cancelled; the screen is observed again before the next one runs.
        try await stage.letPass(.milliseconds(600))
        try await stage.look()
        stage.show(screen("8"))
        let observation = try await stage.reobserve()
        #expect(observation.measurement.settleEvidence != .heardDuringAction)
        await stage.observer.stop()
    }

    @Test("which actions may open something and keep the full wait")
    func openers() throws {
        func element(_ rawRole: String) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: "e1"), role: .button, rawRole: rawRole, app: calc)
        }
        func press(_ line: String) throws -> Action { try #require(Action(line: line)) }
        let click = Action.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)
        for line in ["press cmd+t", "press cmd+n", "press cmd+w", "press return", "press space", "press ctrl+tab",
                     "open \"Calc\"", "open-url https://example.com"] {
            #expect(SettleListening.mayOpenSomething(try press(line), target: nil), "\(line)")
        }
        for line in ["press 7", "press tab", "press down", "press delete", "type \"abc\"", "scroll focused 0,-400"] {
            #expect(!SettleListening.mayOpenSomething(try press(line), target: nil), "\(line)")
        }
        #expect(SettleListening.mayOpenSomething(.typeText(text: "a\n", into: .focused), target: nil))
        #expect(!SettleListening.mayOpenSomething(click, target: element("AXButton")))
        for opener in ["AXLink", "AXMenuItem", "AXPopUpButton", "AXMenuButton", "AXDockItem"] {
            #expect(SettleListening.mayOpenSomething(click, target: element(opener)), "\(opener)")
        }
        #expect(SettleListening.mayOpenSomething(click, target: nil), "a point has no role to judge by")
    }

    @Test("the log line says why the wait ended and how long it took, with no screen text")
    func logLine() async throws {
        let stage = try await Stage.make()
        await stage.observer.listenBeforeAction()
        stage.show(screen("987654321"))
        try await stage.signalDuringAction()
        let observation = try await stage.reobserve()
        let line = SettleListening.logLine(.press(try KeyCombo(key: "7")), observation.measurement)
        #expect(line.hasPrefix("settle action="), "\(line)")
        #expect(line.contains("end=heardDuringAction settleMs="), "\(line)")
        #expect(line.contains(" readMs="), "\(line)")
        #expect(!line.contains("987654321"))
        await stage.observer.stop()
    }
}

/// Records, in order, when the loop asked to listen and what it re-observed.
private actor ListeningSpy: Observer {
    private(set) var calls: [String] = []
    private let update = ObservationUpdate(snapshot: LoopTestFixtures.snapshot(), generation: 1)

    func listenBeforeAction() async { calls.append("listen") }
    func currentObservation() async throws -> ObservationUpdate { update }
    func reobserve(after action: Action) async throws -> ObservationUpdate {
        calls.append(LoopDiagnostics.verb(of: action))
        return update
    }
}

@Suite("The loop listens before the actions that stay on their screen")
struct ListeningInTheLoopTests {
    @Test("typing is listened to; a shortcut that opens a tab is not")
    func perStep() async throws {
        let steps = [
            LoopTestFixtures.step(.typeText(text: "a", into: .focused), origin: .fastPath),
            LoopTestFixtures.step(.press(try KeyCombo(key: "t", modifiers: [.command])), origin: .fastPath),
            LoopTestFixtures.step(.press(try KeyCombo(key: "7")), origin: .fastPath),
        ]
        let spy = ListeningSpy()
        let coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
            router: FakeTurnRouter(routeHandler: { _, _ in .local(steps: steps) }),
            gate: FakeStepGate(), executor: FakeStepExecutor(), observer: spy, voice: FakeVoiceIO(),
            overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()
        ))
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("digita a, abre uma aba e aperta 7"))
        let calls = await spy.calls
        await coordinator.stop()
        #expect(calls.count == 5, "\(calls)")
        #expect(calls.first == "listen", "\(calls)")
        #expect(calls.filter { $0 == "listen" }.count == 2, "\(calls)")
        #expect(calls.count == 5 && calls[2] != "listen" && calls[3] == "listen", "\(calls)")
    }
}

/// How the app configures the observer: one application at a time, no frame stream, nothing at all while idle.
@Suite("The observation the app runs", .serialized)
struct LiveObservationTests {
    private let mail = AppRef(bundleID: "com.example.mail", name: "Mail", pid: 9)

    private let time = SteppedObservationClock()

    private func make() -> (FakeAccessibilityReader, FakeScreenSource, ScreenObserver) {
        let reader = FakeAccessibilityReader(snapshots: [screen("0")], frontmost: calc)
        let source = FakeScreenSource()
        var configuration = ScreenObserverConfiguration(settleTimeout: .milliseconds(450), ownProcessID: -1, frontmostLookupTimeout: .seconds(60))
        configuration.streamsFrames = false
        configuration.notificationsEndWait = false
        return (reader, source, ScreenObserver(accessibilityReader: reader, screenSource: source, configuration: configuration, observationClock: time))
    }

    /// Announces `kind` and comes back once the observer has it.
    private func announce(_ kind: AccessibilityChange.Kind, _ reader: FakeAccessibilityReader, to observer: ScreenObserver) async {
        let before = await observer.testingSignalsHeard()
        reader.emitChange(AccessibilityChange(kind: kind, app: calc, at: Date()))
        #expect(await SignalWait.poll(every: .milliseconds(1)) { await observer.testingSignalsHeard() > before })
    }

    private func heard(by observer: ScreenObserver, _ reader: FakeAccessibilityReader, from app: AppRef, listening: Bool = false) async throws -> Int? {
        reader.setSnapshots([screen("0")], frontmost: calc)
        time.after(.milliseconds(100)) {
            if listening { return await announce(.valueChanged, reader, to: observer) }
            reader.emitChange(AccessibilityChange(kind: .valueChanged, app: app, at: Date()))
            // Time for it to be heard, if anybody listened.
            try? await Task.sleep(for: .milliseconds(30))
        }
        let observation = try await time.run { try await observer.reobserveDetailed(after: .wait(milliseconds: 0)) }
        return observation.measurement.settleDiagnostics?.heard
    }

    @Test("nothing is listened to or captured while idle, only the app in front while active")
    func idleAndActive() async throws {
        let (reader, source, observer) = make()
        _ = try await observer.currentDetailedObservation()
        #expect(try await heard(by: observer, reader, from: calc) == 0, "idle before")
        await observer.beginActiveObservation()
        #expect(try await heard(by: observer, reader, from: calc, listening: true) == 1)
        #expect(try await heard(by: observer, reader, from: mail) == 0, "another app is not listened to")
        await observer.endActiveObservation()
        #expect(try await heard(by: observer, reader, from: calc) == 0, "idle after")
        #expect(source.recordedStreamConfigurations().isEmpty)
        await observer.stop()
    }

    @Test("the log says when the first and the last notification came, and of which kinds")
    func firstLastAndKinds() async throws {
        let (reader, _, observer) = make()
        await observer.beginActiveObservation()
        _ = try await observer.currentDetailedObservation()
        time.after(.milliseconds(40)) { await announce(.windowCreated, reader, to: observer) }
        time.after(.milliseconds(120)) { await announce(.focusChanged, reader, to: observer) }
        let observation = try await time.run { try await observer.reobserveDetailed(after: .openApplication(name: "x")) }
        let seen = try #require(observation.measurement.settleDiagnostics)
        let first = try #require(seen.firstMs), last = try #require(seen.lastMs)
        #expect(first == 40 && last == 120, "first=\(first) last=\(last)")
        #expect(seen.kinds == ["focusChanged", "windowCreated"])
        let line = SettleListening.logLine(.openApplication(name: "x"), observation.measurement)
        #expect(line.hasSuffix(" first=\(first) last=\(last) kinds=focusChanged,windowCreated"), "\(line)")
        await observer.stop()
    }

    @Test("the first notification does not end the ordinary wait")
    func firstNotificationDoesNotEndTheWait() async throws {
        let (reader, _, observer) = make()
        await observer.beginActiveObservation()
        _ = try await observer.currentDetailedObservation()
        time.after(.milliseconds(30)) { await announce(.valueChanged, reader, to: observer) }
        time.after(.milliseconds(300)) { reader.setSnapshots([screen("late")], frontmost: calc) }
        let observation = try await time.run { try await observer.reobserveDetailed(after: .openApplication(name: "x")) }
        #expect(Stage.shown(observation) == "late")
        #expect(observation.measurement.settleEvidence == .timeout)
        await observer.stop()
    }
}
