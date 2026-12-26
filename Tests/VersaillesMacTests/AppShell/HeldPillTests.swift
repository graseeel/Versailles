import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesRuntime
import VersaillesTestSupport
@testable import VersaillesMac

/// Field feedback, 20/12/2026 21h14: "Eu fiquei o tempo inteiro segurando a tecla de ação. Mesmo assim, quando executou uma
/// ação, ele sumiu, voltou para o notch. O correto seria manter até eu soltar o dedo."
///
/// The video showed, for each action said while holding: the listening pill vanished, the session's own pill came
/// with "Agindo", then "Pronto", then nothing. While the keys are down the pill stays listening; what was done shows
/// in it as a short line; only the release ends it.
@Suite("AppShell pill kept listening while held", .timeLimit(.minutes(5)))
@MainActor
struct HeldPillTests {
    private actor Voice: InvocationVoiceControlling {
        nonisolated let events: AsyncStream<VoiceEvent>
        private let continuation: AsyncStream<VoiceEvent>.Continuation
        nonisolated let errors = AsyncStream<VersaillesError> { _ in }
        nonisolated let level = AsyncStream<Float> { _ in }

        init() { (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self) }
        func startListening(locale: String, format: AudioFormat) async throws {}
        func stopListening() async {}
        nonisolated func emit(_ event: VoiceEvent) { continuation.yield(event) }
    }

    private actor Coordinator: InvocationTurnCoordinating {
        private(set) var transcripts: [String] = []
        private(set) var createdItems: [String?] = []
        func runTurn(transcript: Transcript) async {
            transcripts.append(transcript.text)
            createdItems.append(nil)
        }
        func runTurn(transcript: Transcript, createdItemApplication: AppRef?) async {
            transcripts.append(transcript.text)
            createdItems.append(createdItemApplication?.bundleID)
        }
        func interrupt() async {}
    }

    private final class Screen {
        var front: String? = "com.apple.finder"
        var focusReleases = 0
        var dismissals = 0
    }

    private struct Fixture {
        let controller: InvocationPanelController
        let model: InvocationPanelModel
        let voice: Voice
        let coordinator: Coordinator
        let screen: Screen
    }

    private func fixture() -> Fixture {
        let model = InvocationPanelModel()
        let voice = Voice(), coordinator = Coordinator(), screen = Screen()
        let controller = InvocationPanelController(
            model: model, voice: voice, coordinator: coordinator,
            // The fake microphone sends no level: its watchdog must not end the hold during the test.
            idleTimeout: UnexercisedClocks.idleTimeout,
            audioLimit: .seconds(60), watchdogSleep: UnexercisedClocks.watchdogSleep,
            present: {}, dismiss: { screen.dismissals += 1 }, announce: { _ in },
            releaseFocus: { screen.focusReleases += 1 },
            frontmostApplication: { screen.front }, frontmostLimit: UnexercisedClocks.frontmostLimit)
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app")
        ])
        controller.configureLiveSpeech(fastPath: RoutingServices(registry: ProviderRegistry(), applications: catalog).fastPath,
                                       applicationNames: { ["Notas"] })
        return Fixture(controller: controller, model: model, voice: voice, coordinator: coordinator, screen: screen)
    }

    private func transcript(_ text: String, final: Bool) -> Transcript {
        let now = Date()
        return Transcript(id: UUID(), text: text, isFinal: final, locale: "pt-BR",
                          startedAt: now, updatedAt: now, providerID: "test")
    }

    private func waitFor(_ condition: @MainActor () async -> Bool) async {
        await waitWhile { await !condition() }
    }

    /// The person's request, with Apple's real partials: open, new note, then the list, all while holding.
    @Test func thePillStaysListeningThroughEveryActionUntilTheRelease() async {
        let f = fixture()
        f.controller.open(hold: true)
        for partial in ["Abre", "Abre as", "Abre as notas"] { f.voice.emit(.transcript(transcript(partial, final: false))) }
        await waitFor { await f.coordinator.transcripts.count == 1 }
        await waitFor { f.model.announcement == appText("Abri Notas", "Opened Notas") }
        #expect(f.controller.isHolding)
        #expect(f.model.phase == .listening, "the pill keeps listening while the keys are down")
        #expect(f.model.announcement == appText("Abri Notas", "Opened Notas"), "what was done shows as a short line, never \"Pronto\"")
        #expect(f.screen.focusReleases == 0, "the held pill never took the keyboard: it must not vanish for the action")
        #expect(f.screen.dismissals == 0)

        f.voice.emit(.transcript(transcript("Abre as notas cria uma nova nota e escreve", final: false)))
        f.screen.front = "com.apple.Notes"
        await waitFor { await f.coordinator.transcripts.count == 2 }
        await waitFor { f.model.announcement == appText("Criei uma nova nota", "Created a new note") }
        #expect(f.model.phase == .listening)
        #expect(f.model.announcement == appText("Criei uma nova nota", "Created a new note"))
        #expect(f.screen.focusReleases == 0)
        #expect(f.controller.isHolding)

        // Only now the person lets go; the rest of the sentence goes to the final turn, for the direct writing.
        f.voice.emit(.transcript(transcript("Abre as notas cria uma nova nota e escreve uma lista de compras", final: false)))
        f.controller.endHold(.talk)
        f.voice.emit(.transcript(transcript("Abre as notas, cria uma nova nota e escreve uma lista de compras.", final: true)))
        f.voice.emit(.endpointReached)
        await waitFor { await f.coordinator.transcripts.count == 3 }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(await f.coordinator.transcripts == ["Abre as notas", "cria uma nova nota", "e escreve uma lista de compras."])
        #expect(await f.coordinator.createdItems == [nil, nil, "com.apple.Notes"])
        #expect(f.screen.focusReleases == 1, "the final turn gives the screen back, as before")
        await f.controller.shutdown()
    }

    /// The session's own states while held: the panel takes them, so no second pill opens next to the listening one.
    /// An error is written in the listening pill; a confirmation always goes to the session's pill.
    @Test func theSessionsStatesStayInTheListeningPillWhileHeld() async {
        let f = fixture()
        f.controller.open(hold: true)
        #expect(f.controller.absorbSessionState(.thinking, detail: nil))
        #expect(f.controller.absorbSessionState(.acting, detail: "Abrindo Notas"))
        #expect(f.controller.absorbSessionState(.idle, detail: nil), "never \"Pronto\" while the keys are down")
        #expect(f.model.phase == .listening)
        #expect(f.controller.absorbSessionState(.error, detail: "Não consegui abrir as Notas."))
        #expect(f.model.announcement == "Não consegui abrir as Notas.")
        #expect(f.model.phase == .listening, "an error of an early clause does not end the hold")
        #expect(f.controller.isHolding)
        #expect(!f.controller.absorbSessionState(.awaitingConfirmation, detail: nil), "a confirmation must be seen")
        f.controller.endHold(.talk)
        #expect(f.model.phase == .submitting, "it thinks at once, before the last syllable is heard")
        #expect(!f.controller.absorbSessionState(.idle, detail: nil), "after the release the session's pill is back")
        await f.controller.shutdown()
    }

    /// The wrapper the app puts around the session's pill sends on only what the panel did not take.
    @Test func theOverlaySendsOnOnlyWhatThePanelDoesNotTake() async throws {
        let base = FakeOverlay()
        let overlay = HeldSpeechOverlay(base: base, absorb: { state, _ in state != .error })
        await overlay.show(state: .acting, detail: "Abrindo Notas")
        await overlay.show(state: .idle, detail: nil)
        await overlay.show(state: .error, detail: "Falhou")
        await overlay.hide()
        #expect(base.recordedStates() == [OverlayStateRecord(state: .error, detail: "Falhou")])
        #expect(base.hideCount() == 1)
        let step = ActionStep(id: UUID(), action: .press(try KeyCombo(key: "return")), origin: .fastPath)
        let request = ConfirmationRequest(id: UUID(), summary: "Enviar?", risk: .high, step: step,
                                          expiresAt: Date().addingTimeInterval(5))
        _ = await overlay.requestConfirmation(request)
        #expect(base.recordedConfirmationRequests().count == 1)
    }

    @MainActor private final class ControllerBox {
        var controller: InvocationPanelController?
    }

    /// The real session, with its pill behind the same wrapper as in the app: the early "abre o Notas" runs while
    /// held and none of its states reach the session's pill; after the release, the final turn's states do.
    @Test func theRealSessionsEarlyActionNeverOpensItsOwnPillWhileHeld() async throws {
        let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        let pipeline = VoicePipeline(dependencies: .init(
            audioInput: FakeAudioInput(chunks: [AudioChunk(format: format, data: Data(repeating: 1, count: 320), hostTimeNanos: 1)]),
            speechToText: FakeSpeechToText()))
        let apps = FakeApplicationController()
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app")
        ])
        let pill = FakeOverlay()
        let box = ControllerBox()
        let session = SessionCoordinator(dependencies: .init(
            router: await RoutingServices(registry: ProviderRegistry(), applications: catalog).makeRouter(),
            gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: ActionExecutor(
                input: FakeInputDriver(), applications: apps,
                accessibility: FakeAccessibilityReader(), applicationResolver: catalog, clock: RecordingClock()),
            observer: ScreenObserver(accessibilityReader: FakeAccessibilityReader(snapshots: [
                AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 1),
                                      elements: [], capturedAt: Date())
            ]), screenSource: FakeScreenSource()),
            voice: pipeline,
            overlay: HumanOverlay(base: HeldSpeechOverlay(base: pill, absorb: { state, detail in
                box.controller?.absorbSessionState(state, detail: detail) ?? false
            })),
            journal: ActionJournal(), eventBus: EventBus()),
            applicationResolver: catalog)
        let model = InvocationPanelModel()
        let controller = InvocationPanelController(
            model: model, voice: await InvocationVoiceAdapter(pipeline: pipeline),
            coordinator: InvocationCoordinatorAdapter(session: session),
            idleTimeout: UnexercisedClocks.idleTimeout,
            audioLimit: .seconds(60), watchdogSleep: UnexercisedClocks.watchdogSleep,
            // The app in front is the test's, not the one somebody is using on this Mac.
            present: {}, dismiss: {}, announce: { _ in }, frontmostApplication: { "com.apple.finder" })
        box.controller = controller
        controller.configureLiveSpeech(fastPath: RoutingServices(registry: ProviderRegistry(), applications: catalog).fastPath)
        controller.open(hold: true)
        await pipeline.emitForInvocationTest(.transcript(transcript("abre o Notas e cria uma nova nota", final: false)))
        // It opened, and the pill went on to the next words: appText("Abri Notas", "Opened Notas") itself may leave as soon as it comes.
        await waitFor { !apps.recordedOpenedApplications().isEmpty && model.announcement != "Abrindo Notas" }
        #expect(apps.recordedOpenedApplications() == ["com.apple.Notes"])
        #expect(controller.isHolding)
        #expect(model.phase == .listening)
        #expect(pill.recordedStates().isEmpty, "no Agindo, no Pronto next to the listening pill")
        #expect(pill.hideCount() == 0)

        controller.endHold(.talk)
        await pipeline.emitForInvocationTest(.transcript(transcript("abre o Notas e cria uma nova nota", final: true)))
        await pipeline.emitForInvocationTest(.endpointReached)
        await waitFor { !pill.recordedStates().isEmpty }
        #expect(!pill.recordedStates().isEmpty, "after the release the final turn shows in the session's pill again")
        await controller.shutdown()
        await session.stop()
    }
}

