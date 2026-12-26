import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// Nobody said that these words are for the assistant, and only the model tells. Until it does nothing of them is seen or heard, and
/// whoever calls goes first.
@Suite("Words in doubt until the model takes them", .timeLimit(.minutes(5)))
struct TakingWordsInDoubtTests {
    /// A session over some words. Its model answers when the test says so.
    private final class Room: Sendable {
        let overlay = LoopFakeOverlay(), executor = FakeStepExecutor(), observer = FakeObserver(), voice = FakeVoiceIO()
        let microphone = FakeStopListener(), time = ManualTimeSource()
        let router: FakeTurnRouter, coordinator: SessionCoordinator
        let model: AsyncThrowingStream<PlannedStep, Error>.Continuation

        init(
            recent: RecentRequest = RecentRequest(), mayTake: (@Sendable () async -> Bool)? = nil,
            whileRouting: (@Sendable (ManualTimeSource) async -> Void)? = nil
        ) {
            let (answer, model) = AsyncThrowingStream.makeStream(of: PlannedStep.self)
            self.model = model
            let clock = time
            router = FakeTurnRouter(routeHandler: { _, _ in
                await whileRouting?(clock)
                return .planner(stream: answer)
            })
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

    /// Nothing on the screen says that the words are being judged, so whoever is there goes on working: another tab, another window. "Close
    /// that window too" was about the one that was in front when it was said.
    @Test("a key for the window that was in front goes to no other that came there meanwhile")
    func anotherWindowCameMeanwhile() async {
        let room = Room()
        let turn = await room.hear()
        var other = LoopTestFixtures.snapshot()
        other.windowTitle = "Outra janela"
        let now = ObservationUpdate(snapshot: other, generation: 2)
        await room.observer.setObservation(now)
        await room.observer.answerGlance(now)
        room.answer(Self.close, .control(.done))
        await turn.value
        #expect(await room.executor.executedSteps.isEmpty)
    }

    /// The screen the model was asked about, what is in front once it answers, and what the tab says of itself. `isGlance`: false when
    /// only a whole reading tells.
    struct Front: Sendable, CustomTestStringConvertible {
        var testDescription: String
        var before: AccessibilitySnapshot, now: AccessibilitySnapshot
        var isSelected: Bool?
        var isGlance = true

        init(_ name: String, _ before: AccessibilitySnapshot, _ now: AccessibilitySnapshot, isSelected: Bool? = nil, isGlance: Bool = true) {
            (testDescription, self.before, self.now, self.isSelected, self.isGlance) = (name, before, now, isSelected, isGlance)
        }
    }

    private static func window(_ title: String?, _ identity: UInt64? = nil, tabs: Int = 0, page: Bool = false, pid: Int32 = 42) -> AccessibilitySnapshot {
        var screen = LoopTestFixtures.snapshot()
        (screen.app.pid, screen.windowTitle, screen.windowIdentity) = (pid, title, identity)
        for index in 0..<tabs {
            screen.elements.append(ScreenElement(
                id: ElementID(rawValue: "tab\(index)"), role: .tab, rawRole: "AXRadioButton", title: index == 0 ? title : "Aba \(index)",
                frame: Rect(x: Double(index) * 100, y: 0, width: 100, height: 20), isSelected: index == 0))
        }
        if page { screen.elements.append(ScreenElement(id: ElementID(rawValue: "page"), role: .group, rawRole: "AXWebArea")) }
        return screen
    }

    private static func withAPasswordInFocus(_ screen: AccessibilitySnapshot) -> AccessibilitySnapshot {
        var screen = screen
        let field = ScreenElement(id: ElementID(rawValue: "s"), role: .textField, rawRole: "AXTextField", subrole: "AXSecureTextField", isFocused: true)
        screen.elements.append(field)
        screen.focusedElement = field.id
        return screen
    }

    private func steps(_ front: Front) async -> (count: Int, room: Room) {
        let room = Room()
        await room.observer.setObservation(ObservationUpdate(snapshot: front.before, generation: 1))
        let turn = await room.hear()
        let now = ObservationUpdate(snapshot: front.now, generation: 2)
        if front.isGlance { await room.observer.answerGlance(now) } else { await room.observer.setObservation(now) }
        await room.observer.answerSelected(front.isSelected)
        room.answer(Self.close, .control(.done))
        await turn.value
        return (await room.executor.executedSteps.count, room)
    }

    @Test("over another window, tab or application they are left with no sign", arguments: [
        Front("another application, with a window of the same name", window("Contas"), window("Contas", pid: 7)),
        Front("another window of the same name", window("Sem título", 1), window("Sem título", 2)),
        Front("another tab", window("Contas", 1, tabs: 2), window("Aba 1", 1), isSelected: false),
        Front("another tab of the same name", window("Contas", 1, tabs: 2), window("Contas", 1), isSelected: false),
        Front("another tab, which nobody could ask", window("Contas", 1, page: true), window("Aba 1", 1)),
        Front("another window, with nothing but its name", window("Pedido 2"), window("Pedido 3")),
        Front("a dialog with no name", window("Contas"), window(nil)),
        Front("a password now, which the glance leaves out", window("Contas"), withAPasswordInFocus(window("Contas")), isGlance: false),
        Front("another window, only seen by a whole reading", window("Contas"), window("Notas"), isGlance: false),
    ])
    func whatWasInFrontIsGone(_ front: Front) async {
        let (count, room) = await steps(front)
        #expect(count == 0)
        #expect(await room.signs() == Self.none)
    }

    @Test("what a title says of itself does not leave them", arguments: [
        Front("a message came", window("(3) Caixa de entrada"), window("(4) Caixa de entrada")),
        Front("a clock", window("24:59 - Foco"), window("24:58 - Foco")),
        Front("the song of a player, or a document that was saved", window("Uma música", 1), window("Outra música", 1)),
        Front("the page ended loading", window("exemplo.com", 1, tabs: 2, page: true), window("Exemplo - início", 1), isSelected: true),
        Front("the page ended loading, and nobody knows which window it is", window("exemplo.com", tabs: 2), window("Exemplo - início"), isSelected: true),
        Front("no window at all, before and after", window(nil), window(nil), isGlance: false),
    ])
    func whatWasInFrontStays(_ front: Front) async {
        #expect(await steps(front).count == 1)
    }

    /// A tab is asked, and the window looked at, only for words that the model takes.
    @Test("nothing else pays for the look", arguments: [(true, true), (true, false), (false, true)])
    func theLook(isInDoubt: Bool, isTaken: Bool) async {
        let room = Room(), screen = ObservationUpdate(snapshot: Self.window("Contas", 1, tabs: 2), generation: 1)
        await room.observer.setObservation(screen)
        await room.observer.answerGlance(screen)
        await room.observer.answerSelected(true)
        let said = isInDoubt ? Self.said(Self.words) : LoopTestFixtures.transcript(Self.words)
        let turn = Task { [coordinator = room.coordinator] in await coordinator.runTurn(transcript: said) }
        #expect(await waitUntil { await !room.router.routedTranscripts.isEmpty })
        #expect(await room.observer.glancesAsked == 0)
        if isTaken { room.answer(Self.close, Self.close, .control(.done)) } else { room.answer(.control(.notForIt)) }
        await turn.value
        let looks = isInDoubt && isTaken ? 1 : 0
        #expect(await room.observer.glancesAsked == looks)
        #expect(await room.observer.tabsAsked.count == looks)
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
        // The model never answers. Whether the turn gets to look at the time before the alarm rings is the computer's
        // business, and both end the same way.
        room.time.advance(by: SessionCoordinatorConfiguration().turnTimeLimit + .seconds(1))
        await turn.value
        #expect(await waitUntil { await room.observer.endCount == 1 })
        #expect(await room.signs() == Self.none)
    }

    /// A busy computer, or one just woken: the turn sees its time is up before the alarm set for it has run.
    @Test("past their time before the alarm has run, words in doubt are told of nothing")
    func pastTheTimeBeforeTheAlarm() async {
        let room = Room(whileRouting: { time in
            await time.waitForSleepers()
            time.jump(by: SessionCoordinatorConfiguration().turnTimeLimit + .seconds(1))
        })
        let turn = await room.hear()
        await turn.value
        #expect(await waitUntil { await room.observer.endCount == 1 })
        #expect(await room.signs() == Self.none)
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
