import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// The model asks "Qual plano?" and somebody answers: the request is as trusted as the less trusted of the two.
@Suite("Who counts when the model's question is answered", .timeLimit(.minutes(5)))
struct AnswerSpeakerTests {
    private actor Speakers: MediaPlaybackProbing {
        private var isPlaying = false
        func play(_ playing: Bool) { isPlaying = playing }
        func isAudioPlaying() async -> Bool? { false }
        func isAnySoundPlaying() async -> Bool? { isPlaying }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func bump() { lock.withLock { count += 1 } }
    }

    enum Voice: Sendable {
        case shortcut, name, nameOverSound, openInSilence, openOverSound

        func says(_ text: String) -> Transcript {
            var transcript = LoopTestFixtures.transcript(text)
            switch self {
            case .shortcut: transcript.origin = .shortcut
            case .name, .nameOverSound: transcript.origin = .wakePhrase
            case .openInSilence: (transcript.origin, transcript.conversation) = (.openMicrophone, .silence)
            case .openOverSound: (transcript.origin, transcript.conversation, transcript.measured) = (.openMicrophone, .playing, .room)
            }
            return transcript
        }
    }

    /// Who the gate is told of, once `voices` said the request and then each answer.
    private func speaker(_ voices: [Voice]) async -> [RequestSpeaker] {
        let speakers = Speakers(), asked = Counter(), questions = voices.count - 1
        let gate = FakeStepGate()
        @Sendable func next() -> AsyncThrowingStream<PlannedStep, Error> {
            asked.bump()
            guard asked.value > questions else { return makePlannedStream([.control(.ask("Qual plano?"))]) }
            let press = LoopTestFixtures.step(.click(target: .element(LoopTestFixtures.buttonE1.id), button: .left, count: 1), origin: .planner)
            return makePlannedStream([.action(press), .control(.done)])
        }
        let router = FakeTurnRouter(routeHandler: { _, _ in .planner(stream: next()) }, continueHandler: { _, _ in next() })
        let (activity, _) = AsyncStream.makeStream(of: UserInputEvent.self)
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: router, gate: gate, executor: FakeStepExecutor(), observer: FakeObserver(), voice: FakeVoiceIO(), overlay: LoopFakeOverlay(),
                journal: ActionJournal(), eventBus: EventBus(), userActivity: activity, mediaPlayback: speakers),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(20), reopenListeningOnAsk: false))
        for (index, voice) in voices.enumerated() {
            await speakers.play(voice == .nameOverSound)
            await coordinator.runTurn(transcript: voice.says(index == 0 ? "assina o plano" : index == 1 ? "o anual" : "sem o seguro"))
        }
        let told = await gate.evaluatedContexts.map(\.speaker)
        await coordinator.stop()
        return told
    }

    @Test(arguments: [
        // A video asked, and somebody answers in silence, by the name or with the shortcut.
        ([Voice.nameOverSound, .name], RequestSpeaker.loudspeaker), ([.nameOverSound, .shortcut], .loudspeaker), ([.nameOverSound, .openInSilence], .loudspeaker),
        // The other way round, as before.
        ([.shortcut, .nameOverSound], .loudspeaker), ([.shortcut, .name], .caller), ([.name, .shortcut], .caller), ([.openOverSound, .shortcut], .anyone),
        // The first of three is not forgotten.
        ([.nameOverSound, .shortcut, .shortcut], .loudspeaker),
        // The same voice twice is the same voice.
        ([.shortcut, .shortcut], .person), ([.name, .name], .caller), ([.openInSilence, .openInSilence], .person),
    ])
    func theLessTrustedCounts(_ voices: [Voice], _ expected: RequestSpeaker) async {
        let told = await speaker(voices)
        #expect(!told.isEmpty)
        #expect(told.allSatisfy { $0 == expected }, "\(voices): \(told)")
    }
}
