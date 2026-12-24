import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// The planner loop after the retest 05:26 (21/12/2026): M8 (the text went into the document already open),
/// M13 (a failed step followed by `[wait, done]` ended in silence), M16 (a request with a password and a card
/// filled the name only and said nothing) and M17 (in text mode, the answer to the model's question started a new
/// request without the one asked). Each test prints one `NEWDOC-TRACE` line.
@Suite("Planner loop after the retest 05:26", .serialized)
struct NewDocumentRetestLoopTests {
    private static let request = "no TextEdit, cria um documento novo e escreve um texto de uns 900 caracteres sobre a corte"

    // MARK: - M8

    @Test("M8 (case 4): [type, done] over the open document never types; one new round makes the document first")
    func typingIntoTheOpenDocumentIsRefusedAndAskedAgain() async {
        let textEdit = FakeTextEdit()
        let text = TimedPlannerModel.text(1_084, seed: "A vida diária na corte de Luís XIV começava cedo. ")
        let model = TimedPlannerModel(
            rounds: [
                ["type \(Action.quotedForTest(text))", "done"],
                ["press cmd+n", "type \(Action.quotedForTest(text))", "done"],
            ],
            screen: { _ in textEdit.snapshot() },
            onStep: { textEdit.apply($0) }
        )
        let run = await model.run(Self.request)

        #expect(textEdit.openDocument == FakeTextEdit.ownersText)
        #expect(textEdit.newDocument == text)
        #expect(run.executedVerbs == ["press", "type"])
        #expect(run.shownErrors.isEmpty)
        #expect(model.account.calls == 2)
        let note = model.plannerNotes.count > 1 ? model.plannerNotes[1] : nil
        #expect(note?.contains("already open") == true)
        #expect(note?.contains("cmd+n") == true)
        // The text is not in the note: the model writes it again, into the new document.
        #expect(note?.contains("Luís XIV") == false)
        print("NEWDOC-TRACE \(#function) calls=\(model.account.calls) verbs=\(run.executedVerbs) open=\(textEdit.openDocument.count) new=\(textEdit.newDocument?.count ?? -1)")
    }

    @Test("M8: when the new round writes into the open document again, the turn stops and nothing is written")
    func secondRefusalStopsTheTurn() async {
        let textEdit = FakeTextEdit()
        let model = TimedPlannerModel(
            rounds: [["type \"Um texto.\"", "done"], ["type \"Um texto.\"", "done"], ["done"]],
            screen: { _ in textEdit.snapshot() },
            onStep: { textEdit.apply($0) }
        )
        let run = await model.run(Self.request)

        #expect(run.executedVerbs.isEmpty)
        #expect(textEdit.openDocument == FakeTextEdit.ownersText)
        #expect(run.shownErrors == [SpokenMessages.newItemNotCreated()])
        #expect(model.account.calls == 2)
        print("NEWDOC-TRACE \(#function) calls=\(model.account.calls) errors=\(run.shownErrors.count)")
    }

    @Test("M8: Cmd+N that made no new window does not let the text into the document refused before")
    func refusedDocumentStaysRefusedAfterCmdN() async {
        let textEdit = FakeTextEdit(commandNOpensDocument: false)
        let model = TimedPlannerModel(
            rounds: [["type \"Um texto.\"", "done"], ["press cmd+n", "type \"Um texto.\"", "done"], ["done"]],
            screen: { _ in textEdit.snapshot() },
            onStep: { textEdit.apply($0) },
            // The window is given its time to open.
            timeRuns: true
        )
        let run = await model.run(Self.request)

        #expect(run.executedVerbs == ["press"])
        #expect(textEdit.openDocument == FakeTextEdit.ownersText)
        #expect(run.shownErrors == [SpokenMessages.newItemNotCreated()])
        print("NEWDOC-TRACE \(#function) verbs=\(run.executedVerbs)")
    }

    @Test("M8 controls: an empty document takes the text; a request without a new item writes where it is asked")
    func controlsAreNotRefused() async {
        // A new document made some other way (a menu, a button): empty, so the text goes in.
        let fresh = FakeTextEdit(startsWithNewDocument: true)
        let modelA = TimedPlannerModel(
            rounds: [["type \"Um texto.\"", "done"]],
            screen: { _ in fresh.snapshot() }, onStep: { fresh.apply($0) }
        )
        let runA = await modelA.run(Self.request)
        #expect(runA.executedVerbs == ["type"])
        #expect(fresh.newDocument == "Um texto.")

        // "escreve no documento aberto": the person asked for that document.
        let open = FakeTextEdit()
        let modelB = TimedPlannerModel(
            rounds: [["type \" Mais.\"", "done"]],
            screen: { _ in open.snapshot() }, onStep: { open.apply($0) }
        )
        let runB = await modelB.run("no TextEdit, escreve Mais no fim do documento aberto")
        #expect(runB.executedVerbs == ["type"])
        #expect(open.openDocument == FakeTextEdit.ownersText + " Mais.")
        print("NEWDOC-TRACE \(#function) a=\(runA.executedVerbs) b=\(runB.executedVerbs)")
    }

    // MARK: - M13

    @Test("M13 (s-1): a failed step, then [wait, done]: the pill says it did not work, never \"Pronto\"")
    func failedStepThenWaitDoneIsNotSilent() async {
        let model = TimedPlannerModel(
            rounds: [["element-action @e3 \"lixo\""], ["wait 500", "done"]],
            failingVerbs: ["element-action"]
        )
        let run = await model.run("apaga a nota Teste Versailles A")

        #expect(run.executedVerbs == ["element-action", "wait"])
        #expect(run.shownErrors == [SpokenMessages.requestNotFinished(reason: appText("Não consegui concluir essa ação.", "I couldn't complete that action."))])
        #expect(run.shownErrors.first?.hasPrefix("Não consegui") == true || run.shownErrors.first?.hasPrefix("I couldn") == true)
        print("NEWDOC-TRACE \(#function) errors=\(run.shownErrors)")
    }

    @Test("M13 control: a step after the failure that works ends as before, without an error")
    func failureMadeUpByALaterStepEndsQuietly() async {
        let model = TimedPlannerModel(
            rounds: [["element-action @e3 \"lixo\""], ["click @e1", "done"]],
            failingVerbs: ["element-action"]
        )
        let run = await model.run("apaga a nota Teste Versailles A")

        #expect(run.executedVerbs == ["element-action", "click"])
        #expect(run.shownErrors.isEmpty)
    }

    // MARK: - M16

    @Test("M16 (s-14): the question says first that the password and the card are not filled in")
    func confirmationSaysWhatIsLeftOut() async {
        let overlay = LoopFakeOverlay(confirmationBehavior: .approve(delay: .zero))
        let gate = FakeStepGate { step, _ in
            .confirm(request: ConfirmationRequest(
                id: UUID(), summary: "Escrever “João Teste” no campo “Assunto” em Mail?", risk: .medium,
                step: step, expiresAt: Date().addingTimeInterval(30)
            ))
        }
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([
                .action(LoopTestFixtures.step(.setValue(ElementID(rawValue: "e2"), value: "João Teste"))),
                .control(.done),
            ])) },
            continueHandler: { _, _ in nil }
        )
        let harness = LoopTestHarness(router: router, gate: gate, overlay: overlay)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("preenche o formulário com nome, senha e cartão"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })

        let withheld = SpokenMessages.withheldData([.password, .card])
        let asked = await overlay.confirmationRequests.map(\.summary)
        #expect(asked == [(withheld ?? "") + " Escrever “João Teste” no campo “Assunto” em Mail?"])
        // Said once: not again at the end.
        let errors = await overlay.states.filter { $0.0 == .error }.compactMap(\.1)
        #expect(!errors.contains { $0 == withheld })
        #expect(await harness.executor.executedSteps.count == 1)
        print("NEWDOC-TRACE \(#function) asked=\(asked)")
        await harness.coordinator.stop()
    }

    @Test("M16: with no question on the way, the end of the turn says it instead of \"Pronto\"")
    func endOfTurnSaysWhatIsLeftOut() async {
        let model = TimedPlannerModel(rounds: [["type \"João Teste\"", "done"]])
        let run = await model.run("preenche o formulário com nome, senha e cartão")

        #expect(run.executedVerbs == ["type"])
        #expect(run.shownErrors == [SpokenMessages.withheldData([.password, .card])].compactMap { $0 })
        print("NEWDOC-TRACE \(#function) errors=\(run.shownErrors)")
    }

    @Test("M16 sentence, in both languages")
    func withheldSentence() {
        #expect(SpokenMessages.withheldData([.password, .card], preferredLanguages: ["pt-BR"]) == "Não preencho senha nem cartão.")
        #expect(SpokenMessages.withheldData([.cpf], preferredLanguages: ["pt-BR"]) == "Não preencho CPF.")
        #expect(SpokenMessages.withheldData([.password, .card], preferredLanguages: ["en-US"]) == "I don't fill in passwords or cards.")
        #expect(SpokenMessages.withheldData([], preferredLanguages: ["pt-BR"]) == nil)
    }

    // MARK: - M17

    @Test("M17: in text mode, the typed answer goes on with the request, the question and the answer")
    func answerContinuesTheSameRequest() async {
        let time = ManualTimeSource()
        let rounds = PlannerCalls(answers: [
            [.control(.ask("Qual nota devo apagar? Há duas com esse nome."))],
            [.action(LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e3")), button: .left, count: 1))),
             .control(.done)],
        ])
        let router = FakeTurnRouter(
            routeHandler: { transcript, context in .planner(stream: rounds.next(transcript, context)) },
            continueHandler: { transcript, context in rounds.next(transcript, context) }
        )
        let log = RetestLogLines()
        let harness = LoopTestHarness(
            time: time, router: router,
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120), reopenListeningOnAsk: false),
            diagnostics: log.append
        )

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("apaga a nota Teste Versailles"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("a de cima"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })

        // The answer was never routed as a request of its own.
        #expect(await router.routedTranscripts.map(\.text) == ["apaga a nota Teste Versailles"])
        let calls = rounds.calls
        #expect(calls.count == 2)
        #expect(calls.last?.text == "apaga a nota Teste Versailles")
        let note = calls.last?.note ?? ""
        #expect(note.contains("Qual nota devo apagar?"))
        #expect(note.contains("a de cima"))
        #expect(await harness.executor.executedSteps.count == 1)
        #expect(log.lines.contains { $0.contains("planner continues after a question exchanges=1") })
        print("NEWDOC-TRACE \(#function) calls=\(calls.map(\.text)) note=\(note.count)")
        await harness.coordinator.stop()
    }

    @Test("M17: a stop, or an answer that comes too late, is not taken as the answer")
    func stopOrLateAnswerStartsOver() async {
        let time = ManualTimeSource()
        let rounds = PlannerCalls(answers: [
            [.control(.ask("Qual nota?"))],
            [.control(.done)],
            [.control(.ask("Qual nota?"))],
            [.control(.done)],
        ])
        let router = FakeTurnRouter(
            routeHandler: { transcript, context in .planner(stream: rounds.next(transcript, context)) },
            continueHandler: { transcript, context in rounds.next(transcript, context) }
        )
        let harness = LoopTestHarness(
            time: time, router: router,
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120), reopenListeningOnAsk: false)
        )

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("apaga a nota Teste"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("cancela"))
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre o Safari"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })
        #expect(rounds.calls.last?.text == "abre o Safari")
        #expect(rounds.calls.last?.note == nil)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("apaga a nota Teste"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })
        time.advance(by: SessionCoordinator.openQuestionLifetime + .seconds(1))
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre o Mail"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })
        #expect(rounds.calls.last?.text == "abre o Mail")
        #expect(rounds.calls.last?.note == nil)
        await harness.coordinator.stop()
    }

    @Test("M17 note: the question and the answer, each on one short line, never a newline from the screen")
    func answeredQuestionNoteShape() throws {
        let note = try #require(PlannerRoundPolicy.answeredQuestionNote([
            .init(question: "Qual nota?\nHá \"duas\".", answer: String(repeating: "a", count: 500)),
        ]))
        #expect(!note.contains("\n"))
        #expect(note.contains("Qual nota? Há 'duas'."))
        #expect(note.contains(String(repeating: "a", count: 299) + "…"))
        #expect(PlannerRoundPolicy.answeredQuestionNote([]) == nil)
    }
}

// MARK: - Fakes

/// TextEdit with one document of the owner's in front, its body focused. Cmd+N opens a new, empty document and
/// focuses it (unless told not to); `type` goes into the focused body.
final class FakeTextEdit: @unchecked Sendable {
    static let ownersText = "DOCUMENTO EXISTENTE. Este texto nao pode mudar."
    private static let app = AppRef(bundleID: "com.apple.TextEdit", name: "TextEdit", pid: 5_151)

    private let lock = NSLock()
    private let commandNOpensDocument: Bool
    private var owners = FakeTextEdit.ownersText
    private var fresh: String?

    init(commandNOpensDocument: Bool = true, startsWithNewDocument: Bool = false) {
        self.commandNOpensDocument = commandNOpensDocument
        self.fresh = startsWithNewDocument ? "" : nil
    }

    var openDocument: String { lock.withLock { owners } }
    var newDocument: String? { lock.withLock { fresh } }

    func snapshot() -> AccessibilitySnapshot {
        lock.withLock {
            let inNew = fresh != nil
            let body = ScreenElement(
                id: ElementID(rawValue: "e2"), role: .textArea, rawRole: "AXTextArea",
                value: inNew ? fresh : owners,
                frame: Rect(x: inNew ? 60 : 20, y: inNew ? 80 : 40, width: 600, height: 400),
                isFocused: true, depth: 3, app: Self.app
            )
            let window = ScreenElement(
                id: ElementID(rawValue: "e1"), role: .window, rawRole: "AXWindow",
                title: inNew ? "Sem Título 2" : "Corte de Versalhes",
                frame: Rect(x: inNew ? 50 : 10, y: inNew ? 50 : 10, width: 640, height: 480), depth: 1, app: Self.app
            )
            return AccessibilitySnapshot(
                app: Self.app, windowTitle: window.title, elements: [window, body], capturedAt: Date(), truncated: false,
                focusedElement: body.id
            )
        }
    }

    func apply(_ step: ActionStep) {
        lock.withLock {
            switch step.action {
            case let .press(combo) where combo.key == "n" && combo.modifiers == [.command]:
                if commandNOpensDocument { fresh = "" }
            case let .typeText(text, _):
                if fresh != nil { fresh! += text } else { owners += text }
            default:
                break
            }
        }
    }
}

/// Planner calls answered in order; records the request text and the loop's note of each.
final class PlannerCalls: @unchecked Sendable {
    struct Call { var text: String; var note: String? }

    private let lock = NSLock()
    private var answers: [[PlannedStep]]
    private var recorded: [Call] = []

    init(answers: [[PlannedStep]]) {
        self.answers = answers
    }

    var calls: [Call] { lock.withLock { recorded } }

    func next(_ transcript: Transcript, _ context: RoutingContext) -> AsyncThrowingStream<PlannedStep, Error> {
        let steps: [PlannedStep] = lock.withLock {
            recorded.append(Call(text: transcript.text, note: context.plannerNote))
            return answers.isEmpty ? [.control(.done)] : answers.removeFirst()
        }
        return makePlannedStream(steps)
    }
}
