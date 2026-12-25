import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

private let app = AppRef(bundleID: "dev.test.browser", name: "Navegador", pid: 50)
private let barFrame = Rect(x: 10, y: 900, width: 1500, height: 6)

private func drawn(_ id: String, _ role: ElementRole, _ rawRole: String, _ frame: Rect, subrole: String? = nil) -> ScreenElement {
    ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, subrole: subrole, label: id, frame: frame, app: app)
}

/// A page with a progress bar and something of the page over it. The bar is moved by a click on it, by its own steps or value
/// when it takes them, and by the keys of a slider while it has the focus. It shows a new place two readings late.
private final class CoveredBar: AccessibilityReader, InputDriver, @unchecked Sendable {
    let base: FakeAccessibilityReader
    let fakeInput = FakeInputDriver()
    let bar: ScreenElement
    private let lock = NSRecursiveLock()

    let total: Int
    var second: Int
    /// What the bar says until the media moves: hidden controls stop following it.
    var says: Int?
    var covers: [ScreenElement] = []
    /// Drawn over the bar only until the pointer moves there.
    var hidesUntilHovered = false
    var takesClicks = true
    /// Room at each end of the bar that is no part of the way, in points: a click goes a little beside what it was for.
    var room = 0.0
    var takesValue = false
    /// The value goes to the nearest of these, in seconds.
    var valueStep = 1
    var takesFocus = true
    var pageSize = 60
    var stepSize = 5
    /// How many keys it takes before the page moves the focus elsewhere.
    var losesFocusAfter = Int.max
    /// What the hit test names in the place of the bar, as the browser's own player does: nothing says what is drawn over them both.
    var answersForTheBar: ScreenElement?
    var onStep: (@Sendable (String) -> Void)?

    var focused = false
    var clicks: [Point] = []
    var strayClicks: [Point] = []
    var keys: [String] = []
    var steps: [String] = []
    var values: [String] = []
    var moves: [Point] = []
    var touchedTheEnd = false
    private var late: (value: Int, readings: Int)?

    init(second: Int = 300, total: Int = 1200, actions: [String] = [], name: String = "Barra de progresso", describe: (inout ScreenElement) -> Void = { _ in }) {
        var bar = drawn("bar", .slider, "AXSlider", barFrame)
        (bar.label, bar.minValue, bar.maxValue, bar.value, bar.actions) = (name, 0, Double(total), "\(second)", actions)
        describe(&bar)
        (self.bar, self.second, self.total) = (bar, second, total)
        base = FakeAccessibilityReader(snapshots: [AccessibilitySnapshot(
            app: app, windowTitle: "Aula", elements: [bar], capturedAt: Date(timeIntervalSince1970: 0))], frontmost: app)
    }

    private func move(to place: Int) {
        late = (says ?? second, 2)
        says = nil
        second = min(max(place, 0), total)
        if second == total { touchedTheEnd = true }
    }
    private func shown() -> Int {
        if let waiting = late {
            late = waiting.readings > 1 ? (waiting.value, waiting.readings - 1) : nil
            return waiting.value
        }
        return says ?? second
    }
    private func cover(at point: Point) -> ScreenElement? { covers.first { $0.frame?.contains(point) == true } }

    // MARK: The page read

    func frontmostApplication() async throws -> AppRef? { app }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
    func element(at point: Point) async throws -> ScreenElement? {
        if let cover = lock.withLock({ cover(at: point) }) { return cover }
        if let player = lock.withLock({ answersForTheBar }), barFrame.contains(point) { return player }
        return barFrame.contains(point) ? try await pin(bar) : nil
    }
    func windowCover(over element: ScreenElement) async -> WindowCover? {
        WindowCover(home: Rect(x: 0, y: 0, width: 1520, height: 980), windows: [])
    }
    func pin(_ approved: ScreenElement) async throws -> ScreenElement {
        var live = try await base.pin(approved)
        lock.withLock { (live.value, live.isFocused) = (live.maxValue == 100 ? "\(shown() * 100 / total)" : "\(shown())", focused) }
        return live
    }
    func pin(_ approved: ScreenElement, at point: Point) async throws -> ScreenElement {
        guard barFrame.contains(point), lock.withLock({ cover(at: point) }) == nil else { throw ApprovedElementError.covered(approved.id) }
        return try await pin(approved)
    }
    func perform(_ actionName: String, on element: ElementID) async throws {
        try Task.checkCancellation()
        lock.withLock {
            steps.append(actionName)
            move(to: second + (actionName == "AXIncrement" ? stepSize : -stepSize))
        }
        onStep?(actionName)
    }
    func setValue(_ value: String, on element: ElementID) async throws {
        lock.withLock {
            values.append(value)
            guard takesValue, let number = Double(value), let high = bar.maxValue else { return }
            move(to: Int((number / high * Double(total) / Double(valueStep)).rounded(.down)) * valueStep)
        }
    }
    func focus(_ element: ElementID) async throws { lock.withLock { focused = takesFocus } }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }

    // MARK: The mouse and the keyboard on it

    var userActivity: AsyncStream<UserInputEvent> { fakeInput.userActivity }
    func execute(_ primitive: InputPrimitive) async throws {
        lock.withLock {
            switch primitive {
            case let .click(_, point, _):
                guard barFrame.contains(point), cover(at: point) == nil else { return strayClicks.append(point) }
                clicks.append(point)
                if takesClicks { move(to: Int(((point.x - barFrame.minX - room) / (barFrame.size.width - 2 * room) * Double(total)).rounded())) }
            case let .moveMouse(point):
                moves.append(point)
                if hidesUntilHovered { covers = [] }
            case let .press(combo) where focused:
                keys.append(combo.key)
                switch combo.key {
                case "home": move(to: 0)
                case "end": move(to: total)
                case "page-up": move(to: second + pageSize)
                case "page-down": move(to: second - pageSize)
                case "right": move(to: second + stepSize)
                case "left": move(to: second - stepSize)
                default: break
                }
                if keys.count >= losesFocusAfter { focused = false }
            case let .press(combo): keys.append("lost " + combo.key)
            default: break
            }
        }
    }
}

/// "Pula pro meio" is not lost because something of the page is drawn over that place of the bar.
@Suite("A place of the progress bar that is covered", .timeLimit(.minutes(5)))
struct SeekUnderACoverTests {
    private struct Run {
        var result: ActionExecutionResult
        var page: CoveredBar
        var slept: Duration
        var log: [String]
        var failure: String? { if case let .failed(reason) = result.outcome { reason } else { nil } }
    }

    private static let middle = Rect(x: 700, y: 880, width: 120, height: 40)
    private static let button = drawn("Aceitar", .button, "AXButton", middle)
    /// Over the whole bar.
    private static let lid = drawn("Capa", .button, "AXButton", Rect(x: 0, y: 890, width: 1520, height: 30))

    private func seek(_ second: Int, on page: CoveredBar, exact: Bool = false) async -> Run {
        let point = Point(x: min(max(barFrame.minX + Double(second) / Double(page.total) * barFrame.size.width, barFrame.minX + 1),
                                 barFrame.maxX - 1), y: barFrame.center.y)
        return await run(.click(target: .point(point), button: .left, count: 1),
                         rationale: "versailles.\(exact ? "seek" : "place") \(second)", on: page)
    }

    private func run(_ action: Action, rationale: String?, on page: CoveredBar) async -> Run {
        let (clock, log) = (RecordingClock(), FakeLogSink())
        let executor = ActionExecutor(
            input: page, applications: FakeApplicationController(runningApplications: [app]), accessibility: page,
            eventBus: EventBus(), configuration: ActionExecutorConfiguration(), clock: clock,
            style: { ActionStyle(typingMode: .fastTyping, visibility: .background) }, logSink: log)
        var step = ActionStep(id: UUID(), action: action, origin: .fastPath)
        step.rationale = rationale
        let result = await executor.executeStep(step, approvedTarget: page.bar)
        return Run(result: result, page: page, slept: clock.totalSlept, log: log.records().map(\.message))
    }

    // MARK: What was said

    /// Said by different people, at 5 minutes of 20: where the media has to be then, and by how much it may miss.
    private static let said: [(text: String, second: Int, slack: Int)] = [
        ("pula pro meio", 600, 13), ("vai pro meio do vídeo aí", 600, 13), ("bota no meio do vídeo", 600, 13),
        ("avança para a metade do vídeo", 600, 13), ("vai para o meio do vídeo, por favor", 600, 13),
        ("pula pro final do vídeo", 1200, 13), ("vai pro fim do vídeo", 1200, 13),
        ("volta pro começo do vídeo", 0, 13), ("volta para o início do vídeo", 0, 13),
        ("vai para um terço do vídeo", 400, 13), ("pula para três quartos do vídeo", 900, 13),
        ("vai para 30% do vídeo", 360, 13), ("coloca em 75 por cento do vídeo", 900, 13),
        ("vai para 2 minutos", 120, 3), ("pula para os 15 minutos", 900, 3), ("avança 10 segundos", 310, 3),
        ("volta 30 segundos", 270, 3), ("pula 5 minutos", 600, 3),
        ("vai lá pro meio do vídeo", 600, 13), ("pula lá pro meio", 600, 13), ("volta pro comecinho do vídeo", 0, 13),
        ("pula pra 1/3 do vídeo", 400, 13), ("vai pra dois terços do vídeo", 800, 13), ("vai pros 2 minutos", 120, 3),
        ("mais 10 segundos", 310, 3), ("skip to 2/3 of the video", 800, 13), ("fast forward to the end of the video", 1200, 13),
        ("skip to the middle of the video", 600, 13), ("jump to the end of the video", 1200, 13),
        ("go back to the beginning of the video", 0, 13), ("go to 25% of the video", 300, 13),
        ("skip ahead 30 seconds", 330, 3), ("go to 12 minutes", 720, 3)
    ]

    private static func action(for text: String, on page: CoveredBar) -> (Action, String?)? {
        let screen = AccessibilitySnapshot(app: app, elements: [
            drawn("video", .group, "AXGroup", Rect(x: 0, y: 60, width: 1520, height: 855)), page.bar], capturedAt: Date())
        guard let intent = FastPathEngine().evaluate(
            transcript: LoopTestFixtures.transcript(text), sessionOpen: true, snapshot: screen, lastActionLine: nil).intent,
              case let .actions(actions) = ScreenIntentResolver().resolve(intent, on: screen), let action = actions.first else { return nil }
        return (action, ScreenIntentResolver.seekRationale(for: intent, on: screen))
    }

    /// The browser's own player writes nothing on its bar while it plays: the bar still says where the last jump was.
    @Test(arguments: [("avança 10 segundos", 210, true), ("volta 30 segundos", 170, true), ("mais 10 segundos", 210, true),
                      ("skip ahead 30 seconds", 230, true), ("pula pro meio do vídeo", 600, false), ("vai para 2 minutos", 120, false)])
    func aTimeFromHereIsCountedFromWhereTheMediaIs(text: String, second: Int, isFromHere: Bool) async throws {
        for (says, media) in [(20, 200), (200, 200)] {
            let page = CoveredBar(second: says, actions: ["AXIncrement", "AXDecrement"], name: "barra de progressão de vídeo") {
                $0.valueDescription = "tempo decorrido: \(says / 60):\(says % 60)"
            }
            let (action, rationale) = try #require(Self.action(for: text, on: page), "\(text)")
            (page.second, page.says, page.stepSize) = (media, says, 1)
            let run = await run(action, rationale: rationale, on: page)
            #expect(run.failure == nil && page.clicks.count == 1 && abs(page.second - second) <= 3, "\(says): \(page.second)")
            #expect(page.steps == (isFromHere ? ["AXIncrement", "AXDecrement"] : []))
        }
    }

    /// One that says its time in words is written to by its page, and is taken at its word.
    // MARK: The step that brings an old bar up to date

    private static func plain(second: Int, says: Int? = nil) -> CoveredBar {
        let page = CoveredBar(second: second, actions: ["AXIncrement", "AXDecrement"], name: "barra de progressão de vídeo") { $0.valueDescription = "tempo decorrido" }
        (page.stepSize, page.says) = (1, says)
        return page
    }

    /// "Pare", or a hand on the mouse, between the step forward and the one back: the media stays where it was.
    @Test func theStepIsTakenBackThoughTheRequestIsStopped() async throws {
        let page = Self.plain(second: 200, says: 150)
        let (step, rationale) = try #require(Self.action(for: "avança 10 segundos", on: page))
        let (ready, go) = AsyncStream.makeStream(of: Void.self)
        let turn = Task {
            for await _ in ready { break }
            return await run(step, rationale: rationale, on: page)
        }
        page.onStep = { if $0 == "AXIncrement" { turn.cancel() } }
        go.yield(())
        let done = await turn.value
        #expect(done.result.outcome == .cancelled)
        #expect(page.steps == ["AXIncrement", "AXDecrement"] && page.second == 200 && page.clicks.isEmpty, "\(page.steps) \(page.second)")
    }

    /// At the end, where what is live plays, there is no step forward: the one back alone would leave it behind.
    @Test(arguments: [1200, 1198])
    func atTheEndOfTheBarNoStepIsSent(second: Int) async throws {
        let page = Self.plain(second: second)
        let (step, rationale) = try #require(Self.action(for: "volta 10 segundos", on: page))
        let done = await run(step, rationale: rationale, on: page)
        #expect(done.result.outcome == .success && page.steps.isEmpty && page.clicks.count == 1, "\(page.steps)")
        #expect(abs(page.second - second + 10) <= 1)
    }

    /// A dialog over the bar is answered first: not even the step goes out under it.
    @Test func underADialogNoStepIsSent() async throws {
        let page = Self.plain(second: 200, says: 150)
        page.covers = [drawn("Continuar?", .group, "AXSheet", Rect(x: 0, y: 700, width: 1520, height: 280))]
        let (step, rationale) = try #require(Self.action(for: "volta 10 segundos", on: page))
        let done = await run(step, rationale: rationale, on: page)
        #expect(done.result.wasRefusedUntouched && page.steps.isEmpty && page.second == 200, "\(page.steps)")
    }

    // MARK: A layer that nothing names

    /// Over a player that answers for its bar, the first click may have gone to a layer: no second one does, and the keys take the media there.
    @Test func whereThePlayerAnswersForItsBarNoSecondClickGoes() async {
        let page = CoveredBar()
        (page.takesClicks, page.answersForTheBar) = (false, drawn("video", .group, "AXGroup", Rect(x: 0, y: 60, width: 1520, height: 860)))
        let done = await seek(600, on: page, exact: true)
        #expect(page.clicks.count == 1 && page.strayClicks.isEmpty, "\(page.clicks)")
        #expect(done.result.outcome == .success && abs(page.second - 600) <= 4 && !page.keys.isEmpty, "\(page.second) \(done.failure ?? "")")
        // The bar itself answered, and did not move: once more, as always.
        let deaf = CoveredBar()
        deaf.takesClicks = false
        _ = await seek(600, on: deaf, exact: true)
        #expect(deaf.clicks.count == 2)
    }

    @Test func aBarThatSaysItsTimeIsTakenAtItsWord() throws {
        let told = CoveredBar { $0.valueDescription = "5 minutos e 0 segundos de 20 minutos e 0 segundos" }
        #expect(try ScreenIntentResolver.secondsFromHere(#require(Self.action(for: "avança 10 segundos", on: told)).1) == nil)
        let own = CoveredBar { $0.valueDescription = "tempo decorrido: 5:00" }
        #expect(try ScreenIntentResolver.secondsFromHere(#require(Self.action(for: "volta 10 segundos", on: own)).1) == -10)
        #expect(try ScreenIntentResolver.secondsFromHere(#require(Self.action(for: "vai para 2 minutos", on: own)).1) == nil)
    }

    /// The whole bar is under it: only the bar's value, its steps or the keys are left.
    @Test(arguments: said.map(\.text), [true, false])
    func everyPlaceArrives(text: String, takesValue: Bool) async throws {
        let wanted = try #require(Self.said.first { $0.text == text })
        let page = CoveredBar()
        page.takesValue = takesValue
        page.covers = [Self.lid]
        let (action, rationale) = try #require(Self.action(for: text, on: page), "\(text)")
        let done = await run(action, rationale: rationale, on: page)
        #expect(done.result.outcome == .success, "\(text): \(done.failure ?? "") \(page.keys)")
        #expect(abs(page.second - wanted.second) <= wanted.slack, "\(text): \(page.second)")
        #expect(page.clicks.isEmpty && page.strayClicks.isEmpty && page.moves.isEmpty)
        #expect(!page.keys.contains { $0.hasPrefix("lost") })
        #expect(done.slept < .seconds(1), "\(text): \(done.slept)")
    }

    /// The bar of a plain video, as a browser in Portuguese and one in English name it: it takes a value.
    @Test(arguments: ["barra de progressão de vídeo", "video time scrubber"])
    func theBarOfAPlainVideoIsKnownByItsName(name: String) async throws {
        let page = CoveredBar(actions: ["AXIncrement", "AXDecrement"], name: name) { $0.valueDescription = "tempo decorrido: 5:00" }
        (page.covers, page.takesValue, page.stepSize) = ([Self.button], true, 1)
        for (text, second) in [("pula pro meio", 600), ("vai para 30% do vídeo", 360), ("vai pro fim do vídeo", 1200)] {
            let (action, rationale) = try #require(Self.action(for: text, on: page), "\(text)")
            #expect(await run(action, rationale: rationale, on: page).result.outcome == .success, "\(text)")
            #expect(abs(page.second - second) <= 3, "\(text): \(page.second)")
        }
    }

    // MARK: Another place of the bar

    @Test(arguments: [false, true])
    func anotherHeightIsTheSamePlace(exact: Bool) async {
        let page = CoveredBar()
        page.covers = [drawn("Legenda", .staticText, "AXStaticText", Rect(x: 300, y: 860, width: 900, height: 44))]
        let done = await seek(600, on: page, exact: exact)
        #expect(done.result.outcome == .success, "\(done.failure ?? "")")
        #expect(page.clicks == [Point(x: 760, y: 905)], "\(page.clicks)")
        #expect(page.second == 600 && page.keys.isEmpty && page.values.isEmpty && page.moves.isEmpty)
        #expect(done.log.contains("bar reached by=height"))
    }

    /// 15 points of the bar are a hundredth of it.
    @Test func aPlaceMayBeALittleBesideButATimeMayNot() async {
        let narrow = drawn("Aceitar", .button, "AXButton", Rect(x: 752, y: 880, width: 20, height: 40))
        let place = CoveredBar()
        place.covers = [narrow]
        let done = await seek(600, on: place)
        #expect(done.result.outcome == .success && place.clicks == [Point(x: 750, y: 903)], "\(place.clicks)")
        #expect(place.strayClicks.isEmpty && place.keys.isEmpty)

        let time = CoveredBar()
        time.covers = [narrow]
        #expect(await seek(600, on: time, exact: true).result.outcome == .success)
        #expect(time.clicks.isEmpty && !time.keys.isEmpty && abs(time.second - 600) <= 3, "\(time.second)")

        // The beginning is the beginning, not twelve seconds into it.
        let start = CoveredBar()
        start.covers = [drawn("Menu", .button, "AXButton", Rect(x: 0, y: 880, width: 14, height: 40))]
        #expect(await seek(0, on: start).result.outcome == .success)
        #expect(start.clicks.isEmpty && start.second == 0 && start.keys == ["home"], "\(start.keys)")
    }

    @Test func theOtherPlacesOfABar() {
        let wide = Rect(x: 0, y: 0, width: 1520, height: 980)
        let point = Point(x: 760, y: 903)
        #expect(PlayerControls.places(beside: point, on: barFrame, under: wide, mayMove: true).isEmpty)
        #expect(PlayerControls.places(beside: point, on: barFrame, under: Self.middle, mayMove: true).isEmpty)
        #expect(PlayerControls.places(beside: point, on: barFrame, under: nil, mayMove: false)
            == [Point(x: 760, y: 905), Point(x: 760, y: 901)])
        #expect(PlayerControls.places(beside: point, on: barFrame, under: nil, mayMove: true).count == 3)
    }

    // MARK: The bar's own ways

    @Test func aBarThatTakesAValueNeedsNoKey() async {
        let page = CoveredBar()
        (page.covers, page.takesValue) = ([Self.button], true)
        let done = await seek(600, on: page)
        #expect(done.result.outcome == .success && page.second == 600 && page.values == ["600"])
        #expect(page.keys.isEmpty && !page.focused)
        #expect(done.log.contains("bar reached by=value"))
    }

    /// The value is written in the unit of the bar, whatever its words say.
    @Test func aBarThatCountsInHundredthsGetsHundredths() async {
        let page = CoveredBar { ($0.maxValue, $0.value, $0.valueDescription) = (100, "25", "5 minutos e 0 segundos de 20 minutos") }
        (page.covers, page.takesValue) = ([Self.button], true)
        _ = await seek(600, on: page)
        #expect(page.values == ["50"])
    }

    /// Nothing on the bar says how long the media is: its numbers are not seconds, and nobody goes by them.
    @Test func aBarThatIsNoClockIsNotTakenForOne() async {
        func page() -> CoveredBar { CoveredBar(second: 0) { ($0.maxValue, $0.value) = (100, "0") } }
        let free = page()
        let clicked = await seek(600, on: free)
        #expect(clicked.result.outcome == .success && free.clicks.count == 1 && free.second == 600)
        // A time said exactly is read back there, as before, and nothing pushes the media on from where the click left it.
        let exact = CoveredBar(second: 0, actions: ["AXIncrement", "AXDecrement"]) { ($0.maxValue, $0.value) = (100, "0") }
        let unread = await seek(60, on: exact, exact: true)
        #expect(unread.failure?.contains("did not move") == true && exact.second == 60 && exact.steps.isEmpty, "\(exact.second)")
        let covered = page()
        covered.covers = [Self.button]
        let refused = await seek(600, on: covered)
        #expect(refused.result.wasRefusedUntouched && covered.values.isEmpty && covered.keys.isEmpty)
    }

    @Test func nearbyTheStepsOfTheBarAreEnough() async {
        let page = CoveredBar(actions: ["AXIncrement", "AXDecrement"])
        page.covers = [Self.lid]
        #expect(await seek(310, on: page, exact: true).result.outcome == .success)
        #expect(page.second == 310 && page.steps == ["AXIncrement", "AXIncrement"] && page.keys.isEmpty)
    }

    /// A page and an arrow are as long as the bar says: a minute and 5 seconds here, a tenth and a hundredth there.
    @Test(arguments: [(60, 5), (120, 12), (90, 10), (30, 1)])
    func howFarAKeyGoesIsReadFromTheBar(page size: Int, step: Int) async {
        for goal in [150, 480, 600, 1130] {
            let page = CoveredBar()
            (page.covers, page.pageSize, page.stepSize) = ([Self.lid], size, step)
            let done = await seek(goal, on: page)
            #expect(done.result.outcome == .success, "\(goal): \(page.keys)")
            #expect(abs(page.second - goal) <= 13, "\(goal): \(page.second)")
            #expect(!page.touchedTheEnd, "passing by the end may start the media over")
            #expect(done.slept < .seconds(1), "\(goal): \(done.slept)")
        }
    }

    /// The first page may be longer than what is left.
    @Test(arguments: [(60, 5), (120, 12)])
    func nearTheEndTheFirstPageDoesNotTouchIt(page size: Int, step: Int) async {
        let page = CoveredBar(second: 1100)
        (page.covers, page.pageSize, page.stepSize) = ([Self.lid], size, step)
        let done = await seek(1180, on: page)
        #expect(done.result.outcome == .success && abs(page.second - 1180) <= 13, "\(page.second) \(page.keys)")
        #expect(!page.touchedTheEnd, "\(page.keys)")
    }

    /// The value took the media half a minute short of a time said exactly: the keys count from there.
    @Test func aValueThatOnlyGoesNearIsCountedFrom() async {
        let page = CoveredBar()
        (page.covers, page.takesValue, page.valueStep) = ([Self.lid], true, 120)
        let done = await seek(830, on: page, exact: true)
        #expect(done.result.outcome == .success && abs(page.second - 830) <= 3, "\(page.second) \(page.keys)")
        #expect(page.keys.count <= 8, "\(page.keys)")
    }

    @Test func theKeysThatEndNearestAndNeverByTheEnd() throws {
        #expect(ProgressBarKeys.first(from: 300, to: 0, total: 1200) == .home)
        #expect(ProgressBarKeys.first(from: 900, to: 300, total: 1200) == .home)
        #expect(ProgressBarKeys.first(from: 300, to: 600, total: 1200) == .page)
        #expect(ProgressBarKeys.first(from: 300, to: 1199, total: 1200) == .end)
        // Ten pages of two minutes are the end itself.
        let nearTheEnd = try #require(ProgressBarKeys.plan(from: 0, to: 1190, page: 120, step: 12, total: 1200))
        #expect(nearTheEnd == (9, 9))
        let back = try #require(ProgressBarKeys.plan(from: 365, to: 90, page: 60, step: 5, total: 1200))
        #expect(back == (-5, 5))
        #expect(ProgressBarKeys.plan(from: 0, to: 7200, page: 5, step: nil, total: 14_400) == nil, "too many keys")
        #expect(ProgressBarKeys.whole(61, of: 5) == 60 && ProgressBarKeys.whole(47, of: 5) == 47)
    }

    /// A step longer than the way is taken back, and that is no arrival.
    @Test func aStepTooLongIsNoArrival() async {
        let page = CoveredBar(actions: ["AXIncrement", "AXDecrement"])
        (page.takesClicks, page.stepSize) = (false, 10)
        let done = await seek(304, on: page, exact: true)
        #expect(done.failure?.contains("did not move") == true && page.second == 300, "\(page.steps)")
    }

    /// With its controls hidden a player stops telling where it is: the first key shows it.
    @Test func anOldPlaceOnTheBarIsNotGoneBy() async {
        let page = CoveredBar(second: 340)
        (page.covers, page.says) = ([Self.button], 305)
        let done = await seek(600, on: page)
        #expect(done.result.outcome == .success && abs(page.second - 600) <= 13, "\(page.second) \(page.keys)")
    }

    @Test func aClickThatTheBarDoesNotShowGoesOnToTheNextWay() async {
        let page = CoveredBar()
        page.takesClicks = false
        let done = await seek(600, on: page)
        #expect(done.result.outcome == .success && page.clicks.count == 1 && abs(page.second - 600) <= 13, "\(page.second)")
        let deaf = CoveredBar()
        (deaf.takesClicks, deaf.takesFocus) = (false, false)
        let still = await seek(600, on: deaf)
        #expect(still.failure?.contains("did not move") == true && deaf.second == 300)
    }

    /// The bar of a plain video has room at its ends: a click there lands a hundredth or two beside the place. That is near
    /// enough for "três quartos", and a time said exactly is then set by the bar itself, with no second click.
    @Test(arguments: [true, false])
    func aBarWithRoomAtItsEndsGetsThereToo(takesValue: Bool) async {
        func page() -> CoveredBar {
            let page = CoveredBar(actions: takesValue ? ["AXIncrement", "AXDecrement"] : [])
            (page.room, page.takesValue, page.stepSize) = (55, takesValue, takesValue ? 1 : 5)
            return page
        }
        let place = page()
        let done = await seek(900, on: place)
        #expect(done.result.outcome == .success && place.clicks.count == 1 && place.second == 924, "\(place.second)")
        #expect(place.values.isEmpty && place.keys.isEmpty && place.steps.isEmpty)
        for second in [120, 300 + 50, 1000] {
            let time = page()
            let exact = await seek(second, on: time, exact: true)
            #expect(exact.result.outcome == .success && abs(time.second - second) <= 4, "\(second): \(time.second) \(exact.failure ?? "")")
            #expect(time.clicks.count == 1 && exact.slept < .seconds(1), "\(second): \(time.clicks.count) \(exact.slept)")
        }
    }

    // MARK: What stops it

    @Test(arguments: [("AXSheet", nil), ("AXGroup", "AXApplicationDialog"), ("AXGroup", "AXApplicationAlertDialog")])
    func nothingGoesAroundADialogOfThePage(rawRole: String, subrole: String?) async {
        let page = CoveredBar(actions: ["AXIncrement", "AXDecrement"])
        page.takesValue = true
        page.covers = [drawn("Continuar?", .group, rawRole, Rect(x: 500, y: 700, width: 500, height: 203), subrole: subrole)]
        let done = await seek(600, on: page)
        #expect(done.result.wasRefusedUntouched && page.second == 300)
        #expect(page.clicks.isEmpty && page.strayClicks.isEmpty && page.keys.isEmpty && page.values.isEmpty && page.steps.isEmpty)
    }

    @Test func noKeyGoesOutWithoutTheFocusOnTheBar() async {
        let page = CoveredBar()
        (page.covers, page.takesFocus) = ([Self.button], false)
        let done = await seek(600, on: page)
        #expect(done.result.wasRefusedUntouched && page.keys.isEmpty && page.clicks.isEmpty && page.strayClicks.isEmpty)
        #expect(ActionExecutor.isCovered(done.failure ?? "") && ActionExecutor.isOutOfReach(done.failure ?? ""))
        #expect(done.slept < .seconds(1), "\(done.slept)")

        let lost = CoveredBar()
        (lost.covers, lost.losesFocusAfter) = ([Self.button], 3)
        let halfway = await seek(600, on: lost)
        #expect(lost.keys.count == 3 && !lost.keys.contains { $0.hasPrefix("lost") }, "\(lost.keys)")
        #expect(halfway.failure?.contains("did not move") == true && halfway.result.effectApplied)
    }

    /// The page itself answers for the whole bar, as a browser may go on saying: nobody waits for the pointer to change that.
    @Test func underThePageItselfThePointerIsNotWaitedFor() async {
        let page = CoveredBar()
        page.covers = [drawn("page", .group, "AXGroup", Rect(x: 0, y: 0, width: 1520, height: 980))]
        let done = await seek(600, on: page)
        #expect(done.result.outcome == .success && abs(page.second - 600) <= 13)
        #expect(page.moves.isEmpty && page.clicks.isEmpty && done.slept < .milliseconds(700), "\(page.moves) \(done.slept)")
    }

    /// The video over its own hidden bar: the pointer goes there once, after the ways that take no time.
    @Test func thePointerBringsHiddenControlsBackOnce() async {
        let page = CoveredBar()
        (page.takesFocus, page.hidesUntilHovered) = (false, true)
        page.covers = [drawn("video", .group, "AXGroup", Rect(x: 0, y: 0, width: 1520, height: 980))]
        let done = await seek(600, on: page)
        #expect(done.result.outcome == .success && page.second == 600, "\(done.failure ?? "")")
        #expect(page.moves.count == 1 && page.clicks.count == 1 && page.strayClicks.isEmpty)
        #expect(done.slept < .seconds(1), "\(done.slept)")
    }
}
