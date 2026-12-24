import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// What the recognizer wrote for a request reaches the model as the request it was.
@Suite("A turn reads the request as it was said", .timeLimit(.minutes(5)))
struct SaidRequestTurnTests {
    private func routed(_ text: String, _ origin: RequestOrigin, sound: Bool? = false) async -> String? {
        let router = FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.control(.done)])) }
        let coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
            router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: FakeStepExecutor(),
            observer: FakeObserver(), voice: FakeVoiceIO(), overlay: LoopFakeOverlay(confirmationBehavior: .hang), journal: ActionJournal(),
            eventBus: EventBus(), stopListener: FakeStopListener()))
        var transcript = LoopTestFixtures.transcript(text)
        transcript.origin = origin
        transcript.soundWhileSaid = sound
        await coordinator.runTurn(transcript: transcript)
        return await router.routedTranscripts.first?.text
    }

    @Test(arguments: [
        ("Resumo que está escrito nesta página.", "Resume o que está escrito nesta página."),
        ("Traduzo o texto da página.", "Traduz o texto da página."), ("Ó, resume a página.", "resume a página."),
        ("Um, summarize this page.", "summarize this page."), ("A nota comprar leite.", "Anota comprar leite."),
        ("A nota da minha lista de compras, comprar leite.", "Anota na minha lista de compras: comprar leite."),
    ])
    func theModelGetsWhatWasAsked(heard: String, asked: String) async {
        for origin in [RequestOrigin.shortcut, .wakePhrase, .openMicrophone] {
            #expect(await routed(heard, origin) == asked, "\(origin)")
        }
    }

    @Test func whatIsTypedOrMayComeFromTheLoudspeakerGoesAsItIs() async {
        let text = "Resumo que está escrito nesta página."
        #expect(await routed(text, .typed) == text)
        #expect(await routed(text, .openMicrophone, sound: true) == text)
        #expect(await routed("Ele manda a mensagem.", .shortcut) == "Ele manda a mensagem.")
    }
}
