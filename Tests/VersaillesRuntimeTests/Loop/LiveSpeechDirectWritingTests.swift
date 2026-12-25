import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport

// (20/12/2026, round 2) "abre as notas, crie uma nova nota e preencha uma lista de compras", held.
//
// Notes opened and the new note was created while the person spoke, each in its own early turn. The final
// turn carries only the rest ("e preencha uma lista…") and the app where that note was created. the direct-writing
// direct writing now covers it: same app, still in front, an empty editable field in focus. Every piece still
// goes through the real `SafetyStepGate`. Without those conditions the request is routed as before.

private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 501)
private let finder = AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 77)
private let versailles = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 9_001)
/// What the panel passes: it knows the app by name and bundle ID only.
private let createdByLiveSpeech = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 0)

/// `secure`: a real password field (`AXSecureTextField`) in the body's place.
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

private func observation(app: AppRef, elements: [ScreenElement]) -> ObservationUpdate {
    let focused = elements.first(where: \.isFocused)?.id
    let snapshot = AccessibilitySnapshot(
        app: app, windowTitle: app.name, elements: elements, capturedAt: Date(), focusedElement: focused
    )
    let metadata = ObservationMetadataExtractor.make(
        snapshot: snapshot, frontmost: .external(app), image: nil,
        ownProcessID: versailles.pid, ownBundleIdentifiers: ["dev.versailles.app"]
    )
    return ObservationUpdate(snapshot: snapshot, elementsInvalidated: false, generation: 1, metadata: metadata)
}

/// The new note as Notes leaves it after Cmd+N: an empty body in focus.
private func newNote(label: String? = "Corpo da nota", value: String = "", secure: Bool = false) -> ObservationUpdate {
    observation(app: notes, elements: [noteList(), body(label: label, value: value, secure: secure)])
}

private func spoken(_ text: String) -> Transcript {
    let now = Date()
    return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple")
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

/// The production router shape: the real engine routes, `DirectTextWriter` writes.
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

private struct NotesCatalog: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        TextNormalizer.normalize(name) == "notas" ? FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes") : nil
    }

    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

private func isWritingRequest(_ request: GenerationRequest) -> Bool {
    let system = request.messages.first?.content.compactMap { part -> String? in
        if case let .text(text) = part { return text }
        return nil
    }.joined() ?? ""
    return system.hasPrefix("Escreva só o texto")
}

private func typedText(_ steps: [ActionStep]) -> String {
    steps.compactMap { step -> String? in
        if case let .typeText(text, _) = step.action { return text }
        return nil
    }.joined()
}

@Suite("Direct writing after live speech", .serialized)
struct LiveSpeechDirectWritingTests {
    private struct Harness {
        let coordinator: SessionCoordinator
        let executor: FakeStepExecutor
        let generator: FakeGeneratorProvider
        let events: EventCollector
        let lines: Lines
        let overlay: LoopFakeOverlay
    }

    private func harness(screen: ObservationUpdate, time: TextModelWaitClock = .continuous) async -> Harness {
        let writing: [GenerationEvent] = ["Lista de compras\n", "Arroz\nFeijão\n", "Café\n"].map { .textDelta($0) }
            + [.finished(GenerationUsage(model: "fake", inputTokens: 0, outputTokens: 12, total: .zero))]
        // The planner, if it is ever called, answers nothing executable.
        let generator = FakeGeneratorProvider(rules: [{ isWritingRequest($0) ? writing : [.textDelta("done\n")] }])
        let engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: NotesCatalog()), generator: generator)
        let executor = FakeStepExecutor(customHandler: { ActionExecutionResult(step: $0, outcome: .success, duration: .zero) })
        let bus = EventBus()
        let lines = Lines()
        let overlay = LoopFakeOverlay()
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: EngineRouter(engine: engine),
                gate: SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(
                    pids: [versailles.pid], bundleIDPrefixes: ["dev.versailles"], processNames: ["Versailles"]
                ), preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: executor, observer: FixedObserver(screen),
                voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: bus,
                diagnostics: { lines.append($0) }
            ),
            configuration: SessionCoordinatorConfiguration(
                interruptedDisplayDuration: .milliseconds(50), confirmationTimeout: .milliseconds(200),
                speakReplies: false
            ),
            applicationResolver: NotesCatalog(), timeSource: time
        )
        return Harness(
            coordinator: coordinator, executor: executor, generator: generator,
            events: await EventCollector(bus: bus), lines: lines, overlay: overlay
        )
    }

    private static let rest = "e preencha uma lista de compras com arroz, feijão e café."

    @Test func theRestIsWrittenStraightIntoTheNoteLiveSpeechCreated() async throws {
        let h = await harness(screen: newNote())
        await h.coordinator.runTurn(transcript: spoken(Self.rest), createdItemApplication: createdByLiveSpeech)
        let executed = await h.executor.executedSteps
        #expect(typedText(executed) == "Lista de compras\nArroz\nFeijão\nCafé\n")
        #expect(executed.allSatisfy { if case .typeText = $0.action { $0.origin == .planner } else { false } })
        // Only the short writing request, with the person's words minus the connector; no screen planning.
        let requests = h.generator.recordedRequests()
        #expect(requests.count == 1)
        #expect(requests.allSatisfy(isWritingRequest))
        let parts = requests.first?.messages.flatMap(\.content) ?? []
        #expect(parts.contains(.text("preencha uma lista de compras com arroz, feijão e café")))
        #expect(!parts.contains { if case .image = $0 { true } else { false } })
        #expect(h.lines.all.contains("direct write start app=com.apple.Notes source=liveSpeech"), "\(h.lines.all)")
        _ = await h.events.waitFor { $0.last == .stateChanged(.idle) }
        #expect(await h.events.stateChanges().last == .idle)
        #expect(await h.events.interrupts().isEmpty)
    }

    @Test func aTitleIntroducerInsideLiveSpeechWritingIsNotCutAsTitle() async throws {
        let h = await harness(screen: newNote())
        await h.coordinator.runTurn(transcript: spoken("e escreve uma lista de livros com o título e autor de cada um."),
                                    createdItemApplication: createdByLiveSpeech)
        let requests = h.generator.recordedRequests()
        #expect(requests.count == 1)
        #expect(h.lines.all.contains("direct write start app=com.apple.Notes source=liveSpeech"), "\(h.lines.all)")
        #expect(!h.lines.all.contains { $0.contains("title=first") }, "\(h.lines.all)")
    }

    @Test func thePillSaysWritingWhileTheRestIsWritten() async throws {
        // Here the turn starts thinking, not acting: the writing is what turns the pill to acting, and it says
        // "Escrevendo" (in the system's language) rather than the typing of its first piece.
        let h = await harness(screen: newNote())
        await h.coordinator.runTurn(transcript: spoken(Self.rest), createdItemApplication: createdByLiveSpeech)
        let shown = await h.overlay.states
        #expect(shown.filter { $0.0 == .acting }.map(\.1) == [SpokenMessages.writing()], "\(shown)")
        #expect(shown.last?.0 == .idle)
    }

    @Test func theWritingWordFollowsTheSystemLanguage() {
        #expect(SpokenMessages.writing(preferredLanguages: ["pt-BR", "en-US"]) == "Escrevendo")
        #expect(SpokenMessages.writing(preferredLanguages: ["en-US", "pt-BR"]) == "Writing")
        #expect(SpokenMessages.writing(preferredLanguages: ["de-DE"]) == "Writing")
    }

    @Test func withoutALiveCreationTheSameRestIsRoutedAsBefore() async throws {
        let h = await harness(screen: newNote())
        await h.coordinator.runTurn(transcript: spoken(Self.rest))
        #expect(typedText(await h.executor.executedSteps).isEmpty)
        #expect(!h.generator.recordedRequests().contains(where: isWritingRequest))
        #expect(!h.lines.all.contains { $0.hasPrefix("direct write start") })
    }

    @Test func theAppMustStillBeInFront() async throws {
        let h = await harness(screen: observation(app: finder, elements: []))
        await h.coordinator.runTurn(transcript: spoken(Self.rest), createdItemApplication: createdByLiveSpeech)
        #expect(typedText(await h.executor.executedSteps).isEmpty)
        #expect(!h.generator.recordedRequests().contains(where: isWritingRequest))
    }

    @Test func theFocusedFieldMustBeEmpty() async throws {
        // Words in it: that is the note that was there, and the new one did not open.
        let h = await harness(screen: newNote(value: "Reunião de segunda"), time: ManualTimeSource().movedByShortWaits)
        await h.coordinator.runTurn(transcript: spoken(Self.rest), createdItemApplication: createdByLiveSpeech)
        #expect(typedText(await h.executor.executedSteps).isEmpty)
        // The list is not lost: it is written once, for the pill.
        #expect(h.generator.recordedRequests().filter(isWritingRequest).count == 1)
        #expect(await h.overlay.answers.last?.text.hasSuffix("Lista de compras\nArroz\nFeijão\nCafé") == true)
    }

    @Test func aRestThatDoesMoreThanWriteGoesToThePlanner() async throws {
        let h = await harness(screen: newNote())
        await h.coordinator.runTurn(transcript: spoken("e preencha uma lista de compras e envia para a Ana."),
                                    createdItemApplication: createdByLiveSpeech)
        #expect(typedText(await h.executor.executedSteps).isEmpty)
        #expect(!h.generator.recordedRequests().contains(where: isWritingRequest))
    }

    @Test func anUnlabeledNoteBodyIsWrittenToo() async throws {
        // Notes' real new-note body has no label; it hides its value but is no password field.
        let h = await harness(screen: newNote(label: nil))
        await h.coordinator.runTurn(transcript: spoken(Self.rest), createdItemApplication: createdByLiveSpeech)
        #expect(typedText(await h.executor.executedSteps) == "Lista de compras\nArroz\nFeijão\nCafé\n")
        #expect(!h.lines.all.contains { $0.hasPrefix("step blocked") }, "\(h.lines.all)")
        #expect(await h.events.interrupts().isEmpty)
    }

    @Test func theSafetyGateStillDecidesEveryPiece() async throws {
        // A real password field where the empty body would be: the direct write starts, and the gate refuses
        // every piece.
        let h = await harness(screen: newNote(label: nil, secure: true))
        await h.coordinator.runTurn(transcript: spoken(Self.rest), createdItemApplication: createdByLiveSpeech)
        #expect(typedText(await h.executor.executedSteps).isEmpty)
        #expect(h.lines.all.contains("step blocked action=type origin=directWrite reason=secureField"), "\(h.lines.all)")
        _ = await h.events.waitFor { $0.contains(.interrupted(.safety)) }
        #expect(await h.events.interrupts() == [.safety])
    }
}
