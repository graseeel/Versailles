import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

// Second independent review (21/12/2026), part 1: a picture of a password manager never leaves the Mac.
@Suite("Second review: the picture", .timeLimit(.minutes(5)))
struct PasswordPictureReviewTests {
    private static let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 10)
    private static let vault = AppRef(bundleID: "com.1password.1password", name: "1Password", pid: 11)
    private static let own = AppRef(bundleID: "dev.example.agent", name: "Agent", pid: 1)
    private static let picture = ImagePayload(data: Data("1password-vault".utf8), mimeType: "image/png", pixelWidth: 10, pixelHeight: 10)

    private static func page(_ app: AppRef = safari, empty: Bool = false) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: app, windowTitle: "Agenda", elements: empty ? [] : [
            ScreenElement(id: ElementID(rawValue: "e1"), role: .button, rawRole: "AXButton", label: "Organizar",
                          frame: Rect(x: 0, y: 0, width: 80, height: 30), app: app),
        ], capturedAt: Date())
    }

    private static func observer(_ reader: FakeAccessibilityReader, during: @escaping @Sendable () -> Void = {}) -> ScreenObserver {
        let frame = ScreenFrame(id: 1, display: DisplayID(rawValue: 1), capturedAt: Date(),
                                frameInPoints: Rect(x: 0, y: 0, width: 10, height: 10), scale: 1, image: picture)
        return ScreenObserver(accessibilityReader: reader, screenSource: PictureReviewScreenSource(frame: frame, onCapture: during),
                              configuration: .init(ownProcessID: 1))
    }

    /// The finding of the first review, in a normal turn.
    @Test func firstReviewThePasswordManagerCameForwardDuringTheCapture() async {
        let reader = FakeAccessibilityReader(snapshots: [Self.page()], frontmost: Self.safari)
        let generator = FakeGeneratorProvider(events: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))])
        let coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
            router: TurnRouterEngine(generator: generator, plannerSpeculationEnabled: false), gate: FakeStepGate(),
            executor: FakeStepExecutor(), observer: Self.observer(reader) { reader.setSnapshots([Self.page()], frontmost: Self.vault) },
            voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus()))
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("Versailles, organiza os próximos compromissos"))
        #expect(generator.recordedRequests().count == 1)
        #expect(!generator.recordedRequests().flatMap(\.messages).flatMap(\.content).contains { if case .image = $0 { true } else { false } })
    }

    /// It came forward and left while the picture was being taken: in front before and after, there is only Safari.
    @Test(.disabled("Open in the third review: handled in the Mac's capture, out of reach here")) func aPasswordManagerThatCameAndWentDuringTheCaptureIsNotInThePicture() async throws {
        let reader = FakeAccessibilityReader(snapshots: [Self.page()], frontmost: Self.safari)
        let update = try await Self.observer(reader) {
            reader.setSnapshots([Self.page()], frontmost: Self.vault)
            reader.setSnapshots([Self.page()], frontmost: Self.safari)
        }.currentObservation()
        #expect(update.image == nil)
    }

    /// Versailles has the keyboard (the pill opened with a tap) and the password manager is the window behind it.
    @Test(.disabled("Open in the third review: handled in the Mac's capture, out of reach here")) func thePasswordManagerBehindVersaillesIsNotPictured() async throws {
        let reader = FakeAccessibilityReader(snapshots: [Self.page(Self.own, empty: true)], frontmost: Self.own)
        let observer = Self.observer(reader)
        let update = try await observer.currentObservation()
        #expect(update.snapshot.app == Self.own)
        #expect(update.image == nil, "nothing says what is behind, and the picture leaves only Versailles out")
        #expect(await observer.mayStillSendPicture(of: update) == false)
    }

    /// What the app does with that reading: no tree goes out (`externalSnapshot` is nil); the decision model still gets the picture.
    @Test(.disabled("Open in the third review: handled in the Mac's capture, out of reach here")) func withoutATreeThePictureDoesNotGoToTheDecisionModel() async throws {
        let provider = FakeDecisionProvider(answers: ["route": .choice(key: "agent_task", scores: ["agent_task": 0.9])],
                                            capabilities: [.decisionNoul, .decisionChoice, .decisionBox, .imageInput])
        let engine = TurnRouterEngine(decisionProvider: provider, plannerSpeculationEnabled: false)
        let context = RoutingContext(snapshot: nil, screenImage: Self.picture, sessionOpen: true, snapshotGeneration: 1,
                                     screenImageFrameInPoints: Rect(x: 0, y: 0, width: 10, height: 10))
        _ = try await engine.route(transcript: LoopTestFixtures.transcript("Versailles, acha o botão de enviar"), context: context)
        let sent = await provider.recordedRequests()
        #expect(!sent.isEmpty, "the decision model was asked")
        #expect(!sent.flatMap(\.evidence).contains { if case .image = $0.value { true } else { false } })
    }
}

private final class PictureReviewScreenSource: ScreenSource, @unchecked Sendable {
    private let frame: ScreenFrame
    private let onCapture: @Sendable () -> Void
    init(frame: ScreenFrame, onCapture: @escaping @Sendable () -> Void) { self.frame = frame; self.onCapture = onCapture }
    func displays() async throws -> [DisplayInfo] { [] }
    func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame { onCapture(); return frame }
    func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error> { AsyncThrowingStream { _ in } }
    func setActivity(_ level: CaptureActivity) async {}
}
