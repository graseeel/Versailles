import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// "Escreve que estou chegando, mas ainda não manda": the text is written, and the model goes on to press "Enviar". That step does only what they
/// said not to do, so there is nothing to ask. It does not run, and the request ends there, with nothing said, as done.
@Suite("A step that does what they said not to do", .timeLimit(.minutes(5)))
struct RefusedStepTurnTests {
    private struct Silent: MediaPlaybackProbing {
        func isAudioPlaying() async -> Bool? { false }
        func isAnySoundPlaying() async -> Bool? { false }
    }

    private struct Page: StepGateContextEnrichmentProvider {
        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
            StepGateContextEnrichment(url: URL(string: "https://site.example/home"), isWebPage: true)
        }
    }

    private actor Rounds {
        private(set) var asked = 0
        func next() { asked += 1 }
    }

    private struct Ended {
        var ran: [Action]
        var questions: [String]
        var state: AgentState
        var spoken: [String]
        var answers: Int
        var rounds: Int
        var outcomes: [ActionOutcome]
    }

    private static let field = ScreenElement(
        id: ElementID(rawValue: "e2"), role: .textArea, rawRole: "AXTextArea", label: "Mensagem", value: "",
        frame: Rect(x: 10, y: 60, width: 300, height: 40), isFocused: true, app: LoopTestFixtures.sampleApp)
    private static let writing = Action.typeText(text: "Estou chegando", into: .element(field.id))

    /// A model that writes in one round and presses `label` in the next.
    private func turn(_ said: String, pressing label: String = "Enviar", origin: RequestOrigin = .openMicrophone, inDoubt: Bool = false) async -> Ended {
        let button = ScreenElement(
            id: ElementID(rawValue: "e1"), role: .button, rawRole: "AXButton", label: label,
            frame: Rect(x: 330, y: 60, width: 90, height: 30), actions: ["AXPress"], app: LoopTestFixtures.sampleApp)
        let screen = LoopTestFixtures.snapshot(elements: [Self.field, button], focused: Self.field.id)
        let write = PlannedStep.action(LoopTestFixtures.step(Self.writing))
        let press = PlannedStep.action(LoopTestFixtures.step(.click(target: .element(button.id), button: .left, count: 1)))
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .deny()), observer = FakeObserver(snapshot: screen)
        // As in a real session: what the model answers was made with the text of the screen in it.
        await observer.setObservation(ObservationUpdate(snapshot: screen, generation: 1, metadata: ObservationMetadata(containsScreenReadText: true)))
        let rounds = Rounds(), voice = FakeVoiceIO(), journal = ActionJournal()
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([write])) },
            continueHandler: { _, _ in
                await rounds.next()
                return makePlannedStream([press])
            })
        let coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
            router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor, observer: observer,
            voice: voice, overlay: overlay, journal: journal, eventBus: EventBus(), gateContextEnrichmentProvider: Page(), mediaPlayback: Silent()),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(20), reopenListeningOnAsk: false))
        var words = LoopTestFixtures.transcript(said)
        words.origin = origin
        words.soundWhileSaid = false
        words.isJudgedRequest = !inDoubt
        words.goesOn = inDoubt ? .perhaps : nil
        await coordinator.runTurn(transcript: words)
        let state = await coordinator.state
        let ended = await Ended(
            ran: executor.executedSteps.map(\.action), questions: overlay.confirmationRequests.map(\.summary), state: state, spoken: voice.spokenTexts,
            answers: overlay.answers.count, rounds: rounds.asked, outcomes: journal.entries().map(\.outcome))
        await coordinator.stop()
        return ended
    }

    @Test("it does not run and is not asked: the request ends there, in silence", arguments: [
        ("escreve que estou chegando, mas ainda não manda", "Enviar"), ("escreve que estou chegando e não envia", "Enviar mensagem"),
        ("write that I'm on my way, but don't send it yet", "Send"),
    ])
    func itEndsThere(_ said: String, _ label: String) async {
        for (origin, inDoubt) in [(RequestOrigin.shortcut, false), (.openMicrophone, false), (.openMicrophone, true)] {
            let ended = await turn(said, pressing: label, origin: origin, inDoubt: inDoubt)
            #expect(ended.ran == [Self.writing], "\(origin) \(inDoubt)")
            #expect(ended.questions.isEmpty, "\(origin) \(inDoubt)")
            #expect(ended.state == .idle && ended.spoken.isEmpty && ended.answers == 0, "\(origin) \(inDoubt)")
            #expect(ended.rounds == 1, "nothing goes back to the model")
            #expect(ended.outcomes.last == .skipped(reason: "the person said not to do it"))
        }
    }

    @Test("what they did not refuse asks as before", arguments: [
        // Nothing said of it, a denial about one person, and a button that does something else.
        ("escreve que estou chegando", "Enviar"), ("escreve que estou chegando, mas não manda pro Beto", "Enviar"),
        ("escreve que estou chegando, mas ainda não manda", "Excluir conversa"), ("write that I'm on my way, but don't send it yet", "Buy now"),
    ])
    func otherStepsAsk(_ said: String, _ label: String) async {
        let ended = await turn(said, pressing: label)
        #expect(ended.ran == [Self.writing])
        #expect(ended.questions.count == 1)
    }
}
