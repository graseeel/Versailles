import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// The planner loop after the retest of build 04:09 (field test, 21/12/2026): M8 (an unreadable step and the steps
/// after it), M11 (Calculator cut to one key per round) and M1 (`timeout-firstText` with no new try).
///
/// The M8 and M11 traces run on the real loop and the real line parser through `TimedPlannerModel`, which keeps
/// the account of calls and characters. The M1 cases
/// run the real `TurnRouterEngine` (prompt, wait limits, parser) over a scripted text model. Each test prints one
/// `RETEST-TRACE` line.
@Suite("Planner loop after the retest of build 04:09", .serialized)
struct PlannerRetestLoopTests {
    // MARK: - M11: Calculator

    @Test("M11: 12 × 7 + 45 ÷ 5 − 3 is pressed in one round, and the display ends at 90")
    func calculatorExpressionInOneRound() async {
        let calculator = FakeCalculator()
        let keys = ["1", "2", "×", "7", "+", "4", "5", "÷", "5", "−", "3", "="]
        let lines = keys.map { "element-action @\(calculator.elementID(of: $0).rawValue) \"AXPress\"" } + ["done"]
        let model = TimedPlannerModel(
            rounds: [lines, ["done"]],
            screen: { _ in calculator.snapshot() },
            onStep: { calculator.press($0) }
        )
        let run = await model.run("na Calculadora, calcula 12 × 7 + 45 ÷ 5 − 3")

        #expect(run.executedVerbs == Array(repeating: "element-action", count: keys.count))
        #expect(calculator.pressed == keys)
        #expect(calculator.display == "90")
        #expect(model.account.calls == 1)
        #expect(model.account.cutCalls == 0)
        #expect(run.shownErrors.isEmpty)
        trace(model, run)
    }

    @Test("M11: the keys are found again by role, name and place when the element numbers shift")
    func calculatorKeysSurviveShiftedNumbers() async {
        // After the first key an indicator appears before the keys (the reader numbers elements in order), so
        // every `@eN` the answer wrote now names the element before it. The loop must press the planned keys.
        let calculator = FakeCalculator(indicatorAfterFirstKey: true)
        let keys = ["1", "2", "×", "7", "="]
        let lines = keys.map { "element-action @\(calculator.elementID(of: $0).rawValue) \"AXPress\"" } + ["done"]
        let model = TimedPlannerModel(
            rounds: [lines, ["done"]],
            screen: { _ in calculator.snapshot() },
            onStep: { calculator.press($0) }
        )
        let run = await model.run("na Calculadora, calcula 12 × 7")

        #expect(calculator.pressed == keys)
        #expect(calculator.display == "84")
        #expect(model.account.calls == 1)
        trace(model, run)
    }

    @Test("M11: a key whose button changed name after the change still ends the answer")
    func changedKeyStillCutsTheAnswer() async {
        // The clear key reads "AC" before any digit and "C" after: pressing it was planned for "AC".
        let calculator = FakeCalculator()
        let lines = [
            "element-action @\(calculator.elementID(of: "7").rawValue) \"AXPress\"",
            "element-action @\(calculator.elementID(of: "AC").rawValue) \"AXPress\"",
            "done",
        ]
        let model = TimedPlannerModel(
            rounds: [lines, ["done"]],
            screen: { _ in calculator.snapshot() },
            onStep: { calculator.press($0) }
        )
        let run = await model.run("na Calculadora, digita 7 e limpa")

        #expect(calculator.pressed == ["7"])
        #expect(model.account.calls == 2)
        trace(model, run)
    }

    // MARK: - M8: an unreadable step

    @Test("M8 (3.2): the unreadable 'new document' step is asked again; the text is typed once, after it")
    func unreadableNewDocumentStepIsAskedAgain() async {
        let text = TimedPlannerModel.text(1_041, seed: "A vida diária na corte de Luís XIV começava cedo. ")
        let model = TimedPlannerModel(rounds: [
            ["element-action @e9 \"AXPress\"", "type \(Action.quotedForTest(text))", "done"],
            ["press cmd+n", "done"],
        ])
        let run = await model.run("no TextEdit, cria um documento novo e escreve um texto de uns 900 caracteres")

        #expect(run.executedVerbs == ["press", "type"])
        #expect(run.typedTexts == [text])
        #expect(model.account.calls == 2)
        #expect(model.account.cutCalls == 0)
        let note = model.plannerNotes.count > 1 ? model.plannerNotes[1] : nil
        #expect(model.plannerNotes.first == .some(nil))
        #expect(note?.contains("line 1") == true)
        #expect(note?.contains("type (1041 characters, kept)") == true)
        // `@e9` is on no screen of the trace (an unknown element: the parser's "unknown element reference").
        // The kept text is never sent again: the model is told its size, not its words.
        #expect(note?.contains("Luís XIV") == false)
        trace(model, run)
    }

    @Test("M8: when the new round has an unreadable step too, the turn stops and says so")
    func unreadableAgainStopsTheTurn() async {
        let text = TimedPlannerModel.text(600, seed: "Os jardins de Versalhes. ")
        let model = TimedPlannerModel(rounds: [
            ["element-action @e9 \"AXPress\"", "type \(Action.quotedForTest(text))", "done"],
            ["element-action @e9 \"AXPress\"", "done"],
            ["press cmd+n", "done"],
        ])
        let run = await model.run("no TextEdit, cria um documento novo e escreve um texto")

        #expect(run.executedVerbs.isEmpty)
        #expect(model.account.calls == 2)
        #expect(run.shownErrors == [PlannerRoundPolicy.unreadableAgainMessage()])
        trace(model, run)
    }

    @Test("M8: if the new round writes the long text itself, the kept one is not typed too")
    func newRoundThatWritesTheTextDropsTheKeptOne() async {
        let first = TimedPlannerModel.text(900, seed: "Primeira versão do texto. ")
        let second = TimedPlannerModel.text(900, seed: "Segunda versão do texto. ")
        let model = TimedPlannerModel(rounds: [
            ["element-action @e9 \"AXPress\"", "type \(Action.quotedForTest(first))", "done"],
            ["press cmd+n", "type \(Action.quotedForTest(second))", "done"],
        ])
        let run = await model.run("no TextEdit, cria um documento novo e escreve um texto")

        #expect(run.executedVerbs == ["press", "type"])
        #expect(run.typedTexts == [second])
        trace(model, run)
    }

    @Test("M8: an answer of unreadable lines only is asked for again, and its `done` ended nothing")
    func unreadableOnlyIsAskedAgain() async {
        let model = TimedPlannerModel(rounds: [
            ["Claro! Vou escrever.", "done"],
            ["press cmd+n", "done"],
        ])
        let run = await model.run("escreve um poema no documento aberto")

        #expect(run.executedVerbs == ["press"])
        #expect(model.account.calls == 2)
        trace(model, run)
    }

    // MARK: - M1: no first text in time

    private static let limit: Duration = .milliseconds(200)

    @Test("M1: the first call writes nothing in time; one new try on a new connection does the request")
    func lateFirstTextIsTriedOnceMoreOnANewConnection() async throws {
        let model = FreshConnectionProbeModel(calls: [.hang, .lines(["press cmd+n", "done"])])
        let log = RetestLogLines()
        let calls = RetestLogLines()
        let harness = LoopTestHarness(router: Self.router(model, calls: calls), diagnostics: log.append)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("cria um documento novo no TextEdit"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })

        #expect(await harness.executor.executedSteps.map(\.action) == [.press(try KeyCombo(key: "n", modifiers: [.command]))])
        #expect(model.freshConnectionPerCall == [false, true])
        #expect(log.lines.contains { $0.contains("first text late attempt=1; new try attempt=2") })
        // A call is reported after its answer ended, which can be after the turn is already idle.
        #expect(await waitUntil { calls.lines.count == 2 })
        #expect(calls.lines.first?.contains("round=0") == true && calls.lines.first?.contains("outcome=timeout-firstText") == true)
        #expect(calls.lines.last?.contains("outcome=finished") == true)
        // Never the person's words in the log.
        #expect(!(log.lines + calls.lines).contains { $0.contains("documento") || $0.contains("TextEdit") })
        #expect(await harness.overlay.states.filter { $0.0 == .error }.isEmpty)
        print("RETEST-TRACE \(#function) requests=\(model.requestCount) log=\(log.lines.filter { $0.contains("first text") })")
        await harness.coordinator.stop()
    }

    @Test("M1: when the new try is late too, the pill says the model did not answer in time")
    func lateTwiceSaysTheServiceTookTooLong() async {
        let model = FreshConnectionProbeModel(calls: [.hang, .hang, .lines(["done"])])
        let log = RetestLogLines()
        let harness = LoopTestHarness(router: Self.router(model, calls: RetestLogLines()), diagnostics: log.append)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("cria um documento novo no TextEdit"))
        #expect(await waitUntil { await harness.coordinator.state == .error })

        #expect(model.requestCount == 2)
        #expect(await harness.executor.executedSteps.isEmpty)
        let errors = await harness.overlay.states.filter { $0.0 == .error }.compactMap(\.1)
        #expect(errors == [TextModelRetry.lateAgainMessage()])
        #expect(errors.first?.contains("não respondeu a tempo") == true || errors.first?.contains("did not answer in time") == true)
        #expect(log.lines.contains { $0.contains("first text late attempt=2; no new try") })
        print("RETEST-TRACE \(#function) requests=\(model.requestCount) errors=\(errors.count)")
        await harness.coordinator.stop()
    }

    @Test("M1: a late answer after a step of an EARLIER answer is tried again, and that step is not repeated")
    func lateAfterAnEarlierStepIsTriedAgain() async {
        // Field log 07:26: `round=1 first text late attempt=1; steps already done, no new try`. Nothing of the late
        // answer ran; the step before it is in the history the new try is asked with.
        let model = FreshConnectionProbeModel(calls: [.lines(["press cmd+n"]), .hang, .lines(["done"])])
        let harness = LoopTestHarness(router: Self.router(model, calls: RetestLogLines()))

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("cria um documento novo no TextEdit"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })

        #expect(model.requestCount == 3)
        #expect(model.freshConnectionPerCall == [false, false, true])
        #expect(await harness.executor.executedSteps.count == 1)
        #expect(await harness.overlay.states.filter { $0.0 == .error }.isEmpty)
        await harness.coordinator.stop()
    }

    private static func router(_ model: FreshConnectionProbeModel, calls: RetestLogLines) -> FakeTurnRouter {
        var engine = TurnRouterEngine(fastPath: FastPathEngine(), generator: model)
        engine.onPlannerCall = { calls.append($0.logLine) }
        let base = engine
        let short = limit
        // A call that hangs ends at the short limit; one that answers is never late, however loaded the machine is.
        let planner: @Sendable () -> TurnRouterEngine = {
            var next = base
            let wait: Duration = model.nextCallHangs ? short : .seconds(60)
            next.textModelWait = TextModelWaitLimits(firstText: wait, betweenText: wait, firstTextBeforeNewTry: wait)
            return next
        }
        return FakeTurnRouter(
            // The planner route as `route` builds it, through the same prompt and parser as every later round.
            routeHandler: { transcript, context in
                guard let stream = try await planner().continuePlanner(transcript: transcript, context: context) else {
                    return .ignore
                }
                return .planner(stream: stream)
            },
            continueHandler: { transcript, context in
                try await planner().continuePlanner(transcript: transcript, context: context)
            }
        )
    }

    private func trace(_ model: TimedPlannerModel, _ run: ReplayedTurn, name: String = #function) {
        let account = model.account
        print(
            "RETEST-TRACE \(name) calls=\(account.calls) cut=\(account.cutCalls) chars=\(account.characters) "
                + "model-ms=\(account.modelMilliseconds) steps=\(run.executedVerbs.count) errors=\(run.shownErrors.count)"
        )
    }
}

// MARK: - Carry-over rule, alone

@Suite("PlannerRoundPolicy.carriedOver")
struct PlannerCarryOverTests {
    private static let app = AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 4_242)

    private static func button(_ id: String, _ label: String, x: Double, y: Double = 100) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: id), role: .button, rawRole: "AXButton", label: label,
            frame: Rect(x: x, y: y, width: 40, height: 40), actions: ["AXPress"], depth: 2
        )
    }

    private static func display(_ value: String) -> ScreenElement {
        ScreenElement(
            id: ElementID(rawValue: "e1"), role: .staticText, rawRole: "AXStaticText", label: "Visor", value: value,
            frame: Rect(x: 0, y: 0, width: 240, height: 60), depth: 2
        )
    }

    private static func screen(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: app, elements: elements, capturedAt: Date(), truncated: false)
    }

    private static func step(_ action: Action, generation: UInt64 = 1) -> ActionStep {
        ActionStep(
            id: UUID(), action: action, origin: .planner,
            provenance: StepProvenance(referencedElementIDs: Action.elementIDsForTest(action), snapshotGeneration: generation)
        )
    }

    @Test("A new value in another element keeps the step, addressed to the new screen")
    func newValueElsewhereKeepsTheStep() throws {
        let before = Self.screen([Self.display("1"), Self.button("e2", "2", x: 40)])
        let after = Self.screen([Self.display("12"), Self.button("e2", "2", x: 40)])
        let carried = try #require(PlannerRoundPolicy.carriedOver(
            Self.step(.performElementAction(ElementID(rawValue: "e2"), name: "AXPress")),
            plannedOn: before, now: after, nowGeneration: 7
        ))
        #expect(carried.provenance?.snapshotGeneration == 7)
        #expect(carried.action == .performElementAction(ElementID(rawValue: "e2"), name: "AXPress"))
    }

    @Test("Shifted numbers: the element is found by its traits, never by its old @eN")
    func shiftedNumbersMapToTheSameElement() throws {
        let before = Self.screen([Self.display("1"), Self.button("e2", "2", x: 40)])
        var indicator = Self.display("M")
        indicator.label = "Memória"
        indicator.frame = Rect(x: 0, y: 60, width: 20, height: 20)
        indicator.id = ElementID(rawValue: "e1")
        var shiftedDisplay = Self.display("1")
        shiftedDisplay.id = ElementID(rawValue: "e2")
        let after = Self.screen([indicator, shiftedDisplay, Self.button("e3", "2", x: 40)])
        let carried = try #require(PlannerRoundPolicy.carriedOver(
            Self.step(.click(target: .element(ElementID(rawValue: "e2")), button: .left, count: 1)),
            plannedOn: before, now: after, nowGeneration: 3
        ))
        #expect(carried.action == .click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1))
        #expect(carried.provenance?.referencedElementIDs == [ElementID(rawValue: "e3")])
    }

    @Test("Gone, moved, another role, another name or a twin: cut")
    func changedTargetsAreCut() {
        let before = Self.screen([Self.display("1"), Self.button("e2", "2", x: 40)])
        let action = Action.performElementAction(ElementID(rawValue: "e2"), name: "AXPress")
        var asLink = Self.button("e2", "2", x: 40)
        asLink.role = .link
        asLink.rawRole = "AXLink"
        let changed: [AccessibilitySnapshot] = [
            Self.screen([Self.display("1")]),
            Self.screen([Self.display("1"), Self.button("e2", "2", x: 90)]),
            Self.screen([Self.display("1"), asLink]),
            Self.screen([Self.display("1"), Self.button("e2", "C", x: 40)]),
            Self.screen([Self.display("1"), Self.button("e2", "2", x: 40), Self.button("e3", "2", x: 40)]),
        ]
        for after in changed {
            #expect(PlannerRoundPolicy.carriedOver(Self.step(action), plannedOn: before, now: after, nowGeneration: 2) == nil)
        }
    }

    @Test("A point: kept while the same element is on top there, cut once a sheet covers it")
    func pointStepsFollowTheElementUnderThem() {
        let before = Self.screen([Self.display("1"), Self.button("e2", "2", x: 40)])
        let click = Self.step(.click(target: .point(Point(x: 60, y: 120)), button: .left, count: 1))
        let same = Self.screen([Self.display("12"), Self.button("e2", "2", x: 40)])
        #expect(PlannerRoundPolicy.carriedOver(click, plannedOn: before, now: same, nowGeneration: 2) != nil)

        let sheet = ScreenElement(
            id: ElementID(rawValue: "e3"), role: .other, rawRole: "AXSheet",
            frame: Rect(x: 0, y: 80, width: 240, height: 200), depth: 3
        )
        let covered = Self.screen([Self.display("12"), Self.button("e2", "2", x: 40), sheet])
        #expect(PlannerRoundPolicy.carriedOver(click, plannedOn: before, now: covered, nowGeneration: 2) == nil)
    }

    @Test("set-value, move and drag are never carried; another app is never the same screen")
    func neverCarried() {
        let before = Self.screen([Self.display("1"), Self.button("e2", "2", x: 40)])
        let after = Self.screen([Self.display("12"), Self.button("e2", "2", x: 40)])
        for action in [
            Action.setValue(ElementID(rawValue: "e2"), value: "x"),
            .moveMouse(to: Point(x: 1, y: 1)),
            .drag(from: Point(x: 1, y: 1), to: Point(x: 2, y: 2)),
        ] {
            #expect(PlannerRoundPolicy.carriedOver(Self.step(action), plannedOn: before, now: after, nowGeneration: 2) == nil)
        }
        let otherApp = AccessibilitySnapshot(
            app: AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 1), elements: after.elements,
            capturedAt: Date(), truncated: false
        )
        let press = Self.step(.performElementAction(ElementID(rawValue: "e2"), name: "AXPress"))
        #expect(PlannerRoundPolicy.carriedOver(press, plannedOn: before, now: otherApp, nowGeneration: 2) == nil)
    }
}

// MARK: - Fakes

/// A Calculator: a display and a keypad. A key press appends to the expression; `=` evaluates it with the usual
/// precedence. The clear key reads "AC" while nothing was typed and "C" after, as on the Mac.
final class FakeCalculator: @unchecked Sendable {
    private static let app = AppRef(bundleID: "com.apple.calculator", name: "Calculadora", pid: 4_242)
    private static let layout: [[String]] = [
        ["AC", "±", "%", "÷"],
        ["7", "8", "9", "×"],
        ["4", "5", "6", "−"],
        ["1", "2", "3", "+"],
        ["0", ",", "="],
    ]

    private let lock = NSLock()
    private let indicatorAfterFirstKey: Bool
    private var expression = ""
    private var shown = "0"
    private var keys: [String] = []

    init(indicatorAfterFirstKey: Bool = false) {
        self.indicatorAfterFirstKey = indicatorAfterFirstKey
    }

    var display: String { lock.withLock { shown } }
    var pressed: [String] { lock.withLock { keys } }

    /// The key's `@eN` on the screen as it is now.
    func elementID(of label: String) -> ElementID {
        snapshot().elements.first { $0.label == label || (label == "AC" && $0.label == "C") }?.id
            ?? ElementID(rawValue: "e0")
    }

    func snapshot() -> AccessibilitySnapshot {
        lock.withLock {
            var elements: [ScreenElement] = []
            if indicatorAfterFirstKey, !keys.isEmpty {
                elements.append(ScreenElement(
                    id: ElementID(rawValue: "x"), role: .staticText, rawRole: "AXStaticText", label: "Memória",
                    frame: Rect(x: 4, y: 4, width: 20, height: 12), depth: 2
                ))
            }
            elements.append(ScreenElement(
                id: ElementID(rawValue: "x"), role: .staticText, rawRole: "AXStaticText", label: "Visor", value: shown,
                frame: Rect(x: 0, y: 20, width: 232, height: 60), depth: 2
            ))
            for (row, labels) in Self.layout.enumerated() {
                for (column, label) in labels.enumerated() {
                    let shownLabel = label == "AC" && !expression.isEmpty ? "C" : label
                    elements.append(ScreenElement(
                        id: ElementID(rawValue: "x"), role: .button, rawRole: "AXButton", label: shownLabel,
                        frame: Rect(x: Double(column) * 58, y: 90 + Double(row) * 50, width: 56, height: 48),
                        actions: ["AXPress"], depth: 2
                    ))
                }
            }
            for index in elements.indices { elements[index].id = ElementID(rawValue: "e\(index + 1)") }
            return AccessibilitySnapshot(
                app: Self.app, windowTitle: "Calculadora", elements: elements, capturedAt: Date(), truncated: false
            )
        }
    }

    /// Presses the key the step names on the screen as it is now (the loop addressed it there).
    func press(_ step: ActionStep) {
        guard case let .performElementAction(id, _) = step.action,
              let label = snapshot().elements.first(where: { $0.id == id })?.label else { return }
        lock.withLock {
            keys.append(label)
            switch label {
            case "=":
                shown = Self.evaluate(expression)
                expression = ""
            case "C", "AC":
                expression = ""
                shown = "0"
            default:
                expression += label
                shown = String(expression.reversed().prefix { $0.isNumber }.reversed())
                if shown.isEmpty { shown = String(expression.last ?? "0") }
            }
        }
    }

    /// `+ −` after `× ÷`, left to right, whole numbers.
    static func evaluate(_ expression: String) -> String {
        var numbers: [Double] = []
        var operators: [Character] = []
        var current = ""
        for character in expression {
            if character.isNumber {
                current.append(character)
            } else {
                numbers.append(Double(current) ?? 0)
                current = ""
                operators.append(character)
            }
        }
        numbers.append(Double(current) ?? 0)
        var terms: [Double] = [numbers[0]]
        var signs: [Character] = []
        for (index, op) in operators.enumerated() {
            let next = numbers[index + 1]
            switch op {
            case "×": terms[terms.count - 1] *= next
            case "÷": terms[terms.count - 1] /= next
            default:
                signs.append(op)
                terms.append(next)
            }
        }
        var result = terms[0]
        for (index, sign) in signs.enumerated() {
            result = sign == "+" ? result + terms[index + 1] : result - terms[index + 1]
        }
        return result == result.rounded() ? String(Int(result)) : String(result)
    }
}

/// A text model with one script per call; it records whether each call was asked for a fresh connection.
final class FreshConnectionProbeModel: GeneratorProvider, @unchecked Sendable {
    enum Call: Sendable {
        /// Writes nothing until cancelled (only keep-alive comments, as a server does).
        case hang
        case lines([String])
    }

    let id = ProviderID(rawValue: "quebragalho")
    let kind = ProviderKind.generator
    let displayName = "QuebraGalho"
    let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]

    private let lock = NSLock()
    private var calls: [Call]
    private var fresh: [Bool] = []

    init(calls: [Call]) {
        self.calls = calls
    }

    var requestCount: Int { lock.withLock { fresh.count } }
    var nextCallHangs: Bool {
        lock.withLock {
            if case .hang = calls.first { return true }
            return false
        }
    }
    var freshConnectionPerCall: [Bool] { lock.withLock { fresh } }

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let call: Call = lock.withLock {
            fresh.append(HTTPConnectionScope.requiresFreshConnection)
            return calls.count > 1 ? calls.removeFirst() : (calls.first ?? .lines(["done"]))
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    switch call {
                    case .hang:
                        try await Task.sleep(for: .seconds(3_600))
                    case let .lines(lines):
                        for line in lines { continuation.yield(.textDelta(line + "\n")) }
                        continuation.yield(.finished(GenerationUsage(model: "muse-ember-1.1", total: .zero)))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Lines a test collects from a log hook.
final class RetestLogLines: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    var lines: [String] { lock.withLock { stored } }
    @Sendable func append(_ line: String) { lock.withLock { stored.append(line) } }
}

extension Action {
    static func elementIDsForTest(_ action: Action) -> [ElementID] {
        switch action {
        case let .click(.element(id), _, _), let .scroll(.element(id), _, _), let .typeText(_, .element(id)):
            return [id]
        case let .performElementAction(id, _), let .setValue(id, _):
            return [id]
        default:
            return []
        }
    }
}
