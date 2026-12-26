import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// The field traces of 21/12/2026 (field test, cases 2.6, 3.2, 3.3, 5.0 and 5.1) replayed on the real loop and the
/// real line parser, with a text model that answers from a script and keeps an account of every call.
///
/// The account charges what a real call costs: a fixed wait for the first text plus a price per character
/// written (`TimedPlannerModel.firstTextMilliseconds`, `millisecondsPerCharacter`, both taken from the log). A
/// call the loop stops reading before its end is counted as cut, and is charged up to the line that was
/// being written when it was cut, as in the log (`outcome=cancelled` with the whole text already paid).
///
/// Each test prints one `ROUND-TRACE` line, to compare the numbers
/// of the same file run on the code before the change and after it.
@Suite("Planner rounds replayed from the field traces", .serialized)
struct PlannerRoundTraceTests {
    @Test("2.6: the done written right after the search is read; no round only to say done")
    func searchThenDone() async {
        let model = TimedPlannerModel(rounds: [
            ["open-url https://www.google.com/search?q=receita+de+p%C3%A3o", "done"],
            ["done"],
        ])
        let run = await model.run("abre o navegador e pesquisa receita de pão no Google")

        #expect(run.executedVerbs == ["open-url"])
        #expect(model.account.calls == 1)
        #expect(model.account.cutCalls == 0)
    }

    @Test("3.2: the long text after Cmd+N is typed from the first answer, never written twice")
    func newDocumentThenLongText() async {
        let first = TimedPlannerModel.text(1_125, seed: "A vida na corte de Luís XIV começava cedo. ")
        let second = TimedPlannerModel.text(1_140, seed: "Em Versalhes, o dia do rei seguia o relógio. ")
        let model = TimedPlannerModel(rounds: [
            ["press cmd+n", "type \(Action.quotedForTest(first))", "done"],
            ["type \(Action.quotedForTest(second))", "done"],
        ])
        let run = await model.run("no TextEdit, cria um documento novo e escreve um texto de uns 900 caracteres")

        #expect(run.executedVerbs == ["press", "type"])
        #expect(run.typedTexts == [first])
        #expect(model.account.calls == 1)
        #expect(model.account.cutCalls == 0)
    }

    @Test("3.3: after the button that opens the document, the paragraph planned with it is typed")
    func pressButtonThenParagraph() async {
        let paragraph = TimedPlannerModel.text(330, seed: "O Palácio de Versalhes foi a sede do poder. ")
        let model = TimedPlannerModel(rounds: [
            ["element-action @e1 \"AXPress\"", "type \(Action.quotedForTest(paragraph))", "done"],
            ["type \(Action.quotedForTest(paragraph))", "done"],
        ])
        let run = await model.run("abre o TextEdit e cria um documento novo com um parágrafo sobre o Palácio de Versalhes")

        #expect(run.executedVerbs == ["element-action", "type"])
        #expect(model.account.calls == 1)
        #expect(model.account.cutCalls == 0)
    }

    @Test("5.0: a click that fails after the long text was typed does not have the text written again")
    func failedClickAfterLongText() async {
        let text = TimedPlannerModel.text(1_700, seed: "Os jardins de Versalhes têm fontes, canais e bosques. ")
        let again = TimedPlannerModel.brokenText(1_867, paragraphs: 4)
        let model = TimedPlannerModel(
            rounds: [
                ["type \(Action.quotedForTest(text))", "click 640,400"],
                ["click 640,400"],
                again + ["done"],
            ],
            failingVerbs: ["click"]
        )
        let run = await model.run("no TextEdit, escreve um texto de uns 2000 caracteres sobre os jardins de Versalhes")

        #expect(run.typedTexts == [text])
        #expect(model.account.calls == 2)
        #expect(model.account.rounds.contains(2) == false)
    }

    @Test("5.1: a long text broken over raw lines is typed whole, in one answer")
    func brokenLinesAreOneText() async {
        let broken = TimedPlannerModel.brokenText(1_800, paragraphs: 4)
        let model = TimedPlannerModel(rounds: [broken + ["done"]])
        let run = await model.run("no TextEdit, escreve um texto de uns 2000 caracteres sobre os jardins de Versalhes")

        #expect(run.executedVerbs == ["type"])
        #expect(run.typedTexts.first?.contains("\n\n") == true)
        #expect(model.account.calls == 1)
    }

    @Test("An answer of unreadable lines only is asked for again once, never twice")
    func unreadableAnswerIsAskedForOnceMore() async {
        let model = TimedPlannerModel(rounds: Array(repeating: ["Claro! Vou escrever o texto agora.", "Aqui está o que farei:"], count: 3))
        let run = await model.run("escreve um poema no documento aberto")

        #expect(run.executedVerbs.isEmpty)
        #expect(run.shownErrors == [SpokenMessages.plannerGaveNoAction()])
        #expect(model.account.calls == 2)
    }

    @Test("A step for the screen before the change still ends the answer, and the next round plans it again")
    func staleElementStepStillCutsTheAnswer() async {
        // After `AXPress` the button `@e3` named is no longer where it was (M11: only a change that
        // touches the step's own target cuts the answer; a new value elsewhere does not).
        var moved = LoopTestFixtures.buttonE3
        moved.frame = Rect(x: 320, y: 260, width: 80, height: 32)
        let after = LoopTestFixtures.snapshot(elements: [LoopTestFixtures.buttonE1, LoopTestFixtures.fieldE2, moved])
        let model = TimedPlannerModel(rounds: [
            ["element-action @e1 \"AXPress\"", "click @e3", "done"],
            ["done"],
        ], screen: { index in index == nil ? LoopTestFixtures.snapshot() : after })
        let run = await model.run("aperta Enviar e depois Apagar")

        // `click @e3` named an element of the screen before `AXPress` changed it: never run blind.
        #expect(run.executedVerbs == ["element-action"])
        #expect(model.account.calls == 2)
    }
}

// MARK: - Scripted text model with an account

/// What one replayed turn did on the screen.
struct ReplayedTurn {
    var executedVerbs: [String]
    var typedTexts: [String]
    /// What the pill showed as an error, in order.
    var shownErrors: [String]
    /// What was said to the person, in order: a question, an answer, a failure.
    var spoken: [String] = []
}

/// A text model that answers each round from a script, through the real line parser, and keeps an account.
final class TimedPlannerModel: @unchecked Sendable {
    /// Wait for the first text of a call, in the field log (~6 s with default reasoning, 2.6 and 3.2).
    static let firstTextMilliseconds = 6_000
    /// Price of one written character, in the field log (3.2: 1,140 characters in 6.7 s; 5.0: 1,867 in 10.2 s).
    static let millisecondsPerCharacter = 1.5

    struct Call {
        var round: Int
        var costs: [Int]
        var pulled = 0
        var finished = false

        var wasCut: Bool { pulled < costs.count && !finished }
        /// Characters paid: what was read, plus the line being written when the call was cut.
        var charged: Int {
            let read = costs.prefix(pulled).reduce(0, +)
            return wasCut ? read + costs[pulled] : read
        }
    }

    struct Account {
        var calls: Int
        var cutCalls: Int
        var characters: Int
        var rounds: [Int]
        var modelMilliseconds: Int
    }

    private let rounds: [[String]]
    private let failingVerbs: Set<String>
    /// The screen before the turn (index nil) and after each step (its index), when not the fixture's.
    private let screen: (@Sendable (Int?) -> AccessibilitySnapshot)?
    /// Runs with each executed step, before the screen after it is read.
    private let onStep: (@Sendable (ActionStep) -> Void)?
    /// How many times something was copied. A copy is waited for, so with it the test's time runs.
    private let clipboardChanges: (@Sendable () -> Int)?
    /// How much of the picture each step changed; nil when nobody measures it.
    private let changeRatio: Double?
    /// The test's time runs by itself: the turn waits for something that may not come.
    private let timeRuns: Bool
    /// The session's system. The lines are always read as on the system the test runs on: a test whose keys differ between
    /// the two systems gives `.current`, so that both are the same one.
    private let system: HostSystem
    private let lock = NSLock()
    private var log: [Call] = []
    private var notes: [String?] = []
    private var effects: [[StepScene.Effect?]] = []

    init(
        rounds: [[String]],
        failingVerbs: Set<String> = [],
        screen: (@Sendable (Int?) -> AccessibilitySnapshot)? = nil,
        onStep: (@Sendable (ActionStep) -> Void)? = nil,
        clipboardChanges: (@Sendable () -> Int)? = nil,
        changeRatio: Double? = nil,
        timeRuns: Bool = false,
        system: HostSystem = .mac
    ) {
        self.rounds = rounds
        self.failingVerbs = failingVerbs
        self.screen = screen
        self.onStep = onStep
        self.clipboardChanges = clipboardChanges
        self.changeRatio = changeRatio
        self.timeRuns = timeRuns || clipboardChanges != nil
        self.system = system
    }

    /// The loop's note (`RoutingContext.plannerNote`) each call was asked with, in order.
    var plannerNotes: [String?] { lock.withLock { notes } }

    /// What the history said of each step done before each call.
    var historyEffects: [[StepScene.Effect?]] { lock.withLock { effects } }

    var account: Account {
        lock.withLock {
            let characters = log.reduce(0) { $0 + $1.charged }
            let milliseconds = log.reduce(0) {
                $0 + Self.firstTextMilliseconds + Int((Double($1.charged) * Self.millisecondsPerCharacter).rounded())
            }
            return Account(
                calls: log.count,
                cutCalls: log.filter(\.wasCut).count,
                characters: characters,
                rounds: log.map(\.round),
                modelMilliseconds: milliseconds
            )
        }
    }

    /// Runs one turn of `request` on the real coordinator, with a screen that changes after every step.
    func run(_ request: String, name: String = #function) async -> ReplayedTurn {
        let screen = screen, changeRatio = changeRatio
        let observer = FakeObserver(
            snapshot: screen?(nil) ?? LoopTestFixtures.snapshot(),
            reobserveHandler: { _, index in
                ObservationUpdate(
                    snapshot: screen?(index) ?? LoopTestFixtures.snapshot(),
                    changeRatio: changeRatio,
                    elementsInvalidated: true,
                    generation: UInt64(index + 2)
                )
            }
        )
        let failing = failingVerbs
        let onStep = onStep
        let executor = FakeStepExecutor(customHandler: { step in
            onStep?(step)
            let verb = LoopDiagnostics.verb(of: step.action)
            return ActionExecutionResult(
                step: step,
                outcome: failing.contains(verb)
                    ? .failed(reason: "Approved element is covered at the click position: e3")
                    : .success,
                duration: .zero,
                effectApplied: !failing.contains(verb)
            )
        })
        let router = FakeTurnRouter(
            routeHandler: { [self] _, context in
                .planner(stream: answer(round: 0, context: context))
            },
            continueHandler: { [self] _, context in
                context.iteration < rounds.count ? answer(round: context.iteration, context: context) : nil
            }
        )
        let harness = LoopTestHarness(observer: observer, router: router, executor: executor, clipboardChanges: clipboardChanges,
                                      system: system)
        let clock = !timeRuns ? nil : Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(2))
                harness.time.advance(by: .milliseconds(50))
            }
        }
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(request))
        // After a question the microphone opens for its answer.
        _ = await waitUntil { await [.idle, .listening].contains(harness.coordinator.state) }
        clock?.cancel()
        let executed = await harness.executor.executedSteps
        let shownErrors = await harness.overlay.states.filter { $0.0 == .error }.compactMap(\.1)
        let spoken = await harness.voice.spokenTexts
        await harness.coordinator.stop()

        let typed = executed.compactMap { step -> String? in
            if case let .typeText(text, _) = step.action { return text }
            return nil
        }
        let turn = ReplayedTurn(
            executedVerbs: executed.map { LoopDiagnostics.verb(of: $0.action) },
            typedTexts: typed,
            shownErrors: shownErrors,
            spoken: spoken
        )
        let summary = account
        print(
            "ROUND-TRACE \(name) calls=\(summary.calls) cut=\(summary.cutCalls) rounds=\(summary.rounds) "
                + "chars=\(summary.characters) model-ms=\(summary.modelMilliseconds) steps=\(turn.executedVerbs)"
        )
        return turn
    }

    /// One call: the round's lines go through the real parser; the loop reads the steps one at a time.
    private func answer(round: Int, context: RoutingContext) -> AsyncThrowingStream<PlannedStep, Error> {
        lock.withLock {
            notes.append(context.plannerNote)
            effects.append(context.history.map { $0.scene?.effect })
        }
        var core = PlannerStreamCore(
            snapshot: context.snapshot ?? LoopTestFixtures.snapshot(),
            snapshotGeneration: context.snapshotGeneration ?? 0,
            configuration: StreamingPlanParserConfiguration(),
            // The scripts write `click 640,400`: an image as large as the screen keeps the point where it is.
            screenImage: PlannerScreenImage(
                pixelWidth: 1440, pixelHeight: 900, frameInPoints: Rect(x: 0, y: 0, width: 1440, height: 900)
            )
        )
        var items: [PlannedStep] = []
        var costs: [Int] = []
        var unpaid = 0
        func take(_ batch: PlannerParseBatch) {
            for step in batch.steps {
                items.append(step)
                costs.append(unpaid)
                unpaid = 0
            }
        }
        for line in rounds[min(round, rounds.count - 1)] {
            unpaid += line.count + 1
            let batch = core.append(line + "\n")
            take(batch)
            if batch.isTerminal { break }
        }
        take(core.finish())

        let index: Int = lock.withLock {
            log.append(Call(round: round, costs: costs))
            return log.count - 1
        }
        let steps = items
        return AsyncThrowingStream(unfolding: { [self] in
            await Task.yield()
            return lock.withLock { () -> PlannedStep? in
                let position = log[index].pulled
                guard position < steps.count else {
                    log[index].finished = true
                    return nil
                }
                log[index].pulled += 1
                return steps[position]
            }
        })
    }

    /// A text of exactly `count` characters, on one line.
    static func text(_ count: Int, seed: String) -> String {
        var text = ""
        while text.count < count { text += seed }
        return String(text.prefix(count))
    }

    /// A `type` line whose text the model broke with raw line breaks and blank lines, as in 5.0 and 5.1.
    static func brokenText(_ count: Int, paragraphs: Int) -> [String] {
        let each = max(1, count / max(1, paragraphs))
        var lines: [String] = []
        for index in 0..<paragraphs {
            let body = text(each, seed: "Parágrafo \(index + 1) sobre os jardins de Versalhes. ")
            let opening = index == 0 ? "type \"" : ""
            let closing = index == paragraphs - 1 ? "\"" : ""
            lines.append(opening + body + closing)
            if index < paragraphs - 1 { lines.append("") }
        }
        return lines
    }
}

extension Action {
    /// A quoted planner text, escaped as the grammar asks.
    static func quotedForTest(_ text: String) -> String {
        (try? Action.typeText(text: text, into: nil).line).map { String($0.dropFirst("type ".count)) } ?? "\"\""
    }
}

