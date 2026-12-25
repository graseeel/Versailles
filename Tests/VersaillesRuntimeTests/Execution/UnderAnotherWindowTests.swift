import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

private let app = AppRef(bundleID: "dev.test.browser", name: "Navegador", pid: 50)
private let home = Rect(x: 0, y: 0, width: 1000, height: 800)
/// A video left floating over the corner at the bottom left.
private let floating = Rect(x: 0, y: 500, width: 400, height: 300)

private func element(_ id: String, _ role: ElementRole, _ rawRole: String, _ frame: Rect, actions: [String] = []) -> ScreenElement {
    ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, label: id, frame: frame, isEnabled: true,
                  actions: actions, app: app)
}

/// A page with windows over it. The bar moves by its own increment, by the arrow keys while it has the focus, and by a click.
private final class CoveredReader: AccessibilityReader, @unchecked Sendable {
    let base: FakeAccessibilityReader
    let windows: [WindowCover.Window]
    /// The page's own thing over everything but this.
    var onlyReachable: Rect?
    var second = 60
    var stepSize = 5
    var takesFocus = true
    var focused = false
    var steps: [String] = []
    var onStep: (@Sendable () -> Void)?
    var pointsChecked: [Point] = []
    let lock = NSRecursiveLock()

    init(_ elements: [ScreenElement], windows: [WindowCover.Window]) {
        base = FakeAccessibilityReader(snapshots: [AccessibilitySnapshot(
            app: app, windowTitle: "Aula", elements: elements, capturedAt: Date(timeIntervalSince1970: 0))], frontmost: app)
        self.windows = windows
    }

    func frontmostApplication() async throws -> AppRef? { app }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
    func element(at point: Point) async throws -> ScreenElement? {
        windows.contains { $0.frame.contains(point) } ? nil : try await base.element(at: point)
    }
    func windowCover(over element: ScreenElement) async -> WindowCover? { WindowCover(home: home, windows: windows) }
    func windowCover(overFrontWindowOf app: AppRef) async -> WindowCover? { WindowCover(home: home, windows: windows) }
    func windowInFront(of app: AppRef, at point: Point?) async -> Rect? { home }
    func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        var live = try await base.pin(approved)
        lock.withLock {
            if live.role == .slider { (live.value, live.isFocused) = ("\(second)", focused) }
        }
        return live
    }
    func pin(_ approved: ScreenElement, at point: Point) async throws -> ScreenElement {
        let free = lock.withLock {
            pointsChecked.append(point)
            return onlyReachable?.contains(point) ?? true
        }
        guard free, !windows.contains(where: { $0.frame.contains(point) }) else { throw ApprovedElementError.covered(approved.id) }
        return try await pin(approved)
    }
    func move(_ name: String, by seconds: Int) {
        let then = lock.withLock {
            steps.append(name)
            second += seconds
            return onStep
        }
        then?()
    }
    func perform(_ actionName: String, on element: ElementID) async throws {
        move(actionName, by: actionName == "AXIncrement" ? stepSize : -stepSize)
    }
    func setValue(_ value: String, on element: ElementID) async throws {}
    func focus(_ element: ElementID) async throws { lock.withLock { focused = takesFocus } }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }
}

/// The keyboard and the mouse of the same page.
private final class PageInput: InputDriver, @unchecked Sendable {
    let base = FakeInputDriver()
    let page: CoveredReader
    init(_ page: CoveredReader) { self.page = page }
    var userActivity: AsyncStream<UserInputEvent> { base.userActivity }
    func execute(_ primitive: InputPrimitive) async throws {
        try await base.execute(primitive)
        switch primitive {
        case let .press(combo) where page.lock.withLock({ page.focused }):
            page.move(combo.key, by: combo.key == "right" ? page.stepSize : -page.stepSize)
        case let .click(_, point, _) where point.y > 690 && point.y < 710:
            page.lock.withLock { page.second = Int((point.x / 1000 * 600).rounded()) }
        default: break
        }
    }
}

@Suite("A target under another window", .timeLimit(.minutes(5)))
struct UnderAnotherWindowTests {
    private struct Run {
        var result: ActionExecutionResult
        var input: [InputPrimitive]
        var page: CoveredReader
        var log: [String]
        var slept: [Duration]
        var clicks: [Point] { input.compactMap { if case let .click(_, point, _) = $0 { point } else { nil } } }
        var wheels: [Point] { input.compactMap { if case let .scroll(point, _, _) = $0 { point } else { nil } } }
        var failure: String? { if case let .failed(reason) = result.outcome { reason } else { nil } }
    }

    private static let page = element("page", .other, "AXWebArea", Rect(x: 0, y: 80, width: 1000, height: 720))
    private static func bar(_ actions: [String] = ["AXIncrement", "AXDecrement"]) -> ScreenElement {
        var bar = element("bar", .slider, "AXSlider", Rect(x: 0, y: 697, width: 1000, height: 6), actions: actions)
        (bar.minValue, bar.maxValue, bar.value) = (0, 600, "60")
        return bar
    }
    private static let video = WindowCover.Window(frame: floating, app: app)

    private func run(
        _ action: Action, on target: ScreenElement, windows: [WindowCover.Window] = [video], goal: Int? = nil,
        scrollPoint: Point? = nil, mark: String = "versailles.seek ", beside others: [ScreenElement] = [], set: (CoveredReader) -> Void = { _ in }
    ) async -> Run {
        let reader = CoveredReader([target] + others, windows: windows)
        set(reader)
        let (input, log, clock) = (PageInput(reader), FakeLogSink(), RecordingClock())
        let executor = ActionExecutor(
            input: input, applications: FakeApplicationController(runningApplications: [app]), accessibility: reader,
            eventBus: EventBus(), configuration: ActionExecutorConfiguration(), clock: clock,
            style: { ActionStyle(typingMode: .fastTyping, visibility: .background) }, logSink: log)
        var step = ActionStep(id: UUID(), action: action, origin: .fastPath)
        step.rationale = goal.map { mark + String($0) }
        let result = await executor.executeStep(step, approvedTarget: target, approvedDropTarget: nil, approvedApplication: app,
                                                openURLWith: nil, scrollPoint: scrollPoint)
        return Run(result: result, input: input.base.recordedPrimitives(), page: reader, log: log.records().map(\.message), slept: clock.sleeps)
    }

    private func seek(_ second: Int) -> Action {
        .click(target: .point(Point(x: Double(second) / 600 * 1000, y: 700)), button: .left, count: 1)
    }
    private func click(_ target: ScreenElement) -> Action { .click(target: .element(target.id), button: .left, count: 1) }

    // MARK: Another place of the same thing

    @Test func theClickGoesToTheLargestFreePart() async {
        let card = element("card", .group, "AXGroup", Rect(x: 100, y: 600, width: 500, height: 40))
        let done = await run(click(card), on: card)
        #expect(done.result.outcome == .success)
        #expect(done.clicks == [Point(x: 500, y: 620)])
        #expect(done.page.pointsChecked == [card.frame!.center, Point(x: 500, y: 620)], "the new place is checked as the first was")
        #expect(done.log.contains("covered by=window role=- app=dev.test.browser"), "\(done.log)")
    }

    /// The middle of what is left of a card may be a button of its own ("Excluir"): that is not what was asked for. The
    /// windows are named, so the page is scrolled and the card is clicked where it always was.
    @Test(arguments: [ElementRole.button, .link, .checkbox, .staticText])
    func theClickDoesNotMoveOntoAnotherControlOfTheCard(role: ElementRole) async {
        let card = element("card", .group, "AXGroup", Rect(x: 100, y: 600, width: 500, height: 40))
        var inner = element("inner", role, "AX" + role.rawValue, Rect(x: 460, y: 605, width: 80, height: 30))
        inner.depth = 2
        let done = await run(click(card), on: card, beside: [inner])
        if role == .staticText {
            #expect(done.clicks == [Point(x: 500, y: 620)])
        } else {
            #expect(done.input.isEmpty && done.result.wasRefusedUntouched)
            #expect(done.result.hiddenBehind == [floating])
        }
    }

    @Test func whatIsRefusedAtTheNewPlaceIsRefused() async {
        let card = element("card", .group, "AXGroup", Rect(x: 100, y: 600, width: 500, height: 40))
        let done = await run(click(card), on: card) { $0.onlyReachable = Rect(x: 0, y: 0, width: 10, height: 10) }
        #expect(done.input.isEmpty && done.result.wasRefusedUntouched)
    }

    @Test func aPlaceChosenByThePersonStaysWhereItIs() async {
        let card = element("card", .group, "AXGroup", Rect(x: 100, y: 600, width: 500, height: 40))
        let done = await run(.click(target: .point(Point(x: 200, y: 620)), button: .left, count: 1), on: card)
        #expect(done.input.isEmpty, "no click elsewhere, and no pointer over what another window covers")
        #expect(done.failure.map(ActionExecutor.isUnderWindow) == true)
        #expect(done.result.wasRefusedUntouched && done.slept.isEmpty)
        #expect(done.result.hiddenBehind.isEmpty)
    }

    @Test func aTargetHiddenWholeSaysBehindWhat() async {
        let button = element("button", .group, "AXGroup", Rect(x: 100, y: 600, width: 100, height: 40))
        let done = await run(click(button), on: button)
        #expect(done.input.isEmpty)
        #expect(done.result.hiddenBehind == [floating])
    }

    @Test func thePressNeedsNoFreePlace() async {
        let button = element("button", .button, "AXButton", Rect(x: 100, y: 600, width: 100, height: 40), actions: ["AXPress"])
        let done = await run(click(button), on: button)
        #expect(done.result.outcome == .success && done.input.isEmpty && done.page.steps == ["AXPress"])
    }

    /// A permission or password dialog, a password manager, anything that waits for an answer: refused as before.
    @Test(arguments: [
        WindowCover.Window(frame: floating, app: AppRef(bundleID: "com.apple.SecurityAgent", name: "SecurityAgent", pid: 9)),
        WindowCover.Window(frame: floating, app: AppRef(bundleID: "com.apple.UserNotificationCenter", name: "UserNotificationCenter", pid: 9)),
        WindowCover.Window(frame: floating, app: AppRef(bundleID: "com.1password.1password", name: "1Password", pid: 9)),
        WindowCover.Window(frame: floating, app: app, asksForAnAnswer: true),
    ])
    func nothingGoesAroundADialog(window: WindowCover.Window) async {
        let card = element("card", .group, "AXGroup", Rect(x: 100, y: 600, width: 500, height: 40))
        let clicked = await run(click(card), on: card, windows: [window])
        #expect(clicked.input.isEmpty && clicked.failure != nil && clicked.result.hiddenBehind.isEmpty)
        let scrolled = await run(.scroll(target: .focused, dx: 0, dy: -400), on: Self.page, windows: [window],
                                 scrollPoint: Point(x: 200, y: 700))
        #expect(scrolled.input.isEmpty && scrolled.failure != nil)
        let sought = await run(seek(70), on: Self.bar(), windows: [window], goal: 70)
        #expect(sought.clicks.isEmpty)
    }

    /// The bar's own steps and the arrow keys are no way around it either: the keys could be the dialog's.
    @Test(arguments: [
        WindowCover.Window(frame: floating, app: AppRef(bundleID: "com.apple.SecurityAgent", name: "SecurityAgent", pid: 9)),
        WindowCover.Window(frame: floating, app: app, asksForAnAnswer: true),
    ], [[], ["AXIncrement", "AXDecrement"]])
    func theBarDoesNotMoveUnderADialog(window: WindowCover.Window, actions: [String]) async {
        let sought = await run(seek(70), on: Self.bar(actions), windows: [window], goal: 70)
        #expect(sought.input.isEmpty && sought.page.steps.isEmpty && !sought.page.focused)
        #expect(sought.result.wasRefusedUntouched)
    }

    // MARK: The wheel

    @Test func theWheelTurnsOverAnyFreePlaceOfThePage() async {
        let done = await run(.scroll(target: .focused, dx: 0, dy: -400), on: Self.page, scrollPoint: Point(x: 200, y: 700))
        #expect(done.result.outcome == .success && done.wheels.count == 1)
        #expect(done.wheels.allSatisfy { Self.page.frame!.contains($0) && !floating.contains($0) })
        // Something of the page itself is over most of it.
        let little = await run(.scroll(target: .focused, dx: 0, dy: -400), on: Self.page, windows: [], scrollPoint: Point(x: 500, y: 440)) {
            $0.onlyReachable = Rect(x: 650, y: 200, width: 100, height: 600)
        }
        #expect(little.wheels.count == 1 && little.wheels.allSatisfy { $0.x == 700 })
    }

    @Test func aPageCoveredWholeIsNotScrolled() async {
        let done = await run(.scroll(target: .focused, dx: 0, dy: -400), on: Self.page,
                             windows: [WindowCover.Window(frame: home, app: app)], scrollPoint: Point(x: 200, y: 700))
        #expect(done.input.isEmpty && done.failure != nil)
    }

    // MARK: The media

    @Test(arguments: [(70, 5, 2), (70, 10, 1), (75, 5, 3), (72, 5, 2), (50, 5, 2), (30, 5, 6)])
    func theBarGoesThereByItsOwnSteps(goal: Int, size: Int, count: Int) async {
        let done = await run(seek(goal), on: Self.bar(), goal: goal) { $0.stepSize = size }
        #expect(done.result.outcome == .success, "\(done.failure ?? "")")
        #expect(done.input.isEmpty, "no mouse, no key")
        #expect(done.page.steps == Array(repeating: goal > 60 ? "AXIncrement" : "AXDecrement", count: count))
        #expect(goal > 60 ? done.page.second <= goal : done.page.second >= goal)
        #expect(done.slept.reduce(.zero, +) < .milliseconds(300))
    }

    @Test func aBarThatDoesNotMoveGetsOneStepOnly() async {
        let done = await run(seek(70), on: Self.bar(), goal: 70) { $0.stepSize = 0 }
        #expect(done.page.steps.count == 1)
        #expect(done.result.wasRefusedUntouched, "decided again, by whoever reads the screen")
    }

    @Test func aStepLargerThanWhatWasAskedIsTakenBack() async {
        let done = await run(seek(65), on: Self.bar(), goal: 65) { $0.stepSize = 10 }
        #expect(done.page.steps == ["AXIncrement", "AXDecrement"] && done.page.second == 60)
        #expect(done.result.wasRefusedUntouched)
    }

    @Test func aBarWithNoStepsGetsTheArrowWithTheFocusOnIt() async {
        let done = await run(seek(50), on: Self.bar([]), goal: 50)
        #expect(done.result.outcome == .success && done.page.steps == ["left", "left"])
        let unfocused = await run(seek(50), on: Self.bar([]), goal: 50) { $0.takesFocus = false }
        #expect(unfocused.input.isEmpty && unfocused.result.wasRefusedUntouched)
    }

    /// Minute 6 is far, and in sight; minute 3 is under the window, whose edge is at minute 4.
    @Test(arguments: ["versailles.seek ", "versailles.place "])
    func farAwayTheNearestFreePlaceIsClickedAndTheStepsDoTheRest(mark: String) async {
        let done = await run(seek(210), on: Self.bar(), goal: 210, mark: mark)
        #expect(done.result.outcome == .success, "\(done.failure ?? "")")
        #expect(done.clicks == [Point(x: 404, y: 700)])
        #expect(done.page.steps == Array(repeating: "AXDecrement", count: 6))
        #expect((210...215).contains(done.page.second), "\(done.page.second)")
        let tooFar = await run(seek(150), on: Self.bar(), goal: 150, mark: mark)
        #expect(tooFar.input.isEmpty && tooFar.page.steps.isEmpty && tooFar.result.wasRefusedUntouched)
    }

    @Test func aStopInTheMiddleEndsTheSteps() async {
        let bar = Self.bar()
        let reader = CoveredReader([bar], windows: [Self.video])
        let executor = ActionExecutor(
            input: PageInput(reader), applications: FakeApplicationController(runningApplications: [app]), accessibility: reader,
            eventBus: EventBus(), configuration: ActionExecutorConfiguration(), clock: RecordingClock(),
            style: { ActionStyle(typingMode: .fastTyping, visibility: .background) })
        var step = ActionStep(id: UUID(), action: seek(110), origin: .fastPath)
        step.rationale = "versailles.seek 110"
        let running = LockedTask()
        reader.onStep = { if reader.steps.count == 3 { running.cancel() } }
        let started = Task { [step] in await executor.executeStep(step, approvedTarget: bar) }
        running.set(started)
        #expect(await started.value.outcome == .cancelled)
        #expect(reader.steps.count == 3, "\(reader.steps)")
    }
}

private final class LockedTask: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<ActionExecutionResult, Never>?
    private var isCancelled = false
    func set(_ task: Task<ActionExecutionResult, Never>) {
        if lock.withLock({ self.task = task; return isCancelled }) { task.cancel() }
    }
    func cancel() { lock.withLock { isCancelled = true; return task }?.cancel() }
}
