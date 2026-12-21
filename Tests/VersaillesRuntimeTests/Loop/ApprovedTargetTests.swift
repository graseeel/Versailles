import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
import VersaillesTestSupport

private typealias Node = LiveTreeAccessibilityReader.Node
private typealias Effect = LiveTreeAccessibilityReader.Effect

private func node(
    _ key: String,
    _ role: ElementRole,
    y: Double,
    actions: [String] = ["AXPress"],
    value: String? = nil
) -> Node {
    Node(key: key, element: ScreenElement(
        id: ElementID(rawValue: "template"),
        role: role,
        rawRole: role == .textField ? "AXTextField" : "AXButton",
        title: key,
        value: value,
        frame: Rect(x: 100, y: y, width: 120, height: 24),
        actions: actions
    ))
}

/// Reading order: e1 "Apagar tudo", e2 "Arquivar", e3 "Senha", e4 "Assunto". One item inserted before
/// them turns e2 into "Apagar tudo" and e4 into "Senha".
private func mailNodes() -> [Node] {
    [
        node("Apagar tudo", .button, y: 100),
        node("Arquivar", .button, y: 140),
        node("Senha", .textField, y: 180, actions: []),
        node("Assunto", .textField, y: 220, actions: [], value: "antes"),
    ]
}

private let archive = ElementID(rawValue: "e2")
private let subject = ElementID(rawValue: "e4")

/// Coordinator, real `ActionExecutor` and a live tree. `onGate` runs inside the safety check, that is,
/// after the coordinator read the screen and before the executor acts.
private struct LiveHarness {
    let reader: LiveTreeAccessibilityReader
    let input = FakeInputDriver()
    let router: FakeTurnRouter
    let gate: FakeStepGate
    let observer: FakeObserver
    let journal = ActionJournal()
    let coordinator: SessionCoordinator

    init(
        reader: LiveTreeAccessibilityReader,
        router: FakeTurnRouter,
        onGate: @escaping @Sendable (Int) -> Void
    ) {
        self.reader = reader
        self.router = router
        let calls = Counter()
        self.gate = FakeStepGate { _, _ in
            onGate(calls.next())
            return .allow
        }
        self.observer = FakeObserver(snapshot: reader.capture()) { _, index in
            ObservationUpdate(
                snapshot: reader.capture(),
                elementsInvalidated: true,
                generation: UInt64(index + 2)
            )
        }
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        self.coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router,
                gate: gate,
                executor: ActionExecutor(
                    input: input,
                    applications: FakeApplicationController(),
                    accessibility: reader
                ),
                observer: observer,
                voice: FakeVoiceIO(),
                overlay: LoopFakeOverlay(),
                journal: journal,
                eventBus: EventBus(),
                userActivity: activity
            ),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(50))
        )
    }

    func run() async {
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("arquiva a mensagem"))
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}

private func localRouter(_ action: Action) -> FakeTurnRouter {
    FakeTurnRouter { _, _ in .local(steps: [LoopTestFixtures.step(action)], spokenReply: nil) }
}

@Suite("Approved target")
struct ApprovedTargetTests {
    static let actions: [Action] = [
        .click(target: .element(archive), button: .left, count: 1),
        .performElementAction(archive, name: "AXPress"),
        .setValue(subject, value: "novo"),
        .typeText(text: "novo", into: .element(subject)),
    ]

    /// The reported flaw: an item appears between approval and execution, so the approved id now names
    /// another control. Only the approved control may receive the effect.
    @Test(arguments: actions)
    func insertedItemNeverRedirectsTheApprovedAction(_ action: Action) async {
        let reader = LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: mailNodes())
        let harness = LiveHarness(reader: reader, router: localRouter(action)) { call in
            guard call == 1 else { return }
            // A banner elsewhere on screen: the approved control stays where it was.
            reader.withState { $0.nodes.insert(node("Aviso", .button, y: 20), at: 0) }
        }

        await harness.run()

        let touched = Set(reader.effects.map(\.key))
        let expected = action.referencesSubject ? "Assunto" : "Arquivar"
        #expect(touched == [expected], "touched \(touched)")
        #expect(await harness.journal.entries().map(\.outcome) == [.success])
    }

    /// The insertion also pushes the approved control down: it is no longer where it was approved, so the
    /// first attempt does nothing, and the request is decided again from the new reading.
    @Test(arguments: actions)
    func movedTargetIsRefusedThenDecidedAgainOnTheNewScreen(_ action: Action) async {
        let reader = LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: mailNodes())
        let router = FakeTurnRouter { _, context in
            // A real router finds the target by name in the snapshot it receives.
            let name = action.referencesSubject ? "Assunto" : "Arquivar"
            let id = context.snapshot?.elements.first { $0.title == name }?.id ?? archive
            let generation = context.snapshotGeneration ?? 0
            return .local(steps: [LoopTestFixtures.step(
                action.retargeted(to: id),
                provenance: StepProvenance(
                    referencedElementIDs: [id],
                    textFromScreen: false,
                    snapshotGeneration: generation
                )
            )], spokenReply: nil)
        }
        let harness = LiveHarness(reader: reader, router: router) { call in
            guard call == 1 else { return }
            reader.withState { state in
                for index in state.nodes.indices { state.nodes[index].element.frame?.origin.y += 40 }
                state.nodes.insert(node("Aviso", .button, y: 100), at: 0)
            }
        }

        await harness.run()

        #expect(Set(reader.effects.map(\.key)) == [action.referencesSubject ? "Assunto" : "Arquivar"])
        let entries = await harness.journal.entries()
        #expect(entries.count == 2)
        #expect(entries.first?.effectApplied == false)
        #expect(entries.first?.outcome.failureReason?.contains("changed before the action") == true)
        #expect(entries.last?.outcome == .success)
        // Decided and approved again, not just retried.
        #expect(await router.routedContexts.count == 2)
        #expect(await harness.gate.evaluatedSteps.count == 2)
        // Typing is paced in small groups: the text that reached the field is what counts.
        let typed = harness.input.recordedPrimitives().compactMap { primitive -> String? in
            if case let .typeText(text) = primitive { text } else { nil }
        }
        if case .typeText = action {
            #expect(typed.joined() == "novo")
        } else {
            #expect(typed.isEmpty)
        }
    }

    @Test func screenThatKeepsChangingStopsAfterOneNewDecision() async {
        let reader = LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: mailNodes())
        let router = FakeTurnRouter { _, context in
            .local(steps: [LoopTestFixtures.step(
                .click(target: .element(archive), button: .left, count: 1),
                provenance: StepProvenance(
                    referencedElementIDs: [archive],
                    textFromScreen: false,
                    snapshotGeneration: context.snapshotGeneration ?? 0
                )
            )], spokenReply: nil)
        }
        let harness = LiveHarness(reader: reader, router: router) { call in
            reader.withState { $0.nodes[1].element.title = "Outro \(call)" }
        }

        await harness.run()

        #expect(reader.effects.isEmpty)
        #expect(await router.routedContexts.count == 2)
        #expect(await harness.coordinator.state == .idle)
    }

    /// Routing the whole request again would repeat the first action, so a later one only reports.
    @Test func changeAfterAnAppliedActionNeverRepeatsTheBatch() async {
        let reader = LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: mailNodes())
        let router = FakeTurnRouter { _, _ in
            .local(steps: [
                LoopTestFixtures.step(.wait(milliseconds: 1)),
                LoopTestFixtures.step(
                    .click(target: .element(archive), button: .left, count: 1),
                    provenance: StepProvenance(
                        referencedElementIDs: [archive],
                        textFromScreen: false,
                        snapshotGeneration: 2
                    )
                ),
            ], spokenReply: nil)
        }
        let harness = LiveHarness(reader: reader, router: router) { call in
            guard call == 2 else { return }
            reader.withState { $0.nodes[1].element.title = "Outro" }
        }

        await harness.run()

        #expect(reader.effects.isEmpty)
        #expect(await router.routedContexts.count == 1)
    }

    @Test func plannerReplansOnceFromTheNewScreen() async {
        let reader = LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: mailNodes())
        let click = { @Sendable (id: ElementID, generation: UInt64) -> PlannedStep in
            .action(LoopTestFixtures.step(
                .click(target: .element(id), button: .left, count: 1),
                provenance: StepProvenance(
                    referencedElementIDs: [id],
                    textFromScreen: false,
                    snapshotGeneration: generation
                )
            ))
        }
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([click(archive, 1)])) },
            continueHandler: { _, context in
                guard context.replanReason != nil else { return makePlannedStream([.control(.done)]) }
                let id = context.snapshot?.elements.first { $0.title == "Arquivar" }?.id ?? archive
                return makePlannedStream([click(id, context.snapshotGeneration ?? 0), .control(.done)])
            }
        )
        let harness = LiveHarness(reader: reader, router: router) { call in
            guard call == 1 else { return }
            reader.withState { state in
                state.nodes[1].element.frame?.origin.y += 60
                state.nodes.insert(node("Aviso", .button, y: 20), at: 0)
            }
        }

        await harness.run()

        #expect(reader.effects == [Effect(kind: "perform", key: "Arquivar", value: "AXPress")])
        let reason = await router.continuationContexts.first?.replanReason
        #expect(reason == "Approved element changed before the action: e2 (position)")
    }

    /// Typing without a target was approved for the field that had the focus then.
    @Test(arguments: [
        Action.typeText(text: "novo", into: nil),
        .typeText(text: "novo", into: .focused),
        .click(target: .focused, button: .left, count: 2),
    ])
    func keyboardFocusThatMovedAfterApprovalReceivesNothing(_ action: Action) async {
        let reader = LiveTreeAccessibilityReader(
            app: LoopTestFixtures.sampleApp,
            nodes: mailNodes(),
            focusedKey: "Assunto"
        )
        let harness = LiveHarness(reader: reader, router: FakeTurnRouter { _, context in
            context.replanReason == nil ? .local(steps: [LoopTestFixtures.step(action)], spokenReply: nil) : .ignore
        }) { _ in
            reader.withState { $0.focusedKey = "Senha" }
        }

        await harness.run()

        #expect(harness.input.recordedPrimitives().isEmpty)
        #expect(await harness.journal.entries().first?.effectApplied == false)
    }

    /// A step that names an element but carries no approval is refused instead of being looked up by id.
    @Test(arguments: actions)
    func elementStepWithoutApprovalIsRefused(_ action: Action) async {
        let reader = LiveTreeAccessibilityReader(app: LoopTestFixtures.sampleApp, nodes: mailNodes())
        _ = reader.capture()
        let executor = ActionExecutor(
            input: FakeInputDriver(),
            applications: FakeApplicationController(),
            accessibility: reader
        )

        let result = await executor.executeStep(LoopTestFixtures.step(action))

        #expect(result.outcome.failureReason?.contains("not approved") == true)
        #expect(reader.effects.isEmpty)
    }

    /// The executor no longer reads the tree, and a later reading that recycles ids does not matter.
    @Test func executingAnApprovedStepTakesNoSnapshot() async {
        let delay = Duration.milliseconds(150)
        let reader = LiveTreeAccessibilityReader(
            app: LoopTestFixtures.sampleApp,
            nodes: mailNodes(),
            snapshotDelay: delay
        )
        let approved = reader.capture().elements
        let executor = ActionExecutor(
            input: FakeInputDriver(),
            applications: FakeApplicationController(),
            accessibility: reader
        )

        for action in Self.actions {
            let id = action.referencesSubject ? subject : archive
            let result = await executor.executeStep(
                LoopTestFixtures.step(action),
                approvedTarget: approved.first { $0.id == id }
            )
            #expect(result.outcome == .success)
        }
        #expect(reader.snapshotCount == 1)
    }
}

private extension Action {
    var referencesSubject: Bool {
        switch self {
        case .setValue, .typeText: true
        default: false
        }
    }

    func retargeted(to id: ElementID) -> Action {
        switch self {
        case let .click(_, button, count): .click(target: .element(id), button: button, count: count)
        case let .performElementAction(_, name): .performElementAction(id, name: name)
        case let .setValue(_, value): .setValue(id, value: value)
        case let .typeText(text, _): .typeText(text: text, into: .element(id))
        default: self
        }
    }
}

private extension ActionOutcome {
    var failureReason: String? {
        guard case let .failed(reason) = self else { return nil }
        return reason
    }
}
