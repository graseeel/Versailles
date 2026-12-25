import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Courtesy is left out only to know an order that this Mac does by itself. The model, and whoever writes, get the sentence as it was said.
@Suite("What was said reaches the model whole", .timeLimit(.minutes(2)))
struct WordsAsSaidTests {
    private struct Apps: FastPathApplicationResolving {
        func resolveApplication(named spokenName: String) -> FastPathApplication? { resolveExactApplication(named: spokenName) }
        func resolveExactApplication(named spokenName: String) -> FastPathApplication? {
            ["notas", "notes"].contains(TextNormalizer.normalize(spokenName)) ? FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes") : nil
        }
    }

    private static func said(_ text: String, isFinal: Bool = true, origin: RequestOrigin = .shortcut) -> Transcript {
        var said = LoopTestFixtures.transcript(text, isFinal: isFinal)
        said.origin = origin
        return said
    }

    static let whole = [
        "Pede pra Ana me ligar quando puder", "Põe na nota: beijo, obrigado", "Bota na lista ligar pra Ana quando puder", "Apaga a frase muito obrigado", "Por gentileza, pede pra Ana me ligar quando puder",
        "Fala pra Ana que eu ligo quando der", "Convida a Lia pra almoçar, se der", "Avisa a Lia que eu chego tarde, obrigado", "Traduz pro inglês: me liga quando puder", "Se puder me manda o link", "Liga pra Ana quando puder",
        "Marca com a Lia quando der", "Pede desculpa pra Ana, por favor", "Explica essa tela, por gentileza", "Anota ligar pra Ana quando puder", "Faz um convite pro almoço, se puder",
        "Ask Ana to call me when you can", "Put this in the note: see you, thank you", "Tell Ana I'll call when I can", "Delete the phrase thank you", "If you can, send me the link", "Invite Lia for lunch if you can",
    ]
    /// What this Mac does or answers by itself, with the order alone.
    static let orders = [
        ("Por gentileza, abre o Notas", "abre o Notas"), ("Abre o Notas quando puder", "Abre o Notas"), ("Obrigado, agora fecha a aba", "agora fecha a aba"), ("Toca o segundo vídeo, por gentileza", "Toca o segundo vídeo"),
        ("Quero ver o vídeo da Lia, se puder", "Quero ver o vídeo da Lia"), ("Quanto é 15% de 80, por gentileza", "Quanto é 15% de 80"), ("Que horas são, por gentileza?", "Que horas são?"),
        ("Pesquisa receita de pão, por gentileza", "Pesquisa receita de pão"), ("Apaga esse e-mail, se puder", "Apaga esse e-mail"), ("Abre o de baixo, se puder", "Abre o de baixo"), ("Aumenta o volume, se não for incômodo", "Aumenta o volume"),
        ("Open Notes when you can", "Open Notes"), ("If you don't mind, close the tab", "close the tab"), ("Play the second video, if you can", "Play the second video"),
        ("Abre o Notas e fecha a aba, por gentileza", "Abre o Notas e fecha a aba"), ("Desfaz isso, por gentileza", "Desfaz isso"),
        // Of a text, only what comes before the order goes.
        ("Por gentileza, anota ligar pra Ana quando puder", "anota ligar pra Ana quando puder"), ("Se puder, abre o Notas e pede pra Ana me ligar quando der", "abre o Notas e pede pra Ana me ligar quando der"),
    ]

    @Test("a request for the model keeps every word, and a draft is made from the same ones", arguments: whole)
    func keepsEveryWord(_ text: String) async {
        let router = FakeTurnRouter { _, _ in .local(steps: []) }
        let harness = LoopTestHarness(router: router)
        await harness.coordinator.runTurn(transcript: Self.said(text))
        #expect(await router.routedTranscripts.map(\.text) == [text])
        #expect(FastPathEngine(appResolver: Apps()).asAnOrder(Self.said(text, isFinal: false)).text == text)
        await harness.coordinator.stop()
    }

    @Test("an order of this Mac goes without it, the same before and after it was all said", arguments: orders)
    func ordersOfThisMac(_ text: String, _ order: String) {
        let engine = FastPathEngine(appResolver: Apps())
        #expect(engine.asAnOrder(Self.said(text)).text == order)
        #expect(engine.asAnOrder(Self.said(text, isFinal: false)).text == order)
        #expect(engine.asAnOrder(Self.said(order)).text == order)
    }

    // MARK: - "Para baixo" under a question

    private typealias S = ScrollScreens
    private static func asking() -> LoopTestHarness {
        let step = LoopTestFixtures.step(.click(target: .element(ElementID(rawValue: "b")), button: .left, count: 1), risk: .medium)
        let gate = FakeStepGate { step, _ in
            if case .scroll = step.action { return .allow }
            return .confirm(request: ConfirmationRequest(id: UUID(), summary: "Confirmar ação?", risk: .medium, step: step, expiresAt: Date().addingTimeInterval(600)))
        }
        let router = FakeTurnRouter { transcript, _ in .local(steps: transcript.text == "resolve isso" ? [step] : []) }
        return LoopTestHarness(
            observer: FakeObserver(snapshot: S.snapshot([
                S.window, S.element("a", "AXScrollArea", Rect(x: 0, y: 80, width: 1200, height: 720), in: "w"), S.element("b", "AXButton", Rect(x: 20, y: 20, width: 80, height: 30), in: "w", title: "Salvar"),
            ])),
            router: router, gate: gate, overlay: LoopFakeOverlay(confirmationBehavior: .hang))
    }

    @Test("the page moves, and the question goes on waiting for its answer", arguments: [("para baixo", -400.0), ("Pra cima, por favor.", 400.0), ("a bit further down", -400.0)])
    func underAQuestion(_ text: String, _ dy: Double) async {
        let harness = Self.asking()
        let turn = Task { await harness.coordinator.runTurn(transcript: Self.said("resolve isso")) }
        #expect(await waitUntil { await harness.coordinator.hasPendingConfirmation })
        await harness.coordinator.handleTranscript(Self.said(text, origin: .wakePhrase))
        #expect(await harness.executor.executedSteps.map(\.action) == [.scroll(target: .focused, dx: 0, dy: dy)])
        #expect(await harness.coordinator.hasPendingConfirmation)
        #expect(await harness.router.routedTranscripts.map(\.text) == ["resolve isso"], "no turn of its own")
        // The answer is still for it.
        await harness.coordinator.handleTranscript(Self.said("não", origin: .wakePhrase))
        await turn.value
        #expect(await !harness.coordinator.hasPendingConfirmation)
        #expect(await harness.executor.executedSteps.count == 1)
        await harness.coordinator.stop()
    }

    @Test("a longer stop ends the question and asks for nothing", arguments: ["Cancela isso.", "cancele isso", "espere um momento", "interrompa isso, por gentileza", "interrupt that", "hold on a second"])
    func aStopOverAQuestion(_ text: String) async {
        let harness = Self.asking()
        let turn = Task { await harness.coordinator.runTurn(transcript: Self.said("resolve isso")) }
        #expect(await waitUntil { await harness.coordinator.hasPendingConfirmation })
        await harness.coordinator.runTurn(transcript: Self.said(text, origin: .wakePhrase))
        await turn.value
        #expect(await !harness.coordinator.hasPendingConfirmation)
        #expect(await harness.router.routedTranscripts.map(\.text) == ["resolve isso"], "no turn of its own")
        #expect(await harness.executor.executedSteps.isEmpty)
        await harness.coordinator.stop()
    }

    @Test("a question of the model waits too, and the answer still goes on with the request")
    func underAQuestionOfTheModel() async {
        let rounds = PlannerCalls(answers: [[.control(.ask("Qual delas?"))], [.control(.done)]])
        let router = FakeTurnRouter(
            routeHandler: { transcript, context in transcript.text == "para baixo" ? .local(steps: []) : .planner(stream: rounds.next(transcript, context)) },
            continueHandler: { transcript, context in rounds.next(transcript, context) })
        let harness = LoopTestHarness(router: router, configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120), reopenListeningOnAsk: false))
        for text in ["apaga a nota da viagem", "para baixo", "a primeira"] {
            await harness.coordinator.runTurn(transcript: Self.said(text))
            #expect(await waitUntil { await harness.coordinator.state == .idle })
        }
        #expect(await router.routedTranscripts.map(\.text) == ["apaga a nota da viagem", "para baixo"])
        #expect(rounds.calls.map(\.text) == ["apaga a nota da viagem", "apaga a nota da viagem"])
        #expect(rounds.calls.last?.note?.contains("a primeira") == true)
        await harness.coordinator.stop()
    }

    @Test("what a loudspeaker said moves nothing, and other words take its place as before")
    func nothingElseMovesIt() async {
        let harness = Self.asking()
        let turn = Task { await harness.coordinator.runTurn(transcript: Self.said("resolve isso")) }
        #expect(await waitUntil { await harness.coordinator.hasPendingConfirmation })
        var video = Self.said("para baixo", origin: .openMicrophone)
        (video.soundWhileSaid, video.measured) = (true, .loudspeaker)
        await harness.coordinator.handleTranscript(video)
        #expect(await harness.coordinator.hasPendingConfirmation)
        #expect(await harness.executor.executedSteps.isEmpty)
        await harness.coordinator.handleTranscript(Self.said("não", origin: .wakePhrase))
        await turn.value
        await harness.coordinator.stop()
    }

    @Test("\"para baixo\" stops nothing when nothing runs: the page moves")
    func withNoQuestion() async {
        let router = FakeTurnRouter { _, _ in .local(steps: []) }
        let harness = LoopTestHarness(router: router)
        for text in ["para baixo", "para cima"] { await harness.coordinator.runTurn(transcript: Self.said(text)) }
        #expect(await router.routedTranscripts.map(\.text) == ["para baixo", "para cima"])
        await harness.coordinator.stop()
    }
}
