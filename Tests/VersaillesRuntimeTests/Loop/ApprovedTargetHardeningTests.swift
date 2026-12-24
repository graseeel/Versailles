import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport

// Findings V1 to V7.

private typealias Node = LiveTreeAccessibilityReader.Node

private func node(
    _ key: String,
    _ role: ElementRole = .button,
    frame: Rect,
    actions: [String] = ["AXPress"],
    value: String? = nil,
    titled: Bool = true
) -> Node {
    let rawRole = switch role {
    case .textField: "AXTextField"
    case .staticText: "AXStaticText"
    default: "AXButton"
    }
    return Node(key: key, element: ScreenElement(
        id: ElementID(rawValue: "template"),
        role: role,
        rawRole: rawRole,
        title: titled ? key : nil,
        value: value,
        frame: frame,
        actions: actions
    ))
}

private let archiveFrame = Rect(x: 100, y: 140, width: 120, height: 24)
private let subjectFrame = Rect(x: 100, y: 220, width: 120, height: 24)

private func nodes() -> [Node] {
    [
        node("Arquivar", frame: archiveFrame),
        node("Senha", .textField, frame: Rect(x: 100, y: 180, width: 120, height: 24), actions: []),
        node("Assunto", .textField, frame: subjectFrame, actions: []),
    ]
}

/// A dialog button that opened in front of the whole area.
private let dialog = node("Apagar tudo", frame: Rect(x: 0, y: 0, width: 600, height: 600))

private func liveReader(focusedKey: String? = nil) -> LiveTreeAccessibilityReader {
    LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: nodes(), focusedKey: focusedKey)
}

/// Runs `afterPrimitive` with the number of primitives sent so far, like an app reacting to input.
private final class ReactiveInput: InputDriver, @unchecked Sendable {
    let base = FakeInputDriver()
    private let afterPrimitive: @Sendable (Int) -> Void

    init(afterPrimitive: @escaping @Sendable (Int) -> Void) { self.afterPrimitive = afterPrimitive }

    var userActivity: AsyncStream<UserInputEvent> { base.userActivity }

    func execute(_ primitive: InputPrimitive) async throws {
        try await base.execute(primitive)
        afterPrimitive(base.recordedPrimitives().count)
    }
}

private func typed(_ input: FakeInputDriver) -> String {
    input.recordedPrimitives().compactMap { primitive -> String? in
        if case let .typeText(text) = primitive { text } else { nil }
    }.joined()
}

private func makeExecutor(
    _ reader: any AccessibilityReader,
    input: any InputDriver,
    typing: TypingMode = .fastTyping,
    inserter: (any TextInserter)? = nil,
    guide: (any PointerGuide)? = nil
) -> ActionExecutor {
    ActionExecutor(
        input: input,
        applications: FakeApplicationController(runningApplications: [LoopTestFixtures.sampleApp]),
        accessibility: reader,
        textInserter: inserter,
        pointerGuide: guide,
        clock: RecordingClock(),
        style: { ActionStyle(typingMode: typing, visibility: .foreground) }
    )
}

private extension AccessibilitySnapshot {
    func named(_ name: String) -> ScreenElement? { elements.first { $0.title == name } }
}

private extension ActionExecutionResult {
    var failureReason: String? {
        guard case let .failed(reason) = outcome else { return nil }
        return reason
    }
}

@Suite("Approved target, keyboard focus")
struct ApprovedFocusTests {
    /// V1: with no approved focused element there is no proof of where the keys go.
    @Test(arguments: [
        Action.typeText(text: "segredo", into: nil),
        .typeText(text: "segredo", into: .focused),
        .press(try! KeyCombo(key: "return")),
    ])
    func keyboardInputWithoutAnApprovedFocusIsRefused(_ action: Action) async {
        let reader = liveReader(focusedKey: "Senha")
        _ = reader.capture()
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(LoopTestFixtures.step(action))

        #expect(result.failureReason == "No focused element available")
        #expect(input.recordedPrimitives().isEmpty)
        #expect(!result.effectApplied)
    }

    @Test func keysAreNotPressedWhenTheFocusMoved() async throws {
        let reader = liveReader(focusedKey: "Assunto")
        let approved = reader.capture().named("Assunto")
        reader.withState { $0.focusedKey = "Senha" }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.press(try KeyCombo(key: "return"))),
            approvedTarget: approved
        )

        #expect(result.targetChanged)
        #expect(input.recordedPrimitives().isEmpty)
    }

    /// A reader that keeps the protocol's default `pin` cannot prove anything, so nothing is acted on, and
    /// deciding again would not help.
    @Test func readerWithoutPinRefusesEveryApprovedAction() async throws {
        let base = liveReader(focusedKey: "Assunto")
        let snapshot = base.capture()
        let approved = try #require(snapshot.named("Assunto"))
        let input = FakeInputDriver()
        let executor = makeExecutor(ReaderWithoutPin(base: base), input: input)

        for action: Action in [
            .typeText(text: "x", into: nil),
            .press(try KeyCombo(key: "return")),
            .setValue(approved.id, value: "x"),
            .click(target: .point(subjectFrame.center), button: .left, count: 1),
        ] {
            let result = await executor.executeStep(LoopTestFixtures.step(action), approvedTarget: approved)
            #expect(result.failureReason?.contains("cannot act on approved elements") == true, "\(action)")
            #expect(!result.targetChanged)
        }
        #expect(input.recordedPrimitives().isEmpty)
        #expect(base.effects.isEmpty)
    }

    /// V4: the application accepted the focus request and kept the focus in the password field.
    @Test(arguments: [TypingMode.fastTyping, .paste])
    func textIsNotWrittenWhenTheFocusRequestIsIgnored(_ typing: TypingMode) async throws {
        let reader = liveReader(focusedKey: "Senha")
        let approved = try #require(reader.capture().named("Assunto"))
        reader.withState { $0.ignoresFocusRequests = true }
        let input = FakeInputDriver()
        let inserter = FakeTextInserter()

        let result = await makeExecutor(reader, input: input, typing: typing, inserter: inserter).executeStep(
            LoopTestFixtures.step(.typeText(text: "segredo", into: .element(approved.id))),
            approvedTarget: approved
        )

        #expect(result.failureReason == "Keyboard focus left the approved element: \(approved.id.rawValue)")
        #expect(result.targetChanged)
        #expect(input.recordedPrimitives().isEmpty)
        #expect(inserter.recordedInsertions().isEmpty)
    }

    /// V4: a popup takes the focus in the middle of the typing.
    @Test(arguments: [true, false])
    func typingStopsAtTheGroupWhereTheFocusIsLost(_ namesTheField: Bool) async throws {
        let reader = liveReader(focusedKey: "Assunto")
        let approved = try #require(reader.capture().named("Assunto"))
        let input = ReactiveInput { count in
            if count == 3 { reader.withState { $0.focusedKey = "Senha" } }
        }

        // Four blocks of up to 20 characters: the popup comes after the third one.
        let text = String(repeating: "segredo ", count: 9)
        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.typeText(text: text, into: namesTheField ? .element(approved.id) : nil)),
            approvedTarget: approved
        )

        #expect(typed(input.base) == String(text.prefix(60)))
        #expect(result.failureReason?.contains("Keyboard focus left") == true)
        // Part of the text is on screen: deciding the request again would write it twice.
        #expect(result.effectApplied)
        #expect(!result.targetChanged)
    }

    /// Reading the screen again renumbers ids, and a field may grow as text wraps. Neither loses the focus.
    @Test func typingSurvivesANewReadingAndAGrowingField() async throws {
        let reader = liveReader(focusedKey: "Assunto")
        let approved = try #require(reader.capture().named("Assunto"))
        let input = ReactiveInput { count in
            reader.withState { state in
                let index = state.nodes.firstIndex { $0.key == "Assunto" }!
                state.nodes[index].element.frame?.size.height += 16
                state.nodes[index].element.value = String(repeating: "x", count: count)
                if count == 2 { state.nodes.insert(node("Aviso", frame: Rect(x: 0, y: 0, width: 9, height: 9)), at: 0) }
            }
            _ = reader.capture()
        }

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.typeText(text: "mensagem", into: nil)),
            approvedTarget: approved
        )

        #expect(result.outcome == .success)
        #expect(typed(input.base) == "mensagem")
    }
}

@Suite("Approved target, value and position")
struct ApprovedPlaceTests {
    /// V2: two readings later the same place shows another text. Its value is all that names it.
    @Test func untitledTextThatWasReplacedBetweenReadingsIsRefused() async throws {
        let reader = LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: [
            node("texto", .staticText, frame: archiveFrame, value: "Confirmar envio", titled: false),
        ])
        let approved = try #require(reader.capture().elements.first)
        reader.withState { $0.nodes[0].element.value = "Apagar tudo" }
        _ = reader.capture()

        let result = await makeExecutor(reader, input: FakeInputDriver()).executeStep(
            LoopTestFixtures.step(.performElementAction(approved.id, name: "AXPress")),
            approvedTarget: approved
        )

        #expect(result.failureReason == "Approved element changed before the action: e1 (value)")
        #expect(reader.effects.isEmpty)
    }

    /// The approved copy went through the observer, which replaces private text.
    @Test func textRedactedByTheObserverIsStillRecognized() async throws {
        let reader = LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: [
            node("texto", .staticText, frame: archiveFrame, value: "Cartão 4111 1111 1111 1111", titled: false),
        ])
        var approved = try #require(reader.capture().elements.first)
        let redacted = PrivacyRedactor().redactText(approved.value ?? "").text
        try #require(redacted != approved.value)
        approved.value = redacted

        let result = await makeExecutor(reader, input: FakeInputDriver()).executeStep(
            LoopTestFixtures.step(.performElementAction(approved.id, name: "AXPress")),
            approvedTarget: approved
        )

        #expect(result.outcome == .success)
    }

    static let pointActions: [Action] = [
        .click(target: .point(archiveFrame.center), button: .left, count: 1),
        .scroll(target: .point(archiveFrame.center), dx: 0, dy: 10),
        .typeText(text: "segredo", into: .point(archiveFrame.center)),
        .drag(from: archiveFrame.center, to: Point(x: 900, y: 900)),
    ]

    /// V3: a dialog opened over the point between the approval and the click.
    @Test(arguments: pointActions)
    func pointCoveredAfterApprovalReceivesNothing(_ action: Action) async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState { $0.nodes.append(dialog) }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(action), approvedTarget: approved
        )

        #expect(result.targetChanged)
        #expect(result.failureReason == "Approved element is covered at the click position: e1")
        #expect(input.recordedPrimitives().isEmpty)
    }

    /// V3: the gate knew of no element there, so it could not know that this is a password field either.
    @Test func pointOverAnUnseenSecureFieldReceivesNothing() async {
        let reader = liveReader()
        reader.withState { $0.nodes[0].element.subrole = "AXSecureTextField" }
        let input = FakeInputDriver()

        for action in Self.pointActions {
            let result = await makeExecutor(reader, input: input).executeStep(LoopTestFixtures.step(action))
            #expect(result.failureReason != nil)
        }
        #expect(input.recordedPrimitives().isEmpty)
    }

    /// V3: typing at a point needs an approved element, as any other typing does.
    @Test func typingAtAPointWithoutAnApprovedElementIsRefused() async {
        let input = FakeInputDriver()
        let result = await makeExecutor(liveReader(), input: input).executeStep(
            LoopTestFixtures.step(.typeText(text: "x", into: .point(Point(x: 900, y: 900))))
        )
        #expect(result.failureReason == "No focused element available")
        #expect(input.recordedPrimitives().isEmpty)
    }

    /// V3: the click lands on the approved field, and the text goes there only once it has the focus.
    @Test(arguments: [true, false])
    func typingAtAPointChecksTheFocusAfterTheClick(_ clickMovesFocus: Bool) async {
        let reader = liveReader(focusedKey: "Senha")
        let approved = reader.capture().named("Assunto")
        let input = ReactiveInput { count in
            if count == 1, clickMovesFocus { reader.withState { $0.focusedKey = "Assunto" } }
        }

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.typeText(text: "oi", into: .point(subjectFrame.center))),
            approvedTarget: approved
        )

        #expect(typed(input.base) == (clickMovesFocus ? "oi" : ""))
        #expect((result.outcome == .success) == clickMovesFocus)
        // The click was made, so this is not "nothing was sent".
        #expect(result.effectApplied)
        #expect(!result.targetChanged)
    }

    /// V5: the press was refused while something opened in front of the button. (After a timeout no real
    /// click is made at all: `aPressThatTimedOutIsNeverFollowedByARealClick`.)
    @Test(arguments: [VersaillesError.unsupported("AXPress refused")])
    func fallbackClickNeverHitsWhatCoversTheApprovedElement(_ error: VersaillesError) async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState { state in
            state.performError = error
            state.onPerform = { $0.nodes.append(dialog) }
        }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)),
            approvedTarget: approved
        )

        #expect(input.recordedPrimitives().isEmpty)
        #expect(result.failureReason?.contains("covered") == true)
    }

    /// V5: the press timed out because the button worked and went away.
    @Test func fallbackClickIsNotMadeWhereTheElementUsedToBe() async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState { state in
            state.performError = .timeout
            state.onPerform = { $0.nodes.removeFirst() }
        }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)),
            approvedTarget: approved
        )

        #expect(input.recordedPrimitives().isEmpty)
        #expect(result.failureReason == "Approved element is no longer on screen: e1")
        // It may well have worked, so the request is not decided and carried out again.
        #expect(result.effectApplied)
        #expect(!result.targetChanged)
    }

    /// V5: the owner allows the real mouse without a warning, as long as the element is still there. Only
    /// when the application refuses the press: after a timeout it may have worked, and a click would be a
    /// second one (20/12/2026).
    @Test func fallbackClickStillHappensOnTheApprovedElement() async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState { $0.performError = .unsupported("AXPress refused") }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)),
            approvedTarget: approved
        )

        #expect(result.outcome == .success)
        #expect(result.inputLevel == .mouse)
        #expect(input.recordedPrimitives() == [.click(button: .left, at: archiveFrame.center, count: 1)])
    }

    /// A failure that is not a refusal (here a generic one) never turns into a real click.
    @Test(arguments: [
        VersaillesError.invalidInput("AX perform action failed with error -25200"),
        VersaillesError.permissionDenied(.accessibility),
        VersaillesError.providerUnavailable("unknown"),
    ])
    func aFailedPressThatIsNotARefusalNeverFallsBackToTheMouse(_ error: VersaillesError) async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState { $0.performError = error }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)),
            approvedTarget: approved
        )

        #expect(input.recordedPrimitives().isEmpty)
        #expect(result.failureReason?.contains("a real click was not allowed in its place") == true)
        #expect(result.inputLevel == .accessibility)
    }

    /// V5: the press worked and only the answer was late. A second click would undo it.
    @Test func lateAnswerFromAControlThatReactedIsNotPressedAgain() async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        reader.withState { state in
            state.performError = .timeout
            state.onPerform = { $0.nodes[0].element.isSelected = true }
        }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)),
            approvedTarget: approved
        )

        #expect(result.outcome == .success)
        #expect(input.recordedPrimitives().isEmpty)
    }

    /// V5: the click that replaces a refused focus request obeys the same rule.
    @Test func focusFallbackClickNeverHitsWhatCoversTheField() async {
        let reader = liveReader()
        let approved = reader.capture().named("Assunto")
        reader.withState { state in
            state.focusError = .invalidInput("not settable")
            state.nodes.append(dialog)
        }
        let input = FakeInputDriver()

        _ = await makeExecutor(reader, input: input).executeStep(
            LoopTestFixtures.step(.typeText(text: "x", into: .element(ElementID(rawValue: "e3")))),
            approvedTarget: approved
        )

        #expect(input.recordedPrimitives().isEmpty)
    }

    /// The element is checked after the visible cursor arrives, not before it starts travelling.
    @Test func theCheckHappensAfterTheCursorTravels() async {
        let reader = liveReader()
        let approved = reader.capture().named("Arquivar")
        let input = FakeInputDriver()
        let guide = CoveringGuide { reader.withState { $0.nodes.append(dialog) } }

        let result = await makeExecutor(reader, input: input, guide: guide).executeStep(
            LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "e1")), button: .right, count: 1)),
            approvedTarget: approved
        )

        #expect(input.recordedPrimitives().isEmpty)
        #expect(result.targetChanged)
    }

    @Test(arguments: [ActionTarget.element(ElementID(rawValue: "e3")), .focused])
    func scrollingActsOnlyOnTheApprovedElement(_ target: ActionTarget) async {
        let reader = liveReader(focusedKey: "Assunto")
        let approved = reader.capture().named("Assunto")
        let input = FakeInputDriver()
        let step = LoopTestFixtures.step(.scroll(target: target, dx: 0, dy: 5))
        let executor = makeExecutor(reader, input: input)

        #expect(await executor.executeStep(step, approvedTarget: approved).outcome == .success)
        #expect(input.recordedPrimitives() == [.scroll(at: subjectFrame.center, dx: 0, dy: 5)])

        reader.withState { $0.nodes[2].element.title = "Outro" }
        #expect(await executor.executeStep(step, approvedTarget: approved).targetChanged)
        #expect(input.recordedPrimitives().count == 1)
    }
}

@Suite("Approved target, coordinator")
struct ApprovedTargetCoordinatorTests {
    private struct Harness {
        let reader: LiveTreeAccessibilityReader
        let input = FakeInputDriver()
        let router: FakeTurnRouter
        let gate: FakeStepGate
        let overlay = LoopFakeOverlay(confirmationBehavior: .approve())
        let journal = ActionJournal()
        let coordinator: SessionCoordinator

        init(
            reader: LiveTreeAccessibilityReader,
            router: FakeTurnRouter,
            gate: @escaping @Sendable (ActionStep, StepGateContext) async -> StepGateDecision
        ) {
            self.reader = reader
            self.router = router
            self.gate = FakeStepGate(handler: gate)
            let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
            self.coordinator = SessionCoordinator(
                dependencies: SessionCoordinator.Dependencies(
                    router: router,
                    gate: self.gate,
                    executor: makeExecutor(reader, input: input),
                    observer: LiveDetailedObserver(reader: reader),
                    voice: FakeVoiceIO(),
                    overlay: overlay,
                    journal: journal,
                    eventBus: EventBus(),
                    userActivity: activity
                ),
                configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(50))
            )
        }

        func run() async {
            await coordinator.runTurn(transcript: LoopTestFixtures.transcript("faz isso"))
        }
    }

    private static func oneStep(_ action: Action) -> FakeTurnRouter {
        FakeTurnRouter { _, context in
            context.replanReason == nil ? .local(steps: [LoopTestFixtures.step(action)], spokenReply: nil) : .ignore
        }
    }

    /// V3: the gate must learn what is under the point before text is typed there.
    @Test func typingAtAPointIsHitTestedForTheGate() async {
        let reader = liveReader()
        reader.withState { $0.nodes[2].element.subrole = "AXSecureTextField" }
        let harness = Harness(
            reader: reader,
            router: Self.oneStep(.typeText(text: "segredo", into: .point(subjectFrame.center)))
        ) { _, context in context.pointHitIsSecure ? .block(reason: "senha") : .allow }

        await harness.run()

        let context = await harness.gate.evaluatedContexts.first
        #expect(context?.pointHitIsSecure == true)
        #expect(context?.resolvedElement?.title == "Assunto")
        #expect(harness.input.recordedPrimitives().isEmpty)
    }

    /// V3: the element the gate saw under the point is the one the executor must find there.
    @Test(arguments: ApprovedPlaceTests.pointActions)
    func dialogOpenedDuringTheSafetyCheckReceivesNothing(_ action: Action) async {
        let reader = liveReader()
        let harness = Harness(reader: reader, router: Self.oneStep(action)) { _, _ in
            reader.withState { $0.nodes.append(dialog) }
            return .allow
        }

        await harness.run()

        #expect(harness.input.recordedPrimitives().isEmpty)
        #expect(await harness.router.routedContexts.count == 2)
    }

    /// V3: what is dropped on must also be what the gate saw, not only what is dragged.
    @Test func dragOntoAReplacedDestinationDoesNotStart() async {
        let reader = liveReader()
        let harness = Harness(
            reader: reader,
            router: Self.oneStep(.drag(from: archiveFrame.center, to: subjectFrame.center))
        ) { _, _ in
            reader.withState { $0.nodes[2].element.title = "Lixeira" }
            return .allow
        }

        await harness.run()

        #expect(harness.input.recordedPrimitives().isEmpty)
    }

    @Test func pointActionOnAnUnchangedScreenStillWorks() async {
        let harness = Harness(
            reader: liveReader(),
            router: Self.oneStep(.drag(from: archiveFrame.center, to: subjectFrame.center))
        ) { _, _ in .allow }

        await harness.run()

        #expect(harness.input.recordedPrimitives() == [
            .moveMouse(to: archiveFrame.center),
            .mouseDown(button: .left, at: archiveFrame.center),
        ] + DragPath.points(from: archiveFrame.center, to: subjectFrame.center).map { .moveMouse(to: $0) } + [
            .mouseUp(button: .left, at: subjectFrame.center),
        ])
    }

    private static func clickArchive(_ context: RoutingContext) -> ActionStep {
        let id = context.snapshot?.elements.first { $0.frame == archiveFrame }?.id ?? ElementID(rawValue: "e1")
        return LoopTestFixtures.step(.click(target: .element(id), button: .left, count: 1), provenance: StepProvenance(
            referencedElementIDs: [id], textFromScreen: false, snapshotGeneration: context.snapshotGeneration ?? 0
        ))
    }

    /// V7: a new decision that lands on the planner has already used the turn's single second chance.
    @Test func newDecisionOnThePlannerDoesNotReplanAgain() async {
        let reader = liveReader()
        let router = FakeTurnRouter(
            routeHandler: { _, context in
                let step = Self.clickArchive(context)
                return context.replanReason == nil
                    ? .local(steps: [step], spokenReply: nil)
                    : .planner(stream: makePlannedStream([.action(step)]))
            },
            continueHandler: { _, context in makePlannedStream([.action(Self.clickArchive(context))]) }
        )
        let changes = Changes()
        let harness = Harness(reader: reader, router: router) { _, _ in
            let call = changes.next()
            reader.withState { $0.nodes[0].element.title = "Outro \(call)" }
            return .allow
        }

        await harness.run()

        #expect(await router.routedContexts.count == 2)
        #expect(await router.continuationContexts.isEmpty)
        #expect(await harness.gate.evaluatedSteps.count == 2)
        #expect(reader.effects.isEmpty)
    }

    /// An approval given by the person is for what was on screen then; a new decision asks again.
    @Test func newDecisionAsksThePersonAgain() async {
        let reader = liveReader()
        let changes = Changes()
        let router = FakeTurnRouter { _, context in .local(steps: [Self.clickArchive(context)], spokenReply: nil) }
        let harness = Harness(reader: reader, router: router) { step, _ in
            if changes.next() == 1 { reader.withState { $0.nodes[0].element.title = "Apagar tudo" } }
            return .confirm(request: ConfirmationRequest(
                id: UUID(), summary: "Clicar?", risk: .medium, step: step,
                expiresAt: Date().addingTimeInterval(30)
            ))
        }

        await harness.run()

        #expect(await harness.overlay.confirmationRequests.count == 2)
        #expect(await harness.journal.entries().map { $0.effectApplied } == [false, true])
    }
}

/// A text sent to a place of its own is preceded by a click there, and the gate answers for that click too.
extension ApprovedTargetCoordinatorTests {
    private static let gate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
    private static let places: [ActionTarget] = [.point(archiveFrame.center), .element(ElementID(rawValue: "e1"))]

    /// The focus is refused, so the click is made at the element too.
    private static func reader(_ name: String) -> LiveTreeAccessibilityReader {
        let reader = liveReader()
        reader.withState {
            $0.nodes[0].element.title = name
            $0.focusError = .invalidInput("not settable")
        }
        return reader
    }

    @Test(arguments: places)
    func nothingIsClickedBeforeTheAnswer(_ place: ActionTarget) async {
        for isApproved in [true, false] {
            let harness = Harness(reader: Self.reader("Comprar"), router: Self.oneStep(.typeText(text: "oi", into: place))) { await Self.gate.evaluate(step: $0, context: $1) }
            await harness.overlay.setConfirmationBehavior(isApproved ? .approve() : .deny())

            await harness.run()

            let asked = await harness.overlay.confirmationRequests
            #expect(asked.count == 1 && asked.first?.summary.contains("Comprar") == true, "\(asked.map(\.summary))")
            #expect(harness.input.recordedPrimitives() == (isApproved ? [.click(button: .left, at: archiveFrame.center, count: 1)] : []))
        }
    }

    /// The person said yes to one button, and another one is there when the click goes.
    @Test(arguments: places)
    func whatIsThereNowIsWhatWasApproved(_ place: ActionTarget) async {
        for isCovered in [true, false] {
            let reader = Self.reader("Comprar")
            let harness = Harness(reader: reader, router: Self.oneStep(.typeText(text: "oi", into: place))) { step, context in
                let answer = await Self.gate.evaluate(step: step, context: context)
                reader.withState { state in
                    if isCovered { state.nodes.append(dialog) } else { state.nodes[0].element.title = "Apagar tudo" }
                }
                return answer
            }

            await harness.run()

            #expect(await harness.overlay.confirmationRequests.count == 1)
            #expect(harness.input.recordedPrimitives().isEmpty)
        }
    }

    @Test func aTextFieldIsClickedAndWrittenWithNoQuestion() async {
        for place in [ActionTarget.point(subjectFrame.center), .element(ElementID(rawValue: "e3"))] {
            let harness = Harness(reader: Self.reader("Comprar"), router: Self.oneStep(.typeText(text: "oi", into: place))) { await Self.gate.evaluate(step: $0, context: $1) }

            await harness.run()

            #expect(await harness.overlay.confirmationRequests.isEmpty)
            #expect(harness.input.recordedPrimitives().first == .click(button: .left, at: subjectFrame.center, count: 1))
        }
    }

    /// Where nobody knows what there is, nothing is clicked and nobody is asked.
    @Test func anUnknownPlaceIsRefusedWithNoQuestion() async {
        for origin in [ActionOrigin.planner, .fastPath] {
            let step = LoopTestFixtures.step(.typeText(text: "oi", into: .point(Point(x: 900, y: 900))), origin: origin)
            let harness = Harness(reader: liveReader(), router: FakeTurnRouter { _, context in context.replanReason == nil ? .local(steps: [step], spokenReply: nil) : .ignore }) {
                await Self.gate.evaluate(step: $0, context: $1)
            }

            await harness.run()

            #expect(await harness.overlay.confirmationRequests.isEmpty)
            #expect(harness.input.recordedPrimitives().isEmpty)
        }
    }
}

/// `drag @e1 @e3`: the points are the middles of the two, and the step says which elements they are.
extension ApprovedTargetCoordinatorTests {
    private static func drag(from: Rect = archiveFrame, to: Rect = subjectFrame, naming ids: [String] = ["e1", "e3"]) -> FakeTurnRouter {
        FakeTurnRouter { _, context in
            guard context.replanReason == nil else { return .ignore }
            return .local(steps: [LoopTestFixtures.step(.drag(from: from.center, to: to.center), provenance: StepProvenance(
                referencedElementIDs: ids.map(ElementID.init(rawValue:)), snapshotGeneration: context.snapshotGeneration ?? 0
            ))], spokenReply: nil)
        }
    }

    @Test func aDragBetweenElementsAsksAndGoes() async {
        for isApproved in [true, false] {
            let harness = Harness(reader: liveReader(), router: Self.drag()) { await Self.gate.evaluate(step: $0, context: $1) }
            await harness.overlay.setConfirmationBehavior(isApproved ? .approve() : .deny())

            await harness.run()

            let asked = await harness.overlay.confirmationRequests
            #expect(asked.count == 1 && asked.first?.summary.contains("Arquivar") == true, "\(asked.map(\.summary))")
            #expect(harness.input.recordedPrimitives().last == (isApproved ? .mouseUp(button: .left, at: subjectFrame.center) : nil))
        }
    }

    @Test(arguments: [0, 2])
    func aDragBetweenElementsStopsWhenEitherIsAnotherOne(_ changed: Int) async {
        let reader = liveReader()
        let harness = Harness(reader: reader, router: Self.drag()) { _, _ in
            reader.withState { $0.nodes[changed].element.title = "Lixeira" }
            return .allow
        }

        await harness.run()

        #expect(harness.input.recordedPrimitives().isEmpty)
    }

    /// From the line of the model to the mouse, with the real reader of the plan, the real gate and the real executor.
    @Test func theLineOfTheModelTakesAFileToAFolder() async {
        func row(_ key: String, _ text: String, _ parent: String, y: Double) -> [Node] {
            let row = ScreenElement(id: ElementID(rawValue: "template"), role: .row, rawRole: "AXRow", frame: Rect(x: 0, y: y, width: 900, height: 24))
            var name = node(text, .staticText, frame: Rect(x: 30, y: y + 4, width: 90, height: 16), actions: [])
            (name.element.parent, name.element.depth) = (ElementID(rawValue: parent), 1)
            return [Node(key: key, element: row), name]
        }
        let nodes = row("linha 1", "contas.txt", "e1", y: 100) + row("linha 2", "Projetos", "e3", y: 124)
        let engine = TurnRouterEngine(
            fastPath: FastPathEngine(), generator: ScriptedTextModel(rounds: [[.text("drag @e1 @e3\ndone\n")]]), plannerSpeculationEnabled: false)
        let harness = Harness(
            reader: LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: nodes, focusedKey: nil),
            router: FakeTurnRouter(
                routeHandler: { try await engine.route(transcript: $0, context: $1) },
                continueHandler: { try await engine.continuePlanner(transcript: $0, context: $1) })
        ) { await Self.gate.evaluate(step: $0, context: $1) }
        var said = LoopTestFixtures.transcript("arrasta o contas.txt para a pasta Projetos")
        said.origin = .shortcut

        await harness.coordinator.runTurn(transcript: said)

        let asked = await harness.overlay.confirmationRequests
        #expect(asked.count == 1 && asked.first?.summary.contains("contas.txt") == true, "\(asked.map(\.summary))")
        let sent = harness.input.recordedPrimitives()
        #expect(sent.first == .moveMouse(to: Point(x: 75, y: 112)))
        #expect(sent.last == .mouseUp(button: .left, at: Point(x: 75, y: 136)))
    }

    /// The row has no name of its own, so only the text in it tells that the list moved on. It is also where the row is taken.
    @Test func aRowThatNowShowsAnotherFileIsNotDragged() async {
        for isAnother in [true, false] {
            let row = Node(key: "linha", element: ScreenElement(id: ElementID(rawValue: "template"), role: .row, rawRole: "AXRow", frame: archiveFrame))
            var name = node("contas.txt", .staticText, frame: Rect(x: 104, y: 144, width: 40, height: 16), actions: [])
            (name.element.parent, name.element.depth) = (ElementID(rawValue: "e1"), 1)
            let reader = LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: [row, name, node("Projetos", frame: subjectFrame)], focusedKey: nil)
            let harness = Harness(reader: reader, router: Self.drag(from: Rect(x: 104, y: 144, width: 40, height: 16))) { _, _ in
                if isAnother { reader.withState { $0.nodes[1].element.title = "fotos.zip" } }
                return .allow
            }

            await harness.run()

            #expect(harness.input.recordedPrimitives().isEmpty == isAnother)
        }
    }
}

private final class Changes: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

private struct CoveringGuide: PointerGuide {
    let onTravel: @Sendable () -> Void
    func travel(to point: Point) async { onTravel() }
    func click() async {}
    func beginTyping(near point: Point?) async {}
    func finish() async {}
}

/// Forwards everything except `pin`, which stays at the protocol's default.
private struct ReaderWithoutPin: AccessibilityReader {
    let base: LiveTreeAccessibilityReader
    func frontmostApplication() async throws -> AppRef? { try await base.frontmostApplication() }
    func snapshot(_ query: AccessibilityQuery) async throws -> AccessibilitySnapshot { try await base.snapshot(query) }
    func element(at point: Point) async throws -> ScreenElement? { try await base.element(at: point) }
    func perform(_ actionName: String, on element: ElementID) async throws { try await base.perform(actionName, on: element) }
    func setValue(_ value: String, on element: ElementID) async throws { try await base.setValue(value, on: element) }
    func focus(_ element: ElementID) async throws { try await base.focus(element) }
    func changes(for app: AppRef?) -> AsyncStream<AccessibilityChange> { base.changes(for: app) }
}

/// Observer over the live tree whose hit test answers from its last reading, like `ScreenObserver`.
private actor LiveDetailedObserver: DetailedObserver {
    private let reader: LiveTreeAccessibilityReader
    private var latest: ObservationUpdate
    private var generation: UInt64 = 1

    init(reader: LiveTreeAccessibilityReader) {
        self.reader = reader
        self.latest = ObservationUpdate(snapshot: reader.capture(), generation: 1)
    }

    func currentObservation() async throws -> ObservationUpdate { latest }

    func reobserve(after action: Action) async throws -> ObservationUpdate {
        generation += 1
        latest = ObservationUpdate(snapshot: reader.capture(), elementsInvalidated: true, generation: generation)
        return latest
    }

    func currentGeneration() async -> UInt64 { generation }
    func validateElementReferences(in action: Action, generation referenceGeneration: UInt64) async throws {}

    func hitTest(_ point: Point) async -> ObservedHit? {
        guard let element = latest.snapshot.elements.last(where: { $0.frame?.contains(point) == true }) else { return nil }
        return ObservedHit(
            id: element.id,
            owner: latest.snapshot.app,
            isOwnVersaillesUI: false,
            isSecure: element.subrole == "AXSecureTextField",
            role: element.role,
            rawRole: element.rawRole,
            subrole: element.subrole,
            generation: generation
        )
    }

    func currentDetailedObservation() async throws -> ScreenObservation {
        let now = ContinuousClock().now
        return ScreenObservation(
            update: latest,
            generation: generation,
            metadata: ObservationMetadata(),
            measurement: ObservationMeasurement(
                kind: .current,
                generation: generation,
                operationStartedAt: now,
                operationFinishedAt: now,
                snapshotStartedAt: now,
                snapshotFinishedAt: now,
                snapshotDuration: .zero,
                emittedElementCount: 0,
                snapshotTruncated: false,
                imageIncluded: false
            )
        )
    }

    func reobserveDetailed(after action: Action) async throws -> ScreenObservation {
        _ = try await reobserve(after: action)
        return try await currentDetailedObservation()
    }

    nonisolated func measurementEvents() async -> AsyncStream<ObservationMeasurement> { AsyncStream { $0.finish() } }
}

// MARK: - Shortcuts, and refusing before asking

private func combo(_ key: String, _ modifiers: Set<Modifier> = []) -> Action {
    .press(try! KeyCombo(key: key, modifiers: modifiers))
}

/// Owner's decision of 2026-12-20: a shortcut is aimed at the application in front, text at a field.
@Suite("Shortcuts go to the approved application")
struct ApplicationShortcutTests {
    @Test func shortcutNeedsOnlyTheApprovedApplicationInFront() async throws {
        let reader = liveReader(focusedKey: "Assunto")
        let approved = try #require(reader.capture().named("Assunto"))
        // Where the focus is inside the application no longer matters.
        reader.withState { $0.focusedKey = "Senha" }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input)
            .executeStep(LoopTestFixtures.step(combo("w", [.command])), approvedTarget: approved)

        #expect(result.outcome == .success)
        #expect(input.recordedPrimitives() == [.press(try KeyCombo(key: "w", modifiers: [.command]))])
    }

    @Test func shortcutIsNotSentToAnotherApplication() async throws {
        let reader = liveReader(focusedKey: "Assunto")
        let approved = try #require(reader.capture().named("Assunto"))
        reader.withState { $0.front = AppRef(bundleID: "com.example.other", name: "Outro", pid: 77) }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input)
            .executeStep(LoopTestFixtures.step(combo("w", [.command])), approvedTarget: approved)

        #expect(result.failureReason == "Could not bring Mail to the front")
        #expect(input.recordedPrimitives().isEmpty)
        #expect(!result.effectApplied)
    }

    /// The application that was in front counts, not the one that owns the focused element.
    @Test func shortcutFollowsTheApplicationThatWasInFront() async throws {
        let reader = liveReader(focusedKey: "Assunto")
        let approved = try #require(reader.capture().named("Assunto"))
        let other = AppRef(bundleID: "com.example.other", name: "Outro", pid: 77)
        reader.withState { $0.front = other }
        let input = FakeInputDriver()
        let executor = makeExecutor(reader, input: input)
        let step = LoopTestFixtures.step(combo("w", [.command]))

        let result = await executor.executeStep(
            step, approvedTarget: approved, approvedDropTarget: nil, approvedApplication: other
        )
        #expect(result.outcome == .success)

        let unknown = await executor.executeStep(step)
        #expect(unknown.failureReason == "No application known to be in front")
        #expect(input.recordedPrimitives().count == 1)
    }

    /// Shift and Option compose characters, and Cmd+V writes the clipboard: they all end up in a field.
    @Test(arguments: [
        combo("a", [.shift]), combo("e", [.option]), combo("v", [.command]), combo("v", [.command, .shift]),
    ])
    func combinationsThatWriteStillNeedTheFocusedField(_ action: Action) async throws {
        let reader = liveReader(focusedKey: "Assunto")
        let approved = try #require(reader.capture().named("Assunto"))
        reader.withState { $0.focusedKey = "Senha" }
        let input = FakeInputDriver()

        let result = await makeExecutor(reader, input: input)
            .executeStep(LoopTestFixtures.step(action), approvedTarget: approved)

        #expect(result.targetChanged)
        #expect(input.recordedPrimitives().isEmpty)
    }
}

extension ApprovedTargetCoordinatorTests {
    private static func asking(_ step: ActionStep) -> StepGateDecision {
        .confirm(
            request: ConfirmationRequest(
                id: UUID(), summary: "Posso?", risk: .high, step: step, expiresAt: Date().addingTimeInterval(30)
            ),
            evaluation: nil,
            voiceConfirmationAllowed: false,
            expectedTerms: []
        )
    }

    @Test(arguments: [
        (Action.typeText(text: "oi", into: nil), appText("Não sei em qual campo digitar. Clique no campo e peça de novo.", "I don't know which field to type in. Click the field and ask again.")),
        (.typeText(text: "oi", into: .focused), appText("Não sei em qual campo digitar. Clique no campo e peça de novo.", "I don't know which field to type in. Click the field and ask again.")),
        (combo("return"), appText("Não sei qual campo receberia essa tecla. Clique no campo e peça de novo.", "I don't know which field would get that key. Click the field and ask again.")),
        (combo("v", [.command]), appText("Não sei em qual campo colar. Clique no campo e peça de novo.", "I don't know which field to paste into. Click the field and ask again.")),
        (.click(target: .focused, button: .left, count: 1), appText("Não sei qual controle está em foco, então não fiz nada.", "I don't know which control is focused, so I didn't do anything.")),
        (.typeText(text: "oi", into: .point(Point(x: 900, y: 900))),
         appText("Não encontrei um campo nesse ponto, então não digitei nada.", "I couldn't find a field at that point, so I didn't type anything.")),
    ])
    func whatWouldBeRefusedIsNeverAsked(_ action: Action, _ message: String) async {
        let harness = Harness(reader: liveReader(), router: Self.oneStep(action)) { step, _ in Self.asking(step) }

        await harness.run()

        #expect(await harness.overlay.confirmationRequests.isEmpty)
        #expect(harness.input.recordedPrimitives().isEmpty)
        #expect(await harness.overlay.shownDetails.contains(message))
        let entry = await harness.journal.last()
        #expect(entry?.effectApplied == false)
    }

    @Test func disabledControlIsRefusedWithoutAsking() async {
        let reader = liveReader()
        reader.withState { $0.nodes[0].element.isEnabled = false }
        let router = FakeTurnRouter { _, context in .local(steps: [Self.clickArchive(context)], spokenReply: nil) }
        let harness = Harness(reader: reader, router: router) { step, _ in Self.asking(step) }

        await harness.run()

        #expect(await harness.overlay.confirmationRequests.isEmpty)
        #expect(await harness.overlay.shownDetails.contains(appText("Esse controle está desativado agora, então não fiz nada.", "That control is turned off right now, so I didn't do anything.")))
    }

    @Test func shortcutWithUnknownFocusIsAskedAndThenDone() async throws {
        let harness = Harness(reader: liveReader(), router: Self.oneStep(combo("w", [.command]))) { step, _ in
            Self.asking(step)
        }

        await harness.run()

        #expect(await harness.overlay.confirmationRequests.count == 1)
        #expect(harness.input.recordedPrimitives() == [.press(try KeyCombo(key: "w", modifiers: [.command]))])
    }

    /// What the gate forbids keeps its own answer; the missing field must not hide it.
    @Test func aBlockedStepIsStillReportedAsBlocked() async {
        let harness = Harness(reader: liveReader(), router: Self.oneStep(.typeText(text: "oi", into: nil))) { _, _ in
            .block(reason: "Bloqueado por segurança")
        }

        await harness.run()

        #expect(await harness.journal.last()?.outcome == .skipped(reason: "Bloqueado por segurança"))
    }

    /// The planner gets its one new attempt; if it gives up, the person still hears why.
    @Test func refusalIsToldWhenThePlannerGivesUp() async {
        let router = FakeTurnRouter(
            routeHandler: { _, _ in
                .planner(stream: makePlannedStream([.action(LoopTestFixtures.step(.typeText(text: "oi", into: nil)))]))
            },
            continueHandler: { _, _ in makePlannedStream([.control(.done)]) }
        )
        let harness = Harness(reader: liveReader(), router: router) { step, _ in Self.asking(step) }

        await harness.run()

        #expect(await router.continuationContexts.count == 1)
        #expect(await harness.overlay.confirmationRequests.isEmpty)
        #expect(await harness.overlay.shownDetails.contains(
            appText("Não sei em qual campo digitar. Clique no campo e peça de novo.", "I don't know which field to type in. Click the field and ask again.")
        ))
    }
}

private extension LoopFakeOverlay {
    var shownDetails: [String] { states.compactMap(\.1) }
}
