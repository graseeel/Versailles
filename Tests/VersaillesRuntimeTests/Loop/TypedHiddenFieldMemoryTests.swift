import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport

// Manual test, 20/12/2026 22h20, 4ª tentativa: the planner typed the list into the new note, then typed it
// again in the next round. The note body has no label, so the planner sees its value only as `<hidden len=N>`
// and cannot tell its own text is there. Versailles remembers what it typed into such a
// field and says that, and only that, to the planner; the field's own content stays hidden.

private let notes = AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 501)
private let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 502)
private let versailles = AppRef(bundleID: "dev.versailles.app", name: "Versailles", pid: 9_001)

/// The note body as the screen observer hands it on: unlabeled and editable, so only its length is shown.
private func body(id: String = "e7", app: AppRef = notes, hiddenLength: Int?, x: Double = 300) -> ScreenElement {
    ScreenElement(
        id: ElementID(rawValue: id), role: .textArea, rawRole: "AXTextArea", title: nil, label: nil,
        value: hiddenLength.map { ObservationValuePolicy.hiddenValueMarker(for: String(repeating: "x", count: $0)) },
        frame: Rect(x: x, y: 80, width: 600, height: 500), isEnabled: true, isFocused: true,
        actions: [], app: app
    )
}

private func observation(_ elements: [ScreenElement], app: AppRef = notes, generation: UInt64) -> ObservationUpdate {
    let snapshot = AccessibilitySnapshot(
        app: app, windowTitle: app.name, elements: elements, capturedAt: Date(),
        focusedElement: elements.first(where: \.isFocused)?.id
    )
    let metadata = ObservationMetadataExtractor.make(
        snapshot: snapshot, frontmost: .external(app), image: nil,
        ownProcessID: versailles.pid, ownBundleIdentifiers: ["dev.versailles.app"]
    )
    return ObservationUpdate(snapshot: snapshot, elementsInvalidated: false, generation: generation, metadata: metadata)
}

/// A screen where typing lengthens the focused body; after `typesMoveTo`, a different app's field is in front.
private actor TypingScreen: Observer {
    private var typed = 0
    private var generation: UInt64 = 1
    private let initialLength: Int?
    private let otherAppAfterTyping: Bool

    init(initialLength: Int? = nil, otherAppAfterTyping: Bool = false) {
        self.initialLength = initialLength
        self.otherAppAfterTyping = otherAppAfterTyping
    }

    private var current: ObservationUpdate {
        if otherAppAfterTyping, typed > 0 {
            return observation([body(id: "e4", app: mail, hiddenLength: 40, x: 50)], app: mail, generation: generation)
        }
        let length = (initialLength ?? 0) + typed
        return observation([body(hiddenLength: length == 0 && initialLength == nil ? nil : length)], generation: generation)
    }

    func currentObservation() async throws -> ObservationUpdate { current }

    func reobserve(after action: Action) async throws -> ObservationUpdate {
        if case let .typeText(text, _) = action { typed += text.count }
        generation += 1
        return current
    }
}

private func spoken(_ text: String) -> Transcript {
    let now = Date()
    return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple")
}

private func promptText(_ request: GenerationRequest) -> String {
    request.messages.flatMap(\.content).compactMap { part -> String? in
        if case let .text(text) = part { return text }
        return nil
    }.joined(separator: "\n")
}

private struct EngineRouter: TurnRouter {
    let engine: TurnRouterEngine
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        try await engine.route(transcript: transcript, context: context)
    }
    func continuePlanner(transcript: Transcript, context: RoutingContext) async throws -> AsyncThrowingStream<PlannedStep, Error>? {
        try await engine.continuePlanner(transcript: transcript, context: context)
    }
}

@Suite("What Versailles typed into a hidden field", .serialized)
struct TypedHiddenFieldMemoryTests {
    private static let list = "Arroz\nFeijão\nCafé"

    /// A planner that, like the one in the test, answers one `type` per round and stops only when it can tell
    /// its text is already in the field.
    private func run(screen: TypingScreen) async -> (typed: [String], prompts: [String]) {
        let planner = FakeGeneratorProvider(rules: [{ request in
            let prompt = promptText(request)
            let seesItsText = prompt.contains("you typed")
            return [.textDelta(seesItsText ? "done\n" : "type \"Arroz\\nFeijão\\nCafé\"\n"),
                    .finished(GenerationUsage(model: "fake", inputTokens: 0, outputTokens: 8, total: .zero))]
        }])
        let engine = TurnRouterEngine(fastPath: FastPathEngine(), generator: planner)
        let executor = FakeStepExecutor(customHandler: { ActionExecutionResult(step: $0, outcome: .success, duration: .zero) })
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: EngineRouter(engine: engine),
                gate: SafetyStepGate(ownProcessIdentity: AgentProcessIdentity(
                    pids: [versailles.pid], bundleIDPrefixes: ["dev.versailles"], processNames: ["Versailles"]
                ), preferencesStore: InMemoryConfirmationPreferencesStore()),
                executor: executor, observer: screen,
                voice: FakeVoiceIO(), overlay: LoopFakeOverlay(confirmationBehavior: .approve()), journal: ActionJournal(),
                eventBus: EventBus()
            ),
            configuration: SessionCoordinatorConfiguration(
                interruptedDisplayDuration: .milliseconds(50), confirmationTimeout: .milliseconds(200),
                speakReplies: false
            )
        )
        await coordinator.runTurn(transcript: spoken("coloca nessa nota uma lista de compras com arroz, feijão e café"))
        let typed = await executor.executedSteps.compactMap { step -> String? in
            if case let .typeText(text, _) = step.action { return text }
            return nil
        }
        return (typed, planner.recordedRequests().map(promptText))
    }

    @Test func thePlannerHearsWhatItTypedAndDoesNotTypeItAgain() async {
        let result = await run(screen: TypingScreen())
        #expect(result.typed == [Self.list], "typed \(result.typed.count) times")
        // The second round sees the field as hidden, plus what Versailles itself typed there (the screen block
        // writes `<` and `>` as `⟦` and `⟧`).
        let second = result.prompts.dropFirst().first ?? ""
        #expect(second.contains("value=\"⟦hidden len=17; you typed 17 chars here: \\\"Arroz\\nFeijão\\nCafé\\\"⟧\""), "\(second)")
    }

    @Test func textAlreadyInTheFieldStaysHidden() async {
        // A field that already held 30 characters: the planner learns only the length and what it typed.
        let result = await run(screen: TypingScreen(initialLength: 30))
        #expect(result.typed == [Self.list])
        let second = result.prompts.dropFirst().first ?? ""
        #expect(second.contains("value=\"⟦hidden len=47; you typed 17 chars here: \\\"Arroz"), "\(second)")
    }

    @Test func textTypedElsewhereIsNeverAttributedToAnotherField() async {
        // After typing in the note, another app's unlabeled field is in front.
        let result = await run(screen: TypingScreen(otherAppAfterTyping: true))
        // Nothing was typed there yet: it shows only its length.
        let second = result.prompts.dropFirst().first ?? ""
        #expect(second.contains("value=\"⟦hidden len=40⟧\""), "\(second)")
        #expect(!second.contains("you typed"))
        // Then the planner typed there too, and hears only that.
        let third = result.prompts.dropFirst(2).first ?? ""
        #expect(third.contains("value=\"⟦hidden len=40; you typed 17 chars here: "), "\(third)")
        #expect(result.typed.count == 2)
    }
}
