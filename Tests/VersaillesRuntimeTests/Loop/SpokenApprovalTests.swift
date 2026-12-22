import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Who may say "sim" to a question on the screen: whoever is known to be the person.
@Suite("A spoken yes counts only from the person", .timeLimit(.minutes(1)))
struct SpokenApprovalTests {
    private final class Playback: MediaPlaybackProbing, @unchecked Sendable {
        private let lock = NSLock()
        private var playing: Bool?
        init(_ playing: Bool?) { self.playing = playing }
        func play(_ now: Bool?) { lock.withLock { playing = now } }
        func isAudioPlaying() async -> Bool? { lock.withLock { playing } }
        func isAnySoundPlaying() async -> Bool? { lock.withLock { playing } }
    }

    /// The real router and the real gate, with one button on the screen.
    private struct Bench {
        let coordinator: SessionCoordinator
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang), listener = FakeStopListener()
        let playback: Playback

        init(_ label: String, playing: Bool?) async {
            playback = Playback(playing)
            let app = AppRef(bundleID: "com.google.Chrome", name: "Google Chrome", pid: 41)
            let button = ScreenElement(id: ElementID(rawValue: "e1"), role: .button, rawRole: "AXButton", title: label,
                                       frame: Rect(x: 0, y: 0, width: 90, height: 30), isEnabled: true, actions: ["AXPress"], app: app)
            let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Conversa", elements: [button], capturedAt: Date())
            let read = ObservationUpdate(snapshot: snapshot, generation: 1, metadata: ObservationMetadata(
                focusedApp: app, elementOwners: [button.id: app], containsScreenReadText: true))
            let observer = FakeObserver(snapshot: snapshot, reobserveHandler: { _, _ in read })
            await observer.setObservation(read)
            coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
                router: TurnRouterEngine(), gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor,
                observer: observer, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                stopListener: listener, mediaPlayback: playback))
        }

        func said(_ text: String, _ origin: RequestOrigin, sound: Bool? = nil) -> Transcript {
            var transcript = LoopTestFixtures.transcript(text)
            transcript.origin = origin
            transcript.soundWhileSaid = sound
            return transcript
        }

        /// Asks for the button by name and waits for the question.
        func ask(_ label: String, sound: Bool) async -> Task<Void, Never> {
            let request = said("clica em \(label)", .wakePhrase, sound: sound)
            let turn = Task { await coordinator.runTurn(transcript: request) }
            #expect(await waitUntil { await !overlay.confirmationRequests.isEmpty }, "\(label) asks")
            return turn
        }

        /// Half a second is far more than an accepted answer takes to run its step.
        func runs() async -> Bool {
            for _ in 0..<50 where await executor.executedSteps.isEmpty { try? await Task.sleep(for: .milliseconds(10)) }
            return await !executor.executedSteps.isEmpty
        }
    }

    enum Way: CaseIterable { case listener, transcript }

    private static func answers(_ label: String, _ words: String, requestOver: Bool, answerOver: Bool?, _ way: Way) async -> Bool {
        let bench = await Bench(label, playing: requestOver)
        let turn = await bench.ask(label, sound: requestOver)
        bench.playback.play(answerOver)
        switch way {
        case .listener:
            #expect(await waitUntil { await bench.listener.isOpen })
            await bench.listener.hearAnswer(words)
        case .transcript:
            await bench.coordinator.handleTranscript(bench.said(words, .wakePhrase, sound: answerOver))
        }
        let ran = await bench.runs()
        await bench.coordinator.stop()
        await turn.value
        return ran
    }

    @Test("the sound that asked does not answer", arguments: [("Enviar", "pode mandar"), ("Pagar agora", "pode pagar"), ("Excluir permanentemente", "pode apagar")])
    func theVoiceThatAskedDoesNotAnswer(label: String, words: String) async {
        for way in Way.allCases {
            #expect(await !Self.answers(label, words, requestOver: true, answerOver: true, way), "\(way)")
        }
    }

    @Test("the name approves only in silence, and only what was asked for in silence", arguments: [
        (false, false as Bool?, true), (false, true, false), (false, nil, false), (true, false, false),
    ])
    func theNameInSilence(requestOver: Bool, answerOver: Bool?, approves: Bool) async {
        for way in Way.allCases {
            #expect(await Self.answers("Enviar", "pode mandar", requestOver: requestOver, answerOver: answerOver, way) == approves, "\(way)")
        }
    }

    @Test("a deletion for good is never approved by name; with the shortcut it is")
    func erasingForGood() async {
        for way in Way.allCases {
            #expect(await !Self.answers("Excluir permanentemente", "pode apagar", requestOver: false, answerOver: false, way))
        }
        let bench = await Bench("Excluir permanentemente", playing: false)
        let turn = await bench.ask("Excluir permanentemente", sound: false)
        await bench.coordinator.handleTranscript(bench.said("pode apagar", .shortcut))
        #expect(await bench.runs())
        await bench.coordinator.stop()
        await turn.value
    }

    @Test("the shortcut approves whatever plays")
    func theShortcut() async {
        let bench = await Bench("Enviar", playing: true)
        let turn = await bench.ask("Enviar", sound: true)
        await bench.coordinator.handleTranscript(bench.said("pode mandar", .shortcut))
        #expect(await bench.runs())
        await bench.coordinator.stop()
        await turn.value
    }

    @Test("a microphone left open approves nothing, even in silence; one the person opened does, in silence", arguments: [
        (nil as ConversationSound?, "pode mandar", false), (.silence, "pode mandar", true), (.silence, "sim", false), (.playing, "pode mandar", false),
    ])
    func theOpenMicrophone(conversation: ConversationSound?, words: String, approves: Bool) async {
        let bench = await Bench("Enviar", playing: conversation == .playing)
        let turn = await bench.ask("Enviar", sound: false)
        var answer = bench.said(words, .openMicrophone)
        answer.conversation = conversation
        await bench.coordinator.handleTranscript(answer)
        #expect(await bench.runs() == approves)
        if !approves { #expect(await bench.coordinator.state == .awaitingConfirmation) }
        await bench.coordinator.stop()
        await turn.value
    }

    private static func question(_ summary: String, _ action: String = "press return") -> ConfirmationRequest {
        ConfirmationRequest(id: UUID(), summary: summary, risk: .medium, step: LoopTestFixtures.step(Action(line: action)!),
                            expiresAt: Date().addingTimeInterval(60))
    }

    private static func evaluation(_ reasons: [SafetyReason], _ risk: RiskLevel = .medium) -> SafetyEvaluation {
        SafetyEvaluation(verdict: .confirm, risk: risk, reasons: reasons, summary: "?", requiresPhysicalConfirmation: false,
                         voiceConfirmationAllowed: true, sessionRememberAllowed: false)
    }

    @Test("without the name, a yes alone never sends, pays nor deletes", arguments: [
        ([SafetyReason.send], ["enviar"], "sim", false), ([.send], ["enviar"], "pode mandar", true),
        ([.payment], ["pagar"], "pode", false), ([.payment], ["pagar"], "pode comprar", true),
        ([.possibleDataLoss], ["apagar"], "sim", false), ([.possibleDataLoss], ["apagar"], "pode excluir", true),
        ([.possibleDataLoss], ["fechar"], "sim", true), ([.possibleDataLoss], ["fechar"], "pode fechar", true),
        ([.possibleDataLoss], [], "sim", false), ([.sensitiveFlow], [], "sim", false), ([.systemSettings], [], "sim", true),
        ([.permanentDelete], ["apagar"], "pode apagar", false), ([.grantOrApprove], [], "sim", false),
        ([.possibleDataLoss, .sensitiveFlow], ["fechar"], "sim", false),
    ])
    func whatAYesAloneApproves(reasons: [SafetyReason], terms: [String], words: String, counts: Bool) {
        func says(_ inSilence: Bool, _ speaker: RequestSpeaker) -> Bool {
            SpokenApproval.counts(.openMicrophone, inSilence: inSilence, requestedBy: speaker, evaluation: Self.evaluation(reasons),
                                  words: words, terms: terms)
        }
        #expect(says(true, .person) == counts)
        #expect(!says(false, .person) && !says(true, .loudspeaker))
    }

    @Test("the question's act comes from what it says", arguments: [
        ("Apagar a nota “Fechar contrato”?", "press return", ["apagar"]), ("Clicar no botão “Fechar” em Notas?", "press return", ["fechar"]),
        ("Apertar ⌘Q em Notas?", "press cmd+q", ["fechar"]), ("Apertar Delete em Notas?", "press delete", ["apagar"]),
        ("Clicar no botão “Excluir” em Mail?", "press return", ["apagar"]), ("Clicar no botão “OK”?", "press return", []),
        ("Delete the note “Shopping”?", "press return", ["apagar"]), ("Click the “Close” button in Notes?", "press return", ["fechar"]),
        ("Press ⌘Q in Notes?", "press cmd+q", ["fechar"]), ("Type a blank value in the “Name” field?", "press return", []),
    ])
    func theAct(summary: String, action: String, terms: [String]) {
        #expect(SpokenApproval.terms(for: Self.question(summary, action), evaluation: Self.evaluation([.possibleDataLoss]), given: []) == terms)
        #expect(SpokenApproval.terms(for: Self.question(summary, action), evaluation: Self.evaluation([.possibleDataLoss], .high), given: []) == [],
                "at high risk nothing opens the voice")
        #expect(SpokenApproval.terms(for: Self.question(summary, action), evaluation: Self.evaluation([.send]), given: ["enviar"]) == ["enviar"])
    }

    @Test("the hint only says words that approve", arguments: [
        ([SafetyReason.send], ["enviar"], RiskLevel.high, "pode mandar" as String?, "yes, send" as String?),
        ([.payment], ["pagar"], .high, "pode pagar", "yes, pay"), ([.permanentDelete], ["apagar"], .high, "pode apagar", "yes, delete"),
        ([.possibleDataLoss], ["fechar"], .medium, "pode fechar", "yes, close"), ([.systemSettings], [], .medium, "pode", "yes"),
        ([.send, .payment], ["enviar", "pagar"], .high, "pode mandar pagar", "yes, send pay"), ([.passwordManager], [], .high, nil, nil),
    ])
    func theWordsOfTheHint(reasons: [SafetyReason], terms: [String], risk: RiskLevel, portuguese: String?, english: String?) {
        for (inPortuguese, words) in [(true, portuguese), (false, english)] {
            let evaluation = Self.evaluation(reasons, risk)
            #expect(SpokenApproval.example(evaluation: evaluation, voiceAllowed: true, terms: terms, portuguese: inPortuguese) == words)
            #expect(SpokenApproval.example(evaluation: evaluation, voiceAllowed: false, terms: terms, portuguese: inPortuguese) == nil)
        }
        #expect(SpokenMessages.howToConfirm(shortcut: "Fn+Control", saying: "pode mandar", preferredLanguages: ["pt-BR"])
            == "Clique no botão ou segure Fn+Control e diga “pode mandar”")
        #expect(SpokenMessages.howToConfirm(shortcut: "Fn+Control", saying: "yes, send", preferredLanguages: ["en-US"])
            == "Click the button, or hold Fn+Control and say “yes, send”")
    }

    @Test("a refusal counts from anywhere", arguments: ["não", "cancela", "para"])
    func aRefusal(words: String) async {
        for origin in [RequestOrigin.wakePhrase, .openMicrophone, .shortcut] {
            let bench = await Bench("Enviar", playing: true)
            let turn = await bench.ask("Enviar", sound: true)
            await bench.coordinator.handleTranscript(bench.said(words, origin, sound: true))
            await turn.value
            #expect(await bench.executor.executedSteps.isEmpty)
            #expect(await bench.coordinator.state != .awaitingConfirmation, "\(origin)")
            await bench.coordinator.stop()
        }
    }

    @Test("sound in the middle of the answer counts, even when it is over by the end")
    func soundDuringTheAnswer() async {
        let bench = await Bench("Enviar", playing: false)
        let turn = await bench.ask("Enviar", sound: false)
        #expect(await waitUntil { await bench.listener.isOpen })
        bench.playback.play(true)
        try? await Task.sleep(for: QuietWatch.interval * 3)
        bench.playback.play(false)
        await bench.listener.hearAnswer("pode mandar")
        #expect(await !bench.runs())
        await bench.coordinator.stop()
        await turn.value
    }

    @Test("the pill says once how to answer, and the question stays")
    func theHint() async {
        let bench = await Bench("Enviar", playing: true)
        let turn = await bench.ask("Enviar", sound: true)
        #expect(await waitUntil { await bench.listener.isOpen })
        for _ in 0..<3 { await bench.listener.hearAnswer("pode mandar") }
        await bench.coordinator.handleTranscript(bench.said("sim", .openMicrophone, sound: true))
        #expect(await waitUntil { await !bench.overlay.hints.isEmpty })
        #expect(await bench.overlay.hints == [SpokenMessages.howToConfirm(shortcut: nil, saying: nil)])
        #expect(await bench.coordinator.state == .awaitingConfirmation)
        if let question = await bench.overlay.confirmationRequests.first { await bench.coordinator.resolveConfirmation(id: question.id, approved: true) }
        #expect(await bench.runs(), "the button still answers")
        await turn.value
        await bench.coordinator.stop()
        #expect(SpokenMessages.howToConfirm(shortcut: nil, saying: "pode", preferredLanguages: ["pt-BR"]) == "Para confirmar, clique no botão")
        #expect(SpokenMessages.howToConfirm(shortcut: nil, saying: "pode", preferredLanguages: ["en-US"]) == "To confirm, click the button")
    }

    // MARK: The name in the middle

    private static let names = WakePhraseDetector(phrases: ["Versailles"])

    @Test("the name in the middle of a sentence answers nothing", arguments: [
        "eu falei que o Versailles pode", "o tratado de Versailles, sim", "não fala Versailles sim", "fala pro Versailles que pode sim",
        "a Ana disse Versailles, pode mandar", "ele perguntou se o Versailles confirma", "acho que Versailles sim",
        "o palácio de Versailles, confirmo", "I told Versailles yes", "é o Versailles, pode",
    ])
    func inTheMiddle(_ text: String) {
        if case .command(.answer) = RequestStopSpotter.reading(of: text, isFinal: true, names: Self.names) { Issue.record("\(text)") }
        #expect(Self.names.wordsAfterTheName(in: text).map(ConfirmationMatcher.isAnswer) != true)
        #expect(Self.names.evaluate(text, isFinal: true) == .noMatch, "nor does it call")
    }

    @Test("at the start, or after the end of a sentence, it does", arguments: [
        ("Versailles, pode mandar", "pode mandar"), ("Versailles sim", "sim"), ("ei Versailles, confirma", "confirma"),
        ("tá bom. Versailles, pode mandar", "pode mandar"), ("Que horas são? Versailles, não", "não"), ("ok Versailles, pode sim", "pode sim"),
        ("espera aí… Versailles, sim", "sim"), ("Beleza! Oi Versailles, sim", "sim"), ("então, Versailles, pode pagar", "pode pagar"),
        ("Versalhes, sim", "sim"),
    ])
    func atTheStart(_ text: String, _ answer: String) {
        #expect(RequestStopSpotter.reading(of: text, isFinal: true, names: Self.names) == .command(.answer(answer)))
    }
}
