import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

// Independent review of the planner draft started while the person speaks (21/12/2026).
// Each test states the behaviour that should hold; the ones that fail are the findings.
@Suite("Draft review at the pause", .timeLimit(.minutes(5)))
struct PauseDraftReviewTests {
    static let request = "organiza os próximos compromissos"
    static let app = LoopTestFixtures.sampleApp

    func spoken(_ text: String = Self.request, final: Bool = false) -> Transcript {
        var transcript = LoopTestFixtures.transcript(text, isFinal: final)
        transcript.origin = .shortcut
        // A draft starts only where the recognizer marks a pause.
        transcript.endsSegment = !final
        return transcript
    }

    struct Session {
        let coordinator: SessionCoordinator
        let observer: FakeObserver
        let generator: PausePlanner
        let executor: FakeStepExecutor
        let overlay: LoopFakeOverlay
        let log: PauseLog
        var verbs: [String] { get async { await executor.executedSteps.map { LoopDiagnostics.verb(of: $0.action) } } }
    }

    /// The real router and the real safety gate; only the model, the screen and the hands are scripted.
    func makeSession(
        _ answers: [PausePlanner.Answer], realGate: Bool = false,
        reobserve: (@Sendable (Action, Int) -> ObservationUpdate)? = nil
    ) -> Session {
        let generator = PausePlanner(answers)
        let log = PauseLog()
        var engine = TurnRouterEngine(generator: generator, plannerSpeculationEnabled: true)
        engine.onSpeculation = { log.append($0) }
        let executor = FakeStepExecutor(), observer = FakeObserver(reobserveHandler: reobserve), overlay = LoopFakeOverlay()
        let gate: any StepGate = realGate ? SafetyStepGate(taintTracker: TaintTracker(), preferencesStore: InMemoryConfirmationPreferencesStore()) : FakeStepGate()
        let coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
            router: engine, gate: gate, executor: executor, observer: observer,
            voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus()))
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
        let source = SwitchingScreen(frame: ScreenFrame(
            id: 1, display: DisplayID(rawValue: 1), capturedAt: Date(), frameInPoints: Rect(x: 0, y: 0, width: 10, height: 10),
            scale: 1, image: picture)) {
                reader.setSnapshots([page], frontmost: vault)
                capture.yield()
            }
        // These two limits run on the real clock. Past the reuse window a stalled machine reads the screen again, now with
        // the password manager in front, and no draft ever starts on such a screen.
        let observer = ScreenObserver(accessibilityReader: reader, screenSource: source, configuration: .init(
            snapshotReuseWindow: .seconds(3_600), ownProcessID: 1, frontmostLookupTimeout: .seconds(3_600)))
        let generator = PausePlanner([.never])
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
}

/// Takes the picture after `onCapture`: what is in front may have changed since the tree was read.
final class SwitchingScreen: ScreenSource, @unchecked Sendable {
    private let frame: ScreenFrame
    private let onCapture: @Sendable () -> Void
    init(frame: ScreenFrame, onCapture: @escaping @Sendable () -> Void) { self.frame = frame; self.onCapture = onCapture }
    func displays() async throws -> [DisplayInfo] { [] }
    func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame { onCapture(); return frame }
    func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error> { AsyncThrowingStream { _ in } }
    func setActivity(_ level: CaptureActivity) async {}
}

final class PausePlanner: GeneratorProvider, @unchecked Sendable {
    enum Answer: Sendable { case text(String), never, fails }
    let id = ProviderID(rawValue: "pause-planner")
    let kind = ProviderKind.generator
    let displayName = "Scripted"
    let capabilities: Set<Capability> = [.textInput, .imageInput, .textGeneration, .streamingOutput]
    private let answers: [Answer]
    private let lock = NSLock()
    /// One element per call, as it arrives.
    let (started, startSignal) = AsyncStream.makeStream(of: Void.self)
    private var requests: [GenerationRequest] = []
    private var ended = 0
    init(_ answers: [Answer]) { self.answers = answers }

    var starts: Int { lock.withLock { requests.count } }
    var ends: Int { lock.withLock { ended } }
    var images: [ImagePayload] { lock.withLock { requests }.flatMap(TurnRouterEngine.images(in:)) }
    var prompts: [String] {
        lock.withLock { requests }.map { request in
            request.messages.flatMap(\.content).compactMap { if case let .text(text) = $0 { text } else { nil } }.joined()
        }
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
            case .never: return
            case .fails: continuation.finish(throwing: VersaillesError.http(status: 503, bodyPreview: "overloaded"))
            case let .text(text):
                continuation.yield(.textDelta(text))
                continuation.yield(.finished(GenerationUsage(model: "scripted", total: .zero)))
                continuation.finish()
            }
        }
    }
}

final class PauseLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [PlannerSpeculationEvent] = []
    var events: [PlannerSpeculationEvent] { lock.withLock { stored } }
    func append(_ event: PlannerSpeculationEvent) { lock.withLock { stored.append(event) } }
}
