import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
@testable import VersaillesRuntime
import VersaillesTestSupport

/// The one new try after the text model did not answer in time (field logs 04:09–07:26, 21/12/2026).
///
/// Every case runs the real `TurnRouterEngine` (prompt, wait limits, parser) and the real `SessionCoordinator` over
/// scripted text models that hang (nothing written until cancelled, as a server sending only keep-alives), fail with
/// the transport's own timeout, or answer. Only an attempt that hangs on purpose has a short limit (200 ms instead of
/// 15 s); one that answers gets a ceiling far above any stall, so a loaded machine never makes it late.
@Suite("New try after a late text model", .serialized)
struct TextModelRetryLoopTests {
    private static let limit: Duration = .milliseconds(200)
    /// For an attempt that answers: only a ceiling, so that a product that asks a hanging model when it should not
    /// fails the test instead of hanging it.
    private static let answerCeiling: Duration = .seconds(60)

    /// The limits of the attempt being made. `hanging` is how many attempts, counted from the first, hang on purpose:
    /// only those run out. The new try is told apart as the product does it (`TextModelRetry.isSecondAttempt`).
    fileprivate static func limits(hanging: Int) -> TextModelWaitLimits {
        let attempt = TextModelRetry.isSecondAttempt ? 2 : 1
        let wait = attempt <= hanging ? limit : answerCeiling
        return TextModelWaitLimits(firstText: wait, betweenText: wait, firstTextBeforeNewTry: wait)
    }

    // MARK: - Planner loop

    @Test("Late first text: the new try goes to the next text model in the list, and the pill says it is trying again")
    func lateAnswerGoesToTheNextTextModel() async throws {
        let quebraGalho = LateScriptedTextModel(id: "quebragalho", name: "QuebraGalho", planner: [.hang])
        let gemini = LateScriptedTextModel(id: "gemini", name: "Google Gemini", planner: [.lines(["press cmd+n", "done"])])
        let calls = RetestLogLines()
        let log = RetestLogLines()
        let harness = LoopTestHarness(router: Self.router([quebraGalho, gemini], calls: calls, hanging: 1),
                                      diagnostics: log.append)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("cria um documento novo no TextEdit"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })

        #expect(await harness.executor.executedSteps.map(\.action) == [.press(try KeyCombo(key: "n", modifiers: [.command]))])
        #expect(quebraGalho.requestCount == 1)
        #expect(gemini.requestCount == 1)
        // Another service: no need for a connection of its own.
        #expect(gemini.freshConnectionPerCall == [false])
        // A call is reported after its answer ended, which can be after the turn is already idle.
        #expect(await waitUntil { calls.lines.count == 2 })
        #expect(calls.lines.first?.contains("provider=quebragalho") == true)
        #expect(calls.lines.first?.contains("outcome=timeout-firstText") == true)
        #expect(calls.lines.last?.contains("provider=gemini") == true)
        #expect(calls.lines.last?.contains("outcome=finished") == true)
        let thinking = await harness.overlay.states.filter { $0.0 == .thinking }.compactMap(\.1)
        #expect(thinking.contains(TextModelRetry.retryingMessage()))
        #expect(await harness.overlay.states.filter { $0.0 == .error }.isEmpty)
        #expect(log.lines.contains { $0.contains("first text late attempt=1; new try attempt=2 kind=timeout-firstText") })
        #expect(!(log.lines + calls.lines).contains { $0.contains("documento") || $0.contains("TextEdit") })
        await harness.coordinator.stop()
    }

    @Test("The transport's own timeout before any text earns the new try too (field: session failure kind=transport-timeout)")
    func transportTimeoutIsTriedAgain() async throws {
        let model = LateScriptedTextModel(id: "quebragalho", name: "QuebraGalho", planner: [.transportTimeout, .lines(["press cmd+n", "done"])])
        let log = RetestLogLines()
        let harness = LoopTestHarness(router: Self.router([model], calls: RetestLogLines()), diagnostics: log.append)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("cria um documento novo no TextEdit"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })

        #expect(await harness.executor.executedSteps.map(\.action) == [.press(try KeyCombo(key: "n", modifiers: [.command]))])
        // The only text model: the same one, on a connection of its own.
        #expect(model.freshConnectionPerCall == [false, true])
        #expect(log.lines.contains { $0.contains("new try attempt=2 kind=transport-timeout") })
        #expect(await harness.overlay.states.filter { $0.0 == .error }.isEmpty)
        await harness.coordinator.stop()
    }

    @Test("Late on both text models: the pill says the model did not answer in time, and nothing ran")
    func lateTwiceAcrossTextModels() async {
        let quebraGalho = LateScriptedTextModel(id: "quebragalho", name: "QuebraGalho", planner: [.hang])
        let gemini = LateScriptedTextModel(id: "gemini", name: "Google Gemini", planner: [.hang])
        let log = RetestLogLines()
        let harness = LoopTestHarness(router: Self.router([quebraGalho, gemini], calls: RetestLogLines(), hanging: 2),
                                      diagnostics: log.append)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("cria um documento novo no TextEdit"))
        #expect(await waitUntil { await harness.coordinator.state == .error })

        #expect(quebraGalho.requestCount == 1)
        #expect(gemini.requestCount == 1)
        #expect(await harness.executor.executedSteps.isEmpty)
        let errors = await harness.overlay.states.filter { $0.0 == .error }.compactMap(\.1)
        #expect(errors == [TextModelRetry.lateAgainMessage()])
        #expect(log.lines.contains { $0.contains("first text late attempt=2; no new try") })
        await harness.coordinator.stop()
    }

    @Test("Control: a timeout after a step of the SAME answer ran gets no new try, so that step is never repeated")
    func noNewTryAfterAStepOfTheSameAnswer() async {
        let model = LateScriptedTextModel(
            id: "quebragalho", name: "QuebraGalho",
            planner: [.linesThenTransportTimeout(["press cmd+n"]), .lines(["press cmd+n", "done"])]
        )
        let log = RetestLogLines()
        let harness = LoopTestHarness(router: Self.router([model], calls: RetestLogLines()), diagnostics: log.append)

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("cria um documento novo no TextEdit"))
        #expect(await waitUntil { await harness.coordinator.state == .error })

        #expect(model.requestCount == 1)
        #expect(await harness.executor.executedSteps.count == 1)
        #expect(log.lines.contains { $0.contains("late after 1 step(s) of this answer; no new try") })
        let thinking = await harness.overlay.states.filter { $0.0 == .thinking }.compactMap(\.1)
        #expect(!thinking.contains(TextModelRetry.retryingMessage()))
        await harness.coordinator.stop()
    }

    @Test("Control: a model that answers in time is asked once, on the first text model, on the warm connection")
    func answerInTimeIsAskedOnce() async {
        let quebraGalho = LateScriptedTextModel(id: "quebragalho", name: "QuebraGalho", planner: [.lines(["press cmd+n", "done"])])
        let gemini = LateScriptedTextModel(id: "gemini", name: "Google Gemini", planner: [.lines(["done"])])
        let harness = LoopTestHarness(router: Self.router([quebraGalho, gemini], calls: RetestLogLines()))

        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("cria um documento novo no TextEdit"))
        #expect(await waitUntil { await harness.coordinator.state == .idle })

        #expect(quebraGalho.freshConnectionPerCall == [false])
        #expect(gemini.requestCount == 0)
        await harness.coordinator.stop()
    }

    // MARK: - Direct writing (round=-1, field log 06:36)

    @Test("Direct writing: late first text gets one new try on the next text model; the text is typed once")
    func directWritingLateIsTriedAgain() async {
        let quebraGalho = LateScriptedTextModel(id: "quebragalho", name: "QuebraGalho", writing: [.hang])
        let gemini = LateScriptedTextModel(id: "gemini", name: "Google Gemini", writing: [.lines(["Arroz", "Feijão"])])
        let run = await DirectWriteRun.run([quebraGalho, gemini], hanging: 1)

        #expect(run.typed == "Arroz\nFeijão\n")
        #expect(quebraGalho.writingCount == 1)
        #expect(gemini.writingCount == 1)
        #expect(run.lines.contains { $0.contains("direct write late attempt=1; new try attempt=2") })
        #expect(run.details.contains(TextModelRetry.retryingMessage()))
        #expect(run.errors.isEmpty)
    }

    @Test("Direct writing: late twice ends with the plain sentence and nothing typed")
    func directWritingLateTwice() async {
        let model = LateScriptedTextModel(id: "quebragalho", name: "QuebraGalho", writing: [.hang, .hang])
        let run = await DirectWriteRun.run([model], hanging: 2)

        #expect(run.typed.isEmpty)
        #expect(model.writingCount == 2)
        #expect(model.freshConnectionPerWritingCall == [false, true])
        #expect(run.errors == [TextModelRetry.lateAgainMessage()])
    }

    // MARK: - Rule

    @Test("Which generator the new try asks, and on which connection")
    func routeOfTheNewTry() throws {
        let a = LateScriptedTextModel(id: "a", name: "A")
        let b = LateScriptedTextModel(id: "b", name: "B")
        let c = LateScriptedTextModel(id: "c", name: "C")
        let list = try #require(GeneratorFallback.make([a, b, c]))

        let first = TextModelRetry.route(list)
        #expect(first.generator.id.rawValue == "a")
        #expect(!first.freshConnection)

        TextModelRetry.$isSecondAttempt.withValue(true) {
            let retry = TextModelRetry.route(list)
            #expect((retry.generator as? GeneratorFallback)?.generators.map(\.id.rawValue) == ["b", "c", "a"])
            #expect(!retry.freshConnection)
            let single = TextModelRetry.route(a)
            #expect(single.generator.id.rawValue == "a")
            #expect(single.freshConnection)
        }
    }

    @Test("What counts as late: nothing written in time, or the transport's timeout; not a stalled answer")
    func whatCountsAsLate() {
        #expect(TextModelRetry.isLate(TextModelTimedOut(phase: .firstText, limit: .seconds(15), providerName: "QG")))
        #expect(!TextModelRetry.isLate(TextModelTimedOut(phase: .stalled, limit: .seconds(10), providerName: "QG")))
        #expect(TextModelRetry.isLate(VersaillesError.timeout))
        #expect(!TextModelRetry.isLate(VersaillesError.http(status: 500, bodyPreview: "")))
        #expect(!TextModelRetry.isLate(CancellationError()))
    }

    @Test("The pill's words follow the system language")
    func messagesFollowTheSystemLanguage() {
        #expect(TextModelRetry.retryingMessage(preferredLanguages: ["pt-BR"]) == "Demorou, tentando de novo…")
        #expect(TextModelRetry.retryingMessage(preferredLanguages: ["en-US"]) == "Taking too long, trying again…")
        #expect(TextModelRetry.lateAgainMessage(preferredLanguages: ["pt-BR"]) == "O modelo não respondeu a tempo. Tente de novo.")
        #expect(TextModelRetry.lateAgainMessage(preferredLanguages: ["en-US"]) == "The model did not answer in time. Try again.")
    }

    // MARK: - Helpers

    private static func router(
        _ models: [LateScriptedTextModel], calls: RetestLogLines, hanging: Int = 0
    ) -> FakeTurnRouter {
        var engine = TurnRouterEngine(fastPath: FastPathEngine(), generator: GeneratorFallback.make(models))
        engine.onPlannerCall = { calls.append($0.logLine) }
        let base = engine
        let planner: @Sendable () -> TurnRouterEngine = {
            var engine = base
            engine.textModelWait = limits(hanging: hanging)
            return engine
        }
        return FakeTurnRouter(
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
}

/// A text model that plays a script, separately for planner requests and for direct-writing requests (told apart by
/// the writer's fixed system text). Records, per call, whether it was asked on a connection of its own.
final class LateScriptedTextModel: GeneratorProvider, @unchecked Sendable {
    enum Call: Sendable {
        /// Nothing written until cancelled (keep-alives only, as a server does).
        case hang
        /// The transport's own timeout before any text.
        case transportTimeout
        case lines([String])
        /// Some lines, then the transport's timeout.
        case linesThenTransportTimeout([String])
    }

    let id: ProviderID
    let kind = ProviderKind.generator
    let displayName: String
    let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]

    private let lock = NSLock()
    private var planner: [Call]
    private var writing: [Call]
    private var plannerFresh: [Bool] = []
    private var writingFresh: [Bool] = []

    init(id: String, name: String, planner: [Call] = [.lines(["done"])], writing: [Call] = [.lines(["texto"])]) {
        self.id = ProviderID(rawValue: id)
        self.displayName = name
        self.planner = planner
        self.writing = writing
    }

    var requestCount: Int { lock.withLock { plannerFresh.count } }
    var freshConnectionPerCall: [Bool] { lock.withLock { plannerFresh } }
    var writingCount: Int { lock.withLock { writingFresh.count } }
    var freshConnectionPerWritingCall: [Bool] { lock.withLock { writingFresh } }

    func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> {
        let isWriting = request.messages.first?.content.contains { part in
            if case let .text(text) = part { return text.hasPrefix("Escreva só o texto") || text.hasPrefix("Write only") }
            return false
        } ?? false
        let call: Call = lock.withLock {
            let fresh = HTTPConnectionScope.requiresFreshConnection
            if isWriting {
                writingFresh.append(fresh)
                return writing.count > 1 ? writing.removeFirst() : (writing.first ?? .lines(["texto"]))
            }
            plannerFresh.append(fresh)
            return planner.count > 1 ? planner.removeFirst() : (planner.first ?? .lines(["done"]))
        }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    switch call {
                    case .hang:
                        try await Task.sleep(for: .seconds(3_600))
                    case .transportTimeout:
                        throw VersaillesError.timeout
                    case let .lines(lines):
                        for line in lines { continuation.yield(.textDelta(line + "\n")) }
                        continuation.yield(.finished(GenerationUsage(model: "scripted", total: .zero)))
                    case let .linesThenTransportTimeout(lines):
                        for line in lines { continuation.yield(.textDelta(line + "\n")) }
                        // Let the loop run the step before the failure arrives, as on the network.
                        try await Task.sleep(for: .milliseconds(50))
                        throw VersaillesError.timeout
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

/// One direct write into a note this request just created ("e preencha uma lista…" after live speech), over the
/// real router and writer.
private enum DirectWriteRun {
    struct Result {
        var typed: String
        var lines: [String]
        var details: [String]
        var errors: [String]
    }

    static let editor = AppRef(bundleID: "com.example.editor", name: "Editor", pid: 610)
    static let versailles = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 9_001)

    static func run(_ models: [LateScriptedTextModel], hanging: Int) async -> Result {
        let engine = TurnRouterEngine(fastPath: FastPathEngine(), generator: GeneratorFallback.make(models))
        let executor = FakeStepExecutor(customHandler: { ActionExecutionResult(step: $0, outcome: .success, duration: .zero) })
        let overlay = LoopFakeOverlay()
        let lines = RetestLogLines()
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: WritingRouter(engine: engine, hanging: hanging),
                gate: SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(
                    pids: [versailles.pid], bundleIDPrefixes: ["dev.versailles"], processNames: ["Versailles"]
                ), preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: executor, observer: StillScreen(emptyNote()),
                voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                diagnostics: lines.append
            ),
            configuration: SessionCoordinatorConfiguration(
                interruptedDisplayDuration: .milliseconds(50), confirmationTimeout: .milliseconds(200), speakReplies: false
            )
        )
        let now = Date()
        await coordinator.runTurn(
            transcript: Transcript(id: UUID(), text: "e preencha uma lista de compras", isFinal: true, locale: "pt-BR",
                                   startedAt: now, updatedAt: now, providerID: "parakeet-local"),
            createdItemApplication: AppRef(bundleID: editor.bundleID, name: editor.name, pid: 0)
        )
        _ = await waitUntil(timeout: .seconds(10)) {
            let state = await coordinator.state
            return state == .idle || state == .error
        }
        let typed = await executor.executedSteps.compactMap { step -> String? in
            if case let .typeText(text, _) = step.action { return text }
            return nil
        }.joined()
        let states = await overlay.states
        await coordinator.stop()
        return Result(
            typed: typed, lines: lines.lines,
            details: states.compactMap(\.1),
            errors: states.filter { $0.0 == .error }.compactMap(\.1)
        )
    }

    static func emptyNote() -> ObservationUpdate {
        let body = ScreenElement(
            id: ElementID(rawValue: "e2"), role: .textArea, rawRole: "AXTextArea", value: "",
            frame: Rect(x: 200, y: 100, width: 700, height: 600), isEnabled: true, isFocused: true, app: editor
        )
        let snapshot = AccessibilitySnapshot(app: editor, windowTitle: "Sem título", elements: [body], capturedAt: Date(),
                                             focusedElement: body.id)
        let metadata = ObservationMetadataExtractor.make(
            snapshot: snapshot, frontmost: .external(editor), image: nil,
            ownProcessID: versailles.pid, ownBundleIdentifiers: ["dev.versailles.app"]
        )
        return ObservationUpdate(snapshot: snapshot, elementsInvalidated: false, generation: 1, metadata: metadata)
    }

    private actor StillScreen: Observer {
        let current: ObservationUpdate
        init(_ current: ObservationUpdate) { self.current = current }
        func currentObservation() async throws -> ObservationUpdate { current }
        func reobserve(after action: Action) async throws -> ObservationUpdate { current }
    }

    private struct WritingRouter: TurnRouter, DirectTextWriting {
        let engine: TurnRouterEngine
        let hanging: Int
        func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
            try await engine.route(transcript: transcript, context: context)
        }
        func continuePlanner(transcript: Transcript, context: RoutingContext) async throws -> AsyncThrowingStream<PlannedStep, Error>? {
            try await engine.continuePlanner(transcript: transcript, context: context)
        }
        private var writer: DirectTextWriter {
            DirectTextWriter(fastPath: engine.fastPath, generator: engine.generator,
                             limits: TextModelRetryLoopTests.limits(hanging: hanging))
        }
        func directWritingInstruction(for transcript: Transcript, snapshot: AccessibilitySnapshot?) -> String? {
            writer.directWritingInstruction(for: transcript, snapshot: snapshot)
        }
        func directTextStream(instruction: String, locale: String) -> AsyncThrowingStream<String, Error>? {
            writer.directTextStream(instruction: instruction, locale: locale)
        }
        func directTextStream(instruction: String, locale: String, hasTitle: Bool) -> AsyncThrowingStream<String, Error>? {
            writer.directTextStream(instruction: instruction, locale: locale, hasTitle: hasTitle)
        }
    }
}
