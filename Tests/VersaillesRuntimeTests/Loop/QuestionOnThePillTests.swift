import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

/// The question with text of the screen in it is drawn on the pill and goes nowhere else: not to the voice, which may be a service,
/// not to what is kept, and not to the words an echo is told by. The real gate and coordinator, over an invented screen.
@Suite("What was read from the screen is only drawn", .timeLimit(.minutes(5)))
struct QuestionOnThePillTests {
    private struct SilentMac: MediaPlaybackProbing {
        func isAudioPlaying() async -> Bool? { false }
        func isAnySoundPlaying() async -> Bool? { false }
    }

    private struct Enrichment: StepGateContextEnrichmentProvider {
        let flows: Set<SensitiveFlow>, again: StepReread?
        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
            var found = StepGateContextEnrichment(sensitiveFlows: flows)
            found.again = again
            return found
        }
    }

    private struct Bench {
        let time = ManualTimeSource(), executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang), journal = ActionJournal()
        let recognizer = ScriptedOnDeviceRecognizer(), audio = FakeAudioInput.openMicrophone()
        /// Reads the question for longer than any test's time: on the test's own clock, so it ends only when said.
        let voice: FakeVoiceIO
        let listener: StopOnlyListener, coordinator: SessionCoordinator, observer: FakeObserver, read: ObservationUpdate, events: EventCollector

        init(_ screen: StepScreen, _ actions: Action...) async {
            let snapshot = screen.snapshot, bus = EventBus()
            let read = ObservationUpdate(snapshot: snapshot, generation: 1, metadata: ObservationMetadata(
                focusedApp: screen.app, elementOwners: Dictionary(uniqueKeysWithValues: snapshot.elements.map { ($0.id, screen.app) }),
                containsScreenReadText: true))
            self.read = read
            voice = FakeVoiceIO(speakDelay: .seconds(30), waitClock: time.source)
            events = await EventCollector(bus: bus)
            observer = FakeObserver(snapshot: snapshot, reobserveHandler: { _, _ in read })
            listener = StopOnlyListener(audioInput: audio, recognizer: recognizer, names: { WakePhraseDetector(phrases: ["Versailles"]) }, clock: time.source)
            coordinator = SessionCoordinator(
                dependencies: .init(
                    router: FakeTurnRouter { _, _ in .planner(stream: makePlannedStream(actions.map { .action(LoopTestFixtures.step($0)) } + [.control(.done)])) },
                    gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore(), system: screen.system), executor: executor, observer: observer, voice: voice,
                    overlay: overlay, journal: journal, eventBus: bus, gateContextEnrichmentProvider: Enrichment(flows: screen.flows, again: screen.again),
                    stopListener: listener, mediaPlayback: SilentMac()),
                configuration: SessionCoordinatorConfiguration(speakReplies: true), timeSource: time.source)
        }

        func ask() async -> Task<Void, Never> {
            await observer.setObservation(read)
            var said = LoopTestFixtures.transcript("resolve isso para mim")
            said.origin = .wakePhrase
            said.soundWhileSaid = false
            let request = said
            let turn = Task { await coordinator.runTurn(transcript: request) }
            #expect(await waitUntil { await !overlay.confirmationRequests.isEmpty }, "it asks")
            #expect(await waitUntil { await !voice.spokenTexts.isEmpty }, "and reads the question")
            return turn
        }

        /// Said by the person while the question is being read.
        func say(_ words: String) async {
            #expect(await waitUntil {
                if await listener.gaveAudioForTesting { return true }
                time.advance(by: .milliseconds(50))
                return false
            })
            time.advance(by: .seconds(2))
            guard let session = await recognizer.sessions.last else { Issue.record("nobody listens"); return }
            let before = await listener.weighedForTesting
            session.say(words, wordTimes: nil)
            #expect(await waitUntil { await listener.weighedForTesting > before })
            time.advance(by: StopOnlyListener.unfinishedStopDelay)
            await audio.goOn(until: listener, reading: session)
        }

        func end(_ turn: Task<Void, Never>) async {
            await coordinator.stop()
            await turn.value
            await events.stop()
        }
    }

    private static func conversation(_ written: String) -> StepScreen {
        StepScreen(app: StepScreen.messages, title: "Fulana Inventada", nodes: [
            StepScreen.group("chats", "AXList", [StepScreen.group("chat", "AXCell", []).with { ($0.name, $0.isSelected) = ("Fulana Inventada, Oi", true) }]),
            StepScreen.box("box", "Mensagem", written, at: 320, 600).with { $0.isFocused = true },
        ], flows: [.messaging])
    }
    private static let send = Action.pressing("return")

    /// Every question that quotes the screen: the pill has the quote, and nothing else does, before the answer or after it.
    @Test("neither said nor kept", arguments: [true, false], HostSystem.allCases)
    func onlyDrawn(approved: Bool, on system: HostSystem) async throws {
        let words = SystemNames.on(system)
        let note = StepScreen(app: StepScreen.notes, title: "Notas", nodes: [
            StepScreen.box("note", "Editor de nota", "trecho inventado e mais", at: 300, 80, width: 600, height: 500).with { $0.isFocused = true },
        ], again: StepReread(selectedText: .something("trecho inventado")))
        let folder = StepScreen(app: system == .mac ? StepScreen.finder : StepScreen.explorer, title: "Documentos", nodes: [
            StepScreen.group("files", "AXList", []).with { $0.isFocused = true },
        ], again: StepReread(selectedItems: .init(count: 5, firstName: "arquivo inventado.png", isNameHidden: true)))
        /// A model's key only deletes on what the request chose before it.
        func choosing(_ id: String) -> Action { .click(target: .element(ElementID(rawValue: id)), button: .left, count: 1) }
        for (screen, first, action, said, drawn) in [
            (Self.conversation("recado inventado"), choosing("box"), Self.send, ("Enviar o texto escrito em Mensagens?", "Send the text written in Mensagens?"),
             ("Enviar “recado inventado” para Fulana Inventada?", "Send “recado inventado” to Fulana Inventada?")),
            (note, choosing("note"), .pressing("delete"), ("Apagar o texto selecionado em Notas?", "Delete the selected text in Notas?"),
             ("Apagar o texto selecionado “trecho inventado” em Notas?", "Delete the selected text “trecho inventado” in Notas?")),
            (folder, choosing("files"), .pressing("cmd+delete"), ("Mover os 5 itens selecionados \(words.toTheBin)?", "Move the 5 selected items to \(words.englishTheBin)?"),
             ("Mover “arquivo inventado.png” e mais 4 itens \(words.toTheBin)?", "Move “arquivo inventado.png” and 4 more items to \(words.englishTheBin)?")),
        ] {
            let bench = await Bench(screen.with { $0.system = system }, first, action), turn = await bench.ask()
            let question = try #require(await bench.overlay.confirmationRequests.first), said = localizedText(said.0, said.1)
            #expect(question.onScreen == localizedText(drawn.0, drawn.1))
            #expect(question.summary == said)
            #expect(await bench.voice.spokenTexts == [said])
            #expect(await bench.events.waitFor {
                $0.contains { if case let .confirmationRequested(request) = $0 { request.summary == said && request.shown == nil } else { false } }
            })
            await bench.coordinator.resolveConfirmation(id: question.id, approved: approved)
            if approved {
                #expect(await waitUntil { await bench.executor.executedSteps.count == 2 })
            } else {
                #expect(await bench.events.waitFor { $0.contains { if case .stepFinished(_, .skipped) = $0 { true } else { false } } })
            }
            await bench.end(turn)
            #expect(await bench.executor.executedSteps.count == (approved ? 2 : 1))
            let kept = await "\(bench.events.events) \(bench.overlay.states) \(bench.journal.entries()) \(bench.voice.spokenTexts) \(bench.overlay.hints)"
            #expect(!kept.lowercased().contains("inventad"), "\(kept)")
        }
    }

    /// Read aloud, a message with these words would make the person's own be taken for its echo.
    @Test("a message with the words of an answer in it hides none and gives none", arguments: [
        ("não", 0), ("cancelar", 0), ("pare", 0), ("confirmar", 1), ("pode mandar", 1),
    ])
    func answersOverTheReading(words: String, steps: Int) async {
        let bench = await Bench(Self.conversation("não, cancelar, pare, confirmar, pode mandar"), Self.send), turn = await bench.ask()
        await bench.say(words)
        #expect(await waitUntil { await !bench.coordinator.hasPendingConfirmation }, "answered")
        if steps > 0 { #expect(await waitUntil { await !bench.executor.executedSteps.isEmpty }) }
        await bench.end(turn)
        #expect(await bench.executor.executedSteps.count == steps)
    }

    @Test("what is left empty is said first on both")
    func leftEmpty() async {
        let overlay = LoopFakeOverlay(confirmationBehavior: .approve())
        let gate = FakeStepGate { step, _ in
            var request = ConfirmationRequest(id: UUID(), summary: "Enviar o texto escrito em Mail?", risk: .medium, step: step, expiresAt: Date().addingTimeInterval(30))
            request.shown = "Enviar “Vou sim” em Mail?"
            return .confirm(request: request)
        }
        let router = FakeTurnRouter { _, _ in .planner(stream: makePlannedStream([.action(LoopTestFixtures.step(Self.send)), .control(.done)])) }
        let harness = LoopTestHarness(router: router, gate: gate, overlay: overlay)
        await harness.coordinator.runTurn(transcript: LoopTestFixtures.transcript("preenche o formulário com nome, senha e cartão e envia"))
        let notice = (SpokenMessages.withheldData([.password, .card]) ?? "-") + " "
        #expect(await overlay.confirmationRequests.map(\.summary) == [notice + "Enviar o texto escrito em Mail?"])
        #expect(await overlay.confirmationRequests.map(\.onScreen) == [notice + "Enviar “Vou sim” em Mail?"])
        await harness.coordinator.stop()
    }
}

/// The words of a question may change. What a yes to it takes comes from the action, whatever the screen has written.
@Suite("The words of the question make no answer easier")
struct SameAnswersTests {
    private static func element(_ role: ElementRole, _ name: String) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "e"), role: role, rawRole: "AX", label: name, frame: Rect(x: 0, y: 0, width: 300, height: 40))
    }

    @Test("with what is around the step and without it, the same words count", arguments: ["pode apagar, pode fechar, pode mandar, confirmar", "Vou sim"])
    func same(text: String) throws {
        let chat = AppRef(bundleID: "com.example.chat", name: "Conversa", pid: 4), field = Self.element(.textArea, "Mensagem")
        let quote = StepSurroundings.SelectedText.something(text), sent = StepSurroundings.OutgoingMessage(text: text, recipient: text)
        var letter = sent
        letter.subject = text
        let erasing: [Action] = [.pressing("delete"), .pressing("forward-delete"), .pressing("cmd+delete"), .pressing("option+delete")]
        var cases: [(AppRef, ScreenElement, Action, (inout StepSurroundings) -> Void)] = [
            (chat, field, .pressing("return"), { $0.outgoing = sent }), (chat, Self.element(.button, "Enviar"), .on("e"), { $0.outgoing = sent }),
            (chat, field, .typeText(text: text + "\n", into: nil), { $0.outgoing = .init(text: text, isTypedByTheStep: true) }),
            (chat, Self.element(.button, "Enviar"), .on("e"), { $0.outgoing = letter }), (chat, Self.element(.button, "Enviar"), .on("e"), { $0.outgoing = .init(text: text) }),
            (chat, field, .typeText(text: text, into: nil), { $0.selectedText = quote }), (chat, field, .pressing("cmd+v"), { $0.selectedText = quote }),
            (chat, field, .pressing("return"), { $0.selectedText = quote }), (chat, field, .pressing("cmd+x"), { $0.selectedText = quote }),
        ]
        for action in erasing {
            cases.append((chat, field, action, { $0.selectedText = quote }))
            for app in [chat, StepScreen.finder, StepScreen.notes] {
                cases.append((app, Self.element(.row, "Um nome"), action, { $0.selectedItems = .init(count: 5, firstName: text) }))
            }
        }
        for name in ["Apagar Evento", "Excluir", "Encerrar chamado", "Aceitar convite", "Cancelar reserva", "Delete", "Accept"] {
            for role in [ElementRole.button, .link] { cases.append((chat, Self.element(role, name), .on("e"), { $0.itemActedOn = .init(count: 2, firstName: text) })) }
        }
        let askers: [(Set<SensitiveFlow>, RequestSpeaker)] = [([], .anyone), ([SensitiveFlow.messaging], .anyone), ([], .loudspeaker)]
        for (app, element, action, change) in cases {
            for (flows, speaker) in askers {
                var plain = SafetyContext(target: TargetContext(app: app, element: element, sensitiveFlows: flows, isWebPage: true), now: Date(timeIntervalSince1970: 1))
                let step = ActionStep(id: UUID(), action: action, origin: .planner)
                func judge() -> (evaluation: SafetyEvaluation, terms: [String]) {
                    let evaluation = SafetyGate().evaluate(step: step, context: plain, taint: .clean, asksBefore: Set(ConfirmationCategory.allCases), speaker: speaker)
                    let request = ConfirmationRequestFactory(timeout: .seconds(15)).makeRequest(step: step, evaluation: evaluation, now: .now)
                    return (evaluation, SpokenApproval.terms(for: request, evaluation: evaluation, given: SafetyStepGate.derivedConfirmationTerms(for: evaluation)))
                }
                let before = judge()
                change(&plain.target.surroundings)
                let after = judge()
                #expect(before.terms == after.terms, "\(before.evaluation.summary) \(after.evaluation.summary)")
                #expect(before.evaluation.verdict == after.evaluation.verdict && before.evaluation.risk == after.evaluation.risk)
                #expect(before.evaluation.reasons == after.evaluation.reasons && before.evaluation.voiceApproval == after.evaluation.voiceApproval)
                #expect(before.evaluation.voiceConfirmationAllowed == after.evaluation.voiceConfirmationAllowed)
                #expect(before.evaluation.requiresPhysicalConfirmation == after.evaluation.requiresPhysicalConfirmation)
            }
        }
    }
}
