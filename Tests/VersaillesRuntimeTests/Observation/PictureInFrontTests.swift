import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// The tree is read first and the picture taken after it (21/12/2026). When a password manager comes to the front in
/// between, only the picture shows it: what is in front and the focus are looked at again before it is used and sent.
@Suite("The picture belongs to the application of the tree", .timeLimit(.minutes(5)))
struct PictureInFrontTests {
    private static let safari = AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 10)
    private static let mail = AppRef(bundleID: "com.apple.mail", name: "Mail", pid: 12)
    private static let vault = AppRef(bundleID: "com.1password.1password", name: "1Password", pid: 11)
    private static let picture = ImagePayload(data: Data("picture".utf8), mimeType: "image/png", pixelWidth: 10, pixelHeight: 10)

    private static func page(_ app: AppRef = safari, secureFocus: Bool = false) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: app, windowTitle: "Entrar", elements: [
            ScreenElement(id: ElementID(rawValue: "e1"), role: .button, rawRole: "AXButton", label: "Organizar",
                          frame: Rect(x: 0, y: 0, width: 80, height: 30), app: app),
            ScreenElement(id: ElementID(rawValue: "e2"), role: .textField, rawRole: "AXTextField",
                          subrole: secureFocus ? "AXSecureTextField" : nil, label: "Busca",
                          frame: Rect(x: 0, y: 40, width: 80, height: 30), app: app),
        ], capturedAt: Date(), focusedElement: ElementID(rawValue: "e2"))
    }

    /// What happens on the Mac while the picture is being taken.
    private static func observer(
        _ reader: FakeAccessibilityReader, duringCapture: @escaping @Sendable () -> Void = {}
    ) -> ScreenObserver {
        ScreenObserver(accessibilityReader: reader, screenSource: CapturingScreen(onCapture: duringCapture, frame: frame()),
                       configuration: .init(ownProcessID: 1))
    }

    private static func streaming() -> ScreenObserverConfiguration {
        var configuration = ScreenObserverConfiguration(snapshotReuseWindow: .zero, ownProcessID: 1)
        configuration.streamsFrames = true
        return configuration
    }

    private static func frame() -> ScreenFrame {
        ScreenFrame(id: 1, display: DisplayID(rawValue: 1), capturedAt: Date(),
                    frameInPoints: Rect(x: 0, y: 0, width: 10, height: 10), scale: 1, image: picture)
    }

    @Test func thePictureIsKeptWhenNothingChanged() async throws {
        let observer = Self.observer(FakeAccessibilityReader(snapshots: [Self.page()], frontmost: Self.safari))
        let update = try await observer.currentObservation()
        #expect(update.image == Self.picture)
        #expect(await observer.mayStillSendPicture(of: update))
    }

    @Test(arguments: [vault, mail])
    func anotherApplicationInFrontAfterTheTreeLeavesThePictureOut(other: AppRef) async throws {
        let reader = FakeAccessibilityReader(snapshots: [Self.page()], frontmost: Self.safari)
        let observer = Self.observer(reader) { reader.setSnapshots([Self.page()], frontmost: other) }
        let update = try await observer.currentObservation()
        #expect(update.image == nil)
        #expect(update.imageFrameInPoints == nil)
        #expect(update.snapshot.app == Self.safari, "the tree is still used")
    }

    @Test func theFocusEnteringASecureFieldLeavesThePictureOut() async throws {
        let reader = FakeAccessibilityReader(snapshots: [Self.page()], frontmost: Self.safari)
        let observer = Self.observer(reader) { reader.setSnapshots([Self.page(secureFocus: true)], frontmost: Self.safari) }
        #expect(try await observer.currentObservation().image == nil)
    }

    @Test func aPasswordManagerInFrontAllAlongIsNeverPictured() async throws {
        let observer = Self.observer(FakeAccessibilityReader(snapshots: [Self.page(Self.vault)], frontmost: Self.vault))
        #expect(try await observer.currentObservation().image == nil)
    }

    /// While the person speaks the pictures come by themselves: the last one may be older than the application in front.
    @Test func aFrameThatArrivedWithThePasswordManagerInFrontIsNotUsedForTheNextApplication() async throws {
        let reader = FakeAccessibilityReader(snapshots: [Self.page(Self.vault), Self.page()], frontmost: Self.vault)
        let screen = CapturingScreen(onCapture: {}, frame: Self.frame(), streams: true)
        let observer = ScreenObserver(accessibilityReader: reader, screenSource: screen,
                                      configuration: Self.streaming())
        await observer.beginActiveObservation()
        try await Task.sleep(for: .milliseconds(100))
        reader.setSnapshots([Self.page()], frontmost: Self.safari)
        let update = try await observer.reobserve(after: .wait(milliseconds: 1))
        #expect(update.snapshot.app == Self.safari)
        #expect(update.image == nil)
        await observer.stop()
    }

    // MARK: On the screen without being in front

    /// The three ways the check of the application in front cannot see: beside another application, behind Versailles,
    /// and come and gone during the capture. The capture leaves its windows out (`CaptureExclusion`).
    @Test(arguments: ["beside", "behind Versailles", "during the capture"])
    func aPasswordManagerThatIsNotInFrontIsLeftOutOfThePicture(where place: String) async throws {
        let own = AppRef(bundleID: "dev.example.agent", name: "Agent", pid: 1)
        let front = place == "behind Versailles" ? own : Self.safari
        let reader = FakeAccessibilityReader(snapshots: [Self.page(front)], frontmost: front)
        let observer = ScreenObserver(
            accessibilityReader: reader, screenSource: WindowsScreen([Self.safari, Self.vault, own], own: own),
            configuration: .init(ownProcessID: 1))
        let picture = try #require(try await observer.currentObservation().image)
        let shown = String(decoding: picture.data, as: UTF8.self)
        #expect(shown == "Safari", "neither the password manager nor Versailles")
    }

    // MARK: Right before it is sent, on every way to a model

    private static func context(_ allowed: Bool) -> RoutingContext {
        var context = RoutingContext(snapshot: page(), screenImage: picture, sessionOpen: true, snapshotGeneration: 1,
                                     screenImageFrameInPoints: Rect(x: 0, y: 0, width: 10, height: 10))
        context.pictureCheck = ScreenPictureCheck { allowed }
        return context
    }

    private static func pictures(_ requests: [GenerationRequest]) -> Int {
        requests.flatMap(\.messages).flatMap(\.content).filter { if case .image = $0 { true } else { false } }.count
    }

    private static func generator() -> FakeGeneratorProvider {
        FakeGeneratorProvider(events: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))])
    }

    @Test(arguments: [true, false])
    func thePlannerGetsThePictureOnlyWhenItMayStillBeSent(allowed: Bool) async throws {
        let generator = Self.generator()
        let engine = TurnRouterEngine(generator: generator, plannerSpeculationEnabled: false)
        let request = LoopTestFixtures.transcript("Versailles, organiza os próximos compromissos")
        // The prompt built while the person spoke already holds the picture.
        let prepared = await engine.speculate(transcript: LoopTestFixtures.transcript(request.text, isFinal: false),
                                              context: Self.context(allowed))
        for route in [nil, prepared] {
            let before = Self.pictures(generator.recordedRequests())
            _ = try await engine.route(transcript: request, context: Self.context(allowed), preparedRoute: route)
            #expect(Self.pictures(generator.recordedRequests()) - before == (allowed ? 1 : 0))
        }
        let before = Self.pictures(generator.recordedRequests())
        _ = try await engine.continuePlanner(transcript: request, context: Self.context(allowed))
        #expect(Self.pictures(generator.recordedRequests()) - before == (allowed ? 1 : 0))
        #expect(generator.recordedRequests().count == 3, "the request itself always goes")
    }

    @Test(arguments: [true, false])
    func theDecisionModelGetsThePictureOnlyWhenItMayStillBeSent(allowed: Bool) async throws {
        let provider = FakeDecisionProvider(
            answers: ["route": .choice(key: "agent_task", scores: ["agent_task": 0.9])],
            capabilities: [.decisionNoul, .decisionChoice, .decisionBox, .imageInput])
        let generator = Self.generator()
        let engine = TurnRouterEngine(decisionProvider: provider, generator: generator, plannerSpeculationEnabled: false)
        _ = try await engine.route(transcript: LoopTestFixtures.transcript("Versailles, acha o botão de organizar"),
                                   context: Self.context(allowed))
        let sent = await provider.recordedRequests()
        #expect(sent.count == 1)
        #expect(sent.flatMap(\.evidence).contains { if case .image = $0.value { true } else { false } } == allowed)
        #expect(Self.pictures(generator.recordedRequests()) == (allowed ? 1 : 0))
    }

    @Test func aDraftIsNotStartedWithAPictureThatMayNoLongerBeSent() async throws {
        let generator = Self.generator()
        let engine = TurnRouterEngine(generator: generator, plannerSpeculationEnabled: true)
        _ = await engine.speculate(transcript: LoopTestFixtures.transcript("Versailles, organiza os próximos compromissos", isFinal: false).paused,
                                   context: Self.context(false))
        try await Task.sleep(for: .milliseconds(100))
        #expect(generator.recordedRequests().isEmpty)
    }

    /// The loop asks its observer: the whole way, with the application changing after the picture was taken.
    @Test func theLoopAsksTheObserverBeforeEachRequest() async throws {
        let reader = FakeAccessibilityReader(snapshots: [Self.page()], frontmost: Self.safari)
        let observer = Self.observer(reader)
        let generator = Self.generator()
        let bus = EventBus()
        let coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
            router: SwitchingRouter(engine: TurnRouterEngine(generator: generator, plannerSpeculationEnabled: false)) {
                reader.setSnapshots([Self.page()], frontmost: Self.vault)
            },
            gate: FakeStepGate(), executor: FakeStepExecutor(), observer: observer, voice: FakeVoiceIO(),
            overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: bus))
        await coordinator.runTurn(transcript: LoopTestFixtures.transcript("Versailles, organiza os próximos compromissos"))
        #expect(generator.recordedRequests().count == 1)
        #expect(Self.pictures(generator.recordedRequests()) == 0)
    }
}

/// Changes what is in front between the loop's reading and the request.
private struct SwitchingRouter: TurnRouter {
    let engine: TurnRouterEngine
    let beforeRouting: @Sendable () -> Void

    func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? { nil }
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        #expect(context.screenImage != nil)
        beforeRouting()
        return try await engine.route(transcript: transcript, context: context)
    }
    func route(transcript: Transcript, context: RoutingContext, preparedRoute: PreparedRoute?) async throws -> TurnRoute {
        try await route(transcript: transcript, context: context)
    }
    func continuePlanner(transcript: Transcript, context: RoutingContext) async throws -> AsyncThrowingStream<PlannedStep, Error>? {
        try await engine.continuePlanner(transcript: transcript, context: context)
    }
}

private final class CapturingScreen: ScreenSource, @unchecked Sendable {
    private let onCapture: @Sendable () -> Void
    private let frame: ScreenFrame
    private let streams: Bool

    init(onCapture: @escaping @Sendable () -> Void, frame: ScreenFrame, streams: Bool = false) {
        self.onCapture = onCapture
        self.frame = frame
        self.streams = streams
    }

    func displays() async throws -> [DisplayInfo] { [] }
    func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame { onCapture(); return frame }
    func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error> {
        AsyncThrowingStream { continuation in if streams { continuation.yield(frame) } }
    }
    func setActivity(_ level: CaptureActivity) async {}
}

/// A picture that says whose windows are in it, taken with the rule of the real capture.
private struct WindowsScreen: ScreenSource {
    let windows: [AppRef]
    let own: AppRef

    init(_ windows: [AppRef], own: AppRef) { self.windows = windows; self.own = own }

    func displays() async throws -> [DisplayInfo] { [] }
    func capture(_ config: CaptureConfiguration) async throws -> ScreenFrame {
        let shown = windows.filter {
            !CaptureExclusion.leavesOut(
                processID: $0.pid, bundleIdentifier: $0.bundleID, name: $0.name, ownProcessID: own.pid,
                ownBundleIdentifier: own.bundleID, excludeOwnWindows: config.excludeOwnWindows)
        }.map(\.name).joined(separator: ",")
        return ScreenFrame(id: 1, display: DisplayID(rawValue: 1), capturedAt: Date(),
                           frameInPoints: Rect(x: 0, y: 0, width: 10, height: 10), scale: 1,
                           image: ImagePayload(data: Data(shown.utf8), mimeType: "image/png", pixelWidth: 10, pixelHeight: 10))
    }
    func frames(_ config: CaptureConfiguration) -> AsyncThrowingStream<ScreenFrame, Error> { AsyncThrowingStream { _ in } }
    func setActivity(_ level: CaptureActivity) async {}
}
