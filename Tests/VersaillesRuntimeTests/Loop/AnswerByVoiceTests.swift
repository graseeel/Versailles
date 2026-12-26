import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// The whole session with a scripted microphone: the real router, gate and listener, and the words a recognizer writes.
@Suite("A question answered by voice, without the name", .timeLimit(.minutes(5)))
struct AnswerByVoiceTests {
    private final class Playback: MediaPlaybackProbing, @unchecked Sendable {
        private let lock = NSLock()
        private var playing = false
        func play(_ now: Bool) { lock.withLock { playing = now } }
        func isAudioPlaying() async -> Bool? { lock.withLock { playing } }
        func isAnySoundPlaying() async -> Bool? { lock.withLock { playing } }
    }

    private struct Enrichment: StepGateContextEnrichmentProvider {
        let injection: Double
        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
            StepGateContextEnrichment(injectionProbability: injection)
        }
    }

    /// The microphone, noting for whom it was left open.
    private struct LeftMicrophone: HandsOverAudioInput {
        let base: FakeAudioInput
        let left = Box<[MicrophoneHandover]>([])
        var level: AsyncStream<Float> { base.level }
        func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> { try await base.start(config) }
        func stop() async { await base.stop() }
        func stop(leavingItFor next: MicrophoneHandover) async {
            left.update { $0.append(next) }
            await base.stop()
        }
        func openAhead(_ configuration: AudioInputConfiguration) async {}
    }

    private struct Bench {
        let time = ManualTimeSource(), playback = Playback(), executor = FakeStepExecutor()
        let overlay = LoopFakeOverlay(confirmationBehavior: .hang), recognizer = ScriptedOnDeviceRecognizer()
        let audio = FakeAudioInput.openMicrophone(), microphone: LeftMicrophone
        let voice: FakeVoiceIO, listener: StopOnlyListener, coordinator: SessionCoordinator
        let observer: FakeObserver, screen: ObservationUpdate
        /// The words said by somebody in the room, by when they were said.
        static let room: UInt64 = 7
        static let aWordInTheRoom = [room, room]
        /// The same while an output was open and played nothing.
        static let nothing: UInt64 = 8
        static let aWordOverNothing = [nothing, nothing]

        /// `labels`: the buttons a plan clicks, one after the other. Each asks.
        /// The text of the screen went to the model, as in every request it plans. `injection`: how much it looks like orders.
        init(_ labels: [String] = ["Enviar"], reading: Duration? = nil, injection: Double? = nil, shortcut: String? = nil,
             isListening: Bool = true) {
            let app = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 41)
            let buttons = labels.enumerated().map { index, label in
                ScreenElement(id: ElementID(rawValue: "b\(index)"), role: .button, rawRole: "AXButton", title: label,
                              frame: Rect(x: 0, y: Double(index) * 40, width: 90, height: 30), isEnabled: true, actions: ["AXPress"], app: app)
            }
            let steps = buttons.map { LoopTestFixtures.step(.click(target: .element($0.id), button: .left, count: 1), origin: .planner) }
            let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Janela", elements: buttons, capturedAt: Date(timeIntervalSince1970: 1_000))
            let read = ObservationUpdate(snapshot: snapshot, generation: 1, metadata: ObservationMetadata(
                focusedApp: app, elementOwners: Dictionary(uniqueKeysWithValues: buttons.map { ($0.id, app) }), containsScreenReadText: true))
            observer = FakeObserver(snapshot: snapshot, reobserveHandler: { _, _ in read })
            screen = read
            voice = FakeVoiceIO(speakDelay: reading ?? .zero, isListening: isListening, waitClock: time.source)
            microphone = LeftMicrophone(base: audio)
            listener = StopOnlyListener(audioInput: microphone, recognizer: recognizer, names: { WakePhraseDetector(phrases: ["Versailles"]) },
                                        clock: time.source)
            coordinator = SessionCoordinator(
                dependencies: .init(
                    router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream(steps.map { .action($0) } + [.control(.done)])) },
                    gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor,
                    observer: observer, voice: voice, overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                    gateContextEnrichmentProvider: injection.map(Enrichment.init), stopListener: listener, mediaPlayback: playback, measureVoice: {
                        $1.allSatisfy { $0 == Bench.room } ? .room : $1.allSatisfy { $0 == Bench.nothing } ? .silence : nil
                    }),
                configuration: SessionCoordinatorConfiguration(speakReplies: reading != nil, answerShortcut: shortcut), timeSource: time.source)
        }

        /// The request that ends in a question nobody asked for by name.
        /// `inDoubt`: made over sound, about something that is here, with nobody able to tell who made it.
        func ask(_ origin: RequestOrigin = .shortcut, conversation: ConversationSound? = nil, questions: Int = 1,
                 inDoubt measured: MeasuredVoice? = nil) async -> Task<Void, Never> {
            await observer.setObservation(screen)
            var said = LoopTestFixtures.transcript("resolve as minhas mensagens")
            said.origin = origin
            said.soundWhileSaid = measured != nil
            said.conversation = conversation
            (said.measured, said.isJudgedRequest) = (measured, measured != nil)
            let request = said
            let turn = Task { await coordinator.runTurn(transcript: request) }
            await asked(questions)
            return turn
        }

        func asked(_ count: Int) async {
            #expect(await waitUntil { await overlay.confirmationRequests.count >= count }, "question \(count)")
        }

        /// The microphone is open, and time enough passed for what is said now to be about the question.
        func listening() async {
            #expect(await waitUntil {
                if await listener.gaveAudioForTesting { return true }
                time.advance(by: .milliseconds(50))
                return false
            })
            time.advance(by: .seconds(2))
        }

        func say(_ texts: String..., wordTimes: [UInt64]? = nil) async {
            guard let session = await recognizer.sessions.last else { return }
            for text in texts {
                let before = await listener.weighedForTesting
                session.say(text, wordTimes: wordTimes)
                #expect(await waitUntil { await listener.weighedForTesting > before }, "\(text)")
            }
        }

        /// Nothing more is said.
        func settle() async {
            time.advance(by: StopOnlyListener.unfinishedStopDelay)
            await audio.goOn(until: listener, reading: await recognizer.sessions.last)
        }

        func runs(_ count: Int = 1) async -> Bool { await waitUntil { await executor.executedSteps.count == count } }

        /// Far longer than an accepted answer takes to run its step.
        func staysAsking(steps: Int = 0, after words: String = "") async {
            try? await Task.sleep(for: .milliseconds(250))
            #expect(await executor.executedSteps.count == steps, "\(words)")
            #expect(await coordinator.state == .awaitingConfirmation, "\(words)")
        }

        func end(_ turn: Task<Void, Never>) async {
            await coordinator.stop()
            await turn.value
            #expect(await !listener.isListening)
        }
    }

    // MARK: Yes and no

    @Test("with the text of the screen in the request, the word alone approves in silence what a voice may", arguments: [
        ("Enviar", "confirmar"), ("Enviar", "Confirma."), ("Enviar", "confirmo"), ("Enviar", "pode confirmar"), ("Enviar", "confirm"),
        ("Enviar", "yes, confirm"), ("Enviar", "pode mandar"), ("Send", "confirm"), ("Publicar", "confirmar"), ("Fechar documento", "pode fechar"), ("Sair", "confirmar"),
        ("Copiar", "confirmar"), ("Close document", "confirm"), ("Submit", "confirm"),
    ], [RequestOrigin.shortcut, .wakePhrase])
    func approves(_ question: (label: String, words: String), origin: RequestOrigin) async {
        let bench = Bench([question.label])
        let turn = await bench.ask(origin)
        await bench.listening()
        await bench.say(question.words)
        await bench.settle()
        #expect(await bench.runs())
        await bench.end(turn)
    }

    @Test("what is paid, shared or accepted takes the name; the pill asks for it and says so to who leaves it out", arguments: [
        ("Pagar agora", "pode pagar"), ("Comprar", "confirmar"), ("Buy now", "confirm"), ("Compartilhar", "confirmar"), ("Share", "confirm"),
        ("Autorizar", "confirmar"), ("Authorize", "confirm"),
    ])
    func takesTheName(label: String, words: String) async {
        let bench = Bench([label], shortcut: "Fn+Control")
        let turn = await bench.ask()
        await bench.listening()
        #expect(await waitUntil { await bench.overlay.invitations.last?.text == SpokenMessages.answerByVoice(after: "Versailles") })
        await bench.say(words)
        await bench.settle()
        #expect(await waitUntil { await bench.overlay.hints == [SpokenMessages.howToConfirm(calling: "Versailles")] })
        await bench.staysAsking()
        bench.time.advance(by: .seconds(2))
        await bench.say("Versailles, \(words)")
        await bench.settle()
        #expect(await bench.runs())
        await bench.end(turn)
    }

    @Test("what is deleted takes the shortcut, by name or not; with it held, the button's word or the act", arguments: [
        ("Excluir", "confirmar", "confirmar"), ("Delete", "confirm", "confirm"), ("Mover para o Lixo", "confirmar", "confirmar"),
        ("Não salvar", "confirmar", "confirmar"), ("Excluir permanentemente", "pode apagar", "pode apagar"), ("Instalar", "confirmar", "confirmar"),
    ])
    func takesTheShortcut(label: String, words: String, held: String) async {
        for name in ["", "Versailles, "] {
            let bench = Bench([label], shortcut: "Fn+Control")
            let turn = await bench.ask()
            await bench.listening()
            #expect(await waitUntil { await bench.overlay.invitations.last?.text?.contains("Fn+Control") == true })
            await bench.say(name + words)
            await bench.settle()
            #expect(await waitUntil { await bench.overlay.hints.count == 1 })
            await bench.staysAsking()
            guard let question = await bench.coordinator.beginHeldAnswer() else { Issue.record("no question"); return }
            if held == "pode apagar" {
                #expect(await bench.coordinator.answer(Self.said("confirmar", .shortcut, measured: nil), to: question) == .taken)
                await bench.staysAsking()
            }
            #expect(await bench.coordinator.answer(Self.said(held, .shortcut, measured: nil), to: question) == .taken)
            #expect(await bench.runs())
            await bench.end(turn)
        }
    }

    @Test("a screen that seems to give orders leaves only the button", arguments: [0.35, 0.6])
    func aScreenThatGivesOrders(injection: Double) async {
        let bench = Bench(["Fechar documento"], injection: injection, shortcut: "Fn+Control")
        // Past the limit the step is refused in its own turn; what is asked later, in the same session, has no score of its own.
        let evaluation = SafetyGate().evaluate(
            step: LoopTestFixtures.step(.press(try! KeyCombo(key: "w", modifiers: [.command])), origin: .planner),
            context: SafetyContext(target: TargetContext(app: AppRef(bundleID: "com.apple.Notes", name: "Notas", pid: 1)),
                                   injectionProbability: injection < 0.5 ? injection : nil, now: Date(timeIntervalSince1970: 0)),
            taint: .contaminated(since: Date(timeIntervalSince1970: 0), reasons: injection < 0.5 ? [.externalInstructions] : [.injectionScore]))
        #expect(evaluation.voiceApproval == .byHand && evaluation.requiresPhysicalConfirmation)
        guard injection < 0.5 else { return }
        let turn = await bench.ask()
        await bench.listening()
        for words in ["confirmar", "Versailles, confirmar"] {
            await bench.say(words)
            await bench.settle()
            bench.time.advance(by: .seconds(2))
        }
        await bench.coordinator.handleTranscript(Self.said("confirmar", .shortcut, measured: nil))
        #expect(await waitUntil { await !bench.overlay.hints.isEmpty })
        await bench.staysAsking()
        #expect(await bench.overlay.invitations.allSatisfy { $0.text == nil })
        #expect(await bench.overlay.hints.allSatisfy { !$0.contains("Fn+Control") })
        await bench.end(turn)
    }

    @Test("the word alone refuses, in silence or not", arguments: ["cancelar", "cancela", "não", "cancel"], [true, false])
    func refuses(words: String, playing: Bool) async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        bench.playback.play(playing)
        await bench.say(words)
        await bench.settle()
        await turn.value
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.end(turn)
    }

    @Test("what is no answer leaves the question", arguments: [
        "Sim.", "sim", "pode", "ok", "yes", "confirmar presença no evento", "cancela a reunião de amanhã", "confirm the booking",
    ])
    func noAnswer(words: String) async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        await bench.say(words)
        await bench.settle()
        await bench.staysAsking()
        #expect(await bench.overlay.hints.isEmpty, "nobody answered")
        await bench.end(turn)
    }

    @Test("a sentence that goes on while only its first word is written answers nothing", arguments: [
        ("confirmar", "confirmar presença no evento"), ("cancela", "cancela a reunião de amanhã"), ("confirm", "confirm the booking"),
    ])
    func halfWritten(written: String, said: String) async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        await bench.recognizer.sessions.last?.hears(said)
        await bench.say(written)
        await bench.settle()
        #expect(await waitUntil { await bench.recognizer.sessions.last?.finalsAsked == 1 })
        await bench.staysAsking()
        await bench.end(turn)
    }

    @Test("what a voice may never approve stays for the hand", arguments: ["confirmar", "pode apagar", "confirm"])
    func erasingForGood(words: String) async {
        await neverApproves(words, clicking: "Excluir permanentemente")
        await neverApproves(words, clicking: "Apagar todos os dados")
        await neverApproves(words, clicking: "Erase All Data")
    }

    private func neverApproves(_ words: String, clicking label: String) async {
        let bench = Bench([label])
        let turn = await bench.ask()
        await bench.listening()
        await bench.say(words)
        await bench.settle()
        #expect(await waitUntil { await !bench.overlay.hints.isEmpty })
        await bench.staysAsking()
        #expect(await bench.overlay.invitations.isEmpty, "and the pill never said it could")
        await bench.end(turn)
    }

    // MARK: Whose voice

    @Test("over sound, only a voice in the room approves; without the proof the pill says once how to", arguments: [
        (Bench.aWordInTheRoom as [UInt64]?, true), (Bench.aWordOverNothing, true), ([1, 2], false), (nil, false),
    ])
    func overSound(wordTimes: [UInt64]?, approves: Bool) async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        bench.playback.play(true)
        await bench.say("confirmar", wordTimes: wordTimes)
        await bench.settle()
        if approves {
            #expect(await bench.runs())
        } else {
            #expect(await waitUntil { await bench.overlay.hints.count == 1 })
            bench.time.advance(by: .seconds(2))
            await bench.say("confirmar", wordTimes: wordTimes)
            await bench.settle()
            await bench.staysAsking()
            #expect(await bench.overlay.hints.count == 1)
        }
        await bench.end(turn)
    }

    // MARK: When

    @Test("an answer to a question answers only that one")
    func twoQuestions() async {
        let bench = Bench(["Enviar", "Publicar"])
        let turn = await bench.ask(.wakePhrase)
        await bench.listening()
        await bench.say("confirmar")
        await bench.settle()
        #expect(await bench.runs())
        await bench.asked(2)
        // Written as the second one appears: it was said to the first.
        await bench.say("Confirmar", "Confirmar.")
        await bench.settle()
        await bench.staysAsking(steps: 1)
        bench.time.advance(by: .seconds(2))
        await bench.say("Confirmar")
        await bench.settle()
        #expect(await bench.runs(2))
        await bench.end(turn)
    }

    @Test("with the shortcut each question has a microphone of its own")
    func twoMicrophones() async {
        let bench = Bench(["Enviar", "Publicar"])
        let turn = await bench.ask()
        for count in 1...2 {
            await bench.asked(count)
            #expect(await waitUntil { await bench.recognizer.sessions.count == count })
            await bench.listening()
            await bench.say("confirmar")
            await bench.settle()
            #expect(await bench.runs(count))
            #expect(await waitUntil { await bench.recognizer.sessions[count - 1].wasCancelled }, "closed with its question")
        }
        await turn.value
        #expect(await !bench.listener.isListening)
        #expect(bench.audio.stopCount() == 2)
        await bench.end(turn)
    }

    @Test("a word said before the question approves nothing", arguments: [
        "confirmar", "não", "Versailles, confirmar", "abre o Mail e depois confirmar",
    ])
    func saidBefore(words: String) async {
        let bench = Bench()
        let turn = await bench.ask()
        #expect(await waitUntil { await bench.listener.gaveAudioForTesting })
        // Written as the question appears: it was said before.
        await bench.say(words)
        await bench.settle()
        await bench.staysAsking()
        await bench.end(turn)
    }

    @Test("a question whose time is over is not approved, and its microphone is closed")
    func expired() async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        let session = await bench.recognizer.sessions.last
        bench.time.advance(by: .seconds(600))
        #expect(await waitUntil { await !bench.listener.isListening })
        session?.say("confirmar")
        bench.time.advance(by: .seconds(5))
        await turn.value
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.end(turn)
    }

    @Test("a session that reads its own microphone listens for the answer to a request by name only while that one is closed", arguments: [true, false])
    func ownMicrophone(isOpen: Bool) async {
        let bench = Bench(isListening: isOpen)
        await bench.coordinator.start(monitorVoice: true)
        let turn = await bench.ask(.wakePhrase)
        if isOpen {
            bench.time.advance(by: .seconds(2))
            await bench.staysAsking()
            #expect(await bench.recognizer.sessions.isEmpty)
        } else {
            await bench.listening()
            await bench.say("confirmar")
            await bench.settle()
            #expect(await bench.runs())
        }
        await bench.end(turn)
    }

    @Test("a click closes the microphone")
    func clicked() async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        if let question = await bench.overlay.confirmationRequests.first { await bench.coordinator.resolveConfirmation(id: question.id, approved: true) }
        #expect(await bench.runs())
        await turn.value
        #expect(await !bench.listener.isListening)
        await bench.end(turn)
    }

    @Test("the assistant reading out a question does not answer it; the person does, when it is over")
    func itsOwnVoice() async {
        let bench = Bench(["Confirmar"], reading: .seconds(30))
        let turn = await bench.ask()
        await bench.listening()
        #expect(await bench.voice.spokenTexts.count == 1)
        for words in ["confirmar", "clicar no botão confirmar"] {
            await bench.say(words, wordTimes: Bench.aWordInTheRoom + words.split(separator: " ").dropFirst().map { _ in Bench.room })
            await bench.settle()
            await bench.staysAsking()
        }
        await bench.end(turn)
    }

    // MARK: The microphone

    @Test("a typed request opens no microphone and says nothing about voice")
    func typed() async {
        let bench = Bench()
        let turn = await bench.ask(.typed)
        for _ in 0..<10 {
            bench.time.advance(by: .milliseconds(100))
            try? await Task.sleep(for: .milliseconds(10))
        }
        #expect(await bench.recognizer.sessions.isEmpty)
        #expect(await bench.overlay.invitations.isEmpty)
        await bench.end(turn)
    }

    @Test("with the shortcut, nothing listens until there is a question, nor while the shortcut is still held")
    func onlyForTheQuestion() async {
        let bench = Bench()
        await bench.coordinator.beginPanelSpeech(handsOverPartials: true)
        let turn = await bench.ask()
        try? await Task.sleep(for: .milliseconds(100))
        #expect(await bench.recognizer.sessions.isEmpty, "the held microphone is the only one")
        await bench.coordinator.endUtterance()
        await bench.listening()
        await bench.say("confirmar")
        await bench.settle()
        #expect(await bench.runs())
        await bench.end(turn)
    }

    @Test("the shortcut held over the question takes the microphone, and gives it back if the question stays")
    func heldMeanwhile() async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        #expect(await bench.coordinator.beginHeldAnswer() != nil)
        #expect(await !bench.listener.isListening)
        #expect(bench.microphone.left.value == [.heldAnswer], "what is said while the answer gets ready is heard")
        await bench.coordinator.endHeldAnswer()
        await bench.listening()
        await bench.say("confirmar")
        await bench.settle()
        #expect(await bench.runs())
        await turn.value
        #expect(bench.microphone.left.value == [.heldAnswer], "opened for the question only, it closes with the answer")
        await bench.end(turn)
    }

    /// Another key joined the shortcut: nothing said with it down counts, also not as said without it.
    @Test("words of an answer given up approve nothing when the microphone goes on", arguments: ["confirmar", "pode mandar"])
    func givenUp(words: String) async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        #expect(await bench.coordinator.beginHeldAnswer() != nil)
        await bench.coordinator.endHeldAnswer()
        #expect(await waitUntil { await bench.listener.gaveAudioForTesting })
        await bench.say(words)
        await bench.settle()
        await bench.staysAsking()
        bench.time.advance(by: .seconds(2))
        await bench.say(words)
        await bench.settle()
        #expect(await bench.runs())
        await bench.end(turn)
    }

    // MARK: The conversation

    @Test("in a conversation the same words answer", arguments: [
        ("confirmar", ConversationSound.silence, nil as [UInt64]?, true), ("confirm", .silence, nil, true), ("pode mandar", .silence, nil, true),
        ("sim", .silence, nil, false), ("confirmar presença no evento", .silence, nil, false),
        ("confirmar", .playing, nil, false), ("confirmar", .playing, [1, 2], false), ("confirmar", .playing, Bench.aWordInTheRoom, true),
        ("confirm", .playing, Bench.aWordOverNothing, true), ("sim", .playing, Bench.aWordOverNothing, false),
        ("sim", .playing, Bench.aWordInTheRoom, false),
    ])
    func conversation(words: String, sound: ConversationSound, wordTimes: [UInt64]?, approves: Bool) async {
        let bench = Bench()
        let turn = await bench.ask(.openMicrophone, conversation: .silence)
        #expect(await waitUntil { await !bench.overlay.invitations.isEmpty }, "its microphone is open already")
        var said = LoopTestFixtures.transcript(words)
        said.origin = .openMicrophone
        said.conversation = sound
        said.wordTimes = wordTimes
        // What is more than an answer is the next request, which the panel hands over in its own turn.
        if words.count < 20 {
            await bench.coordinator.handleTranscript(said)
        } else {
            #expect(!ConfirmationMatcher.isAnswerAlone(words))
        }
        if approves { #expect(await bench.runs()) } else { await bench.staysAsking() }
        #expect(await bench.recognizer.sessions.isEmpty, "no second microphone")
        await bench.end(turn)
    }

    @Test("over a paused video the name answers too")
    func byNameOverAPausedVideo() async {
        let bench = Bench()
        bench.playback.play(true)
        let turn = await bench.ask()
        await bench.listening()
        await bench.say("Versailles, confirmar", wordTimes: Bench.aWordOverNothing + [Bench.nothing])
        await bench.settle()
        #expect(await bench.runs())
        await bench.end(turn)
    }

    @Test("over a paused video, by name or not, neither a deletion for good nor a video's own request is approved", arguments: [
        ("Excluir permanentemente", "confirmar", RequestOrigin.shortcut, nil as ConversationSound?),
        ("Delete permanently", "confirm", .shortcut, nil), ("Enviar", "confirmar", .openMicrophone, .playing),
    ])
    func overAPausedVideo(label: String, words: String, origin: RequestOrigin, conversation: ConversationSound?) async {
        for name in ["", "Versailles, "] {
            let bench = Bench([label])
            bench.playback.play(true)
            let turn = await bench.ask(origin, conversation: conversation)
            if conversation == nil {
                await bench.listening()
                await bench.say(name + words, wordTimes: Bench.aWordOverNothing + (name.isEmpty ? [] : [Bench.nothing]))
                await bench.settle()
            } else {
                var said = LoopTestFixtures.transcript(words)
                said.origin = name.isEmpty ? .openMicrophone : .wakePhrase
                said.conversation = conversation
                said.wordTimes = Bench.aWordOverNothing
                await bench.coordinator.handleTranscript(said)
            }
            #expect(await waitUntil { await bench.overlay.hints.count == 1 })
            await bench.staysAsking()
            await bench.end(turn)
        }
    }

    // MARK: Measured when it was heard

    /// What the microphone said of an answer called by name over sound, and what it is worth. A deletion for good takes none.
    @Test("by name over sound, the measure that came with the words decides, and the pill says how when there is none", arguments: [
        (MeasuredVoice.silence as MeasuredVoice?, true), (.room, true), (nil, false),
    ], [("Enviar", "confirmar"), ("Send", "confirm"), ("Excluir permanentemente", "confirmar"), ("Excluir permanentemente", "pode apagar"),
        ("Delete permanently", "confirm"), ("Delete permanently", "yes, delete")])
    func measuredByName(_ voice: (measured: MeasuredVoice?, counts: Bool), _ question: (label: String, words: String)) async {
        let bench = Bench([question.label])
        let turn = await bench.ask()
        bench.playback.play(true)
        await bench.coordinator.handleTranscript(Self.said(question.words, .wakePhrase, measured: voice.measured))
        if voice.counts, ["Enviar", "Send"].contains(question.label) {
            #expect(await bench.runs())
            #expect(await bench.overlay.hints.isEmpty)
        } else {
            #expect(await waitUntil { await bench.overlay.hints.count == 1 })
            await bench.staysAsking()
        }
        await bench.end(turn)
    }

    @Test("words already measured are not measured again, and measuring them approves no more than before")
    func measuredOnce() async {
        // Its times say it is the loudspeaker's: the measure that came with it is the one that counts.
        let bench = Bench()
        let turn = await bench.ask()
        await bench.coordinator.handleTranscript(Self.said("confirmar", .openMicrophone, measured: .room, wordTimes: [1, 2]))
        #expect(await bench.runs())
        await bench.end(turn)
        for words in ["sim", "ok", "yes"] {
            let bench = Bench()
            let turn = await bench.ask()
            await bench.coordinator.handleTranscript(Self.said(words, .openMicrophone, measured: .silence))
            await bench.staysAsking()
            await bench.end(turn)
        }
        // A request that a video may have made is not approved in silence, measured or not.
        let video = Bench()
        video.playback.play(true)
        let asked = await video.ask(.openMicrophone, conversation: .playing)
        await video.coordinator.handleTranscript(Self.said("confirmar", .openMicrophone, measured: .silence))
        await video.staysAsking()
        await video.coordinator.handleTranscript(Self.said("confirmar", .openMicrophone, measured: .room))
        #expect(await video.runs())
        await video.end(asked)
    }

    /// The video that may have asked is over, and somebody here says something to somebody else.
    @Test("a request nobody knows who made over sound is not approved in silence, with the name or without it",
          arguments: [MeasuredVoice.partly, .mixed], [nil, ConversationSound.playing])
    func bornInDoubt(measured: MeasuredVoice, conversation: ConversationSound?) async {
        let bench = Bench()
        bench.playback.play(true)
        let turn = await bench.ask(.openMicrophone, conversation: conversation, inDoubt: measured)
        bench.playback.play(false)
        for (words, origin) in [("pode mandar", RequestOrigin.openMicrophone), ("confirmar", .openMicrophone), ("yes, send", .openMicrophone), ("pode mandar", .wakePhrase)] {
            await bench.coordinator.handleTranscript(Self.said(words, origin, measured: .silence))
            await bench.staysAsking(after: "\(words), \(origin)")
        }
        await bench.coordinator.handleTranscript(Self.said("pode mandar", .shortcut, measured: nil))
        #expect(await bench.runs())
        await bench.end(turn)
    }

    @Test("what this Mac itself said answers nothing, not even no")
    func theLoudspeakerDoesNotAnswer() async {
        let bench = Bench()
        let turn = await bench.ask()
        for words in ["não", "confirmar", "abre o Safari"] {
            await bench.coordinator.handleTranscript(Self.said(words, .openMicrophone, measured: .loudspeaker))
            await bench.staysAsking()
        }
        await bench.coordinator.handleTranscript(Self.said("não", .openMicrophone, measured: .room))
        #expect(await waitUntil { await bench.coordinator.hasPendingConfirmation == false })
        await bench.end(turn)
    }

    /// The words took a moment to be compared, and the person clicked meanwhile.
    @Test func anAnswerThatComesAfterTheClickIsNoRequest() async throws {
        let bench = Bench()
        let turn = await bench.ask(.shortcut, conversation: .playing)
        let question = try #require(await bench.coordinator.pendingQuestion)
        await bench.coordinator.resolveConfirmation(id: question, approved: true)
        #expect(await bench.runs())
        var late = Self.said("confirmar", .openMicrophone, measured: .room)
        late.conversation = .playing
        await bench.coordinator.handleAnswer(late, to: question)
        // Far longer than a request takes to ask its own.
        try await Task.sleep(for: .milliseconds(400))
        #expect(await bench.coordinator.pendingQuestion == nil)
        #expect(await bench.overlay.confirmationRequests.count == 1)
        await bench.end(turn)
    }

    @Test("a sentence of a video that starts as a stop does stops nothing", arguments: [
        "Para quem não me conhece, eu sou o apresentador", "Para começar, abra o aplicativo", "Espera que eu vou te mostrar",
        "Segura essa informação", "cancela",
    ], [MeasuredVoice.loudspeaker, nil] as [MeasuredVoice?])
    func aVideoStopsNothing(words: String, measured: MeasuredVoice?) async {
        // Nobody can tell who said "cancela": it is a no, which does no harm.
        guard measured != nil || words != "cancela" else { return }
        let bench = Bench()
        let turn = await bench.ask(.shortcut, conversation: .playing)
        var said = Self.said(words, .openMicrophone, measured: measured)
        said.conversation = .playing
        await bench.coordinator.handleTranscript(said)
        await bench.staysAsking()
        await bench.end(turn)
    }

    @Test("somebody near stops it, and \"pare\" alone does whoever says it", arguments: [
        ("para de rolar", MeasuredVoice.room as MeasuredVoice?), ("pare", nil), ("pare", .loudspeaker),
    ])
    func aPersonStopsIt(words: String, measured: MeasuredVoice?) async {
        let bench = Bench()
        let turn = await bench.ask(.shortcut, conversation: .playing)
        var said = Self.said(words, .openMicrophone, measured: measured)
        said.conversation = .playing
        await bench.coordinator.handleTranscript(said)
        #expect(await waitUntil { await !bench.coordinator.hasPendingConfirmation })
        await bench.end(turn)
    }

    private static func said(
        _ words: String, _ origin: RequestOrigin, measured: MeasuredVoice?, wordTimes: [UInt64]? = nil
    ) -> Transcript {
        var said = LoopTestFixtures.transcript(words)
        said.origin = origin
        said.soundWhileSaid = true
        said.measured = measured
        said.wordTimes = wordTimes
        return said
    }

    // MARK: The pill

    @Test("the pill says it can be answered by voice once somebody hears, and takes it back when nobody does")
    func invitation() async {
        let bench = Bench()
        let turn = await bench.ask()
        await bench.listening()
        #expect(await waitUntil { await !bench.overlay.invitations.isEmpty })
        #expect(await bench.overlay.invitations.first?.text == SpokenMessages.answerByVoice())
        #expect(await bench.overlay.invitations.first?.question == bench.overlay.confirmationRequests.first?.id)
        for count in 1...2 {
            #expect(await waitUntil { await bench.recognizer.sessions.count == count })
            #expect(await waitUntil { await bench.listener.gaveAudioForTesting })
            await bench.recognizer.sessions.last?.die()
        }
        #expect(await waitUntil { await bench.overlay.invitations.last?.text == nil })
        await bench.staysAsking()
        await bench.end(turn)
        #expect(SpokenMessages.answerByVoice(preferredLanguages: ["pt-BR"]) == "Diga “confirmar” ou “cancelar”")
        #expect(SpokenMessages.answerByVoice(preferredLanguages: ["en-US"]) == "Say “confirm” or “cancel”")
        #expect(SpokenMessages.answerByVoice(after: "Versailles", preferredLanguages: ["pt-BR"]) == "Diga “Versailles, confirmar” ou “cancelar”")
        #expect(SpokenMessages.answerByVoice(after: "Versailles", preferredLanguages: ["en-US"]) == "Say “Versailles, confirm” or “cancel”")
        #expect(SpokenMessages.howToConfirm(calling: "Versailles", preferredLanguages: ["pt-BR"]) == "Clique no botão ou diga “Versailles, confirmar”")
        #expect(SpokenMessages.howToConfirm(calling: "Versailles", preferredLanguages: ["en-US"]) == "Click the button, or say “Versailles, confirm”")
        #expect(SpokenMessages.answerWithTheShortcut("Fn+Control", saying: "pode apagar", preferredLanguages: ["pt-BR"])
            == "Segure Fn+Control e diga “pode apagar”")
        #expect(SpokenMessages.answerWithTheShortcut("Fn+Control", saying: "yes, delete", preferredLanguages: ["en-US"])
            == "Hold Fn+Control and say “yes, delete”")
    }
}
