import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

private struct Playing: MediaPlaybackProbing {
    let playing: Bool?
    func isAudioPlaying() async -> Bool? { playing }
    func isAnySoundPlaying() async -> Bool? { playing }
}

private struct Catalog: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        TextNormalizer.normalize(name) == "notas" ? FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes") : nil
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    func isApplicationRunning(bundleID: String) -> Bool? { true }
}

@Suite("Player keys: the whole turn, with no model", .timeLimit(.minutes(5)))
struct PlayerKeysLoopTests {
    private static func said(_ text: String, on elements: [ScreenElement], playing: Bool? = nil) async -> [Action] {
        let executor = FakeStepExecutor()
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: TurnRouterEngine(fastPath: FastPathEngine(appResolver: Catalog())), gate: FakeStepGate(),
                executor: executor, observer: FakeObserver(snapshot: Screens.snapshot(elements)), voice: FakeVoiceIO(),
                overlay: FakeOverlay(), journal: ActionJournal(), eventBus: EventBus(),
                mediaPlayback: Playing(playing: playing)),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)),
            timeSource: ManualTimeSource().source)
        let now = Date()
        await coordinator.runTurn(transcript: Transcript(
            id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
            providerID: FastPathEngine.typedProviderID))
        return await executor.executedSteps.map(\.action)
    }

    private static func key(_ name: String) -> Action { Action(line: "press \(name)")! }
    private static func press(_ id: String) -> Action { .performElementAction(ElementID(rawValue: id), name: "AXPress") }

    @Test func nextIsOnePressOnThePlayer() async {
        let elements = [Screens.button("pause", "Pausar (k)"),
                        Screens.element("next", .link, "Próximo (SHIFT+n)", Rect(x: 70, y: 610, width: 40, height: 40))]
        #expect(await Self.said("próximo vídeo", on: elements, playing: true) == [Self.press("next")])
    }

    @Test func theVolumeGoesUpByTwoPresses() async {
        #expect(await Self.said("aumenta o volume", on: []) == [Self.key("volume-up"), Self.key("volume-up")])
    }

    @Test func threeSkipsOfTheSameButtonAllRun() async {
        let elements = [Screens.bar, Screens.button("back", "Voltar 10 segundos")]
        #expect(await Self.said("volta 30 segundos", on: elements)
            == [Self.press("back"), Self.press("back"), Self.press("back")])
    }

    @Test func theAppComesForwardAndTheMusicPauses() async {
        let actions = await Self.said("volta para o Notas e pausa a música", on: [], playing: true)
        #expect(actions == [.openApplication(name: "Notas"), Self.key("media-play-pause")])
    }

    @Test func nothingIsStartedWhenNothingPlays() async {
        #expect(await Self.said("volta para o Notas e pausa a música", on: [], playing: false)
            == [.openApplication(name: "Notas")])
    }
}
