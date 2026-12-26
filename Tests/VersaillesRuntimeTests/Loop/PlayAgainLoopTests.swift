import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime
import VersaillesTestSupport

private actor Sound: MediaPlaybackProbing {
    private(set) var plays: Bool
    init(_ plays: Bool) { self.plays = plays }
    func set(_ plays: Bool) { self.plays = plays }
    private var readings: UInt64 = 1
    /// The number of a new reading of the screen: nothing is pressed on one without it.
    func reading(_ screen: AccessibilitySnapshot) -> ObservationUpdate {
        readings += 1
        return ObservationUpdate(snapshot: screen, generation: readings)
    }
    func isAudioPlaying() async -> Bool? { plays }
    func isAnySoundPlaying() async -> Bool? { plays }
}

/// A player with a bar, its time and one button, which says what a press on it would do.
private struct Watching {
    let coordinator: SessionCoordinator
    let executor: FakeStepExecutor
    let sound: Sound
    let overlay = LoopFakeOverlay()

    /// `startsOnTheBar`: a click on the bar makes it play, as with some that came to their end. `isHidden`: its controls show once the
    /// pointer moves. `isThere`: whether there is a player in front at all.
    init(playing: Bool = false, startsOnTheBar: Bool = false, isHidden: Bool = false, isThere: Bool = true) {
        let sound = Sound(playing), observer = FakeObserver(snapshot: Self.screen(playing, controls: !isHidden, isThere: isThere))
        let executor = FakeStepExecutor(customHandler: { step in
            switch step.action {
            case .moveMouse: await observer.setObservation(await sound.reading(Self.screen(await sound.plays)))
            case .click:
                if startsOnTheBar { await sound.set(true) }
                await observer.setObservation(await sound.reading(Self.screen(await sound.plays)))
            case .performElementAction, .press:
                await sound.set(!(await sound.plays))
                await observer.setObservation(await sound.reading(Self.screen(await sound.plays, isThere: isThere)))
            default: break
            }
            return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
        })
        (self.sound, self.executor) = (sound, executor)
        coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: TurnRouterEngine(), gate: FakeStepGate(), executor: executor, observer: observer, voice: FakeVoiceIO(), overlay: overlay,
                journal: ActionJournal(), eventBus: EventBus(), mediaPlayback: sound),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)), timeSource: ManualTimeSource().source)
    }

    private static func screen(_ plays: Bool, controls: Bool = true, isThere: Bool = true) -> AccessibilitySnapshot {
        let bar = ScreenElement(id: ElementID(rawValue: "bar"), role: .slider, rawRole: "AXSlider", label: "Barra de progresso", value: "60",
                                frame: Rect(x: 20, y: 590, width: 900, height: 6), actions: ["AXPress"], app: Screens.app)
        let clock = Screens.element("clock", .button, "1 Minutos 0 Segundos de 5 Minutos 0 Segundos", Rect(x: 225, y: 610, width: 61, height: 37))
        return Screens.snapshot(isThere ? [Screens.player] + (controls ? [bar, clock, Screens.button("button", plays ? "Pausar (k)" : "Reproduzir (k)")] : []) : [])
    }

    func say(_ text: String) async { await coordinator.runTurn(transcript: LoopTestFixtures.transcript(text)) }

    /// What was sent to the player, without the pointer that brings its controls back.
    var done: [String] {
        get async {
            await executor.executedSteps.compactMap { step in
                switch step.action {
                case .moveMouse, .wait: nil
                case .click(.point, _, _): "bar"
                case let .performElementAction(id, _): id.rawValue
                case .press: "key"
                default: "other"
                }
            }
        }
    }
}

@Suite("A stopped player, asked to play again or from a point", .timeLimit(.minutes(5)))
struct PlayAgainLoopTests {
    static let plays = [
        "toca essa música de novo", "toca o vídeo desde o começo", "toca a partir do minuto 2", "recomeça o vídeo", "coloca o vídeo a partir da metade",
        "play this song again", "play the video from the beginning", "play from 1:30", "restart the video",
    ]
    static let goesOn = ["coloca a música de novo", "bota o vídeo de novo", "põe essa música outra vez", "coloque o vídeo novamente", "put the song on again"]
    static let moves = ["volta pro começo do vídeo", "coloca o vídeo no minuto 3", "pula pra metade do vídeo", "go back to the beginning of the video", "skip to the middle of the video"]

    private func expect(_ session: Watching, _ done: [String], _ text: String) async {
        await session.say(text)
        let (sent, errors) = (await session.done, await session.overlay.states.filter { $0.0 == .error }.compactMap(\.1))
        #expect(sent == done, "\(text)")
        #expect(errors == [], "\(text)")
        #expect(await session.coordinator.state == .idle)
        await session.coordinator.stop()
    }

    @Test("it goes there and plays", arguments: plays)
    func playsFromThere(_ text: String) async {
        let session = Watching()
        await expect(session, ["bar", "button"], text)
        #expect(await session.sound.plays)
    }

    @Test("put on again, it plays from where it was", arguments: goesOn)
    func playsFromWhereItWas(_ text: String) async {
        let session = Watching()
        await expect(session, ["button"], text)
        #expect(await session.sound.plays)
    }

    @Test("only moved, it stays stopped", arguments: moves)
    func onlyMoves(_ text: String) async {
        await expect(Watching(), ["bar"], text)
    }

    @Test("one that plays goes there and is not paused", arguments: plays + goesOn + moves)
    func alreadyPlaying(_ text: String) async {
        let session = Watching(playing: true)
        await expect(session, ["bar"], text)
        #expect(await session.sound.plays)
    }

    @Test("one that the bar itself makes play is not paused", arguments: ["toca essa música de novo", "play from 1:30"])
    func playsByItself(_ text: String) async {
        let session = Watching(startsOnTheBar: true)
        await expect(session, ["bar"], text)
        #expect(await session.sound.plays)
    }

    @Test("with its controls hidden, the same")
    func hiddenControls() async {
        await expect(Watching(isHidden: true), ["bar", "button"], "toca essa música de novo")
        await expect(Watching(isHidden: true), ["button"], "coloca a música de novo")
        await expect(Watching(playing: true, isHidden: true), ["bar"], "toca o vídeo desde o começo")
    }

    @Test("stopped and out of sight, what was put on again goes on", arguments: goesOn)
    func outOfSight(_ text: String) async {
        await expect(Watching(isThere: false), ["key"], text)
    }

    @Test("the sound put on again leaves the media where it is", arguments: ["coloca o áudio de novo", "put the audio on again"])
    func theSoundAgain(_ text: String) async {
        for playing in [false, true] {
            let session = Watching(playing: playing)
            await session.say(text)
            #expect(await !session.done.contains("bar"))
            await session.coordinator.stop()
        }
    }
}
