import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// A call: nothing to pause (`isAudioPlaying`), and still a voice that comes out of this Mac.
private final class CountingPlayback: MediaPlaybackProbing, @unchecked Sendable {
    private let lock = NSLock(), playing: Bool?
    private var count = 0
    init(_ playing: Bool?) { self.playing = playing }
    var reads: Int { lock.withLock { count } }
    func isAudioPlaying() async -> Bool? { false }
    func isAnySoundPlaying() async -> Bool? { lock.withLock { count += 1; return playing } }
}

/// Where a request came from, from its arrival to the gate, the answer and the stop.
@Suite("A turn knows who may have spoken", .timeLimit(.minutes(1)))
struct WhoSpokeTurnTests {
    private struct Bench {
        let coordinator: SessionCoordinator
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang), listener = FakeStopListener()
        let playback: CountingPlayback
        let hold = LoopLatch()

        /// The model answers with a click on "Enviar"; `slow` keeps it thinking until the latch opens. The real gate
        /// takes no spoken yes for a send; `voiceMayAnswer` puts one in its place whose question does. With `time`, the
        /// loop's waits pass only when the test moves it.
        init(playing: Bool?, slow: Bool = false, voiceMayAnswer: Bool = false, time: ManualTimeSource? = nil) {
            playback = CountingPlayback(playing)
            let send = LoopTestFixtures.step(.click(target: .element(LoopTestFixtures.buttonE1.id), button: .left, count: 1), origin: .planner)
            let hold = hold
            let router = FakeTurnRouter { _, _ in
                if slow { await hold.enterAndWait() }
                return .planner(stream: makePlannedStream([.action(send), .control(.done)]))
            }
            let gate: any StepGate = voiceMayAnswer ? FakeStepGate { step, _ in
                .confirm(request: ConfirmationRequest(id: UUID(), summary: "Confirmar ação?", risk: .medium, step: step,
                                                      expiresAt: Date().addingTimeInterval(60)), voiceConfirmationAllowed: true)
            } : SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())
            coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
                router: router, gate: gate,
                executor: executor, observer: FakeObserver(), voice: FakeVoiceIO(), overlay: overlay,
                journal: ActionJournal(), eventBus: EventBus(), stopListener: listener, mediaPlayback: playback),
                timeSource: time?.source ?? .continuous)
        }

        func said(_ text: String, _ origin: RequestOrigin, conversation: ConversationSound? = nil) -> Transcript {
            var transcript = LoopTestFixtures.transcript(text)
            transcript.origin = origin
            transcript.conversation = conversation
            return transcript
        }

        /// Whether the request sent (true) or asked first (false).
        func sends(_ origin: RequestOrigin) async -> Bool {
            let turn = Task { await coordinator.runTurn(transcript: said("manda oi pra Ana", origin)) }
            _ = await waitUntil {
                let sent = await !executor.executedSteps.isEmpty
                let asked = await !overlay.confirmationRequests.isEmpty
                return sent || asked
            }
            let sent = await !executor.executedSteps.isEmpty
            await coordinator.stop()
            await turn.value
            return sent
        }
    }

    @Test(arguments: [
        (RequestOrigin.shortcut, true as Bool?, true), (.typed, true, true), (.wakePhrase, false, true),
        (.wakePhrase, true, false), (.wakePhrase, nil, false), (.openMicrophone, false, false), (.openMicrophone, true, false),
    ])
    func aSendRunsOnlyWhenThePersonAsked(origin: RequestOrigin, playing: Bool?, sends: Bool) async {
        let bench = Bench(playing: playing)
        #expect(await bench.sends(origin) == sends)
        #expect(bench.playback.reads == (origin == .wakePhrase ? 1 : 0), "read once, and only when it matters")
    }

    @Test("in a conversation the person opened, the answer counts as the request did: by what it was said over")
    func whoMayAnswerInAConversation() async {
        for sound in [ConversationSound.silence, .playing] {
            let bench = Bench(playing: sound == .silence, voiceMayAnswer: true)
            let turn = Task { await bench.coordinator.runTurn(transcript: bench.said("manda oi pra Ana", .openMicrophone, conversation: sound)) }
            #expect(await waitUntil { await !bench.overlay.confirmationRequests.isEmpty })
            await bench.coordinator.handleTranscript(bench.said("sim", .openMicrophone, conversation: sound))
            if sound == .silence {
                #expect(await waitUntil { await bench.executor.executedSteps.count == 1 })
            } else {
                try? await Task.sleep(for: Self.answerTime)
                #expect(await bench.executor.executedSteps.isEmpty)
                #expect(await bench.coordinator.state == .awaitingConfirmation)
            }
            #expect(bench.playback.reads == 0, "the panel already read it")
            await bench.coordinator.stop()
            await turn.value
        }
    }

    @Test("a conversation hears its own 'pare': its microphone is never closed for another")
    func aConversationOpensNoSecondMicrophone() async {
        let bench = Bench(playing: false, slow: true)
        let turn = Task { await bench.coordinator.runTurn(transcript: bench.said("resume a página", .openMicrophone, conversation: .playing)) }
        try? await Task.sleep(for: SessionCoordinator.requestStopDelay * 2)
        #expect(await bench.listener.openCount == 0)
        await bench.hold.open()
        await bench.coordinator.stop()
        await turn.value
    }

    /// An accepted answer runs its step a moment after the words were handed over: long enough to see it run.
    private static let answerTime: Duration = .milliseconds(150)

    @Test("a 'sim' without the name, with the Mac playing, answers nothing; the button does", arguments: [
        (RequestOrigin.openMicrophone, true as Bool?, false), (.openMicrophone, nil, false), (.openMicrophone, false, true),
        (.shortcut, true, true), (.wakePhrase, true, true),
    ])
    func whoMayAnswerTheQuestion(origin: RequestOrigin, playing: Bool?, confirms: Bool) async throws {
        let bench = Bench(playing: playing, voiceMayAnswer: true)
        let turn = Task { await bench.coordinator.runTurn(transcript: bench.said("manda oi pra Ana", .openMicrophone)) }
        #expect(await waitUntil { await !bench.overlay.confirmationRequests.isEmpty })
        await bench.coordinator.handleTranscript(bench.said("sim", origin))
        if !confirms {
            try await Task.sleep(for: Self.answerTime)
            #expect(await bench.executor.executedSteps.isEmpty)
            #expect(await bench.coordinator.state == .awaitingConfirmation, "the question is still there")
            let question = try #require(await bench.overlay.confirmationRequests.first)
            await bench.coordinator.resolveConfirmation(id: question.id, approved: true)
        }
        #expect(await waitUntil { await bench.executor.executedSteps.count == 1 })
        await bench.coordinator.stop()
        await turn.value
    }

    @Test func aNoCountsWhoeverSaidIt() async {
        let bench = Bench(playing: true)
        let turn = Task { await bench.coordinator.runTurn(transcript: bench.said("manda oi pra Ana", .openMicrophone)) }
        #expect(await waitUntil { await !bench.overlay.confirmationRequests.isEmpty })
        await bench.coordinator.handleTranscript(bench.said("não", .openMicrophone))
        await turn.value
        #expect(await bench.executor.executedSteps.isEmpty)
        #expect(await bench.coordinator.state != .awaitingConfirmation)
        await bench.coordinator.stop()
    }

    // MARK: "Pare" while it runs

    @Test(arguments: [RequestOrigin.wakePhrase, .openMicrophone])
    func pareEndsARequestMadeWithTheMicrophoneOpen(origin: RequestOrigin) async {
        let bench = Bench(playing: false, slow: true)
        let turn = Task { await bench.coordinator.runTurn(transcript: bench.said("resume a página", origin)) }
        #expect(await waitUntil { await bench.listener.isOpen }, "it listens while the model thinks")
        await bench.listener.hearDirection(up: true)
        await bench.listener.hearStop()
        #expect(await waitUntil { await bench.coordinator.state == .interrupted })
        await bench.hold.open()
        await turn.value
        #expect(await bench.executor.executedSteps.isEmpty)
        #expect(await !bench.listener.isOpen, "it closes with the request")
        await bench.coordinator.stop()
    }

    @Test func theListeningClosesWhenTheRequestEnds() async {
        let bench = Bench(playing: false, slow: true)
        let turn = Task { await bench.coordinator.runTurn(transcript: bench.said("manda oi pra Ana", .wakePhrase)) }
        #expect(await waitUntil { await bench.listener.isOpen })
        await bench.hold.open()
        await turn.value
        #expect(await bench.executor.executedSteps.count == 1)
        #expect(await !bench.listener.isOpen)
        #expect(await bench.listener.openCount == 1)
        await bench.coordinator.stop()
    }

    @Test func aRequestDoneAtOnceNeverOpensTheMicrophone() async {
        // The microphone opens only after a delay: on the real clock, a loaded machine could take longer than it.
        let bench = Bench(playing: false, time: ManualTimeSource())
        #expect(await bench.sends(.wakePhrase))
        #expect(await bench.listener.openCount == 0)
    }

    @Test(arguments: [RequestOrigin.shortcut, .typed])
    func aRequestWithTheShortcutOrTypedOpensNoMicrophone(origin: RequestOrigin) async {
        // Slow on purpose: a request done at once opens no microphone whoever made it.
        let bench = Bench(playing: false, slow: true)
        let turn = Task { await bench.coordinator.runTurn(transcript: bench.said("manda oi pra Ana", origin)) }
        try? await Task.sleep(for: SessionCoordinator.requestStopDelay * 2)
        #expect(await bench.listener.openCount == 0)
        await bench.hold.open()
        await turn.value
        #expect(await bench.executor.executedSteps.count == 1)
        await bench.coordinator.stop()
    }

    @Test(arguments: [
        ("pare", true), ("para", true), ("para tudo", true), ("Versailles, pare", true), ("chega", true), ("não, cancela", true),
        ("stop", true), ("please stop", true), ("para agora", true), ("can you stop", true), ("você pode parar", true),
        ("para com isso", true), ("chega disso", true), ("para de rolar a página", true), ("deixa pra lá", true), ("esquece isso", true),
        ("never mind", true), ("não era isso", true), ("não foi isso que eu pedi", true), ("that's not it", true),
        ("not what I asked", true), ("não, para", true), ("não. Cancela.", true),
        ("não pare de sonhar", false), ("não para, não para", false), ("sem parar", false), ("don't stop me now", false),
        ("nunca cancele", false), ("cancela quando quiser", false), ("a inscrição você cancela quando quiser", false),
        ("cancel anytime", false), ("it stops here", false), ("non stop", false), ("pare para pensar", false), ("não esquece", false),
        ("deixa a janela aberta", false), ("não era isso tudo que diziam", false), ("não é isso o que importa", false),
        ("para a Ana", false), ("ela chega amanhã", false), ("vou mandar para você", false), ("o jogo parou", false), ("pausa a música", false),
    ])
    func onlyAStopIsAStopInARequest(words: String, stops: Bool) {
        #expect((RequestStopSpotter.reading(of: words, isFinal: true) == .command(.stop)) == stops)
        // "para" may still become "para a Ana": a partial waits.
        #expect(RequestStopSpotter.reading(of: "manda oi para", isFinal: false) == .unfinished)
        #expect(RequestStopSpotter.reading(of: "deixa", isFinal: false) == .unfinished)
    }
}
