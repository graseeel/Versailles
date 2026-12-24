import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// What was asked and done on a bank's page is as private as what was answered there, and the next request would take both
/// to the model.
@Suite("What was done on a page of money is not kept", .timeLimit(.minutes(1)))
struct MoneyPageMemoryTests {
    private struct Flows: StepGateContextEnrichmentProvider {
        let flows: Set<SensitiveFlow>
        var hinted: Set<SensitiveFlow> = []
        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
            var page = StepGateContextEnrichment(sensitiveFlows: flows)
            page.hintedFlows = hinted
            return page
        }
    }

    private func kept(on flows: Set<SensitiveFlow>, hinted: Set<SensitiveFlow> = []) async -> [String] {
        let recent = RecentRequest(), time = ManualTimeSource()
        let press = LoopTestFixtures.step(.performElementAction(LoopTestFixtures.buttonE1.id, name: "AXPress"), origin: .fastPath)
        let coordinator = SessionCoordinator(
            dependencies: SessionCoordinator.Dependencies(
                router: FakeTurnRouter { _, _ in .local(steps: [press]) }, gate: FakeStepGate(), executor: FakeStepExecutor(),
                observer: FakeObserver(), voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus(),
                gateContextEnrichmentProvider: Flows(flows: flows, hinted: hinted), recentRequest: recent),
            configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120)), timeSource: time.source)
        await coordinator.runTurn(transcript: LoopTestFixtures.asked("Clica em enviar 350 para a Lia"))
        return recent.conversation.exchanges(now: time.source.now()).map(\.said)
    }

    @Test(arguments: [SensitiveFlow.banking, .checkout])
    func onAPageOfMoneyItIsNot(_ flow: SensitiveFlow) async {
        let said = await kept(on: [flow])
        #expect(said.isEmpty)
    }

    @Test func onAnyOtherPageItIs() async {
        let said = await kept(on: [])
        #expect(said == ["Clica em enviar 350 para a Lia"])
    }

    /// A word in the name of the page is for the gate to ask about, and shows no payment.
    @Test func onAPageOnlyNamedLikeOneItIsToo() async {
        let said = await kept(on: [.checkout], hinted: [.checkout])
        #expect(said == ["Clica em enviar 350 para a Lia"])
        let atABank = await kept(on: [.banking, .checkout], hinted: [.checkout])
        #expect(atABank.isEmpty)
    }

    // MARK: - Without another look

    /// Says what each look at the page finds, the last one for good, once the latch opens.
    private actor Looks: StepGateContextEnrichmentProvider {
        private var pages: [Set<SensitiveFlow>]
        private let latch: LoopLatch?
        private(set) var count = 0

        init(_ pages: [Set<SensitiveFlow>], heldBy latch: LoopLatch? = nil) { (self.pages, self.latch) = (pages, latch) }

        func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
            count += 1
            let flows = pages.count > 1 ? pages.removeFirst() : pages.first ?? []
            await latch?.enterAndWait()
            return StepGateContextEnrichment(sensitiveFlows: flows)
        }
    }

    private static func press() -> ActionStep { LoopTestFixtures.step(.performElementAction(LoopTestFixtures.buttonE1.id, name: "AXPress"), origin: .fastPath) }

    private struct Session {
        let recent = RecentRequest(), time = ManualTimeSource()
        let coordinator: SessionCoordinator
        var said: [String] { recent.conversation.exchanges(now: time.source.now()).map(\.said) }

        init(_ looks: Looks, steps: [ActionStep], reply: String? = nil) {
            coordinator = SessionCoordinator(
                dependencies: SessionCoordinator.Dependencies(
                    router: FakeTurnRouter { _, _ in .local(steps: steps, spokenReply: reply) }, gate: FakeStepGate(), executor: FakeStepExecutor(),
                    observer: FakeObserver(), voice: FakeVoiceIO(), overlay: LoopFakeOverlay(), journal: ActionJournal(), eventBus: EventBus(),
                    gateContextEnrichmentProvider: looks, recentRequest: recent),
                configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120)), timeSource: time.source)
        }
    }

    /// The gate looked at the page for each step, and the end of the turn costs nothing more.
    @Test func whatTheGateSawIsNotLookedAtAgain() async {
        for pages in [[Set<SensitiveFlow>()], [[.banking]]] {
            let looks = Looks(pages), session = Session(looks, steps: [Self.press()])
            await session.coordinator.runTurn(transcript: LoopTestFixtures.asked("Clica em enviar 350 para a Lia"))
            #expect(await looks.count == 1)
            #expect(await session.coordinator.lateLook == nil)
        }
    }

    @Test(arguments: [[Set<SensitiveFlow>([.banking]), []], [[], [.checkout]]])
    func oneStepThereIsEnough(_ pages: [Set<SensitiveFlow>]) async {
        let session = Session(Looks(pages), steps: [Self.press(), Self.press()])
        session.recent.conversation.note(.init(said: "Quanto custa a casa?", outcome: .notDone), at: session.time.source.now())
        await session.coordinator.runTurn(transcript: LoopTestFixtures.asked("Clica em enviar 350 para a Lia"))
        #expect(session.said.isEmpty, "what comes next must not go on from something older either")
    }

    // MARK: - What came to nothing

    @Test(arguments: [SensitiveFlow.banking, .checkout])
    func whatWasAskedThereAndNotDoneIsNotKept(_ flow: SensitiveFlow) async {
        let looks = Looks([[flow]]), session = Session(looks, steps: [], reply: "Não achei esse botão.")
        await session.coordinator.runTurn(transcript: LoopTestFixtures.asked("Paga 350 para a Lia"))
        await session.coordinator.lateLook?.value
        #expect(session.said.isEmpty)
        #expect(await looks.count == 1)
    }

    /// No step made the gate look, so the page is looked at then, and the turn is over before the answer.
    @Test func theEndDoesNotWaitForThatLook() async {
        let latch = LoopLatch(), session = Session(Looks([[]], heldBy: latch), steps: [], reply: "Não achei esse botão.")
        await session.coordinator.runTurn(transcript: LoopTestFixtures.asked("Paga 350 para a Lia"))
        #expect(await session.coordinator.state == .idle)
        #expect(session.said.isEmpty, "not kept while nobody knows")
        await latch.open()
        await session.coordinator.lateLook?.value
        #expect(session.said == ["Paga 350 para a Lia"])
    }

    /// The next turn may end before that look does, and what follows goes on from the last one.
    @Test func whatCameAfterStaysTheLast() {
        let conversation = RecentConversation(), now = ContinuousClock.now
        conversation.note(.init(said: "Abre as notas", outcome: .did(["open \"Notas\""])), at: now + .seconds(1))
        conversation.note(.init(said: "Paga 350 para a Lia", outcome: .notDone), at: now)
        #expect(conversation.exchanges(now: now + .seconds(1)).map(\.said) == ["Abre as notas"])
    }

    /// The screen was locked, or the conversation ended, while the page was looked at.
    @Test func whatWasForgottenMeanwhileStaysForgotten() async {
        let latch = LoopLatch(), session = Session(Looks([[]], heldBy: latch), steps: [], reply: "Não achei esse botão.")
        await session.coordinator.runTurn(transcript: LoopTestFixtures.asked("Paga 350 para a Lia"))
        session.recent.conversation.forget()
        await latch.open()
        await session.coordinator.lateLook?.value
        #expect(session.said.isEmpty)
    }

    /// The next request passed by a private place while the page of this one was still being looked at. What is said after it is kept.
    @Test func whatAPrivatePlaceTookMeanwhileStaysForgotten() async {
        let latch = LoopLatch(), session = Session(Looks([[]], heldBy: latch), steps: [], reply: "Não achei esse botão."), conversation = session.recent.conversation
        await session.coordinator.runTurn(transcript: LoopTestFixtures.asked("Paga 350 para a Lia"))
        let begun = conversation.timesForgotten
        conversation.forgetExchanges()
        await latch.open()
        await session.coordinator.lateLook?.value
        #expect(session.said.isEmpty)
        conversation.note(.init(said: "Abre as notas", outcome: .did(["open \"Notas\""])), at: session.time.source.now(), begun: begun)
        #expect(session.said == ["Abre as notas"], "a request that still ran then ends later")
    }
}
