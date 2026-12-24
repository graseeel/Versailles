import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

// Independent review of the planner draft started while the person speaks (21/12/2026): wrong target, wrong time,
// privacy, the same words, cost. Each test states the behaviour that should hold.
@Suite("Planner draft, reviewed", .timeLimit(.minutes(1)))
struct DraftReviewTests {
    static let request = "organiza os próximos compromissos"
    static let app = LoopTestFixtures.sampleApp

    func spoken(_ text: String = Self.request, final: Bool = false) -> Transcript {
        var transcript = LoopTestFixtures.transcript(text, isFinal: final)
        transcript.origin = .shortcut
        transcript.endsSegment = !final
        return transcript
    }

    struct Session {
        let coordinator: SessionCoordinator
        let observer: FakeObserver
        let generator: ReviewPlanner
        let executor: FakeStepExecutor
        let overlay: LoopFakeOverlay
        let log: ReviewLog
        var verbs: [String] { get async { await executor.executedSteps.map { LoopDiagnostics.verb(of: $0.action) } } }
    }

    /// The real router and the real safety gate; only the model, the screen and the hands are scripted.
    func makeSession(
        _ answers: [ReviewPlanner.Answer], realGate: Bool = false, recent: RecentRequest = RecentRequest(),
        reobserve: (@Sendable (Action, Int) -> ObservationUpdate)? = nil
    ) -> Session {
        let generator = ReviewPlanner(answers)
        let log = ReviewLog()
        var engine = TurnRouterEngine(generator: generator, plannerSpeculationEnabled: true)
        engine.onSpeculation = { log.append($0) }
        let executor = FakeStepExecutor(), observer = FakeObserver(reobserveHandler: reobserve), overlay = LoopFakeOverlay()
        let gate: any StepGate = realGate ? SafetyStepGate(taintTracker: TaintTracker(), preferencesStore: InMemoryConfirmationPreferencesStore()) : FakeStepGate()
        let coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
            router: engine, gate: gate, executor: executor, observer: observer,
            voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(), recentRequest: recent))
        return Session(coordinator: coordinator, observer: observer, generator: generator, executor: executor,
                       overlay: overlay, log: log)
    }

    func screen(_ elements: [ScreenElement], focus: String? = nil, title: String = "Caixa de entrada",
                app: AppRef = Self.app, generation: UInt64) -> ObservationUpdate {
        var snapshot = LoopTestFixtures.snapshot(elements: elements, focused: focus.map(ElementID.init(rawValue:)))
        snapshot.windowTitle = title
        snapshot.app = app
        return ObservationUpdate(snapshot: snapshot, elementsInvalidated: true, generation: generation)
    }

    func element(_ id: String, _ role: ElementRole, _ raw: String, label: String? = nil, value: String? = nil,
                 at frame: Rect, parent: String? = nil, depth: Int = 1, actions: [String] = []) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: raw, label: label, value: value, frame: frame,
                      actions: actions, parent: parent.map(ElementID.init(rawValue:)), depth: depth, app: Self.app)
    }

    /// Plan on `first`, then the final on `second`.
    func run(_ session: Session, on first: ObservationUpdate, then second: ObservationUpdate, _ text: String = Self.request) async {
        await session.observer.setObservation(first)
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: spoken(text))
        #expect(await waitUntil { session.generator.starts == 1 }, "the draft started")
        await session.observer.setObservation(second)
        await session.coordinator.runTurn(transcript: spoken(text, final: true))
    }

    // MARK: 1. Wrong target

    /// A list of two rows, each with its own "Arquivar". The rows swap places while the person speaks.
    private func mailList(_ names: [String], generation: UInt64) -> ObservationUpdate {
        var elements: [ScreenElement] = []
        for (index, name) in names.enumerated() {
            let y = 100 + Double(index) * 60
            elements.append(element("e\(index * 2 + 1)", .row, "AXRow", label: name,
                                    at: Rect(x: 0, y: y, width: 600, height: 50)))
            elements.append(element("e\(index * 2 + 2)", .button, "AXButton", label: "Arquivar",
                                    at: Rect(x: 500, y: y + 10, width: 80, height: 30),
                                    parent: "e\(index * 2 + 1)", depth: 2, actions: ["AXPress"]))
        }
        return screen(elements, generation: generation)
    }

    @Test func aRowButtonNeverActsOnAnotherRowAfterTheListReordered() async {
        let session = makeSession([.text("click @e2\ndone\n"), .text("done\n")], realGate: true)
        await run(session, on: mailList(["Fatura de dezembro", "Contrato assinado"], generation: 1),
                  then: mailList(["Contrato assinado", "Fatura de dezembro"], generation: 2))
        // @e2 was the "Arquivar" of "Fatura de dezembro"; in that place there is now the one of "Contrato assinado".
        #expect(await session.verbs.isEmpty, "archived 'Contrato assinado' instead of 'Fatura de dezembro'")
        #expect(await session.overlay.confirmationRequests.isEmpty)
    }

    /// The name of the item is in `value` (a text's own words): the plan names "Ana", "Bruno" is there now.
    @Test func aTextWhoseWordsChangedIsNotTheSameTarget() async {
        func people(_ first: String, _ second: String, _ generation: UInt64) -> ObservationUpdate {
            screen([
                element("e1", .staticText, "AXStaticText", value: first, at: Rect(x: 0, y: 100, width: 300, height: 20)),
                element("e2", .staticText, "AXStaticText", value: second, at: Rect(x: 0, y: 130, width: 300, height: 20)),
            ], title: "Conversas", generation: generation)
        }
        let session = makeSession([.text("click @e1\ndone\n"), .text("done\n")], realGate: true)
        await run(session, on: people("Ana", "Bruno", 1), then: people("Bruno", "Ana", 2))
        #expect(await session.verbs.isEmpty, "clicked 'Bruno'; the plan was for 'Ana'")
        #expect(await session.overlay.confirmationRequests.isEmpty)
    }

    /// Another page of the same site, same window title: only the order's number says it is another one.
    @Test func theSameButtonOnAnotherPageWithTheSameTitleIsNotTheSameTarget() async {
        func order(_ number: String, _ generation: UInt64) -> ObservationUpdate {
            screen([
                element("e1", .staticText, "AXStaticText", value: "Pedido \(number)", at: Rect(x: 0, y: 60, width: 300, height: 30)),
                element("e2", .button, "AXButton", label: "Marcar como entregue",
                        at: Rect(x: 0, y: 300, width: 200, height: 30), actions: ["AXPress"]),
            ], title: "Pedidos", generation: generation)
        }
        let session = makeSession([.text("click @e2\ndone\n"), .text("done\n")], realGate: true)
        await run(session, on: order("1001", 1), then: order("1002", 2))
        #expect(await session.verbs.isEmpty, "acted on order 1002; the plan was for 1001")
        #expect(await session.overlay.confirmationRequests.isEmpty)
    }

    /// The focus moved while the person spoke. A first step that does not touch the focus switches the check off.
    @Test func aKeyAfterAScrollStillNeedsThePlannedFocus() async {
        let list = element("e1", .list, "AXList", label: "Mensagens", at: Rect(x: 0, y: 0, width: 300, height: 500))
        let search = element("e2", .textField, "AXTextField", label: "Buscar", at: Rect(x: 400, y: 10, width: 200, height: 30))
        let reply = element("e3", .textField, "AXTextField", label: "Responder", at: Rect(x: 400, y: 400, width: 200, height: 30))
        let after = screen([list, search, reply], focus: "e3", generation: 2)
        let session = makeSession([.text("scroll @e1 0,-100\ntype \"relatório\"\ndone\n"), .text("done\n")], reobserve: { _, _ in after })
        await run(session, on: screen([list, search, reply], focus: "e2", generation: 1), then: after)
        #expect(await session.verbs == ["scroll"], "typed into 'Responder'; the plan was for 'Buscar'")
    }

    /// Control for the test above: with no step before it, the same typing is cut.
    @Test func controlTypingFirstIsCutWhenTheFocusMoved() async {
        let search = element("e2", .textField, "AXTextField", label: "Buscar", at: Rect(x: 400, y: 10, width: 200, height: 30))
        let reply = element("e3", .textField, "AXTextField", label: "Responder", at: Rect(x: 400, y: 400, width: 200, height: 30))
        let session = makeSession([.text("type \"relatório\"\ndone\n"), .text("done\n")])
        await run(session, on: screen([search, reply], focus: "e2", generation: 1),
                  then: screen([search, reply], focus: "e3", generation: 2))
        #expect(await session.verbs.isEmpty)
    }

    private func dialog() -> [ScreenElement] {
        [element("e7", .group, "AXSheet", label: "Descartar alterações?", at: Rect(x: 80, y: 150, width: 400, height: 200)),
         element("e8", .button, "AXButton", label: "Descartar", at: Rect(x: 300, y: 300, width: 100, height: 30),
                 parent: "e7", depth: 2, actions: ["AXPress"])]
    }

    /// A dialog opened, and the application names no focus before nor after: Return answers the dialog.
    @Test(arguments: [true, false])
    func returnPlannedBeforeADialogOpenedDoesNotAnswerIt(realGate: Bool) async {
        let body = element("e1", .button, "AXButton", label: "Salvar", at: Rect(x: 100, y: 200, width: 80, height: 32), actions: ["AXPress"])
        let session = makeSession([.text("press return\ndone\n"), .text("done\n")], realGate: realGate)
        await run(session, on: screen([body], generation: 1), then: screen([body] + dialog(), generation: 2))
        #expect(await session.verbs.isEmpty, "Return went to the dialog that opened after the plan")
    }

    /// A button the dialog now covers is still in the tree, with the same traits.
    @Test func aButtonCoveredByADialogIsNotClicked() async {
        let body = element("e1", .button, "AXButton", label: "Salvar", at: Rect(x: 100, y: 200, width: 80, height: 32), actions: ["AXPress"])
        let session = makeSession([.text("click @e1\ndone\n"), .text("done\n")])
        await run(session, on: screen([body], generation: 1), then: screen([body] + dialog(), generation: 2))
        #expect(await session.verbs.isEmpty, "the click was handed over with a dialog on top of the button")
    }

    @Test func aNewElementWithTheOldNumberIsNotTheTarget() async {
        let send = element("e1", .button, "AXButton", label: "Enviar", at: Rect(x: 100, y: 200, width: 80, height: 32), actions: ["AXPress"])
        var moved = send
        moved.id = ElementID(rawValue: "e2")
        let new = element("e1", .button, "AXButton", label: "Cancelar", at: Rect(x: 10, y: 10, width: 80, height: 32), actions: ["AXPress"])
        let session = makeSession([.text("click @e1\ndone\n"), .text("done\n")])
        await run(session, on: screen([send], generation: 1), then: screen([new, moved], generation: 2))
        let first = await session.executor.executedSteps.first?.action
        #expect(first == .click(target: .element(ElementID(rawValue: "e2")), button: .left, count: 1))
    }

    @Test func aSecondStepIsCutWhenTheFirstOneChangedItsTarget() async {
        let a = element("e1", .button, "AXButton", label: "Próximo", at: Rect(x: 0, y: 0, width: 80, height: 30), actions: ["AXPress"])
        let b = element("e2", .button, "AXButton", label: "Concluir", at: Rect(x: 0, y: 100, width: 80, height: 30), actions: ["AXPress"])
        var gone = b
        gone.label = "Voltar"
        let last = screen([a, gone], generation: 3)
        let session = makeSession([.text("click @e1\nclick @e2\ndone\n"), .text("done\n")], reobserve: { _, _ in last })
        await run(session, on: screen([a, b], generation: 1), then: screen([a, b], generation: 2))
        #expect(await session.verbs == ["click"])
        #expect(session.generator.starts == 2)
    }

    /// "I cannot, there is no such button" was true of the page still loading, not of the one in front.
    @Test func aCannotReadOffTheEarlierScreenIsNotTheAnswerForThisOne() async {
        let spinner = element("e1", .staticText, "AXStaticText", value: "Carregando…", at: Rect(x: 0, y: 0, width: 100, height: 20))
        let button = element("e2", .button, "AXButton", label: "Organizar", at: Rect(x: 0, y: 100, width: 80, height: 30), actions: ["AXPress"])
        let session = makeSession([.text("cannot \"não há compromissos nesta tela\"\n"), .text("click @e2\ndone\n")])
        await run(session, on: screen([spinner], generation: 1), then: screen([spinner, button], generation: 2))
        #expect(session.generator.starts == 2, "the turn ended on what an earlier screen did not have")
        #expect(await session.verbs == ["click"])
    }

    // MARK: 2. Wrong time

    @Test func nothingRunsBeforeTheReleaseNorAfterGivingUp() async {
        let button = element("e1", .button, "AXButton", label: "Salvar", at: Rect(x: 0, y: 0, width: 80, height: 32), actions: ["AXPress"])
        let session = makeSession([.text("click @e1\ndone\n")])
        await session.observer.setObservation(screen([button], generation: 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: spoken())
        #expect(await waitUntil { session.generator.starts == 1 })
        try? await Task.sleep(for: .milliseconds(300))
        #expect(await session.verbs.isEmpty)
        await session.coordinator.cancelPanelSpeech()
        try? await Task.sleep(for: .milliseconds(300))
        #expect(await session.verbs.isEmpty)
    }

    /// Given up, then opened again in the same session on another screen: the new speech plans on the new screen.
    @Test func openingAgainPlansOnTheScreenOfTheNewOpening() async {
        func page(_ name: String, _ generation: UInt64) -> ObservationUpdate {
            screen([element("e1", .button, "AXButton", label: name, at: Rect(x: 0, y: 0, width: 80, height: 32))], generation: generation)
        }
        let session = makeSession([.never])
        await session.observer.setObservation(page("TelaAntiga", 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: spoken())
        #expect(await waitUntil { session.generator.starts == 1 })
        await session.coordinator.cancelPanelSpeech()
        await session.observer.setObservation(page("TelaNova", 2))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        try? await Task.sleep(for: .milliseconds(100))
        await session.coordinator.speculate(partial: spoken())
        #expect(await waitUntil { session.generator.starts == 2 })
        #expect(session.generator.prompts.last?.contains("TelaNova") == true)
        await session.coordinator.stop()
    }

    // MARK: 3. Privacy

    /// The tree is read first and the picture taken after it. A password manager that comes to the front in between is
    /// in the picture, and nothing in the tree says so.
    @Test func aPictureTakenAfterAPasswordManagerCameForwardIsNotSent() async throws {
        let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 10)
        let vault = AppRef(bundleID: "com.1password.1password", name: "1Password", pid: 11)
        let page = AccessibilitySnapshot(app: safari, windowTitle: "Agenda", elements: [
            ScreenElement(id: ElementID(rawValue: "e1"), role: .button, rawRole: "AXButton", label: "Organizar",
                          frame: Rect(x: 0, y: 0, width: 80, height: 30), app: safari),
        ], capturedAt: Date())
        let reader = FakeAccessibilityReader(snapshots: [page], frontmost: safari)
        let picture = ImagePayload(data: Data("1password-vault".utf8), mimeType: "image/png", pixelWidth: 10, pixelHeight: 10)
        let (captured, capture) = AsyncStream.makeStream(of: Void.self)
        let source = ReviewScreen(frame: ScreenFrame(
            id: 1, display: DisplayID(rawValue: 1), capturedAt: Date(), frameInPoints: Rect(x: 0, y: 0, width: 10, height: 10),
            scale: 1, image: picture)) {
                reader.setSnapshots([page], frontmost: vault)
                capture.yield()
            }
        let observer = ScreenObserver(accessibilityReader: reader, screenSource: source, configuration: .init(ownProcessID: 1))
        let generator = ReviewPlanner([.never])
        let engine = TurnRouterEngine(generator: generator, plannerSpeculationEnabled: true)
        let coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
            router: engine, gate: FakeStepGate(), executor: FakeStepExecutor(), observer: observer,
            voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()))
        await coordinator.beginPanelSpeech(handsOverPartials: true)
        await coordinator.speculate(partial: spoken())
        // Waits for both facts, on no clock. Only the suite's time limit ends a wait for one that never comes.
        for await _ in captured { break }
        for await _ in generator.started { break }
        let front = try await reader.frontmostApplication()
        #expect(front == vault && generator.starts == 1,
                "the draft never left with the password manager in front")
        #expect(!generator.images.contains(picture), "the picture of the password manager left the Mac during the speech")
        await coordinator.stop()
    }

    // MARK: 4. The same words

    /// A comma the recognizer drops at the end turns the order into its opposite, and the draft of the order still runs.
    @Test func aMovedCommaThatNegatesTheRequestDropsTheDraft() async {
        let note = element("e1", .button, "AXButton", label: "Arquivar", at: Rect(x: 0, y: 0, width: 80, height: 32), actions: ["AXPress"])
        let session = makeSession([.text("click @e1\ndone\n"), .text("done\n")])
        await session.observer.setObservation(screen([note], generation: 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: spoken("não, arquiva a nota do mercado"))
        #expect(await waitUntil { session.generator.starts == 1 })
        await session.coordinator.runTurn(transcript: spoken("Não arquiva a nota do mercado.", final: true))
        #expect(await session.verbs.isEmpty, "\(session.log.events)")
    }

    /// Dictated words: the draft writes what the partial had, not the capitals and points of the final.
    @Test func dictatedTextIsWrittenAsTheFinalSaysIt() async {
        let field = element("e1", .textArea, "AXTextArea", label: "Mensagem", at: Rect(x: 0, y: 0, width: 300, height: 200))
        let partial = "manda uma mensagem pra ana falando bom dia até amanhã"
        let session = makeSession([.text("type \"bom dia até amanhã\" @e1\ndone\n"), .text("type \"Bom dia! Até amanhã.\" @e1\ndone\n")])
        await session.observer.setObservation(screen([field], focus: "e1", generation: 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: spoken(partial))
        #expect(await waitUntil { session.generator.starts == 1 })
        await session.coordinator.runTurn(transcript: spoken("Manda uma mensagem pra Ana falando: Bom dia! Até amanhã.", final: true))
        #expect(session.generator.prompts.last?.contains("Bom dia! Até amanhã.") == true, "the model never saw the final's text")
    }

    /// The provider refused the draft's call seconds ago. The turn should ask now, not end on that old error.
    @Test func aDraftWhoseCallAlreadyFailedDoesNotEndTheTurn() async {
        let button = element("e1", .button, "AXButton", label: "Organizar", at: Rect(x: 0, y: 0, width: 80, height: 32), actions: ["AXPress"])
        let session = makeSession([.fails, .text("click @e1\ndone\n")])
        await session.observer.setObservation(screen([button], generation: 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: spoken())
        #expect(await waitUntil { session.generator.ends == 1 }, "the call failed")
        await session.coordinator.runTurn(transcript: spoken(final: true))
        #expect(session.generator.starts == 2)
        #expect(await session.verbs == ["click"])
    }

    /// The same refusal, arriving once the turn already took the draft: still no answer, so the turn asks again.
    @Test func aDraftWhoseCallFailsAfterTheTurnTookItDoesNotEndTheTurn() async {
        let button = element("e1", .button, "AXButton", label: "Organizar", at: Rect(x: 0, y: 0, width: 80, height: 32), actions: ["AXPress"])
        let session = makeSession([.never, .text("click @e1\ndone\n")])
        await session.observer.setObservation(screen([button], generation: 1))
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: spoken())
        #expect(await waitUntil { session.generator.starts == 1 })
        let turn = Task { await session.coordinator.runTurn(transcript: spoken(final: true)) }
        #expect(await waitUntil { session.log.events.contains { if case .reused = $0 { true } else { false } } }, "the turn took it")
        session.generator.failOpenCalls()
        await turn.value
        #expect(session.generator.starts == 2)
        #expect(await session.verbs == ["click"])
    }

    /// With the shortcut the final always goes to the text model when the grammar does not know the verb; the partial with
    /// the very same words is taken for noise, so these requests never gain anything.
    @Test(arguments: ["apaga a nota do mercado", "arquiva a fatura de dezembro", "muda o assunto para reunião de amanhã",
                      "responde pra ela dizendo que chego amanhã"])
    func aShortcutRequestThatEndsInThePlannerIsDrafted(text: String) async {
        let session = makeSession([.text("press cmd+n\ndone\n")])
        await session.coordinator.beginPanelSpeech(handsOverPartials: true)
        await session.coordinator.speculate(partial: spoken(text))
        let drafted = await waitUntil { session.generator.starts == 1 }
        await session.coordinator.runTurn(transcript: spoken(text, final: true))
        #expect(session.generator.starts == 1, "the final did reach the text model")
        #expect(drafted, "\(session.log.events.map(\.logLine))")
    }

    // MARK: 5. Cost

    @Test func aDraftThrownAwayIsReleased() async throws {
        let generator = ReviewPlanner([.never])
        let engine = TurnRouterEngine(generator: generator, plannerSpeculationEnabled: true)
        weak var held: SpeculativePlannerStream?
        do {
            let stream = SpeculativePlannerStream(
                request: GenerationRequest(messages: []), partialText: "x", historyCount: 0,
                events: generator.generate(GenerationRequest(messages: [])), parser: engine.planParser,
                snapshot: LoopTestFixtures.snapshot(), snapshotGeneration: 1)
            held = stream
            stream.cancel()
        }
        #expect(await waitUntil { generator.ends == 1 })
        #expect(held == nil)
    }
}

/// Takes the picture after `onCapture`: what is in front may have changed since the tree was read.
final class ReviewScreen: ScreenSource, @unchecked Sendable {
    private let frame: ScreenFrame
    private let onCapture: @Sendable () -> Void
    init(frame: ScreenFrame, onCapture: @escaping @Sendable () -> Void) { self.frame = frame; self.onCapture = onCapture }
    func displays() async throws -> [DisplayInfo] { [] }
    func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame { onCapture(); return frame }
    func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error> { AsyncThrowingStream { _ in } }
    func setActivity(_ level: CaptureActivity) async {}
}

final class ReviewPlanner: GeneratorProvider, @unchecked Sendable {
    enum Answer: Sendable { case text(String), never, fails }
    let id = ProviderID(rawValue: "review-planner")
    let kind = ProviderKind.generator
    let displayName = "Scripted"
    let capabilities: Set<Capability> = [.textInput, .imageInput, .textGeneration, .streamingOutput]
    private let answers: [Answer]
    private let lock = NSLock()
    /// One element per call, as it arrives.
    let (started, startSignal) = AsyncStream.makeStream(of: Void.self)
    private var requests: [GenerationRequest] = []
    private var ended = 0
    private var open: [AsyncThrowingStream<GenerationEvent, Error>.Continuation] = []
    init(_ answers: [Answer]) { self.answers = answers }

    var starts: Int { lock.withLock { requests.count } }
    var ends: Int { lock.withLock { ended } }
    var images: [ImagePayload] { lock.withLock { requests }.flatMap(TurnRouterEngine.images(in:)) }
    var prompts: [String] {
        lock.withLock { requests }.map { request in
            request.messages.flatMap(\.content).compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
        }
    }

    /// The calls that never answered are refused now.
    func failOpenCalls() {
        let calls = lock.withLock { open }
        for call in calls { call.finish(throwing: VersaillesError.http(status: 503, bodyPreview: "overloaded")) }
    }

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let index = lock.withLock { requests.append(request); return requests.count - 1 }
        startSignal.yield()
        let answer = answers[min(index, answers.count - 1)]
        return AsyncThrowingStream { continuation in
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                lock.withLock { self.ended += 1 }
            }
            switch answer {
            case .never: lock.withLock { open.append(continuation) }
            case .fails: continuation.finish(throwing: VersaillesError.http(status: 503, bodyPreview: "overloaded"))
            case let .text(text):
                continuation.yield(.textDelta(text))
                continuation.yield(.finished(GenerationUsage(model: "scripted", total: .zero)))
                continuation.finish()
            }
        }
    }
}

final class ReviewLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [PlannerSpeculationEvent] = []
    var events: [PlannerSpeculationEvent] { lock.withLock { stored } }
    func append(_ event: PlannerSpeculationEvent) { lock.withLock { stored.append(event) } }
}
