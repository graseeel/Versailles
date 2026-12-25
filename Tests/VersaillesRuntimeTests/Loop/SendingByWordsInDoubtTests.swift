import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// The person chose in Ajustes to send with no question when speaking without the shortcut. Words that may have been for somebody
/// else in the room still ask: what is sent does not come back.
@Suite("Sending by words in doubt", .timeLimit(.minutes(5)))
struct SendingByWordsInDoubtTests {
    private struct Silent: MediaPlaybackProbing {
        func isAudioPlaying() async -> Bool? { false }
        func isAnySoundPlaying() async -> Bool? { false }
    }

    private struct Page: StepGateContextEnrichmentProvider {
        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
            StepGateContextEnrichment(url: URL(string: "https://site.example/home"), isWebPage: true)
        }
    }

    private func said(_ text: String, _ goesOn: GoingOn?) -> Transcript {
        var words = LoopTestFixtures.transcript(text)
        words.origin = .openMicrophone
        words.soundWhileSaid = false
        words.isJudgedRequest = goesOn == nil
        words.goesOn = goesOn
        return words
    }

    /// Whether "Enviar" was pressed with no question, when that is what the model made of `said`.
    private func sends(_ said: Transcript) async -> Bool {
        let button = ScreenElement(
            id: ElementID(rawValue: "e1"), role: .button, rawRole: "AXButton", label: "Enviar",
            frame: Rect(x: 10, y: 10, width: 90, height: 30), actions: ["AXPress"], app: LoopTestFixtures.sampleApp)
        let screen = LoopTestFixtures.snapshot(elements: [button], focused: nil)
        let click = PlannedStep.action(LoopTestFixtures.step(.click(target: .element(button.id), button: .left, count: 1), origin: .planner))
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang), observer = FakeObserver(snapshot: screen)
        // As in a real session: what the model answers was made with the text of the screen in it.
        await observer.setObservation(ObservationUpdate(snapshot: screen, generation: 1, metadata: ObservationMetadata(containsScreenReadText: true)))
        let choice = ConfirmationPreferences(asksBefore: ConfirmationPreferences.default.asksBefore, asksWithoutShortcut: false)
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([click, .control(.done)])) },
            continueHandler: { _, _ in makePlannedStream([.control(.done)]) })
        let coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
            router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(choice)), executor: executor,
            observer: observer, voice: FakeVoiceIO(), overlay: overlay,
            journal: ActionJournal(), eventBus: EventBus(), gateContextEnrichmentProvider: Page(), mediaPlayback: Silent()),
            configuration: SessionCoordinatorConfiguration(reopenListeningOnAsk: false))
        let turn = Task { await coordinator.runTurn(transcript: said) }
        #expect(await waitUntil {
            let ran = await !executor.executedSteps.isEmpty
            let asked = await !overlay.confirmationRequests.isEmpty
            return ran || asked
        })
        let ran = await !executor.executedSteps.isEmpty
        await coordinator.stop()
        await turn.value
        return ran
    }

    @Test("they ask, whatever was chosen for the requests of the open window", arguments: ["avisa ela que eu já saí", "text her that I already left"])
    func theyAsk(_ text: String) async {
        #expect(await sends(said(text, nil)), "a request goes as the person chose")
        #expect(await !sends(said(text, .perhaps)))
    }
}
