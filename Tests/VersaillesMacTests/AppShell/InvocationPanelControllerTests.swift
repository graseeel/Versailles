import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

private actor InvocationVoiceFake: InvocationVoiceControlling {
    nonisolated let events: AsyncStream<VoiceEvent>
    private let continuation: AsyncStream<VoiceEvent>.Continuation
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    nonisolated let level = AsyncStream<Float> { _ in }
    private(set) var starts = 0
    private(set) var stops = 0

    init() {
        (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self)
    }

    func startListening(locale: String, format: AudioFormat) async throws { starts += 1 }
    func stopListening() async { stops += 1 }
    nonisolated func emit(_ event: VoiceEvent) { continuation.yield(event) }
}

private actor InvocationCoordinatorFake: InvocationTurnCoordinating {
    private(set) var transcripts: [Transcript] = []
    private(set) var interruptions = 0

    func runTurn(transcript: Transcript) async { transcripts.append(transcript) }
    func interrupt() async { interruptions += 1 }
}

@Suite @MainActor
struct InvocationPanelControllerTests {
    @Test func realPipelineTypingWinsBeforeCoordinatorCanReceiveVoice() async throws {
        let microphone = FakeAudioInput()
        let speech = FakeSpeechToText()
        let pipeline = VoicePipeline(dependencies: .init(audioInput: microphone, speechToText: speech))
        let session = SessionCoordinator(dependencies: .init(
            router: await RoutingServices(registry: ProviderRegistry()).makeRouter(),
            gate: SafetyStepGate(), executor: ActionExecutor(
                input: FakeInputDriver(), applications: FakeApplicationController(),
                accessibility: FakeAccessibilityReader()),
            observer: InvocationObserverFake(), voice: pipeline, overlay: FakeOverlay(),
            journal: ActionJournal(), eventBus: EventBus()))
        await session.start()
        let model = InvocationPanelModel()
        let controller = InvocationPanelController(
            model: model, voice: await InvocationVoiceAdapter(pipeline: pipeline),
            coordinator: InvocationCoordinatorAdapter(session: session),
            present: {}, dismiss: {}, announce: { _ in })
        controller.open()
        for _ in 0..<100 {
            if await pipeline.isListeningNow { break }
            await Task.yield()
        }
        #expect(await pipeline.isListeningNow)
        #expect(microphone.recordedConfigurations().count == 1)
        model.draft = "abre o Finder"
        await controller.shutdown()
        await session.stop()
        #expect(await session.state == AgentState.idle)
        #expect(await session.invocationVoicePipeline?.isListeningNow == false)
        #expect(microphone.stopCount() == 1)
    }

    @Test func realPipelineVoiceReachesBothPanelAndCoordinator() async throws {
        let pipeline = VoicePipeline(dependencies: .init(
            audioInput: FakeAudioInput(), speechToText: FakeSpeechToText()))
        let apps = FakeApplicationController()
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Calculator", bundleID: "com.apple.calculator", path: "/Applications/Calculator.app")
        ])
        let events = EventBus()
        let eventStream = await events.subscribe()
        let failures = Task { () -> [String] in
            var result: [String] = []
            for await event in eventStream {
                if case let .failure(error) = event { result.append(String(describing: error)) }
            }
            return result
        }
        let session = SessionCoordinator(dependencies: .init(
            router: await RoutingServices(registry: ProviderRegistry(), applications: catalog).makeRouter(),
            gate: SafetyStepGate(), executor: ActionExecutor(
                input: FakeInputDriver(), applications: apps,
                accessibility: FakeAccessibilityReader(), applicationResolver: catalog),
            observer: ScreenObserver(accessibilityReader: FakeAccessibilityReader(snapshots: [
                AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1),
                                      elements: [], capturedAt: Date())
            ]), screenSource: FakeScreenSource()),
            voice: pipeline, overlay: FakeOverlay(),
            journal: ActionJournal(), eventBus: events), applicationResolver: catalog)
        let model = InvocationPanelModel()
        let controller = InvocationPanelController(
            model: model, voice: await InvocationVoiceAdapter(pipeline: pipeline),
            coordinator: InvocationCoordinatorAdapter(session: session),
            present: {}, dismiss: {}, announce: { _ in })
        await controller.prepareVoice()
        controller.open()
        await pipeline.emitForInvocationTest(.userSpeechStarted)
        for _ in 0..<100 where model.phase != .listening { await Task.yield() }
        #expect(model.phase == .listening)
        await pipeline.emitForInvocationTest(.transcript(transcript()))
        await pipeline.emitForInvocationTest(.endpointReached)
        for _ in 0..<200 {
            let state = await session.state
            if state == .idle || state == .error { break }
            try? await Task.sleep(for: .milliseconds(10))
        }
        for _ in 0..<100 where model.phase != .hidden {
            try? await Task.sleep(for: .milliseconds(5))
        }
        let finalState = await session.state
        failures.cancel()
        let failureDescriptions = await failures.value
        #expect(failureDescriptions.isEmpty)
        #expect(finalState == .idle)
        #expect(model.phase == .hidden)
        #expect(apps.recordedOpenedApplications() == ["com.apple.calculator"])
        await session.stop()
    }

    @Test func resolvedCatalogReachesGateAndExecutorWithBundleIdentity() async throws {
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Calculadora", bundleID: "com.apple.calculator", path: "/Applications/Calculator.app")
        ])
        let gate = ApplicationGateSpy()
        let apps = FakeApplicationController()
        let assembly = SessionAssembly(
            screen: FakeScreenSource(), accessibility: FakeAccessibilityReader(),
            input: FakeInputDriver(), applications: apps, microphone: FakeAudioInput(),
            speakers: FakeAudioOutput(), overlay: FakeOverlay(),
            installedApplications: catalog)
        let session = SessionCoordinator(dependencies: .init(
            router: await RoutingServices(registry: ProviderRegistry(), applications: catalog).makeRouter(),
            gate: gate,
            executor: ActionExecutor(input: FakeInputDriver(), applications: apps,
                accessibility: FakeAccessibilityReader(), applicationResolver: catalog),
            observer: InvocationObserverFake(), voice: FakeInvocationVoice(),
            overlay: FakeOverlay(), journal: ActionJournal(), eventBus: EventBus()),
            applicationResolver: catalog)
        await session.start()
        let now = Date()
        await session.runTurn(transcript: Transcript(id: UUID(), text: "abre a Calculadora",
            isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "keyboard"))
        #expect(await gate.bundleIDs == ["com.apple.calculator"])
        #expect(apps.recordedOpenedApplications() == ["com.apple.calculator"])
        _ = assembly
        await session.stop()
    }

    private func transcript(_ text: String = "abre a Calculadora") -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "test")
    }

    /// The idle timer runs on the real clock. Its default here is far past any test, so a test that does not
    /// pass its own never races it: on a stalled CI runner the 10 s used before fired mid-test and closed the
    /// panel (phase `.hidden`, no timer). `timeoutClosesAndStopsEverything` passes its own 1 ms.
    private func fixture(
        idleTimeout: Duration = .seconds(3_600)
    ) -> (InvocationPanelController, InvocationPanelModel, InvocationVoiceFake, InvocationCoordinatorFake) {
        let model = InvocationPanelModel()
        let voice = InvocationVoiceFake()
        let coordinator = InvocationCoordinatorFake()
        let controller = InvocationPanelController(
            model: model, voice: voice, coordinator: coordinator,
            idleTimeout: idleTimeout, present: {}, dismiss: {}, announce: { _ in })
        return (controller, model, voice, coordinator)
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield() }
    }

    @Test func shortcutOpensReadyAndStartsVoice() async {
        let (controller, model, voice, _) = fixture()
        controller.open()
        await settle()
        #expect(model.phase == .ready)
        #expect(model.mode == .unified)
        #expect(model.announcement == "Pronto. Fale ou digite.")
        #expect(await voice.starts == 1)
        #expect(controller.hasIdleTimer)
        controller.cancel()
    }

    @Test func typingWinsAfterVoiceAndFinalTranscript() async {
        let (controller, model, voice, coordinator) = fixture()
        controller.open()
        await settle()
        voice.emit(.userSpeechStarted)
        await settle()
        #expect(model.phase == .listening)
        voice.emit(.transcript(transcript()))
        await settle()
        controller.keyPressed()
        model.draft = "abre o Finder"
        voice.emit(.endpointReached)
        await settle()
        #expect(model.phase == .typing)
        #expect(await voice.stops == 1)
        #expect(await coordinator.transcripts.isEmpty)
        #expect(controller.hasIdleTimer)
        controller.cancel()
    }

    @Test func voiceSubmitsOnlyTheFinalTranscriptAtEndpoint() async {
        let (controller, model, voice, coordinator) = fixture()
        controller.open()
        voice.emit(.userSpeechStarted)
        voice.emit(.transcript(transcript()))
        await settle()
        voice.emit(.endpointReached)
        await settle()
        #expect(await coordinator.transcripts.map(\.text) == ["abre a Calculadora"])
        #expect(model.phase == .hidden)
        #expect(!controller.hasIdleTimer)
    }

    @Test func enterSubmitsTrimmedTextThroughTheSameCoordinator() async {
        let (controller, model, voice, coordinator) = fixture()
        controller.open(voiceSkippedInOnboarding: true)
        model.draft = "  abre o Finder\n"
        model.submit()
        await settle()
        #expect(await voice.starts == 0)
        #expect(await coordinator.transcripts.map(\.text) == ["abre o Finder"])
        #expect(model.phase == .hidden)
        #expect(!controller.hasIdleTimer)
    }

    @Test func cancelWhileIdleMeansNoTimerMicrophoneOrSubmission() async {
        let (controller, model, voice, coordinator) = fixture()
        #expect(!controller.hasIdleTimer)
        #expect(await voice.starts == 0)
        controller.open()
        await settle()
        controller.cancel()
        await settle()
        #expect(model.phase == .hidden)
        #expect(!controller.hasIdleTimer)
        #expect(await voice.stops == 1)
        #expect(await coordinator.transcripts.isEmpty)
    }

    @Test func timeoutClosesAndStopsEverything() async {
        let (controller, model, voice, coordinator) = fixture(idleTimeout: .milliseconds(1))
        controller.open()
        for _ in 0..<100 where model.phase != .hidden {
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(model.phase == .hidden)
        #expect(!controller.hasIdleTimer)
        for _ in 0..<100 where await voice.stops != 1 {
            try? await Task.sleep(for: .milliseconds(2))
        }
        #expect(await voice.stops == 1)
        #expect(await coordinator.transcripts.isEmpty)
    }

    @Test func reopeningStartsWithAnEmptyDraft() async {
        let (controller, model, _, _) = fixture()
        controller.open(voiceSkippedInOnboarding: true)
        model.draft = "comando antigo"
        controller.cancel()
        controller.open(voiceSkippedInOnboarding: true)
        #expect(model.draft.isEmpty)
        #expect(model.phase == .typing)
        controller.cancel()
    }

    @Test func microphoneFailureClosesAndReports() async {
        let model = InvocationPanelModel()
        var message: String?
        let controller = InvocationPanelController(
            model: model, voice: FailingInvocationVoice(), coordinator: InvocationCoordinatorFake(),
            present: {}, dismiss: {}, announce: { _ in }, onFailure: { message = $0 })
        controller.open()
        await settle()
        #expect(model.phase == .hidden)
        #expect(message == "Não foi possível abrir o microfone.")
    }

    @Test func speechAfterTypingCannotSubmitVoice() async {
        let (controller, model, voice, coordinator) = fixture()
        controller.open()
        model.draft = "abre o Finder"
        voice.emit(.userSpeechStarted)
        voice.emit(.transcript(transcript()))
        voice.emit(.endpointReached)
        await settle()
        #expect(model.phase == .typing)
        #expect(await coordinator.transcripts.isEmpty)
        controller.cancel()
    }

    @Test func cancelDuringSubmissionInterruptsTheCoordinator() async {
        let (controller, model, voice, coordinator) = fixture()
        controller.open(voiceSkippedInOnboarding: true)
        model.draft = "abre o Finder"
        model.submit()
        controller.cancel()
        await settle()
        #expect(model.phase == .hidden)
        #expect(await coordinator.interruptions == 1)
        #expect(!controller.hasIdleTimer)
        _ = voice
    }
}

private actor ApplicationGateSpy: StepGate {
    private(set) var bundleIDs: [String?] = []
    func evaluate(step: ActionStep, context: StepGateContext) async -> StepGateDecision {
        bundleIDs.append(context.resolvedApplicationBundleID)
        return .allow
    }
}

private actor FakeInvocationVoice: VoiceIO {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
    func speak(_ text: String, voice: String?, locale: String) async throws {}
    func stopSpeaking() async {}
}

private actor FailingInvocationVoice: InvocationVoiceControlling {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    nonisolated let errors = AsyncStream<VersaillesError> { _ in }
    nonisolated let level = AsyncStream<Float> { _ in }
    func startListening(locale: String, format: AudioFormat) async throws {
        throw VersaillesError.providerUnavailable("microphone")
    }
    func stopListening() async {}
}

private struct InvocationObserverFake: Observer {
    func currentObservation() async throws -> ObservationUpdate {
        ObservationUpdate(snapshot: AccessibilitySnapshot(
            app: AppRef(bundleID: "com.apple.finder", name: "Finder", pid: 1),
            elements: [], capturedAt: Date()))
    }

    func reobserve(after action: Action) async throws -> ObservationUpdate {
        try await currentObservation()
    }
}
