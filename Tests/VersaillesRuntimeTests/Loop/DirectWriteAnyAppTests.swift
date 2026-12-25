import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport

// Manual test, 20/12/2026 22h20, 4ª tentativa: live speech created the note, yet the rest of the request went
// to the planner with the screen. Writing into the item a request just created never needs the screen: it works
// for any app whose new item leaves an empty text field in focus, whatever the person said before the verb, and
// when it does not apply the log says why (fixed words only). What the request then does is the normal route's
// business (the local grammar may still type dictated words), not checked here.

private let editor = AppRef(bundleID: "com.example.editor", name: "Editor", pid: 610)
private let other = AppRef(bundleID: "com.example.other", name: "Other", pid: 611)
private let versailles = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 9_001)
/// What the panel passes: name and bundle ID only.
private let createdInEditor = AppRef(bundleID: "com.example.editor", name: "Editor", pid: 0)

private func document(app: AppRef = editor, label: String? = nil, value: String? = nil, focused: Bool = true,
                      secure: Bool = false) -> ObservationUpdate {
    let body = ScreenElement(
        id: ElementID(rawValue: "e2"), role: .textArea,
        rawRole: "AXTextArea", subrole: secure ? "AXSecureTextField" : nil,
        title: nil, label: label, value: value,
        frame: Rect(x: 200, y: 100, width: 700, height: 600), isEnabled: true, isFocused: focused, actions: [], app: app
    )
    let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Sem título", elements: [body], capturedAt: Date(),
                                         focusedElement: focused ? body.id : nil)
    let metadata = ObservationMetadataExtractor.make(
        snapshot: snapshot, frontmost: .external(app), image: nil,
        ownProcessID: versailles.pid, ownBundleIdentifiers: ["dev.versailles.app"]
    )
    return ObservationUpdate(snapshot: snapshot, elementsInvalidated: false, generation: 1, metadata: metadata)
}

private final class Lines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func append(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

private actor FixedObserver: Observer {
    let current: ObservationUpdate
    init(_ current: ObservationUpdate) { self.current = current }
    func currentObservation() async throws -> ObservationUpdate { current }
    func reobserve(after action: Action) async throws -> ObservationUpdate { current }
}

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

private func systemText(_ request: GenerationRequest) -> String {
    request.messages.first?.content.compactMap { part -> String? in
        if case let .text(text) = part { return text }
        return nil
    }.joined() ?? ""
}

private func isWritingRequest(_ request: GenerationRequest) -> Bool {
    systemText(request).hasPrefix("Escreva só o texto")
}

private func spoken(_ text: String) -> Transcript {
    let now = Date()
    return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "parakeet-local")
}

@Suite("Direct writing into any new item", .serialized)
struct DirectWriteAnyAppTests {
    private struct Run {
        var typed: String
        var writingRequests: [GenerationRequest]
        var lines: [String]
        var shown: [String]
    }

    private func run(_ rest: String, screen: ObservationUpdate, created: AppRef? = createdInEditor, wasCut: Bool? = nil) async -> Run {
        let writing: [GenerationEvent] = ["Primeira linha\n", "Segunda linha"].map { .textDelta($0) }
            + [.finished(GenerationUsage(model: "fake", inputTokens: 0, outputTokens: 6, total: .zero, wasCut: wasCut))]
        let generator = FakeGeneratorProvider(rules: [{ isWritingRequest($0) ? writing : [.textDelta("done\n")] }])
        let engine = TurnRouterEngine(fastPath: FastPathEngine(), generator: generator)
        let executor = FakeStepExecutor(customHandler: { ActionExecutionResult(step: $0, outcome: .success, duration: .zero) })
        let lines = Lines(), overlay = LoopFakeOverlay()
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: EngineRouter(engine: engine),
                gate: SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(
                    pids: [versailles.pid], bundleIDPrefixes: ["dev.versailles"], processNames: ["Versailles"]
                ), preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: executor, observer: FixedObserver(screen),
                voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                diagnostics: { lines.append($0) }
            ),
            configuration: SessionCoordinatorConfiguration(
                interruptedDisplayDuration: .milliseconds(50), confirmationTimeout: .milliseconds(200),
                speakReplies: false
            )
        )
        if let created {
            await coordinator.runTurn(transcript: spoken(rest), createdItemApplication: created)
        } else {
            await coordinator.runTurn(transcript: spoken(rest))
        }
        let typed = await executor.executedSteps.compactMap { step -> String? in
            if case let .typeText(text, _) = step.action { return text }
            return nil
        }.joined()
        return Run(typed: typed, writingRequests: generator.recordedRequests().filter(isWritingRequest), lines: lines.all,
                   shown: await overlay.states.compactMap(\.1))
    }

    @Test(arguments: [
        "e preencha uma lista de tarefas.",
        "E, preencha uma lista de tarefas.",
        "e depois escreve uma lista de tarefas",
        "E aí, escreve uma lista de tarefas",
        "então escreva uma lista de tarefas",
        "and then write a list of tasks",
    ])
    func whateverConnectorCameBeforeTheVerbTheTextIsWritten(rest: String) async {
        let result = await run(rest, screen: document())
        #expect(result.typed == "Primeira linha\nSegunda linha", "\(result.lines)")
        let instruction = result.writingRequests.first?.messages.dropFirst().first?.content
        #expect(instruction.map { parts in
            parts.contains { if case let .text(text) = $0 { ["preencha", "escreve", "escreva", "write"].contains { text.hasPrefix($0) } } else { false } }
        } == true, "\(String(describing: instruction))")
    }

    @Test func anAppOtherThanNotesIsWrittenToo() async {
        // An unlabeled body whose value the observer hides, in an app the code knows nothing about.
        let result = await run("e escreve um parágrafo sobre o projeto", screen: document(value: "<hidden len=0>"))
        #expect(result.typed == "Primeira linha\nSegunda linha")
        #expect(result.lines.contains("direct write start app=com.example.editor source=liveSpeech"), "\(result.lines)")
    }

    /// It stays in the new note, and the pill says that it is not all there.
    @Test(arguments: [nil, false, true] as [Bool?]) func aTextThatStoppedShortSaysSo(wasCut: Bool?) async {
        let result = await run("e escreve um parágrafo sobre o projeto", screen: document(), wasCut: wasCut)
        #expect(result.typed == "Primeira linha\nSegunda linha" && result.lines.contains { $0.hasSuffix(" cut") } == (wasCut == true))
        #expect(result.shown.contains(SpokenMessages.textStoppedShort()) == (wasCut == true), "\(result.shown)")
    }

    @Test func anotherAppInFrontIsLoggedAsTheReason() async {
        let result = await run("e escreve um parágrafo", screen: document(app: other))
        #expect(result.writingRequests.isEmpty)
        #expect(result.lines.contains("direct write skipped reason=appNotInFront app=com.example.editor"), "\(result.lines)")
    }

    @Test func aFieldWithTextIsLoggedAsTheReason() async {
        let result = await run("e escreve um parágrafo", screen: document(label: "Corpo", value: "Texto que já estava aqui"))
        #expect(result.writingRequests.isEmpty)
        #expect(result.lines.contains("direct write skipped reason=focusNotEmptyText app=com.example.editor"), "\(result.lines)")
    }

    @Test func aRestThatDoesMoreThanWriteIsLoggedAsTheReason() async {
        let result = await run("e escreve um parágrafo e salva", screen: document())
        #expect(result.writingRequests.isEmpty)
        #expect(result.lines.contains("direct write skipped reason=notOnlyWriting app=com.example.editor"), "\(result.lines)")
    }

    @Test func withoutACreatedItemNothingIsLogged() async {
        // With a field for it in focus it is written there (`WritingPlan`).
        let result = await run("e escreve um parágrafo", screen: document(focused: false), created: nil)
        #expect(!result.lines.contains { $0.hasPrefix("direct write") }, "\(result.lines)")
    }

    /// Item 1 of the brief: the logs name a direct write's pieces `directWrite`, not `planner`; the safety gate still
    /// treats them as model-written text.
    @Test func aDirectWritesPiecesAreLoggedAsSuch() async {
        let result = await run("e escreve um parágrafo", screen: document(secure: true))
        #expect(result.typed.isEmpty)
        #expect(result.lines.contains("step blocked action=type origin=directWrite reason=secureField"), "\(result.lines)")
    }
}
