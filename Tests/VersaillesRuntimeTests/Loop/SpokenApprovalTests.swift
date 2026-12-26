import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Who may say "sim" to a question on the screen: whoever is known to be the person.
@Suite("A spoken yes counts only from the person", .timeLimit(.minutes(5)))
struct SpokenApprovalTests {
    private final class Playback: MediaPlaybackProbing, @unchecked Sendable {
        private let lock = NSLock()
        private var playing: Bool?
        private var heard = 0
        init(_ playing: Bool?) { self.playing = playing }
        func play(_ now: Bool?) { lock.withLock { playing = now } }
        /// How many looks found sound.
        var timesHeard: Int { lock.withLock { heard } }
        func isAudioPlaying() async -> Bool? { lock.withLock { playing } }
        func isAnySoundPlaying() async -> Bool? {
            lock.withLock {
                if playing == true { heard += 1 }
                return playing
            }
        }
    }

    /// What the coordinator wrote in its diagnostics.
    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func append(_ line: String) { lock.withLock { lines.append(line) } }
        var setAnAnswerAside: Bool { lock.withLock { lines.contains { $0.hasPrefix("confirmation answer ignored") } } }
    }

    /// The real router and the real gate, with one button on the screen.
    private struct Bench {
        let coordinator: SessionCoordinator
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang), listener = FakeStopListener()
        let playback: Playback
        /// The question waits for its answer on this time, which no test moves that far: a slow machine cannot end it.
        private let time = ManualTimeSource()
        private let lines = Lines()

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
            // The question also carries its deadline as a date: far enough that no wait before it is shown reaches it.
            let gate = SafetyStepGate(confirmationTimeout: .seconds(3_600), preferencesStore: InMemoryConfirmationPreferencesStore())
            coordinator = SessionCoordinator(dependencies: SessionCoordinator.Dependencies(
                router: TurnRouterEngine(), gate: gate, executor: executor,
                observer: observer, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(),
                diagnostics: { [lines] in lines.append($0) }, stopListener: listener, mediaPlayback: playback),
                timeSource: time.source)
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
            // The stop-only microphone opens a moment into a request: on the test's time, that moment is let pass.
            time.advance(by: SessionCoordinator.requestStopDelay)
            return turn
        }

        /// What became of the one answer given: true once its step ran, false once the coordinator said it set the
        /// answer aside, the question still there. Neither is guessed from how long it took.
        func runs() async -> Bool {
            #expect(await waitUntil { await !executor.executedSteps.isEmpty || lines.setAnAnswerAside }, "the answer was dealt with")
            if await executor.executedSteps.isEmpty { #expect(await coordinator.state == .awaitingConfirmation, "the question stays") }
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

    @Test("without the name, the button's word or the act approves in silence; a yes alone does not, nor anything over sound", arguments: [
        (nil as ConversationSound?, "pode mandar", true), (nil, "confirmar", true), (nil, "sim", false),
        (.silence, "pode mandar", true), (.silence, "confirmar", true), (.silence, "confirm", true), (.silence, "sim", false), (.silence, "ok", false),
        (.playing, "pode mandar", false), (.playing, "confirmar", false),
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

    // MARK: A question is no answer

    @Test("somebody else's question answers nothing in an open microphone, and leaves the question there", arguments: [
        "Confirma?", "Pode mandar?", "confirmar?", "Pode confirmar?", "Confirm?", "Yes, send?", "Confirma?!", "Confirma ?", "Confirma\u{FF1F}",
    ])
    func aQuestionIsNoAnswer(words: String) async {
        for conversation in [nil, ConversationSound.silence] {
            let bench = await Bench("Enviar", playing: false)
            let turn = await bench.ask("Enviar", sound: false)
            var answer = bench.said(words, .openMicrophone)
            answer.conversation = conversation
            await bench.coordinator.handleTranscript(answer)
            #expect(await !bench.runs(), "\(words)")
            #expect(await bench.coordinator.state == .awaitingConfirmation, "\(words)")
            await bench.coordinator.stop()
            await turn.value
        }
        #expect(!ConfirmationMatcher.isAnswerAlone(words))
        if case .answer = RequestStopSpotter.reading(of: words, isFinal: true, names: Self.names, question: ExpectedAnswer()) { Issue.record("\(words)") }
        let aloud = ExpectedAnswer(aloud: "Clicar no botão Enviar?")
        if case .answer = RequestStopSpotter.reading(of: "Clicar no botão enviar. \(words)", isFinal: true, names: Self.names, question: aloud) {
            Issue.record("\(words), after the question read out")
        }
    }

    @Test("the same words with no question mark answer, also after somebody else's question", arguments: [
        ("Confirma.", "Confirma"), ("Confirmar", "Confirmar"), ("pode mandar", "pode mandar"), ("Confirm!", "Confirm"),
    ])
    func withNoQuestionMark(said: String, answer: String) {
        #expect(ConfirmationMatcher.isAnswerAlone(said))
        for (text, pauses) in [(said, Set<Int>()), ("Posso mandar? \(said)", [2])] {
            guard case let .answer(heard, isOver: true) = RequestStopSpotter.reading(
                of: text, isFinal: true, names: Self.names, pauses: pauses, question: ExpectedAnswer()) else {
                Issue.record("\(text)")
                continue
            }
            #expect(heard.words == answer && !heard.isByName)
        }
    }

    @Test("after the name, or with the shortcut held, a question mark changes nothing", arguments: ["Confirma?", "Pode mandar?", "Confirm?", "Yes, send?"])
    func toTheApp(words: String) async {
        for way in Way.allCases {
            #expect(await Self.answers("Enviar", words, requestOver: false, answerOver: false, way), "\(words), \(way)")
        }
        guard case let .answer(heard, isOver: true) = RequestStopSpotter.reading(
            of: "Versailles, \(words)", isFinal: true, names: Self.names, question: ExpectedAnswer()) else {
            Issue.record("\(words)")
            return
        }
        #expect(heard.isByName)
        for origin in [RequestOrigin.shortcut, .typed] {
            let bench = await Bench("Enviar", playing: true)
            let turn = await bench.ask("Enviar", sound: true)
            await bench.coordinator.handleTranscript(bench.said(words, origin))
            #expect(await bench.runs(), "\(words), \(origin)")
            await bench.coordinator.stop()
            await turn.value
        }
    }

    @Test("a refusal still counts with a question mark: nothing is done", arguments: ["Não?", "Cancela?", "Cancel?"])
    func aRefusalThatAsks(words: String) async {
        let bench = await Bench("Enviar", playing: false)
        let turn = await bench.ask("Enviar", sound: false)
        await bench.coordinator.handleTranscript(bench.said(words, .openMicrophone))
        await turn.value
        #expect(await bench.executor.executedSteps.isEmpty)
        await bench.coordinator.stop()
    }

    private static func question(_ summary: String, _ action: String = "press return") -> ConfirmationRequest {
        ConfirmationRequest(id: UUID(), summary: summary, risk: .medium, step: LoopTestFixtures.step(Action(line: action)!),
                            expiresAt: Date().addingTimeInterval(60))
    }

    private static func evaluation(
        _ reasons: [SafetyReason], _ risk: RiskLevel = .medium, _ approval: VoiceApproval? = nil
    ) -> SafetyEvaluation {
        SafetyEvaluation(verdict: .confirm, risk: risk, reasons: reasons, summary: "?", requiresPhysicalConfirmation: false,
                         voiceConfirmationAllowed: true, sessionRememberAllowed: false, voiceApproval: approval)
    }

    @Test("without the name, a yes alone approves nothing; the button's word approves what is sent or closed", arguments: [
        ([SafetyReason.send], ["enviar"], "sim", false), ([.send], ["enviar"], "pode mandar", true),
        ([.payment], ["pagar"], "pode", false), ([.payment], ["pagar"], "pode comprar", false),
        ([.possibleDataLoss], ["apagar"], "sim", false), ([.possibleDataLoss], ["apagar"], "pode excluir", false),
        ([.possibleDataLoss], ["fechar"], "sim", false), ([.possibleDataLoss], ["fechar"], "pode fechar", true),
        ([.possibleDataLoss], [], "sim", false), ([.sensitiveFlow], [], "sim", false), ([.systemSettings], [], "sim", false),
        ([.send], ["enviar"], "confirmar", true), ([.payment], ["pagar"], "pode confirmar", false), ([.possibleDataLoss], ["fechar"], "confirm", true),
        ([.systemSettings], [], "confirmo", false), ([.unknownTarget], [], "confirmo", true), ([.permanentDelete], ["apagar"], "confirmar", false),
        ([.catastrophicDestruction], [], "confirmar", false),
        ([.permanentDelete], ["apagar"], "pode apagar", false), ([.grantOrApprove], [], "sim", false),
        ([.possibleDataLoss, .sensitiveFlow], ["fechar"], "sim", false),
    ])
    func whatAYesAloneApproves(reasons: [SafetyReason], terms: [String], words: String, counts: Bool) {
        // The gate tells a closing from a deletion by the button.
        let evaluation = Self.evaluation(reasons, .medium, terms == ["fechar"] ? .alone : nil)
        func says(_ inSilence: Bool, _ speaker: RequestSpeaker, inTheRoom: Bool = false) -> Bool {
            SpokenApproval.counts(.openMicrophone, inSilence: inSilence, inTheRoom: inTheRoom, requestedBy: speaker, evaluation: evaluation, words: words)
                && ConfirmationMatcher.classify(words, evaluation: evaluation, voiceAllowed: true, expectedTerms: terms) == .approve
        }
        #expect(says(true, .person) == counts)
        #expect(!says(false, .person) && !says(true, .loudspeaker))
        #expect(says(false, .person, inTheRoom: true) == counts && says(false, .loudspeaker, inTheRoom: true) == counts)
        #expect(!SpokenApproval.counts(.openMicrophone, inSilence: true, requestedBy: .person, evaluation: nil, words: words))
    }

    @Test("the button's word approves what the hand has not to, and says so on the pill")
    func theButtonsWord() {
        let send = Self.evaluation([.send], .high)
        #if os(Windows)
        let saidMoreWays = ["Sim, sim, confirmo.", "Confirmo! Confirmo!", "Sim, eu confirmo."]
        #else
        let saidMoreWays: [String] = []
        #endif
        for words in ["confirmar", "Confirma.", "confirmo", "pode confirmar", "sim, confirmar", "confirm", "Yes, confirm."] + saidMoreWays {
            #expect(ConfirmationMatcher.isAnswer(words), "\(words)")
            #expect(ConfirmationMatcher.classify(words, evaluation: send, voiceAllowed: true, expectedTerms: ["enviar"]) == .approve, "\(words)")
            #expect(ConfirmationMatcher.classify(words, evaluation: send, voiceAllowed: false, expectedTerms: ["enviar"]) != .approve, "\(words)")
        }
        // Whose word it was is another question: the shortcut's approves these, a voice alone does not.
        let passwords = Self.evaluation([.passwordManager], .high), erasing = Self.evaluation([.permanentDelete], .high)
        #expect(ConfirmationMatcher.classify("confirmar", evaluation: passwords, voiceAllowed: true, expectedTerms: []) == .approve)
        #expect(ConfirmationMatcher.classify("confirmar", evaluation: erasing, voiceAllowed: true, expectedTerms: ["apagar"]) != .approve)
        #expect(!SpokenApproval.counts(.wakePhrase, inSilence: true, requestedBy: .person, evaluation: passwords, words: "confirmar"))
        var byHand = send
        byHand.requiresPhysicalConfirmation = true
        #expect(ConfirmationMatcher.classify("confirmar", evaluation: byHand, voiceAllowed: true, expectedTerms: ["enviar"]) != .approve)
        #expect(SpokenApproval.needed(byHand, voiceAllowed: true) == .byHand)
        #expect(SpokenApproval.needed(send, voiceAllowed: true) == .alone)
        #expect(SpokenApproval.needed(send, voiceAllowed: false) == .byHand)
        #expect(SpokenApproval.needed(Self.evaluation([.permanentDelete], .high), voiceAllowed: true) == .withTheShortcut)
    }

    @Test("the question's act comes from what it says", arguments: [
        ("Apagar a nota “Fechar contrato”?", "press return", ["apagar"]), ("Clicar no botão “Fechar” em Notas?", "press return", ["fechar"]),
        ("Encerrar o app Notas?", "press cmd+q", ["fechar"]), ("Fechar a aba em Safari?", "press cmd+w", ["fechar"]),
        ("Mover “foto.png” para o Lixo?", "press cmd+delete", ["apagar"]), ("Move “foto.png” to the Trash?", "press cmd+delete", ["apagar"]),
        ("Colar no campo “Nome” em Mail?", "press cmd+v", []), ("Apertar Delete em Notas?", "press delete", ["apagar"]),
        ("Clicar no botão “Excluir” em Mail?", "press return", ["apagar"]), ("Clicar no botão “OK”?", "press return", []),
        ("Delete the note “Shopping”?", "press return", ["apagar"]), ("Click the “Close” button in Notes?", "press return", ["fechar"]),
        ("Quit the app Notes?", "press cmd+q", ["fechar"]), ("Type a blank value in the “Name” field?", "press return", []),
    ])
    func theAct(summary: String, action: String, terms: [String]) {
        #expect(SpokenApproval.terms(for: Self.question(summary, action), evaluation: Self.evaluation([.possibleDataLoss]), given: []) == terms)
        #expect(SpokenApproval.terms(for: Self.question(summary, action), evaluation: Self.evaluation([.possibleDataLoss], .high), given: []) == [],
                "at high risk nothing opens the voice")
        #expect(SpokenApproval.terms(for: Self.question(summary, action), evaluation: Self.evaluation([.send]), given: ["enviar"]) == ["enviar"])
    }

    /// The words of the question changed; what a spoken yes needs did not.
    @Test("a key that says what it does is approved by the same voice as before", arguments: [
        ("cmd+q", "com.apple.calculator", VoiceApproval.alone, ["fechar"]), ("cmd+w", "com.apple.Notes", .alone, ["fechar"]),
        ("cmd+w", "com.apple.Safari", .alone, ["fechar"]), ("cmd+delete", "com.apple.finder", .withTheShortcut, ["apagar"]),
        ("cmd+c", "com.apple.mail", .alone, []), ("cmd+x", "com.apple.mail", .alone, []), ("cmd+v", "com.apple.mail", .alone, []),
    ])
    func theVoiceAKnownKeyNeeds(key: String, bundle: String, approval: VoiceApproval, terms: [String]) throws {
        let app = AppRef(bundleID: bundle, name: "App", pid: 9), step = LoopTestFixtures.step(try #require(Action(line: "press \(key)")))
        for element in [nil, ScreenElement(id: ElementID(rawValue: "e1"), role: .row, rawRole: "AXRow", label: "foto", app: app)] {
            let context = SafetyContext(target: TargetContext(app: app, element: element), now: .now)
            var evaluation = SafetyGate().evaluate(step: step, context: context, taint: .clean)
            if key == "cmd+x", element != nil {
                // Cutting from a known target asks nothing, so there is no question for a voice to answer.
                #expect(evaluation.verdict == .allow && evaluation.voiceApproval == .byHand)
            } else {
                // With no known target Cmd+X asks too.
                #expect(evaluation.verdict == .confirm && evaluation.voiceApproval == approval, "\(key), target known: \(element != nil)")
            }
            evaluation.reasons = [.possibleDataLoss]
            evaluation.risk = .medium
            for language in ["pt-BR", "en-US"] {
                let summary = ConfirmationQuestion.text(for: step.action, context: context, preferredLanguages: [language])
                let request = ConfirmationRequest(id: UUID(), summary: summary, risk: .medium, step: step, expiresAt: .now)
                #expect(SpokenApproval.terms(for: request, evaluation: evaluation, given: []) == terms, "\(summary)")
                // Heard back, a question is known by three of its words: with only two, any two would do.
                #expect(WakeText.tokens(in: summary).count >= 3, "\(summary)")
            }
        }
    }

    @Test("the hint only says words that approve", arguments: [
        ([SafetyReason.send], ["enviar"], RiskLevel.high, "pode mandar" as String?, "yes, send" as String?),
        ([.payment], ["pagar"], .high, "pode pagar", "yes, pay"), ([.permanentDelete], ["apagar"], .high, "pode apagar", "yes, delete"),
        ([.possibleDataLoss], ["fechar"], .medium, "pode fechar", "yes, close"), ([.systemSettings], [], .medium, "confirmar", "confirm"),
        ([.send, .payment], ["enviar", "pagar"], .high, "confirmar", "confirm"), ([.passwordManager], [], .high, "confirmar", "confirm"),
        ([.shellWrite], ["comando"], .high, "confirmar", "confirm"), ([.sharing], ["compartilhar"], .high, "confirmar", "confirm"),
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

    @Test("with the question on the screen, \"cancela\" stops whatever comes after it", arguments: ["cancela a reunião das três", "cancel my two o'clock with Dana"])
    func cancellingSomethingElse(words: String) async {
        for origin in [RequestOrigin.wakePhrase, .shortcut] {
            let bench = await Bench("Enviar", playing: false)
            let turn = await bench.ask("Enviar", sound: false)
            await bench.coordinator.handleTranscript(bench.said(words, origin, sound: false))
            await turn.value
            #expect(await bench.executor.executedSteps.isEmpty)
            #expect(await bench.coordinator.state != .awaitingConfirmation, "\(origin)")
            #expect(await bench.overlay.confirmationRequests.count == 1)
            await bench.coordinator.stop()
        }
    }

    @Test("sound in the middle of the answer counts, even when it is over by the end")
    func soundDuringTheAnswer() async {
        let bench = await Bench("Enviar", playing: false)
        let turn = await bench.ask("Enviar", sound: false)
        #expect(await waitUntil { await bench.listener.isOpen })
        bench.playback.play(true)
        // The watch has noted the sound once it looks again: a second look starts after the first was written down.
        #expect(await waitUntil { bench.playback.timesHeard >= 2 })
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
        // Answers were set aside before this: only the step says the button's was taken.
        #expect(await waitUntil { await !bench.executor.executedSteps.isEmpty }, "the button still answers")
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
        if case .answer = RequestStopSpotter.reading(of: text, isFinal: true, names: Self.names) { Issue.record("\(text)") }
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
        guard case let .answer(heard, isOver: true) = RequestStopSpotter.reading(of: text, isFinal: true, names: Self.names) else {
            Issue.record("\(text)")
            return
        }
        #expect(heard.words == answer && heard.isByName)
        #expect(["versailles", "versalhes"].contains(WakeText.tokens(in: text)[heard.first].normalized), "it begins with the name")
    }
}
