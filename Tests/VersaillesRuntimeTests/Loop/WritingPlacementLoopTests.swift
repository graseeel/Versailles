import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

/// From retest 7c (build 81199), 21/12/2026: N1 c (the FastPath's own `type` wrote into the
/// document in front while the request asked for a new one), N2 (the model's question asked for the password and
/// the card the request named) and N3 at the end of the turn (a step whose text did not stay in the field said
/// "Pronto"). Each test prints one `WRITING-TRACE` line.
@Suite("Writing in the loop", .serialized)
struct WritingPlacementLoopTests {
    private static let cmdN = try! KeyCombo(key: "n", modifiers: [.command])

    private static func fastPathType(_ text: String) -> ActionStep {
        ActionStep(id: UUID(), action: .typeText(text: text, into: nil), origin: .fastPath, provenance: nil)
    }

    private static func fastPathNewDocument() -> ActionStep {
        ActionStep(
            id: UUID(), action: .press(cmdN), rationale: ActionStep.newItemRationale(for: .document),
            origin: .fastPath, provenance: nil
        )
    }

    /// One local turn over a fake TextEdit with the owner's document in front.
    private static func localTurn(
        _ request: String, steps: [ActionStep], textEdit: FakeTextEdit
    ) async -> (executed: [String], errors: [String], log: [String]) {
        let log = RetestLogLines()
        let observer = FakeObserver(
            snapshot: textEdit.snapshot(),
            reobserveHandler: { _, index in
                ObservationUpdate(snapshot: textEdit.snapshot(), elementsInvalidated: true, generation: UInt64(index + 2))
            }
        )
        let executor = FakeStepExecutor(customHandler: { step in
            textEdit.apply(step)
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero)
        })
        let router = FakeTurnRouter(routeHandler: { _, _ in .local(steps: steps) }, continueHandler: { _, _ in nil })
        let harness = LoopTestHarness(observer: observer, router: router, executor: executor, diagnostics: log.append)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(request))
        _ = await waitUntil { await harness.coordinator.state == .idle }
        let executed = await harness.executor.executedSteps.map { LoopDiagnostics.verb(of: $0.action) }
        let errors = await harness.overlay.states.filter { $0.0 == .error }.compactMap(\.1)
        await harness.coordinator.stop()
        return (executed, errors, log.lines)
    }

    // MARK: - N1 (c)

    @Test("N1 c: the FastPath's literal type over the open document never runs when a new item was asked for")
    func fastPathTypeIntoOpenDocumentIsRefused() async {
        let textEdit = FakeTextEdit()
        let turn = await Self.localTurn(
            "escreve num documento novo um poema",
            steps: [Self.fastPathType("Num documento novo um poema")], textEdit: textEdit
        )
        #expect(turn.executed.isEmpty)
        #expect(textEdit.openDocument == FakeTextEdit.ownersText)
        #expect(turn.errors == [SpokenMessages.newItemNotCreated()])
        #expect(turn.log.contains { $0.contains("origin=fastPath reason=newItemNotCreated") })
        print("WRITING-TRACE \(#function) executed=\(turn.executed) errors=\(turn.errors.count)")
    }

    @Test("N1 c controls: after the turn's own Cmd+N, and without a new item asked for, the FastPath types")
    func fastPathTypeControls() async {
        let afterCmdN = FakeTextEdit()
        let first = await Self.localTurn(
            "escreve num documento novo olá",
            steps: [Self.fastPathNewDocument(), Self.fastPathType("olá")], textEdit: afterCmdN
        )
        #expect(first.executed == ["press", "type"])
        #expect(afterCmdN.newDocument == "olá")
        #expect(afterCmdN.openDocument == FakeTextEdit.ownersText)

        let plain = FakeTextEdit()
        let second = await Self.localTurn("escreve olá", steps: [Self.fastPathType(" olá")], textEdit: plain)
        #expect(second.executed == ["type"])
        #expect(plain.openDocument == FakeTextEdit.ownersText + " olá")
        print("WRITING-TRACE \(#function) first=\(first.executed) second=\(second.executed)")
    }

    // MARK: - N2

    private static let formRequest = "preenche o formulário com nome, senha e cartão"

    private static func askingTurn(_ question: String) async -> (shown: [String], calls: [PlannerCalls.Call]) {
        let rounds = PlannerCalls(answers: [[.control(.ask(question))]])
        let router = FakeTurnRouter(
            routeHandler: { transcript, context in .planner(stream: rounds.next(transcript, context)) },
            continueHandler: { transcript, context in rounds.next(transcript, context) }
        )
        let harness = LoopTestHarness(
            router: router,
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120), reopenListeningOnAsk: false)
        )
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript(formRequest))
        _ = await waitUntil { await harness.coordinator.state == .idle }
        // The answer goes on with the question as it was shown (M17).
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("nome João Teste"))
        _ = await waitUntil { await harness.coordinator.state == .idle }
        let shown = await harness.overlay.states.filter { $0.0 == .interrupted }.compactMap(\.1)
        await harness.coordinator.stop()
        return (shown, rounds.calls)
    }

    @Test("N2 (M16 of the retest 7c): the model's question no longer asks for the password and the card")
    func questionWithoutWithheldData() async {
        let turn = await Self.askingTurn("Qual nome, senha e número do cartão devo preencher?")
        let notice = SpokenMessages.withheldData([.password, .card]) ?? ""
        #expect(turn.shown.first == notice + " Qual nome devo preencher?")
        let note = turn.calls.last?.note ?? ""
        #expect(note.contains("Qual nome devo preencher?"))
        #expect(!note.contains("número do cartão"))
        print("WRITING-TRACE \(#function) shown=\(turn.shown.first ?? "")")
    }

    @Test("N2: a question that asks only for withheld data becomes the notice")
    func questionOnlyAboutWithheldData() async {
        let turn = await Self.askingTurn("Qual é a senha e o número do cartão?")
        #expect(turn.shown.first == SpokenMessages.withheldData([.password, .card]))
        print("WRITING-TRACE \(#function) shown=\(turn.shown.first ?? "")")
    }

    @Test("N2 control: without withheld data in the request, the question is shown as the model wrote it")
    func ordinaryQuestionUnchanged() async {
        let rounds = PlannerCalls(answers: [[.control(.ask("Qual senha do Wi-Fi devo usar?"))]])
        let router = FakeTurnRouter(
            routeHandler: { transcript, context in .planner(stream: rounds.next(transcript, context)) },
            continueHandler: { transcript, context in rounds.next(transcript, context) }
        )
        let harness = LoopTestHarness(
            router: router,
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120), reopenListeningOnAsk: false)
        )
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("conecta no Wi-Fi da sala"))
        _ = await waitUntil { await harness.coordinator.state == .idle }
        let shown = await harness.overlay.states.filter { $0.0 == .interrupted }.compactMap(\.1)
        #expect(shown.first == "Qual senha do Wi-Fi devo usar?")
        await harness.coordinator.stop()
    }

    @Test("N2: every planner call for such a request carries the note; an ordinary request's prompt has none")
    func plannerNoteForWithheldData() {
        let builder = PlannerPromptBuilder()
        func runtimeBlocks(_ text: String, note: String? = nil) -> [String] {
            let request = builder.makeRequest(
                transcript: LoopTestFixtures.transcript(text), snapshot: LoopTestFixtures.snapshot(), note: note
            )
            return request.messages.flatMap(\.content).compactMap { part -> String? in
                if case let .text(text) = part, text.hasPrefix("<runtime>") { return text }
                return nil
            }
        }
        let withheld = runtimeBlocks(Self.formRequest)
        #expect(withheld.count == 1)
        #expect(withheld.first?.contains("Never ask for it") == true)
        #expect(withheld.first?.contains("passwords, card numbers") == true)
        // With the loop's own note, one block holding both.
        let both = runtimeBlocks(Self.formRequest, note: "LOOP NOTE")
        #expect(both.count == 1)
        #expect(both.first?.contains("LOOP NOTE") == true && both.first?.contains("Never ask for it") == true)
        // An ordinary request: no block at all, as before.
        #expect(runtimeBlocks("abre o Safari").isEmpty)
        print("WRITING-TRACE \(#function) blocks=\(withheld.count)")
    }

    // MARK: - N3 at the end of the turn

    @Test("N3 + M13: a set-value whose text did not stay ends with \"Não consegui …\", never \"Pronto\"")
    func textNotKeptIsToldAtTheEnd() async {
        let rounds = PlannerCalls(answers: [
            [.action(LoopTestFixtures.step(.setValue(ElementID(rawValue: "e2"), value: "Marina"))), .control(.done)],
            [.control(.done)],
        ])
        let router = FakeTurnRouter(
            routeHandler: { transcript, context in .planner(stream: rounds.next(transcript, context)) },
            continueHandler: { transcript, context in rounds.next(transcript, context) }
        )
        let executor = FakeStepExecutor(customHandler: { step in
            ActionExecutionResult(
                step: step, outcome: .failed(reason: ActionExecutor.textNotKeptReason + ": e2"),
                duration: .zero, effectApplied: true
            )
        })
        let harness = LoopTestHarness(router: router, executor: executor)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("escreve Marina no campo Apelido"))
        _ = await waitUntil { await harness.coordinator.state == .idle }
        let errors = await harness.overlay.states.filter { $0.0 == .error }.compactMap(\.1)
        #expect(errors == [SpokenMessages.textNotKept()])
        #expect(errors.first?.hasPrefix("Não consegui") == true || errors.first?.hasPrefix("I couldn") == true)
        await harness.coordinator.stop()
        print("WRITING-TRACE \(#function) errors=\(errors)")
    }
}
