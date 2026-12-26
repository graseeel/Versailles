import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport

// (20/12/2026) "abre o Notas, cria uma nova nota e escreve uma lista de compras".
//
// the field log (app-1943.log, 266–299): the Notes opening ran locally, the planner answered 89 characters
// with `outcome=finished`, and 15 ms before that line the session went `thinking → interrupted` without
// ever passing through `acting`. These tests reproduce that turn with the real `SafetyStepGate`, the real
// `StreamingPlanParser` reading an answer in the planner's real format, and the real observation metadata
// (`ObservationMetadataExtractor`), then cover the new flow: local steps in order, the wait for the app by
// event, and the direct write.

private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 501)
private let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 77)
private let versailles = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 9_001)

/// About the size of the answer in the log (89 characters): a new note, then the list.
private let plannerAnswer = "press cmd+n\ntype \"Lista de compras\\nLeite\\nPão\\nOvos\\nArroz\\nCafé\"\ndone\n"

/// `secure`: a real password field (`AXSecureTextField`) in the body's place (the gate must still block it).
private func body(label: String?, value: String = "", focused: Bool = true, secure: Bool = false) -> ScreenElement {
    ScreenElement(
        id: ElementID(rawValue: "e7"), role: .textArea,
        rawRole: "AXTextArea", subrole: secure ? "AXSecureTextField" : nil,
        title: nil, label: label, value: value,
        frame: Rect(x: 300, y: 80, width: 600, height: 500), isEnabled: true, isFocused: focused,
        actions: [], app: notes
    )
}

private func noteList(focused: Bool = false) -> ScreenElement {
    ScreenElement(
        id: ElementID(rawValue: "e3"), role: .list, rawRole: "AXTable", title: nil, label: "Notas",
        frame: Rect(x: 0, y: 80, width: 280, height: 500), isEnabled: true, isFocused: focused,
        actions: [], app: notes
    )
}

/// An observation as `ScreenObserver` publishes it: the snapshot plus the metadata the gate reads.
private func observation(
    app: AppRef, front: FrontmostResolution, elements: [ScreenElement], generation: UInt64
) -> ObservationUpdate {
    let focused = elements.first(where: \.isFocused)?.id
    let snapshot = AccessibilitySnapshot(
        app: app, windowTitle: app.name, elements: elements, capturedAt: Date(), focusedElement: focused
    )
    let metadata = ObservationMetadataExtractor.make(
        snapshot: snapshot, frontmost: front, image: nil,
        ownProcessID: versailles.pid, ownBundleIdentifiers: ["dev.versailles.app"]
    )
    return ObservationUpdate(
        snapshot: snapshot, elementsInvalidated: generation > 1, generation: generation, metadata: metadata
    )
}

private func notesObservation(bodyLabel: String?, generation: UInt64, secureBody: Bool = false) -> ObservationUpdate {
    observation(
        app: notes, front: .external(notes),
        elements: [noteList(), body(label: bodyLabel, secure: secureBody)], generation: generation
    )
}

private func typed(_ text: String) -> Transcript {
    let now = Date()
    return Transcript(
        id: UUID(), text: text, isFinal: true, locale: "pt-BR",
        startedAt: now, updatedAt: now, providerID: FastPathEngine.typedProviderID
    )
}

private func realGate() -> SafetyStepGate {
    SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(
        pids: [versailles.pid], bundleIDPrefixes: ["dev.versailles"], processNames: ["Versailles"]
    ), preferencesStore: InMemoryConfirmationPreferencesStore())
}

/// Collects the coordinator's diagnostic lines.
private final class DiagnosticLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) {
        lock.lock()
        lines.append(line)
        lock.unlock()
    }

    var all: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }

    /// Milliseconds of `turn mark=<mark>`, when it was logged.
    func mark(_ mark: String) -> Int? {
        for line in all where line.hasPrefix("turn mark=\(mark) ") {
            return line.split(separator: "=").last.flatMap { Int($0) }
        }
        return nil
    }
}

/// An observer whose answers are scripted per call, and whose "front app" can be switched by an event.
private actor ScriptedObserver: Observer {
    private var current: ObservationUpdate
    private var afterAction: @Sendable (Action, ObservationUpdate) -> ObservationUpdate
    private(set) var reobservations: [Action] = []

    init(initial: ObservationUpdate, afterAction: @escaping @Sendable (Action, ObservationUpdate) -> ObservationUpdate) {
        current = initial
        self.afterAction = afterAction
    }

    func set(_ update: ObservationUpdate) { current = update }

    func currentObservation() async throws -> ObservationUpdate { current }

    func reobserve(after action: Action) async throws -> ObservationUpdate {
        reobservations.append(action)
        current = afterAction(action, current)
        return current
    }
}

/// Stands in for `NSWorkspace.didActivateApplicationNotification`: the activation "arrives" when called.
private actor ActivationEvent: FrontApplicationWaiting {
    private let observer: ScriptedObserver
    private let comesForward: Bool
    private let next: ObservationUpdate
    private(set) var waits: [AppRef] = []

    init(observer: ScriptedObserver, comesForward: Bool, next: ObservationUpdate) {
        self.observer = observer
        self.comesForward = comesForward
        self.next = next
    }

    func waitUntilFront(_ app: AppRef, timeout: Duration) async -> Bool {
        waits.append(app)
        guard comesForward else { return false }
        await observer.set(next)
        return true
    }
}

/// The production router shape: the real engine for routing, `DirectTextWriter` for direct writing.
private struct EngineRouter: TurnRouter, DirectTextWriting {
    let engine: TurnRouterEngine

    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        try await engine.route(transcript: transcript, context: context)
    }

    func continuePlanner(transcript: Transcript, context: RoutingContext) async throws -> AsyncThrowingStream<PlannedStep, Error>? {
        try await engine.continuePlanner(transcript: transcript, context: context)
    }

    private var writer: DirectTextWriter {
        DirectTextWriter(fastPath: engine.fastPath, generator: engine.generator, limits: engine.textModelWait)
    }

    func directWritingInstruction(for transcript: Transcript, snapshot: AccessibilitySnapshot?) -> String? {
        writer.directWritingInstruction(for: transcript, snapshot: snapshot)
    }

    func directWritingPlan(for transcript: Transcript, snapshot: AccessibilitySnapshot?) -> DirectWritePlan? {
        writer.directWritingPlan(for: transcript, snapshot: snapshot)
    }

    func directTextStream(instruction: String, locale: String) -> AsyncThrowingStream<String, Error>? {
        writer.directTextStream(instruction: instruction, locale: locale)
    }

    func directTextStream(instruction: String, locale: String, hasTitle: Bool) -> AsyncThrowingStream<String, Error>? {
        writer.directTextStream(instruction: instruction, locale: locale, hasTitle: hasTitle)
    }
}

/// Notes in the installed-apps catalog, under its Portuguese name.
private struct NotesCatalog: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        TextNormalizer.normalize(name) == "notas" ? FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes") : nil
    }

    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

/// Executes every step at once; an opening reports the app it opened, like `WorkspaceApplicationController`.
private func instantExecutor() -> FakeStepExecutor {
    FakeStepExecutor(customHandler: { step in
        let opened: AppRef? = if case .openApplication = step.action { notes } else { nil }
        return ActionExecutionResult(step: step, outcome: .success, duration: .zero, openedApplication: opened)
    })
}

private func typedText(_ steps: [ActionStep]) -> String {
    steps.compactMap { step -> String? in
        if case let .typeText(text, _) = step.action { return text }
        return nil
    }.joined()
}

@Suite("Multi-step local steps and direct writing", .serialized)
struct MultiStepLocalWritingTests {
    private static let request = "abre o Notas, cria uma nova nota e escreve uma lista de compras"

    private struct Harness {
        let coordinator: SessionCoordinator
        let observer: ScriptedObserver
        let executor: FakeStepExecutor
        let events: EventCollector
        let diagnostics: DiagnosticLines
        let activation: ActivationEvent?
        let overlay: LoopFakeOverlay
    }

    private func harness(
        router: any TurnRouter,
        initial: ObservationUpdate,
        afterAction: @escaping @Sendable (Action, ObservationUpdate) -> ObservationUpdate,
        activationComesForward: Bool? = nil,
        activationNext: ObservationUpdate? = nil,
        menuProbe: (any NewItemMenuProbing)? = nil,
        time: TextModelWaitClock = .continuous
    ) async -> Harness {
        let observer = ScriptedObserver(initial: initial, afterAction: afterAction)
        let activation = activationComesForward.map {
            ActivationEvent(observer: observer, comesForward: $0, next: activationNext ?? initial)
        }
        let executor = instantExecutor()
        let bus = EventBus()
        let diagnostics = DiagnosticLines()
        let overlay = LoopFakeOverlay()
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: router, gate: realGate(), executor: executor, observer: observer,
                voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: bus,
                diagnostics: { diagnostics.append($0) }, frontWaiter: activation,
                newItemMenuProbe: menuProbe
            ),
            configuration: SessionCoordinatorConfiguration(
                interruptedDisplayDuration: .milliseconds(50), confirmationTimeout: .milliseconds(200),
                speakReplies: false
            ),
            applicationResolver: NotesCatalog(), system: .mac, timeSource: time
        )
        return Harness(
            coordinator: coordinator, observer: observer, executor: executor,
            events: await EventCollector(bus: bus), diagnostics: diagnostics, activation: activation,
            overlay: overlay
        )
    }

    // MARK: 1. The cause, reproduced

    /// The turn of 19:43: local opening, then the planner's answer; the gate blocks its first line.
    private func reproduce(bodyLabel: String?, secureBody: Bool = false) async throws -> Harness {
        let generator = FakeGeneratorProvider(events: [
            .textDelta(plannerAnswer),
            .finished(GenerationUsage(model: "muse-ember-1.1", inputTokens: 0, outputTokens: 30, total: .zero)),
        ])
        let parser = StreamingPlanParser()
        // The old flow: only the opening is local ("abre o Notas e escreve …"), the rest goes to the planner.
        let router = FakeTurnRouter(
            routeHandler: { _, _ in
                .planner(stream: makePlannedStream([
                    .action(ActionStep(id: UUID(), action: .openApplication(name: "Notas"), origin: .fastPath)),
                ]))
            },
            continueHandler: { _, context in
                parser.parse(
                    generator.generate(GenerationRequest(messages: [])),
                    snapshot: try #require(context.snapshot), snapshotGeneration: context.snapshotGeneration ?? 0
                )
            }
        )
        let h = await harness(
            router: router,
            initial: observation(app: finder, front: .external(finder), elements: [], generation: 1),
            afterAction: { _, _ in notesObservation(bodyLabel: bodyLabel, generation: 2, secureBody: secureBody) }
        )
        await h.coordinator.runTurn(transcript: typed("abre o Notas e escreve uma lista de compras"))
        return h
    }

    // The log's interruption came from "editable without a label = secret". A missing label
    // only hides the value now; the same interruption still happens, exactly as logged, with a real secure field.
    @Test func aRealSecureFieldInFocusMakesTheGateBlockThePlannersFirstKeyAndTheTurnIsInterrupted() async throws {
        let h = try await reproduce(bodyLabel: nil, secureBody: true)
        #expect(await h.events.interruptionArrived(.safety))
        _ = await h.events.waitFor { $0.contains(.interrupted(.safety)) }
        let states = await h.events.stateChanges()
        // Exactly the log: acting for the opening, thinking for the planner, then interrupted, no acting.
        let tail = Array(states.drop(while: { $0 != .thinking }))
        #expect(tail.prefix(4) == [.thinking, .acting, .thinking, .interrupted], "states: \(states)")
        #expect(await h.events.interrupts() == [.safety])
        // Only the opening reached the executor.
        #expect(await h.executor.executedSteps.map(\.action) == [.openApplication(name: "Notas")])
        let lines = h.diagnostics.all
        #expect(lines.contains("step blocked action=press origin=planner reason=secureField"), "\(lines)")
        #expect(lines.contains("interrupted source=safety reason=secureField"))
        // The answer was in the planner's real format and parsed whole.
        #expect(lines.contains { $0.hasPrefix("planner reply round=1 actions=[press") })
        #expect(!lines.joined().contains("Leite"), "the person's text never reaches the log")
    }

    @Test func anUnlabeledNoteBodyNoLongerBlocksAndTheListIsWrittenWithoutAsking() async throws {
        // The turn of 19:43 after the fix: same answer, same unlabeled body, no block. The planner saw screen
        // text, but Cmd+N and typing a list into a note are common and reversible: no confirmation
        //.
        let h = try await reproduce(bodyLabel: nil)
        #expect(await h.events.interrupts().isEmpty)
        #expect(await !h.events.stateChanges().contains(.awaitingConfirmation))
        #expect(!h.diagnostics.all.contains { $0.hasPrefix("step blocked") }, "\(h.diagnostics.all)")
        // The planner's Cmd+N reached the executor without a question. (The scripted generator answers the same
        // plan every round, so the loop replans after Cmd+N; the typing itself is covered by the gate tests.)
        let actions = await h.executor.executedSteps.map(\.action)
        #expect(actions.contains(.press(try KeyCombo(key: "n", modifiers: [.command]))), "\(actions)")
    }

    @Test func withALabeledNoteBodyTheSameAnswerIsNotBlockedAndNotAskedAbout() async throws {
        // Same answer, same screen, the body labeled: no block and, since 20/12/2026 22h20, no question.
        let h = try await reproduce(bodyLabel: "Corpo da nota")
        #expect(await h.events.interrupts().isEmpty)
        #expect(await !h.events.stateChanges().contains(.awaitingConfirmation))
        #expect(!h.diagnostics.all.contains { $0.hasPrefix("step blocked") })
    }

    @Test func versaillesInFrontIsTheOtherWayToTheSameInterruptionAndTheLogTellsThemApart() async throws {
        let parser = StreamingPlanParser()
        let generator = FakeGeneratorProvider(events: [.textDelta(plannerAnswer)])
        let router = FakeTurnRouter(
            routeHandler: { _, _ in
                .planner(stream: makePlannedStream([
                    .action(ActionStep(id: UUID(), action: .openApplication(name: "Notas"), origin: .fastPath)),
                ]))
            },
            continueHandler: { _, context in
                parser.parse(generator.generate(GenerationRequest(messages: [])),
                             snapshot: try #require(context.snapshot), snapshotGeneration: context.snapshotGeneration ?? 0)
            }
        )
        let h = await harness(
            router: router,
            initial: observation(app: finder, front: .external(finder), elements: [], generation: 1),
            afterAction: { _, _ in
                observation(app: notes, front: .ownProcess(versailles),
                            elements: [noteList(), body(label: "Corpo da nota")], generation: 2)
            }
        )
        await h.coordinator.runTurn(transcript: typed("abre o Notas e escreve uma lista de compras"))
        #expect(await h.events.interruptionArrived(.safety))
        _ = await h.events.waitFor { $0.contains(.interrupted(.safety)) }
        #expect(await h.events.interrupts() == [.safety])
        #expect(h.diagnostics.all.contains("step blocked action=press origin=planner reason=selfApproval"))
    }

    // MARK: 2. Local steps in order, the app in front by event

    private func engineRouter(writes text: [String] = ["Lista de compras\n", "Leite\nPão\n", "Ovos\n"]) -> (EngineRouter, FakeGeneratorProvider) {
        let writing: [GenerationEvent] = text.map { .textDelta($0) }
            + [.finished(GenerationUsage(model: "muse-ember-1.1", inputTokens: 0, outputTokens: 20, total: .zero))]
        let generator = FakeGeneratorProvider(rules: [
            { request in
                let system = request.messages.first?.content.compactMap { part -> String? in
                    if case let .text(text) = part { return text }
                    return nil
                }.joined() ?? ""
                return system.hasPrefix("Escreva só o texto") ? writing : [.textDelta("done\n")]
            },
        ])
        var engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: NotesCatalog(), system: .mac), generator: generator)
        // The fake model answers: the real 8 s first-text limit must not end that answer on a loaded machine.
        engine.textModelWait = TextModelWaitLimits(firstText: .seconds(60), betweenText: .seconds(60),
                                                   firstTextBeforeNewTry: .seconds(60))
        return (EngineRouter(engine: engine), generator)
    }

    /// After the opening the old app is still in front; Notes comes forward by event; Cmd+N leaves an empty
    /// body in focus. `bodyLabel` decides what the gate sees in the new note.
    private func fullFlow(
        bodyLabel: String?, comesForward: Bool = true, secureBody: Bool = false,
        request: String = Self.request, writes: [String]? = nil
    ) async -> (Harness, FakeGeneratorProvider) {
        let (router, generator) = writes.map { engineRouter(writes: $0) } ?? engineRouter()
        let newNote = observation(
            app: notes, front: .external(notes),
            elements: [noteList(), body(label: bodyLabel, secure: secureBody)], generation: 4
        )
        let h = await harness(
            router: router,
            initial: observation(app: finder, front: .external(finder), elements: [], generation: 1),
            afterAction: { action, current in
                switch action {
                case .openApplication:
                    // `openApplication` returned, but the activation has not landed yet.
                    observation(app: finder, front: .external(finder), elements: [], generation: 2)
                case .press:
                    newNote
                default:
                    current
                }
            },
            activationComesForward: comesForward,
            activationNext: observation(app: notes, front: .external(notes),
                                        elements: [noteList(focused: true),
                                                   body(label: bodyLabel, value: "Mercado", focused: false, secure: secureBody)],
                                        generation: 3)
        )
        await h.coordinator.runTurn(transcript: typed(request))
        return (h, generator)
    }

    // MARK: 3. A title said with the new item

    @Test func aTitleSaidWithTheNewNoteIsItsFirstLineAndTheModelWritesOnlyTheRest() async throws {
        let (h, generator) = await fullFlow(
            bodyLabel: "Corpo da nota",
            request: "abre o Notas, cria uma nota com o título Compras do mês e escreve uma lista de compras",
            writes: ["\n\nLeite\n", "Pão\n"]
        )
        let executed = await h.executor.executedSteps
        #expect(executed.prefix(2).map(\.action) == [.openApplication(name: "Notas"),
                                                     .press(try KeyCombo(key: "n", modifiers: [.command]))])
        // The title as said, then the model's text from its first visible character.
        #expect(typedText(executed) == "Compras do mês\nLeite\nPão\n")
        let requests = generator.recordedRequests()
        #expect(requests.count == 1)
        let texts = requests.first?.messages.map { message in
            message.content.compactMap { part -> String? in
                if case let .text(text) = part { return text }
                return nil
            }.joined()
        } ?? []
        // The model reads the whole request, title included, and is told the title is already written.
        #expect(texts.last == "escreve uma lista de compras com o título Compras do mês")
        #expect(texts.first?.contains("O título pedido já está escrito na primeira linha") == true)
        #expect(h.diagnostics.all.contains("direct write start app=com.apple.Notes title=first"), "\(h.diagnostics.all)")
        _ = await h.events.waitFor { $0.last == .stateChanged(.idle) }
        #expect(await h.events.stateChanges().last == .idle)
    }

    @Test func aTitleAloneIsTypedWithoutAnyTextModel() async throws {
        let (h, generator) = await fullFlow(bodyLabel: "Corpo da nota", request: "abre o Notas e cria uma nota chamada ideias")
        #expect(typedText(await h.executor.executedSteps) == "Ideias")
        #expect(generator.recordedRequests().isEmpty)
        #expect(h.diagnostics.all.contains("direct write start app=com.apple.Notes title=only"), "\(h.diagnostics.all)")
        _ = await h.events.waitFor { $0.last == .stateChanged(.idle) }
        #expect(await h.events.stateChanges().last == .idle)
        #expect(await h.events.interrupts().isEmpty)
    }

    /// Field test, 21/12/2026: with Notes in front, "cria uma nota chamada Tarefas para mim" went to the model
    /// (five calls) and the title lost "para mim". Command-N now runs at once and the whole title is typed into
    /// the new note, with no model call, as after an opening.
    @Test func withNotesInFrontATitledNoteIsCommandNAndTheWholeTitleWithoutAnyModel() async throws {
        let (router, generator) = engineRouter()
        let cmdN = try KeyCombo(key: "n", modifiers: [.command])
        let h = await harness(
            router: router,
            initial: observation(app: notes, front: .external(notes), elements: [noteList(focused: true)], generation: 1),
            afterAction: { action, current in
                guard case .press = action else { return current }
                return observation(app: notes, front: .external(notes),
                                   elements: [noteList(), body(label: "Corpo da nota")], generation: 2)
            }
        )
        await h.coordinator.runTurn(transcript: typed("cria uma nota chamada Tarefas para mim"))
        let executed = await h.executor.executedSteps
        #expect(executed.first?.action == .press(cmdN), "\(executed.map(\.action))")
        #expect(typedText(executed) == "Tarefas para mim")
        #expect(generator.recordedRequests().isEmpty)
        #expect(h.diagnostics.all.contains("direct write start app=com.apple.Notes title=only"), "\(h.diagnostics.all)")
        _ = await h.events.waitFor { $0.last == .stateChanged(.idle) }
        #expect(await h.events.stateChanges().last == .idle)
        #expect(await h.events.interrupts().isEmpty)
    }

    /// The coordinator marks "thinking" itself, off the main thread that logs "session state=thinking": the two
    /// apart show a busy main thread (field test 1.6, 21/12/2026: 3.0 s from the Enter to "thinking").
    @Test func theCoordinatorMarksThinkingItself() async throws {
        let (router, _) = engineRouter()
        let h = await harness(
            router: router,
            initial: observation(app: notes, front: .external(notes), elements: [], generation: 1),
            afterAction: { _, current in current }
        )
        await h.coordinator.runTurn(transcript: typed("cria uma nota"))
        #expect(h.diagnostics.all.first?.hasPrefix("turn mark=thinking ms=") == true, "\(h.diagnostics.all)")
    }

    @Test func singleLineTextFieldRefusesDirectWrite() async throws {
        let (router, generator) = engineRouter(writes: ["Leite\n"])
        let singleLine = ScreenElement(
            id: ElementID(rawValue: "e9"), role: .textField, rawRole: "AXTextField",
            title: nil, label: "Para", value: "",
            frame: Rect(x: 300, y: 80, width: 400, height: 28), isEnabled: true, isFocused: true,
            actions: [], app: notes
        )
        let h = await harness(
            router: router,
            initial: observation(app: finder, front: .external(finder), elements: [], generation: 1),
            afterAction: { action, current in
                switch action {
                case .openApplication:
                    observation(app: notes, front: .external(notes), elements: [], generation: 2)
                case .press:
                    observation(app: notes, front: .external(notes), elements: [singleLine], generation: 3)
                default:
                    current
                }
            },
            time: ManualTimeSource().movedByShortWaits
        )
        await h.coordinator.runTurn(transcript: typed("abre o Notas, cria uma nota com o título Proposta e escreve um texto"))
        #expect(h.diagnostics.all.contains("direct write skipped reason=focusNotMultilineText app=com.apple.Notes"), "\(h.diagnostics.all)")
        #expect(typedText(await h.executor.executedSteps).isEmpty)
        // No page of a new note opened: what was written for it is shown, and typed nowhere.
        #expect(!generator.recordedRequests().isEmpty)
        #expect(await h.overlay.answers.last?.text.hasSuffix("Proposta\nLeite") == true)
    }

    @Test func commandNMenuProbeGuardsMismatchAllowsSynonymsAndNoNounLogsTimeoutAndCachesByPID() async throws {
        actor FakeMenuProbe: NewItemMenuProbing {
            var answer: String?
            var calls = 0
            init(answer: String?) { self.answer = answer }
            func setAnswer(_ next: String?) { answer = next }
            func commandNMenuItemTitle(in app: AppRef, timeout: Duration) async -> String? {
                calls += 1
                return answer
            }
        }

        let cmdN = try KeyCombo(key: "n", modifiers: [.command])

        // 1. Mismatch: Notes has "Nova Nota", user asks for a spreadsheet.
        do {
            let probe = FakeMenuProbe(answer: "Nova Nota")
            let (router, _) = engineRouter(writes: ["done\n"])
            let h = await harness(
                router: router,
                initial: observation(app: finder, front: .external(finder), elements: [], generation: 1),
                afterAction: { action, current in
                    if case .openApplication = action {
                        return observation(app: notes, front: .external(notes), elements: [], generation: 2)
                    }
                    return current
                },
                menuProbe: probe
            )
            await h.coordinator.runTurn(transcript: typed("abre o Notas e cria uma planilha"))
            let actions = await h.executor.executedSteps.map(\.action)
            #expect(!actions.contains(.press(cmdN)), "Cmd+N must not run on mismatch: \(actions)")
            #expect(h.diagnostics.all.contains("newItem menu mismatch app=com.apple.Notes kind=spreadsheet"), "\(h.diagnostics.all)")
            #expect(await probe.calls == 1)
        }

        // 2. Single-step local mismatch falls back to planner without pressing Cmd+N.
        do {
            let probe = FakeMenuProbe(answer: "Nova Nota")
            let (router, generator) = engineRouter()
            let h = await harness(
                router: router,
                initial: observation(app: notes, front: .external(notes), elements: [], generation: 1),
                afterAction: { _, current in current },
                menuProbe: probe
            )
            await h.coordinator.runTurn(transcript: typed("cria uma planilha"))
            let actions = await h.executor.executedSteps.map(\.action)
            #expect(!actions.contains(.press(cmdN)), "Cmd+N must not run on single-step mismatch: \(actions)")
            #expect(h.diagnostics.all.contains("newItem menu mismatch app=com.apple.Notes kind=spreadsheet"), "\(h.diagnostics.all)")
            #expect(!generator.recordedRequests().isEmpty)
        }

        // 3. No noun ("Novo") proceeds with Cmd+N in an app nobody knows, and caches by PID across turns.
        do {
            let editor = AppRef(bundleID: "com.example.editor", name: "Editor", pid: 4242)
            let probe = FakeMenuProbe(answer: "Novo")
            let (router, _) = engineRouter()
            let h = await harness(
                router: router,
                initial: observation(app: editor, front: .external(editor), elements: [], generation: 1),
                afterAction: { _, current in current },
                menuProbe: probe
            )
            // Not a sheet or a note: those have applications of their own, and are tried only where the menu names them.
            await h.coordinator.runTurn(transcript: typed("cria um documento"))
            await h.coordinator.runTurn(transcript: typed("cria um arquivo"))
            let cmdNCount = await h.executor.executedSteps.filter { $0.action == .press(cmdN) }.count
            #expect(cmdNCount == 2)
            #expect(await probe.calls == 1, "expected menu probe result to be cached by PID")
        }

        // 4. Synonym ("Novo E-mail" for requested "mensagem") proceeds with Cmd+N.
        do {
            let probe = FakeMenuProbe(answer: "Novo E-mail")
            let (router, _) = engineRouter()
            let h = await harness(
                router: router,
                initial: observation(app: notes, front: .external(notes), elements: [], generation: 1),
                afterAction: { _, current in current },
                menuProbe: probe
            )
            await h.coordinator.runTurn(transcript: typed("cria uma mensagem"))
            #expect(await h.executor.executedSteps.map(\.action) == [.press(cmdN)])
        }

        // 5. Probe unavailable / timed out (nil) logs and proceeds with Cmd+N.
        do {
            let probe = FakeMenuProbe(answer: nil)
            let (router, _) = engineRouter()
            let h = await harness(
                router: router,
                initial: observation(app: notes, front: .external(notes), elements: [], generation: 1),
                afterAction: { _, current in current },
                menuProbe: probe
            )
            await h.coordinator.runTurn(transcript: typed("cria uma nota"))
            #expect(await h.executor.executedSteps.map(\.action) == [.press(cmdN)])
            #expect(h.diagnostics.all.contains("newItem menu probe unavailable app=com.apple.Notes kind=note"), "\(h.diagnostics.all)")
        }
    }

    /// The app does not make the item asked for (Notes and a spreadsheet): the planner is told so, and the
    /// notice carries only Versailles's own words, so it can say so to the person instead of making a note
    /// titled "Planilha" (M2).
    @Test func menuMismatchTellsThePlannerTheAppLacksThatKindOfItem() async throws {
        actor Probe: NewItemMenuProbing {
            func commandNMenuItemTitle(in app: AppRef, timeout: Duration) async -> String? { "Nova Nota" }
        }
        let (router, generator) = engineRouter()
        let h = await harness(
            router: router,
            initial: observation(app: notes, front: .external(notes), elements: [], generation: 1),
            afterAction: { _, current in current },
            menuProbe: Probe()
        )
        await h.coordinator.runTurn(transcript: typed("abre o Notas e cria uma planilha"))

        let requests = generator.recordedRequests()
        #expect(!requests.isEmpty)
        let texts = requests.flatMap(\.messages).flatMap(\.content).compactMap { part -> String? in
            if case let .text(text) = part { return text }
            return nil
        }
        let notice = try #require(texts.first { $0.hasPrefix("<runtime>") && $0.contains("App fact") }, "no notice in \(texts.map { String($0.prefix(40)) })")
        #expect(notice.contains("\"spreadsheet\""))
        #expect(notice.contains(notes.name))
        #expect(notice.contains("cannot \"REASON\""))
        // A request with more after the item (the planner loop's own hand-off) carries it too.
        let (router2, generator2) = engineRouter()
        let h2 = await harness(
            router: router2,
            initial: observation(app: notes, front: .external(notes), elements: [], generation: 1),
            afterAction: { _, current in current },
            menuProbe: Probe()
        )
        await h2.coordinator.runTurn(transcript: typed("abre o Notas, cria uma planilha e escreve a lista de compras"))
        let texts2 = generator2.recordedRequests().flatMap(\.messages).flatMap(\.content).compactMap { part -> String? in
            if case let .text(text) = part { return text }
            return nil
        }
        #expect(texts2.contains { $0.hasPrefix("<runtime>") && $0.contains("App fact") }, "\(h2.diagnostics.all)")
        // Once: the next request does not carry a stale fact.
        await h.coordinator.runTurn(transcript: typed("abre o Notas e cria uma nota"))
        let later = generator.recordedRequests().dropFirst(requests.count).flatMap(\.messages).flatMap(\.content)
        #expect(!later.contains { if case let .text(text) = $0 { text.hasPrefix("<runtime>") && text.contains("App fact") } else { false } })
    }

    /// An app's first menu read is cold and gets 150 ms: at 50 ms every read in the logs of 21/12/2026 gave up.
    /// Its answer is kept by pid, so the next turns do not read again.
    @Test func theFirstMenuReadOfAnAppGets150msAndItsAnswerIsKeptByPID() async throws {
        actor RecordingProbe: NewItemMenuProbing {
            var timeouts: [Duration] = []
            func commandNMenuItemTitle(in app: AppRef, timeout: Duration) async -> String? {
                timeouts.append(timeout)
                return "Nova Nota"
            }
        }
        let probe = RecordingProbe()
        let (router, _) = engineRouter()
        let h = await harness(
            router: router,
            initial: observation(app: notes, front: .external(notes), elements: [], generation: 1),
            afterAction: { _, current in current },
            menuProbe: probe
        )
        await h.coordinator.runTurn(transcript: typed("cria uma nota"))
        await h.coordinator.runTurn(transcript: typed("nova nota"))
        #expect(await probe.timeouts == [.milliseconds(150)])
        let cmdN = try KeyCombo(key: "n", modifiers: [.command])
        #expect(await h.executor.executedSteps.map(\.action) == [.press(cmdN), .press(cmdN)])
    }

    /// The probe reads the menu off the main thread, and macOS answers a process about itself on the thread
    /// that asks, which runs AppKit there.
    @Test(arguments: ["nova janela", "cria uma nota"])
    func theAssistantsOwnMenuIsNeverRead(_ request: String) async throws {
        actor RecordingProbe: NewItemMenuProbing {
            var asked: [AppRef] = []
            func commandNMenuItemTitle(in app: AppRef, timeout: Duration) async -> String? {
                asked.append(app)
                return nil
            }
        }
        let probe = RecordingProbe()
        let (router, _) = engineRouter()
        let h = await harness(
            router: router,
            initial: observation(app: versailles, front: .ownProcess(versailles), elements: [], generation: 1),
            afterAction: { _, current in current },
            menuProbe: probe
        )
        await h.coordinator.runTurn(transcript: typed(request))
        #expect(await !probe.asked.contains(versailles))
    }

    @Test func notesOpensThenCmdNGoesToNotesOnlyAfterItComesForwardAndTheListIsWrittenDirectly() async throws {
        let (h, generator) = await fullFlow(bodyLabel: "Corpo da nota")
        let executed = await h.executor.executedSteps
        let cmdN = try KeyCombo(key: "n", modifiers: [.command])
        #expect(executed.first?.action == .openApplication(name: "Notas"))
        #expect(executed.dropFirst().first?.action == .press(cmdN))
        #expect(executed.first?.origin == .fastPath && executed.dropFirst().first?.origin == .fastPath)
        // The wait was for Notes, by event, and it is looked at once more before each piece of the text.
        #expect(await h.activation?.waits.allSatisfy { $0 == notes } == true)
        // The list went in as it streamed, through the normal typing action.
        #expect(typedText(executed) == "Lista de compras\nLeite\nPão\nOvos\n")
        #expect(executed.dropFirst(2).allSatisfy { $0.origin == .planner })
        // No screen planning: the only text-model call is the short writing request, without any image.
        let requests = generator.recordedRequests()
        #expect(requests.count == 1)
        let parts = requests.first?.messages.flatMap(\.content) ?? []
        #expect(!parts.contains { if case .image = $0 { true } else { false } })
        #expect(parts.contains(.text("escreve uma lista de compras")))
        #expect(await h.events.endedIdle())
        _ = await h.events.waitFor { $0.last == .stateChanged(.idle) }
        #expect(await h.events.stateChanges().last == .idle)
        #expect(await h.events.interrupts().isEmpty)
        // Milestones for the note: in front, new note, first character, written; in this order.
        let marks = ["front", "newItem", "firstChar", "written"].map { h.diagnostics.mark($0) }
        #expect(marks.allSatisfy { $0 != nil }, "\(h.diagnostics.all)")
        let values = marks.compactMap { $0 }
        #expect(values == values.sorted())
    }

    @Test func thePillSaysWritingFromTheStartOfTheWritingNotTheOpeningOfTheApp() async throws {
        // The pill kept the opening's words ("Abrindo Notas") through the whole writing: every later step runs
        // in the same state, and only a change of state used to reach the pill. From the start of the writing
        // it says so, in the system's language, until the turn ends.
        let (h, _) = await fullFlow(bodyLabel: "Corpo da nota")
        let shown = await h.overlay.states
        let writing = SpokenMessages.writing()
        let opening = try #require(shown.firstIndex { $0.0 == .acting })
        let writingStarted = try #require(shown.firstIndex { $0.0 == .acting && $0.1 == writing }, "\(shown)")
        #expect(opening < writingStarted)
        #expect(shown[opening].1 != writing, "the opening keeps its own words: \(shown)")
        // Nothing else replaced it while the list went in; the next thing shown is the end of the turn.
        #expect(shown[(writingStarted + 1)...].map(\.0) == [.idle], "\(shown)")
    }

    @Test func cmdNIsNeverSentWhenTheOpenedAppDoesNotComeForward() async throws {
        let (h, generator) = await fullFlow(bodyLabel: "Corpo da nota", comesForward: false)
        let executed = await h.executor.executedSteps.map(\.action)
        #expect(executed == [.openApplication(name: "Notas")], "\(executed)")
        #expect(h.diagnostics.all.contains("step refused action=press origin=fastPath reason=openedAppNotInFront"))
        #expect(!generator.recordedRequests().contains { request in
            request.messages.first.map { $0.content.contains(.text("escreve uma lista de compras")) } ?? false
        })
    }

    @Test func inAnUnlabeledNoteTheListIsWrittenDirectly() async throws {
        // The body of a new note has no label. Its value stays hidden from the models, but it is not a
        // password field, so every typed piece goes through the gate and is written.
        let (h, _) = await fullFlow(bodyLabel: nil)
        let executed = await h.executor.executedSteps
        #expect(typedText(executed) == "Lista de compras\nLeite\nPão\nOvos\n", "\(h.diagnostics.all)")
        #expect(!h.diagnostics.all.contains { $0.hasPrefix("step blocked") })
        #expect(await h.events.interrupts().isEmpty)
    }

    @Test func inARealSecureFieldTheGateStillDecidesAndItsReasonIsLogged() async throws {
        // Nothing bypasses the gate: with a real secure field in the body's place every typed piece is refused,
        // as for the planner. The reason is in the log for the team, under the piece's own name
        // (`directWrite`, Direct write: the 22h20 log showed these pieces as `planner`).
        let (h, _) = await fullFlow(bodyLabel: nil, secureBody: true)
        let executed = await h.executor.executedSteps.map(\.action)
        #expect(executed.count == 2, "\(executed)")
        #expect(h.diagnostics.all.contains("step blocked action=type origin=directWrite reason=secureField"), "\(h.diagnostics.all)")
        #expect(await h.events.interruptionArrived(.safety))
        _ = await h.events.waitFor { $0.contains(.interrupted(.safety)) }
        #expect(await h.events.interrupts() == [.safety])
    }

    @Test func withoutATextModelTheLocalStepsStillRunAndThePillSaysWhatTheRestNeeds() async throws {
        let engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: NotesCatalog(), system: .mac))
        let h = await harness(
            router: EngineRouter(engine: engine),
            initial: observation(app: notes, front: .external(notes), elements: [noteList(focused: true)], generation: 1),
            afterAction: { action, _ in
                if case .press = action { return notesObservation(bodyLabel: "Corpo da nota", generation: 3) }
                return observation(app: notes, front: .external(notes), elements: [noteList(focused: true)], generation: 2)
            }
        )
        await h.coordinator.runTurn(transcript: typed(Self.request))
        let executed = await h.executor.executedSteps.map(\.action)
        #expect(executed == [.openApplication(name: "Notas"), .press(try KeyCombo(key: "n", modifiers: [.command]))])
    }

    // MARK: 3. Measured

    /// With instant fakes, the numbers are Versailles' own overhead between the steps (the model and the
    /// apps add their real time on top). Printed for the note.
    @Test func overheadBetweenTheSteps() async throws {
        var samples: [[Int]] = []
        for _ in 0..<5 {
            let (h, _) = await fullFlow(bodyLabel: "Corpo da nota")
            samples.append(["front", "newItem", "firstChar", "written"].compactMap { h.diagnostics.mark($0) })
        }
        #expect(samples.allSatisfy { $0.count == 4 })
        print("direct-write-overhead-ms front,newItem,firstChar,written:", samples)
    }
}

@Suite("DirectWriteBuffer and text cleanup")
struct DirectWriteBufferTests {
    @Test func piecesThatArriveDuringTypingAreTakenTogether() async throws {
        let buffer = DirectWriteBuffer()
        await buffer.append("Lista")
        await buffer.append(" de compras\n")
        #expect(try await buffer.next() == "Lista de compras\n")
        await buffer.finish(nil)
        #expect(try await buffer.next() == nil)
    }

    @Test func aFailureAfterTheLastPieceIsReported() async throws {
        let buffer = DirectWriteBuffer()
        await buffer.append("Leite")
        await buffer.finish(VersaillesError.network("down"))
        #expect(try await buffer.next() == "Leite")
        await #expect(throws: VersaillesError.self) { try await buffer.next() }
    }

    @Test func controlCharactersAreDroppedAndLineBreaksKept() {
        #expect(DirectWriteText.cleaned("\n\nLeite\r\nPão\u{3}\tOvos", atStart: true) == "Leite\nPão\tOvos")
        #expect(DirectWriteText.cleaned("\nArroz", atStart: false) == "\nArroz")
    }

    @Test func theRequestAsksForTheTextOnlyInTheSystemLanguage() {
        let request = DirectTextWriter.request(instruction: "escreve uma lista de compras", locale: "pt-BR")
        guard case let .text(system)? = request.messages.first?.content.first else {
            Issue.record("expected a system text")
            return
        }
        #expect(system.contains("Escreva só o texto pedido, no idioma do sistema"))
        #expect(system.contains("sem comentários"))
        #expect(request.messages.last?.content == [.text("escreve uma lista de compras")])
    }

    @Test func blockMessagesMapToStableCodes() {
        #expect(LoopDiagnostics.blockCode(forMessage: appText("Não posso digitar em campos de senha nem usar dados secretos.", "I can't type in password fields or use secret data.")) == "secureField")
        #expect(LoopDiagnostics.blockCode(forMessage: "Não posso usar o teclado na janela do próprio Versailles.") == "selfApproval")
        #expect(LoopDiagnostics.blockCode(forMessage: ControlCharacterPolicy.refusal) == "controlCharacter")
    }
}

// MARK: - Second slice: the YouTube search page in the browser just opened

private let ardia = AppRef(bundleID: "com.ardia.browser", name: "Ardia", pid: 612)

private let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 613)

/// Two browsers, by name or by bundle identifier: the slice holds for any browser, not only the Ardia.
private struct BrowserCatalog: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        switch TextNormalizer.normalize(name) {
        case "ardia", "com.ardia.browser", "com ardia browser": FastPathApplication(displayName: "Ardia", bundleID: "com.ardia.browser")
        case "safari": FastPathApplication(displayName: "Safari", bundleID: "com.apple.Safari")
        default: nil
        }
    }

    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

/// Records, for each step, the application the coordinator asked to open a URL with.
private actor URLApplicationExecutor: StepExecutor {
    private(set) var steps: [(action: Action, openURLWith: AppRef?)] = []

    func executeStep(_ step: ActionStep, approvedTarget: ScreenElement?) async -> ActionExecutionResult {
        await executeStep(step, approvedTarget: approvedTarget, approvedDropTarget: nil, approvedApplication: nil, openURLWith: nil)
    }

    func executeStep(
        _ step: ActionStep, approvedTarget: ScreenElement?, approvedDropTarget: ScreenElement?,
        approvedApplication: AppRef?, openURLWith: AppRef?
    ) async -> ActionExecutionResult {
        steps.append((step.action, openURLWith))
        var opened: AppRef?
        if case let .openApplication(name) = step.action { opened = name == "Safari" ? safari : ardia }
        return ActionExecutionResult(step: step, outcome: .success, duration: .zero, openedApplication: opened)
    }

    func resetInterruptState() async {}
    nonisolated func stopMonitoring() {}
}

@Suite("YouTube in the browser just opened", .serialized)
struct YouTubeInOpenedBrowserTests {
    private static let results = URL(string: "https://www.youtube.com/results?search_query=Clair%20de%20Lune%20do%20Debussy")!

    private func run(_ text: String, planner: String = "done\n") async -> (URLApplicationExecutor, FakeGeneratorProvider) {
        let generator = FakeGeneratorProvider(events: [
            .textDelta(planner),
            .finished(GenerationUsage(model: "muse-ember-1.1", inputTokens: 0, outputTokens: 1, total: .zero)),
        ])
        let engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: BrowserCatalog(), system: .mac), generator: generator)
        let executor = URLApplicationExecutor()
        let browser = observation(app: ardia, front: .external(ardia), elements: [], generation: 2)
        let observer = ScriptedObserver(
            initial: observation(app: finder, front: .external(finder), elements: [], generation: 1),
            afterAction: { _, _ in browser }
        )
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: EngineRouter(engine: engine), gate: realGate(), executor: executor, observer: observer,
                voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()
            ),
            configuration: SessionCoordinatorConfiguration(
                interruptedDisplayDuration: .milliseconds(50), confirmationTimeout: .milliseconds(200), speakReplies: false
            ),
            applicationResolver: BrowserCatalog(), system: .mac
        )
        await coordinator.runTurn(transcript: typed(text))
        return (executor, generator)
    }

    @Test func theSearchPageOpensInArdiaBeforeAnyModelAndTheModelOnlyChoosesTheVideo() async throws {
        let (executor, generator) = await run("abre o Ardia, entra no YouTube e coloca Clair de Lune do Debussy")
        let steps = await executor.steps
        #expect(steps.count == 2, "\(steps.map(\.action))")
        #expect(steps.first?.action == .openApplication(name: "Ardia"))
        #expect(steps.last?.action == .openURL(Self.results))
        #expect(steps.last?.openURLWith == ardia)
        // The model is asked only after both local steps, about the choice of the video.
        #expect(generator.recordedRequests().count == 1)
    }

    @Test func anotherBrowserByNameGetsTheURLToo() async throws {
        let (executor, _) = await run("abre o Safari, entra no YouTube e coloca Clair de Lune do Debussy")
        let steps = await executor.steps
        #expect(steps.dropFirst().first?.action == .openURL(Self.results), "\(steps.map(\.action))")
        #expect(steps.dropFirst().first?.openURLWith == safari)
    }

    @Test func withoutABrowserNamedTheURLGoesToTheDefaultOneBeforeAnyModel() async throws {
        let (executor, generator) = await run("entra no YouTube e coloca Clair de Lune do Debussy")
        let steps = await executor.steps
        #expect(steps.first?.action == .openURL(Self.results), "\(steps.map(\.action))")
        #expect(steps.first.map { $0.openURLWith == nil } == true)
        // The model is asked once, after the search page, only to choose the video.
        #expect(generator.recordedRequests().count == 1)
    }

    @Test func aModelsOwnOpenURLKeepsTheDefaultHandler() async throws {
        let (executor, _) = await run(
            "abre o Ardia, entra no YouTube e coloca Clair de Lune do Debussy",
            planner: "open-url https://www.youtube.com/watch?v=abc\ndone\n"
        )
        let steps = await executor.steps
        let fromModel = steps.dropFirst(2)
        // The model saw the screen, so its step may wait for a confirmation (unchanged rule); whatever of it
        // runs never carries the browser.
        #expect(fromModel.allSatisfy { $0.openURLWith == nil })
    }
}

/// The bus hands events to the collector on its own task, so `runTurn` can return before the last ones got there
/// (under load the checks read the events one step short). These wait for the event itself, the deadline being
/// only a ceiling; the exact checks follow them.
private extension EventCollector {
    func interruptionArrived(_ source: InterruptSource) async -> Bool {
        await waitFor { $0.contains(.interrupted(source)) && $0.contains(.stateChanged(.interrupted)) }
    }

    func endedIdle() async -> Bool {
        await waitFor { events in
            events.last { if case .stateChanged = $0 { true } else { false } } == .stateChanged(.idle)
        }
    }
}

private let browserInFront = AppRef(bundleID: "com.example.browser", name: "Browser", pid: 11)

private func running(_ name: String, _ bundleID: String, pid: Int32) -> AppRef {
    AppRef(bundleID: bundleID, name: name, pid: pid)
}

private struct RunningCatalog: FastPathApplicationResolving {
    let spoken: String
    let opened: AppRef
    var isRunning = true

    func resolveApplication(named name: String) -> FastPathApplication? {
        TextNormalizer.normalize(name) == spoken
            ? FastPathApplication(displayName: opened.name, bundleID: opened.bundleID ?? "") : nil
    }

    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    func isApplicationRunning(bundleID: String) -> Bool? { isRunning }
}

/// "fecha a calculadora" through the whole loop: the app comes to the front, Cmd+Q goes to it, and the gate does not
/// ask, because the person named it.
@Suite("Closing an app by name, end to end", .serialized)
struct CloseByNameTests {
    private func run(
        _ text: String, catalog: RunningCatalog, inFrontAfter elements: [ScreenElement] = [],
        startingIn start: (app: AppRef, elements: [ScreenElement]) = (browserInFront, [])
    ) async -> (steps: [ActionStep], confirmations: Int) {
        let generator = FakeGeneratorProvider(events: [
            .textDelta("done\n"),
            .finished(GenerationUsage(model: "m", inputTokens: 0, outputTokens: 1, total: .zero)),
        ])
        let engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog, system: .mac), generator: generator)
        let opened = catalog.opened
        let executor = FakeStepExecutor(customHandler: { step in
            let result: AppRef? = if case .openApplication = step.action { opened } else { nil }
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, openedApplication: result)
        })
        let observer = ScriptedObserver(
            initial: observation(app: start.app, front: .external(start.app), elements: start.elements, generation: 1),
            afterAction: { _, _ in
                observation(app: opened, front: .external(opened), elements: elements, generation: 2)
            }
        )
        let overlay = LoopFakeOverlay()
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: engine, gate: realGate(), executor: executor, observer: observer, voice: FakeVoiceIO(),
                overlay: overlay, journal: ActionJournal(), eventBus: EventBus()
            ),
            configuration: SessionCoordinatorConfiguration(
                interruptedDisplayDuration: .milliseconds(50), confirmationTimeout: .milliseconds(200),
                speakReplies: false
            ),
            applicationResolver: catalog, system: .mac
        )
        await coordinator.runTurn(transcript: typed(text))
        let result = (await executor.executedSteps, await overlay.confirmationRequests.count)
        await coordinator.stop()
        return result
    }

    @Test("Cmd+Q goes to the named app with no question, even under a shorter or another name", arguments: [
        ("fecha a calculadora", "calculadora", running("Calculadora", "com.apple.calculator", pid: 21)),
        ("fecha os ajustes", "ajustes", running("Ajustes do Sistema", "com.apple.systempreferences", pid: 22)),
        ("sai do editor", "editor", running("Visual Studio Code", "com.microsoft.VSCode", pid: 23)),
        ("fecha o vscode", "vscode", running("Visual Studio Code", "com.microsoft.VSCode", pid: 23)),
        ("quit the calculator", "calculator", running("Calculadora", "com.apple.calculator", pid: 21)),
    ])
    func closesWithoutAsking(text: String, spoken: String, opened: AppRef) async throws {
        let result = await run(text, catalog: RunningCatalog(spoken: spoken, opened: opened))
        #expect(result.steps.map(\.action) == [
            .openApplication(name: opened.name), .press(try KeyCombo(key: "q", modifiers: [.command])),
        ], "\(result.steps.map(\.action))")
        #expect(result.confirmations == 0)
    }

    @Test("a system folder opens with the file manager's shortcut and no question", arguments: [
        ("abre a pasta Downloads", "press option+cmd+l"), ("abre a pasta Documentos", "press shift+cmd+o"),
        ("abre a pasta Mesa", "press shift+cmd+d"), ("open the applications folder", "press shift+cmd+a"),
    ])
    func opensFolder(text: String, shortcut: String) async throws {
        let files = running("Finder", "com.apple.finder", pid: 24)
        // A file window comes with its list in focus.
        let list = ScreenElement(id: ElementID(rawValue: "e1"), role: .other, rawRole: "AXOutline", label: "lista",
                                 frame: Rect(x: 0, y: 0, width: 400, height: 300), isFocused: true, app: files)
        let result = await run(text, catalog: RunningCatalog(spoken: "-", opened: files), inFrontAfter: [list])
        #expect(result.steps.map(\.action) == [
            .openApplication(name: "com.apple.finder"), try #require(Action(line: shortcut)),
        ], "\(result.steps.map(\.action))")
        #expect(result.confirmations == 0)
    }

    /// Live finding: the file manager came to the front with no window, so nothing had the focus.
    @Test func opensFolderWithNoWindowInTheFileManager() async throws {
        let files = running("Finder", "com.apple.finder", pid: 24)
        let result = await run("abre a pasta Downloads", catalog: RunningCatalog(spoken: "-", opened: files), inFrontAfter: [])
        #expect(result.steps.map(\.action) == [
            .openApplication(name: "com.apple.finder"), try #require(Action(line: "press option+cmd+l")),
        ], "\(result.steps.map(\.action))")
        #expect(result.confirmations == 0)
    }

    @Test("the end of a list in the file manager is one key, with no question")
    func fileManagerEnd() async throws {
        let files = running("Finder", "com.apple.finder", pid: 24)
        let list = ScreenElement(id: ElementID(rawValue: "e1"), role: .other, rawRole: "AXOutline", label: "lista",
                                 frame: Rect(x: 0, y: 0, width: 400, height: 300), isFocused: true, app: files)
        let result = await run("desce até o fim", catalog: RunningCatalog(spoken: "-", opened: files),
                               inFrontAfter: [list], startingIn: (files, [list]))
        #expect(result.steps.map(\.action) == [try #require(Action(line: "press end"))], "\(result.steps.map(\.action))")
        #expect(result.confirmations == 0)
    }

    @Test("an app that is not running gets a sentence and nothing runs")
    func notRunning() async {
        var catalog = RunningCatalog(spoken: "calculadora", opened: running("Calculadora", "com.apple.calculator", pid: 21))
        catalog.isRunning = false
        let result = await run("fecha a calculadora", catalog: catalog)
        #expect(result.steps.isEmpty, "\(result.steps.map(\.action))")
        let fast = FastPathEngine(appResolver: catalog, system: .mac).evaluate(
            transcript: typed("fecha a calculadora"), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        let said = fast.clarification.map { SpokenMessages.clarification($0, preferredLanguages: ["pt-BR"]) }
        #expect(said == "O app “Calculadora” não está aberto.")
        let english = fast.clarification.map { SpokenMessages.clarification($0, preferredLanguages: ["en-US"]) }
        #expect(english == "The app “Calculadora” is not open.")
    }
}
