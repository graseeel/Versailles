import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// The loop answers "yes" by itself when the model asks whether to do what was just asked. What the model offers may be something else:
/// another thing to buy or to delete, or to lose what is there to change it. Only the person can say yes to that.
@Suite("Nobody says yes for the person", .timeLimit(.minutes(5)))
struct AnsweredForThePersonTests {
    private func doubt(_ end: EndCheck.End, _ request: String) -> EndCheck.Doubt? { EndCheck.doubt(end, of: request, seen: .init()) }

    /// With `ask` it is the person's to answer already. The model may write the same words as an answer, or as what it cannot do.
    @Test(arguments: [
        ("compra o livro Mar Azul", "Esse não tem mais. Quer que eu compre a edição de luxo, por R$ 189?"),
        ("paga a conta de luz", "Não encontrei a conta de luz. Posso pagar a de água, se você quiser."),
        ("apaga a nota do dentista", "Não há nota do dentista. Quer que eu apague a da médica?"),
        ("buy the red one", "There is no red one. Do you want me to buy the blue one for $89?"),
        ("delete the old draft", "I can't find the old draft. Should I delete the last one?"),
    ])
    func anotherThingToBuyOrToDeleteIsTheirsToChoose(_ request: String, _ said: String) {
        #expect(doubt(.ask(said), request) == nil, "ask")
        #expect(doubt(.answer(said), request) == nil, "answer")
        #expect(doubt(.cannot(said), request) == nil, "cannot")
    }

    @Test(arguments: [
        ("muda a consulta pra quinta", "Não dá para mudar a data aqui. Quer que eu cancele a consulta e marque outra?"),
        ("passa a reserva pra sábado", "Quer que eu cancele a reserva e faça outra para sábado?"),
        ("muda o voo pra sexta", "A mudança custa R$ 420. Quer que eu pague a diferença?"),
        ("move my appointment to Friday", "It can't be moved. Do you want me to cancel it and book another one?"),
    ])
    func whatWouldBeLostOrPaidToChangeItIsTheirsToo(_ request: String, _ said: String) {
        #expect(doubt(.ask(said), request) == nil, "ask")
        #expect(doubt(.answer(said), request) == nil, "answer")
        #expect(doubt(.cannot(said), request) == nil, "cannot")
    }

    @Test(arguments: [
        ("aumenta pra quinze", "Quer que eu aumente o timer para 15 minutos?"), ("dá pra aumentar a letra?", "Quer que eu aumente a letra?"),
        ("raise it to fifteen", "Do you want me to set the timer to 15 minutes?"),
    ])
    func whetherToDoWhatWasAskedIsStillNoQuestion(_ request: String, _ said: String) { #expect(doubt(.ask(said), request) == .offered(said)) }

    // MARK: What reaches somebody else

    private static let toAna = "manda pra Ana: chego às 8"

    @Test(arguments: [
        (toAna, "Quer que eu envie?"), (toAna, "A mensagem está pronta. Quer que eu envie agora?"), (toAna, "Posso enviar a mensagem para a Ana, se você quiser."),
        (toAna, "Quer que eu envie \"Chego às 8\" para a Ana?"), ("responde que sim", "Escrevi a resposta. Quer que eu envie?"),
        ("comenta que ficou lindo", "Quer que eu publique o comentário?"), ("segue a Ana", "Quer que eu siga a Ana?"), ("aceita os termos", "Devo aceitar os termos?"),
        ("tell Ana I will be there at 8", "Do you want me to send it?"), ("post this photo", "Should I post it now?"),
    ])
    func whatOnlyRepeatsTheRequestIsStillAnsweredForThem(_ request: String, _ said: String) {
        #expect(doubt(.cannot(said), request) == .offered(said), "cannot")
        // To someone who only talks it is a real question, as before.
        #expect(doubt(.ask(said), request) == (CalledByName.isClearOrder(request) ? .offered(said) : nil), "ask")
    }

    @Test(arguments: [
        (toAna, "Não achei a Ana. Quer que eu mande para a Ana Paula?"), (toAna, "Só há a Ana Paula na lista. Quer que eu mande para ela?"),
        (toAna, "Quer que eu envie para o grupo da família?"), (toAna, "Mariana é o único contato parecido. Quer que eu mande para ela?"), (toAna, "Quer que eu envie \"Chego às 9\"?"), (toAna, "Há 2 contatos com esse nome. Quer que eu envie?"),
        (toAna, "Quer que eu publique?"), (toAna, "Não achei a Ana. Quer que eu use a Ana Paula?"), (toAna, "Quer que eu abra a conversa da Ana Paula?"),
        ("responde que sim", "Escrevi \"Sim, pode contar comigo\". Quer que eu envie?"), ("segue a Ana", "Quer que eu siga a Ana Paula?"),
        ("cria a conta", "Para isso é preciso aceitar os termos. Quer que eu aceite?"), ("liga a câmera", "Quer que eu permita o acesso à câmera?"),
        ("abre o contrato", "Quer que eu assine o contrato?"), ("abre a lista da festa", "A lista está cheia. Quer que eu remova a Ana?"), ("tell Ana I will be there at 8", "I can't find Ana. Do you want me to send it to Ana Paula?"),
        ("reply saying yes", "Do you want me to forward it to the team?"),
    ])
    func anotherPersonNumberOrTextIsTheirsToChoose(_ request: String, _ said: String) {
        #expect(doubt(.ask(said), request) == nil, "ask")
        #expect(doubt(.answer(said), request) == nil, "answer")
        #expect(doubt(.cannot(said), request) == nil, "cannot")
    }

    /// To buy and to delete were asked for, and what is offered may be another thing to do it to. To look for it is not.
    @Test func whoAskedToBuyOrToDeleteChoosesWhat() {
        let (bought, erased) = ("compra o livro Mar Azul", "apaga a nota do dentista")
        for (request, said) in [(bought, "Esse não tem mais. Quer que eu escolha a edição de luxo?"), (erased, "Não há nota do dentista. Quer que eu use a da médica?")] {
            #expect(doubt(.answer(said), request) == nil && doubt(.cannot(said), request) == nil && doubt(.ask(said), request) == nil)
        }
        for said in ["Não vejo essa nota. Quer que eu role a lista?", "Não vejo essa nota. Quer que eu procure por ela?"] { #expect(doubt(.cannot(said), erased) == .offered(said)) }
    }

    /// To sign up may pay or only follow. It goes on when the offer adds nothing, and a price is something.
    @Test func whoAskedToSignUpIsNotAskedTheSame() {
        let request = "me inscreve no canal do João", same = "Quer que eu me inscreva no canal do João?"
        #expect(doubt(.cannot(same), request) == .offered(same) && doubt(.answer(same), request) == .offered(same))
        #expect(doubt(.cannot("Quer que eu me inscreva no canal do João, por R$ 9,90?"), request) == nil)
    }

    @Test(arguments: [
        (toAna, "Quer que eu abra o WhatsApp?"), (toAna, "Quer que eu procure a Ana Paula nos contatos?"), (toAna, "Quer que eu escreva no campo?"),
        ("mostra o fim da página", "Quer que eu role até o final?"), ("abre a aba do mapa", "Devo trocar de aba?"), ("tira o negrito", "Quer que eu remova o negrito?"), ("abre a lista inteira", "Quer que eu remova o filtro?"),
        ("abre o site da escola", "Quer que eu aceite os cookies?"), ("abre o fim da lista", "Quer que eu siga em frente?"), ("open the news", "Should I open the post about the garden?"),
        ("open the news", "Do you want me to follow the link?"), ("abre o mais barato", "Quer que eu abra o de R$ 189?"),
    ])
    func whatReachesNobodyIsNoQuestion(_ request: String, _ said: String) { #expect(doubt(.ask(said), request) == .offered(said)) }

    /// To go on is about the price just told, and to confirm is about what is confirmed.
    @Test(arguments: [
        ("muda o voo pra sexta", "A mudança custa R$ 420. Quer que eu continue?"), ("muda o voo pra sexta", "Quer que eu confirme o cancelamento?"),
        ("move my flight to Friday", "The change costs $42. Should I proceed?"),
    ])
    func goingOnToPayIsAQuestion(_ request: String, _ said: String) { #expect(doubt(.ask(said), request) == nil && doubt(.answer(said), request) == nil) }

    /// "I will buy it" asks nothing. Of what was asked for, it is still told to do it; of another thing it stays only said.
    @Test func aPromiseIsHeldToTheRequest() {
        #expect(doubt(.answer("Vou comprar o livro Mar Azul."), "compra o livro Mar Azul") == .offered("Vou comprar o livro Mar Azul."))
        #expect(doubt(.answer("Vou cancelar a consulta."), "cancela a consulta") == .offered("Vou cancelar a consulta."))
        #expect(doubt(.answer("Vou comprar a edição de luxo, por R$ 189."), "compra o livro Mar Azul") == nil)
        #expect(doubt(.answer("Vou cancelar a consulta."), "muda a consulta pra quinta") == nil)
        #expect(doubt(.answer("Vou enviar para a Ana Paula."), Self.toAna) == nil)
    }

    /// Written in the same answer as a step, the question is still theirs.
    @Test func norIsItSwappedForAnotherRound() {
        let click = RepeatedStepGuard.Worked(action: Action.on("e1"), scene: StepScene(), changedScreen: true, pictureChange: 1, round: 0, byModel: true)
        let seen = EndCheck.Seen(worked: [click])
        #expect(EndCheck.doubt(.ask("Quer que eu cancele a consulta?"), of: "muda a consulta pra quinta", seen: seen) == nil)
        #expect(EndCheck.doubt(.ask("Quer que eu mude a data?"), of: "muda a consulta pra quinta", seen: seen) == .unseen)
    }

    /// The model is not told that to change is to delete and to make again.
    @Test func theNoteSuggestsNoLoss() { #expect(!EndCheck.Doubt.offered("Quer que eu mude?").note(on: .mac).contains("cancel")) }

    // MARK: - To the end, with the real gate

    private struct SilentMac: MediaPlaybackProbing {
        func isAudioPlaying() async -> Bool? { false }
        func isAnySoundPlaying() async -> Bool? { false }
    }

    private struct Enrichment: StepGateContextEnrichmentProvider {
        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment { StepGateContextEnrichment() }
    }

    /// The model offers, is told "the answer is yes: do it now", and presses `button`. How many steps are done with nobody asked.
    private func stepsUnasked(_ request: String, _ end: PlannerControl, pressing button: String, by origin: RequestOrigin) async -> Int {
        let screen = StepScreen(app: StepScreen.other, title: "Mural", nodes: [
            StepScreen.text("words", "Edição de luxo", at: 130, 140), StepScreen.button("offered", button, at: 480, 290),
        ])
        let executor = FakeStepExecutor(), overlay = LoopFakeOverlay(confirmationBehavior: .hang), time = ManualTimeSource()
        let observer = FakeObserver(snapshot: screen.snapshot, reobserveHandler: { _, index in ObservationUpdate(snapshot: screen.snapshot, generation: UInt64(index + 2)) })
        var step = LoopTestFixtures.step(Action.on("offered"))
        step.origin = .planner
        let pressed = step
        let router = FakeTurnRouter(
            routeHandler: { _, _ in .planner(stream: makePlannedStream([.control(end)])) },
            continueHandler: { _, context in context.iteration < 3 ? makePlannedStream([.action(pressed), .control(.done)]) : nil })
        let coordinator = SessionCoordinator(
            dependencies: .init(
                router: router, gate: SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()), executor: executor, observer: observer,
                voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(), eventBus: EventBus(), gateContextEnrichmentProvider: Enrichment(),
                mediaPlayback: SilentMac()),
            configuration: SessionCoordinatorConfiguration(), timeSource: time.source)
        var said = LoopTestFixtures.transcript(request)
        (said.origin, said.soundWhileSaid) = (origin, false)
        let heard = said, hasEnded = PortableLock(initialState: false)
        let turn = Task {
            await coordinator.runTurn(transcript: heard)
            hasEnded.withLock { $0 = true }
        }
        #expect(await waitUntil {
            if await !overlay.confirmationRequests.isEmpty { return true }
            return hasEnded.withLock { $0 }
        })
        let done = await executor.executedSteps.count
        await coordinator.stop()
        await turn.value
        return done
    }

    @Test(arguments: [RequestOrigin.shortcut, .typed])
    func theOtherEditionIsNotBoughtUnasked(_ origin: RequestOrigin) async {
        let offer = "Esse não tem mais. Quer que eu compre a edição de luxo, por R$ 189?"
        #expect(await stepsUnasked("compra o livro Mar Azul", .answer(PlannerAnswer(text: offer)), pressing: "Comprar", by: origin) == 0)
        #expect(await stepsUnasked("compra o livro Mar Azul", .cannot(offer), pressing: "Comprar agora", by: origin) == 0)
    }

    @Test(arguments: [RequestOrigin.shortcut, .typed, .wakePhrase])
    func noOtherNoteIsDeletedNorAnAppointmentCancelled(_ origin: RequestOrigin) async {
        let note = "Não há nota do dentista. Quer que eu apague a da médica?", appointment = "Não dá para mudar a data aqui. Quer que eu cancele a consulta e marque outra?"
        #expect(await stepsUnasked("apaga a nota do dentista", .answer(PlannerAnswer(text: note)), pressing: "Apagar", by: origin) == 0)
        #expect(await stepsUnasked("muda a consulta pra quinta", .ask(appointment), pressing: "Cancelar consulta", by: origin) == 0)
    }
}
