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
@Suite("A turn knows who may have spoken", .timeLimit(.minutes(5)))
struct WhoSpokeTurnTests {
    private struct Bench {
        let coordinator: SessionCoordinator
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang), listener = FakeStopListener()
        let playback: CountingPlayback
        let hold = LoopLatch()
        /// It passes only when the test moves it: on a slow machine a question does not end before its answer.
        let time = ManualTimeSource()

        /// The model answers with a click on "Enviar"; `slow` keeps it thinking until the latch opens. The real gate
        /// takes no spoken yes for a send; `voiceMayAnswer` puts one in its place whose question does.
        init(playing: Bool?, slow: Bool = false, voiceMayAnswer: Bool = false, scrolls: Bool = false) {
            playback = CountingPlayback(playing)
            let send = LoopTestFixtures.step(scrolls ? Action(line: "press page-down")!
                : .click(target: .element(LoopTestFixtures.buttonE1.id), button: .left, count: 1), origin: .planner)
            let hold = hold
            let router = FakeTurnRouter { _, _ in
                if slow { await hold.enterAndWait() }
                return .planner(stream: makePlannedStream([.action(send), .control(.done)]))
            }
            // A question also carries the date it ends at, on the Mac's own clock: far off, only `time` counts.
            let gate: any StepGate = voiceMayAnswer ? FakeStepGate { step, _ in
                .confirm(request: ConfirmationRequest(id: UUID(), summary: "Confirmar ação?", risk: .medium, step: step,
                                                      expiresAt: Date().addingTimeInterval(3_600)), voiceConfirmationAllowed: true)
            } : SafetyStepGate(confirmationTimeout: .seconds(3_600), preferencesStore: InMemoryConfirmationPreferencesStore())
            coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
                router: router, gate: gate,
                executor: executor, observer: FakeObserver(), voice: FakeVoiceIO(), overlay: overlay,
                journal: ActionJournal(), eventBus: EventBus(), stopListener: listener, mediaPlayback: playback),
                configuration: SessionCoordinatorConfiguration(), timeSource: time.source)
        }

        /// The microphone of the request opens once its delay passed, and no other time does.
        func listens() async -> Bool {
            await time.advanceUntil(within: SessionCoordinator.requestStopDelay) { await listener.isOpen }
        }

        /// The model thinks, and the time the microphone waits for has passed twice.
        func thinksForLong() async {
            #expect(await hold.waitUntilEntered())
            time.advance(by: SessionCoordinator.requestStopDelay * 2)
            try? await Task.sleep(for: WhoSpokeTurnTests.answerTime)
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
        (RequestOrigin.shortcut, true as Bool?, true), (.typed, true, true), (.wakePhrase, false, false),
        (.wakePhrase, true, false), (.wakePhrase, nil, false), (.openMicrophone, false, false), (.openMicrophone, true, false),
    ])
    func aSendRunsOnlyWhenThePersonAsked(origin: RequestOrigin, playing: Bool?, sends: Bool) async {
        let bench = Bench(playing: playing)
        #expect(await bench.sends(origin) == sends)
        if sends { #expect(bench.playback.reads == 0, "read only when it matters") }
    }

    @Test("measured in the room, over sound, a send still asks", arguments: [RequestOrigin.openMicrophone, .wakePhrase])
    func aSendFromTheRoomAsks(origin: RequestOrigin) async {
        let bench = Bench(playing: true)
        var words = bench.said("manda a mensagem", origin)
        words.soundWhileSaid = true
        words.isJudgedRequest = true
        words.measured = .room
        let turn = Task { await bench.coordinator.runTurn(transcript: words) }
        #expect(await waitUntil { await !bench.overlay.confirmationRequests.isEmpty })
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.coordinator.stop()
        await turn.value
    }

    @Test("a voice message that is over when its words arrive was still heard")
    func soundThatEndedCounts() async {
        // Only a click that a video could name tells a silent call from one said over sound: sending waits for both.
        for sound in [true, false, nil] as [Bool?] {
            var transcript = LoopTestFixtures.transcript("manda oi pra Ana")
            transcript.origin = .wakePhrase
            transcript.soundWhileSaid = sound
            #expect(transcript.speaker(soundPlaying: false) == (sound == true ? .loudspeaker : .caller))
        }
        let bench = Bench(playing: false, voiceMayAnswer: true)
        let turn = Task { await bench.coordinator.runTurn(transcript: bench.said("manda oi pra Ana", .openMicrophone)) }
        #expect(await waitUntil { await !bench.overlay.confirmationRequests.isEmpty })
        var yes = bench.said("sim", .openMicrophone)
        yes.soundWhileSaid = true
        await bench.coordinator.handleTranscript(yes)
        try? await Task.sleep(for: Self.answerTime)
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.coordinator.stop()
        await turn.value
    }

    @Test("said with the name in silence, the answer reaches the question; over sound only a refusal does", arguments: [
        (RequestOrigin.wakePhrase, "sim", false, 1), (.openMicrophone, "sim", false, 1), (.wakePhrase, "não", false, 0), (.wakePhrase, "não", true, 0),
    ])
    func theNameAnswers(origin: RequestOrigin, words: String, playing: Bool, steps: Int) async {
        let bench = Bench(playing: playing, voiceMayAnswer: true)
        let turn = Task { await bench.coordinator.runTurn(transcript: bench.said("manda oi pra Ana", origin)) }
        #expect(await waitUntil { await !bench.overlay.confirmationRequests.isEmpty })
        #expect(await bench.listens(), "it listens while it asks")
        await bench.listener.hearAnswer(words)
        await turn.value
        #expect(await bench.executor.executedSteps.count == steps)
        await bench.coordinator.stop()
    }

    @Test("in a conversation, 'sim' answers only with the name and in silence", arguments: [
        (true, ConversationSound.silence, true), (true, .playing, false), (false, .silence, false), (false, .playing, false),
    ])
    func whoAnswersInAConversation(named: Bool, sound: ConversationSound, confirms: Bool) async {
        let bench = Bench(playing: sound == .playing, voiceMayAnswer: true)
        let turn = Task { await bench.coordinator.runTurn(transcript: bench.said("manda oi pra Ana", .openMicrophone, conversation: .silence)) }
        #expect(await waitUntil { await !bench.overlay.confirmationRequests.isEmpty })
        await bench.coordinator.handleTranscript(bench.said("sim", named ? .wakePhrase : .openMicrophone, conversation: sound))
        await expect(bench, confirms)
        await bench.coordinator.stop()
        await turn.value
    }

    private func expect(_ bench: Bench, _ confirms: Bool) async {
        if confirms {
            #expect(await waitUntil { await bench.executor.executedSteps.count == 1 })
        } else {
            try? await Task.sleep(for: Self.answerTime)
            #expect(await bench.executor.executedSteps.isEmpty)
            #expect(await bench.coordinator.state == .awaitingConfirmation, "the question is still there")
        }
    }

    @Test("the session's own microphone hears the name with the answer", arguments: [
        ("Versailles, sim", false, true), ("Versailles sim", false, true), ("sim", false, false), ("Versailles, sim", true, false),
    ])
    func theNameInTheAnswer(words: String, playing: Bool, confirms: Bool) async {
        let bench = Bench(playing: playing, voiceMayAnswer: true)
        let turn = Task { await bench.coordinator.runTurn(transcript: bench.said("manda oi pra Ana", .openMicrophone)) }
        #expect(await waitUntil { await !bench.overlay.confirmationRequests.isEmpty })
        await bench.coordinator.handleTranscript(bench.said(words, .openMicrophone))
        await expect(bench, confirms)
        await bench.coordinator.stop()
        await turn.value
    }

    @Test("an answer to a send says what it approves, in any form of the verb", arguments: [
        ("pode mandar", true), ("pode enviar", true), ("sim, pode mandar", true), ("sim", false), ("pode apagar", false), ("manda", false),
        ("pode mandar e apagar tudo", false),
    ])
    func namingWhatIsApproved(words: String, approves: Bool) {
        let send = SafetyEvaluation(verdict: .confirm, risk: .high, reasons: [.send], summary: "Enviar?", requiresPhysicalConfirmation: false,
                                    voiceConfirmationAllowed: true, sessionRememberAllowed: false)
        let answer = ConfirmationMatcher.classify(words, evaluation: send, voiceAllowed: true, expectedTerms: ["enviar"])
        #expect((answer == .approve) == approves)
        // What was made of text on the screen still needs the button.
        #expect(ConfirmationMatcher.classify(words, evaluation: send, voiceAllowed: false, expectedTerms: ["enviar"]) != .approve)
    }

    @Test("a conversation hears its own 'pare': its microphone is never closed for another")
    func aConversationOpensNoSecondMicrophone() async {
        let bench = Bench(playing: false, slow: true)
        let turn = Task { await bench.coordinator.runTurn(transcript: bench.said("resume a página", .openMicrophone, conversation: .playing)) }
        await bench.thinksForLong()
        #expect(await bench.listener.openCount == 0)
        await bench.hold.open()
        await bench.coordinator.stop()
        await turn.value
    }

    /// An accepted answer runs its step a moment after the words were handed over: long enough to see it run.
    fileprivate static let answerTime: Duration = .milliseconds(150)

    @Test("a 'sim' without the name, or with it while the Mac plays, answers nothing; the button does", arguments: [
        (RequestOrigin.openMicrophone, true as Bool?, false), (.openMicrophone, nil, false), (.openMicrophone, false, false),
        (.shortcut, true, true), (.wakePhrase, true, false), (.wakePhrase, nil, false), (.wakePhrase, false, true),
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
        #expect(await bench.listens(), "it listens while the model thinks")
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
        #expect(await bench.listens())
        await bench.hold.open()
        // Sending waits for an answer, and it goes on listening for it.
        #expect(await waitUntil { await !bench.overlay.confirmationRequests.isEmpty })
        #expect(await bench.listener.isOpen)
        if let question = await bench.overlay.confirmationRequests.first {
            await bench.coordinator.resolveConfirmation(id: question.id, approved: true)
        }
        await turn.value
        #expect(await bench.executor.executedSteps.count == 1)
        #expect(await !bench.listener.isOpen)
        #expect(await bench.listener.openCount == 1)
        await bench.coordinator.stop()
    }

    @Test func aRequestDoneAtOnceNeverOpensTheMicrophone() async {
        let bench = Bench(playing: false, scrolls: true)
        await bench.coordinator.runTurn(transcript: bench.said("desce a página", .wakePhrase))
        #expect(await bench.executor.executedSteps.count == 1)
        #expect(await bench.listener.openCount == 0)
    }

    @Test(arguments: [RequestOrigin.shortcut, .typed])
    func aRequestWithTheShortcutOrTypedOpensNoMicrophone(origin: RequestOrigin) async {
        // Slow on purpose: a request done at once opens no microphone whoever made it.
        let bench = Bench(playing: false, slow: true)
        let turn = Task { await bench.coordinator.runTurn(transcript: bench.said("manda oi pra Ana", origin)) }
        await bench.thinksForLong()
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
