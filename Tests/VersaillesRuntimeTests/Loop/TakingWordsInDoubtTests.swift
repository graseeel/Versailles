import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// Nobody said that these words are for the assistant, and only the model tells. Until it does nothing of them is seen or heard, and
/// whoever calls goes first.
@Suite("Words in doubt until the model takes them", .timeLimit(.minutes(1)))
struct TakingWordsInDoubtTests {
    /// A session over some words. Its model answers when the test says so.
    private final class Room: Sendable {
        let overlay = LoopFakeOverlay(), executor = FakeStepExecutor(), observer = FakeObserver(), voice = FakeVoiceIO()
        let microphone = FakeStopListener(), time = ManualTimeSource()
        let router: FakeTurnRouter, coordinator: SessionCoordinator
        let model: AsyncThrowingStream<PlannedStep, Error>.Continuation

        init(recent: RecentRequest = RecentRequest(), mayTake: (@Sendable () async -> Bool)? = nil) {
            let (answer, model) = AsyncThrowingStream.makeStream(of: PlannedStep.self)
            self.model = model
            router = FakeTurnRouter(routeHandler: { _, _ in .planner(stream: answer) })
            coordinator = SessionCoordinator(
                dependencies: .init(
                    router: router, gate: FakeStepGate(), executor: executor, observer: observer, voice: voice, overlay: overlay,
                    journal: ActionJournal(), eventBus: EventBus(), stopListener: microphone, recentRequest: recent, mayTakeWordsInDoubt: mayTake),
                configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(120)), timeSource: time.source)
        }

        /// The turn over them, once the model is asked.
        func hear(_ text: String = TakingWordsInDoubtTests.words) async -> Task<Void, Never> {
            let turn = Task { [coordinator] in await coordinator.runTurn(transcript: TakingWordsInDoubtTests.said(text)) }
            let router = router
            #expect(await waitUntil { await !router.routedTranscripts.isEmpty })
            return turn
        }

        func answer(_ steps: PlannedStep...) {
            for step in steps { model.yield(step) }
            model.finish()
        }

        /// What anybody could have seen or heard of the session.
        func signs() async -> [Int] {
            await [overlay.states.count, overlay.hideCount, overlay.answers.count, voice.spokenTexts.count, voice.stopSpeakingCount,
                   voice.stopListeningCount, microphone.openCount, microphone.closeCount]
        }
    }

    private static let words = "fecha essa janela também", none = Array(repeating: 0, count: 8)
    private static let close = PlannedStep.action(LoopTestFixtures.step(.press(try! KeyCombo(key: "w", modifiers: [.command])), origin: .planner))

    private static func said(_ text: String) -> Transcript {
        var said = LoopTestFixtures.transcript(text)
        (said.origin, said.soundWhileSaid, said.goesOn) = (.openMicrophone, false, .perhaps)
        return said
    }

    // MARK: What is seen

    @Test("the pill opens with what was said, and not before", arguments: [words, "close that window too"])
    func thePill(_ text: String) async {
        let room = Room()
        let turn = await room.hear(text)
        #expect(await room.signs() == Self.none)
        room.answer(Self.close, .control(.done))
        await turn.value
        let first = await room.overlay.states.first
        #expect(first?.0 == .thinking && first?.1 == text)
        #expect(await room.executor.executedSteps.count == 1)
    }

    @Test("turned down, they leave no sign")
    func turnedDown() async {
        let room = Room()
        let turn = await room.hear()
        room.answer(.control(.notForIt))
        await turn.value
        #expect(await room.signs() == Self.none)
        #expect(await room.executor.executedSteps.isEmpty)
    }

    /// Two microphones do not listen at once, and the one that hears the name goes on until then.
    @Test("the microphone that hears \"pare\" opens once they are a request")
    func theMicrophoneOfARequest() async {
        let room = Room()
        let turn = await room.hear()
        room.time.advance(by: .seconds(1))
        for _ in 0..<200 { await Task.yield() }
        #expect(await room.signs() == Self.none)
        room.model.yield(Self.close)
        #expect(await waitUntil { await !room.executor.executedSteps.isEmpty })
        room.time.advance(by: .seconds(1))
        #expect(await waitUntil { await room.microphone.activities == [.request] })
        room.answer(.control(.done))
        await turn.value
    }

    // MARK: Whoever calls

    @Test("somebody who calls as the model takes them goes first")
    func somebodyCalls() async {
        let asked = LoopCounter()
        let room = Room(mayTake: { await asked.count(); return false })
        let turn = await room.hear()
        #expect(await asked.value == 0)
        room.answer(Self.close, Self.close, .control(.done))
        await turn.value
        #expect(await asked.value == 1)
        #expect(await room.signs() == Self.none)
        #expect(await room.executor.executedSteps.isEmpty)
    }

    /// By then the pill, the voice and the microphone may be of whoever called, who looks at the same screen next.
    @Test("left for somebody else, they let go of the screen and touch nothing more")
    func leftForSomebodyElse() async {
        let room = Room()
        let turn = await room.hear()
        #expect(await room.observer.beginCount == 1)
        await room.coordinator.stop(quietly: true)
        #expect(await room.observer.endCount == 1)
        await turn.value
        // The panel that ran them says goodbye as it closes, and the model answers at last.
        await room.coordinator.cancelPanelSpeech()
        room.answer(Self.close, .control(.done))
        for _ in 0..<200 { await Task.yield() }
        #expect(await room.observer.endCount == 1)
        #expect(await room.signs() == Self.none)
        #expect(await room.executor.executedSteps.isEmpty)
    }

    @Test("over by themselves, they have let go of the screen when the session has ended")
    func overByThemselves() async {
        let room = Room(), letting = LoopLatch()
        await room.observer.holdEnd(on: letting)
        let turn = await room.hear()
        room.answer(.control(.notForIt))
        await turn.value
        #expect(await letting.waitUntilEntered())
        let ending = Task {
            await room.coordinator.stop(quietly: true)
            return await room.observer.endCount
        }
        for _ in 0..<200 { await Task.yield() }
        await letting.open()
        #expect(await ending.value == 1)
        await room.coordinator.cancelPanelSpeech()
        #expect(await room.observer.endCount == 1)
    }

    @Test("left before their turn began, they are asked of nobody")
    func leftBeforeTheTurn() async {
        let room = Room()
        // For the turn that must not be, so that it would end.
        room.answer(Self.close, .control(.done))
        await room.coordinator.stop(quietly: true)
        await room.coordinator.runTurn(transcript: Self.said(Self.words))
        #expect(await room.router.routedTranscripts.isEmpty)
        #expect(await room.observer.beginCount == 0)
        #expect(await room.signs() == Self.none)
    }

    /// A screen that never comes, or a model that nothing cuts off.
    @Test("past the time of a request, nobody is told of a limit")
    func pastTheTimeOfARequest() async {
        let room = Room()
        let turn = await room.hear()
        await room.time.waitForSleepers()
        room.time.advance(by: SessionCoordinatorConfiguration().turnTimeLimit)
        await turn.value
        for _ in 0..<200 { await Task.yield() }
        #expect(await room.signs() == Self.none)
        #expect(await waitUntil { await room.observer.endCount == 1 })
    }

    // MARK: What counts as being turned down

    enum End: CaseIterable { case turnedDown, nothing, somebodyCalled, network, late }

    /// Two in a row that were not for the assistant end the going on (`RecentConversation.mayGoOn`): people are talking there. A model
    /// that did not answer, or not in time, says nothing about that.
    @Test("only an answer of the model counts as one", arguments: End.allCases)
    func whatCounts(_ end: End) async {
        let recent = RecentRequest(), start = ManualTimeSource().source.now()
        recent.conversation.note(.init(said: "abre a carta", outcome: .did(["open \"Pages\""])), at: start)
        for _ in 1...2 {
            let room = Room(recent: recent, mayTake: { end != .somebodyCalled })
            let turn = await room.hear()
            switch end {
            case .turnedDown: room.answer(.control(.notForIt))
            case .somebodyCalled: room.answer(Self.close)
            case .network: room.model.finish(throwing: VersaillesError.network("offline"))
            case .late: room.model.finish(throwing: TextModelTimedOut(phase: .firstText, limit: .seconds(3), providerName: "Test"))
            case .nothing: room.answer()
            }
            await turn.value
            #expect(await room.signs() == Self.none)
        }
        #expect(recent.conversation.mayGoOn(Self.words, locale: "pt-BR", now: start.advanced(by: .seconds(1))) == ![.turnedDown, .nothing].contains(end))
    }
}

private actor LoopCounter {
    private(set) var value = 0
    func count() { value += 1 }
}
