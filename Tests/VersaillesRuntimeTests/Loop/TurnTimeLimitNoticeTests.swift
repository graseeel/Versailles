import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesRuntime

/// A voice whose every sentence lasts `length` of the test's time, and that knows which ones were cut.
private actor TimedVoice: VoiceIO {
    nonisolated let events = AsyncStream<VoiceEvent> { _ in }
    private let clock: TextModelWaitClock
    private let length: Duration
    private(set) var begun: [String] = []
    private(set) var whole: [String] = []
    private(set) var cut: [String] = []

    init(length: Duration, clock: TextModelWaitClock) {
        (self.length, self.clock) = (length, clock)
    }

    func startListening(locale: String, format: AudioFormat) async throws {}
    func stopListening() async {}
    func stopSpeaking() async {}

    func speak(_ text: String, voice: String?, locale: String) async throws {
        begun.append(text)
        do {
            try await clock.sleep(clock.now().advanced(by: length))
        } catch {
            cut.append(text)
            throw error
        }
        whole.append(text)
    }
}

@Suite("What is told at the time limit of a request", .timeLimit(.minutes(5)))
struct TurnTimeLimitNoticeTests {
    private static var notice: String {
        appText("Atingi o limite de tempo deste turno.", "I reached the time limit for this request.")
    }
    private static let pastTheLimit = SessionCoordinatorConfiguration().turnTimeLimit + .seconds(1)

    /// A session whose model never answers the long task.
    private final class Session: Sendable {
        let time = ManualTimeSource()
        let overlay = LoopFakeOverlay(), observer = FakeObserver(), microphone = FakeStopListener(), bus = EventBus()
        let executor = FakeStepExecutor()
        let voice: TimedVoice, coordinator: SessionCoordinator, returned = Box(0)
        private let model = Box<[AsyncThrowingStream<PlannedStep, Error>.Continuation]>([])

        /// `seesItself`: the time passes while the request is decided, and the alarm set for it has not run.
        init(speaks: Bool = true, sentence: Duration = .seconds(3), seesItself: Bool = false, answers: [PlannedStep] = []) {
            voice = TimedVoice(length: sentence, clock: time.source)
            let clock = time, model = model
            let router = FakeTurnRouter { transcript, _ in
                guard transcript.text == "tarefa demorada" else { return .ignore }
                if seesItself {
                    await clock.waitForSleepers()
                    clock.jump(by: TurnTimeLimitNoticeTests.pastTheLimit)
                }
                let (stream, continuation) = AsyncThrowingStream.makeStream(of: PlannedStep.self)
                model.update { $0.append(continuation) }
                if !answers.isEmpty {
                    answers.forEach { continuation.yield($0) }
                    continuation.finish()
                }
                return .planner(stream: stream)
            }
            coordinator = SessionCoordinator(
                dependencies: .init(
                    router: router, gate: FakeStepGate(), executor: executor, observer: observer, voice: voice,
                    overlay: overlay, journal: ActionJournal(), eventBus: bus, stopListener: microphone),
                configuration: SessionCoordinatorConfiguration(
                    interruptedDisplayDuration: .milliseconds(120), speakReplies: speaks),
                timeSource: time.source)
        }

        func start(_ origin: RequestOrigin = .typed) -> Task<Void, Never> {
            var request = LoopTestFixtures.transcript("tarefa demorada")
            request.origin = origin
            return Task { [coordinator, returned, request] in
                await coordinator.runTurn(transcript: request)
                returned.update { $0 += 1 }
            }
        }

        func passTheLimit() async {
            await time.waitForSleepers()
            time.advance(by: TurnTimeLimitNoticeTests.pastTheLimit)
        }

        var errorsOnThePill: [String?] {
            get async { await overlay.states.filter { $0.0 == .error }.map(\.1) }
        }
    }

    /// `whileWriting`: a text being typed is waited for, so the cancelled work has ended, and marked the turn over,
    /// before the limit is told.
    enum Who: CaseIterable { case theAlarm, theTurnItself, whileWriting }

    @Test("written and said whole, once, whoever saw the time pass", arguments: Who.allCases)
    func saidWhole(_ who: Who) async {
        let session = Session(seesItself: who == .theTurnItself)
        session.executor.changing.update { $0 = who == .whileWriting }
        let turn = session.start()
        if who != .theTurnItself { await session.passTheLimit() }
        #expect(await waitUntil { await session.voice.begun == [Self.notice] })
        // The time the screen has to be let go of passes: the words go on, and the request is still open, so that
        // nothing that follows a request silences them.
        session.time.advance(by: .milliseconds(100))
        for _ in 0..<200 { await Task.yield() }
        #expect(await session.voice.cut.isEmpty)
        #expect(session.returned.value == 0)
        session.time.advance(by: .seconds(3))
        await turn.value
        #expect(await session.voice.begun == [Self.notice])
        #expect(await session.voice.whole == [Self.notice])
        #expect(await session.errorsOnThePill == [Self.notice])
        #expect(await waitUntil { await session.observer.endCount == 1 })
        #expect(await session.coordinator.state == .idle)
        await session.coordinator.stop()
    }

    @Test("with the voice off it is written all the same")
    func voiceOff() async {
        let session = Session(speaks: false)
        let turn = session.start()
        await session.passTheLimit()
        await turn.value
        #expect(await session.errorsOnThePill == [Self.notice])
        #expect(await session.voice.begun.isEmpty)
        #expect(await session.coordinator.state == .idle)
        await session.coordinator.stop()
    }

    enum Cut: CaseIterable { case anotherRequest, listening, stopSaid, stopMicrophone, escape, speakingOver }

    @Test("what the person does cuts it at once", arguments: Cut.allCases)
    func cutByThePerson(_ cut: Cut) async {
        let session = Session(sentence: .seconds(3))
        // The stop microphone is only open for a request made by voice.
        let turn = session.start(cut == .stopMicrophone ? .wakePhrase : .typed)
        if cut == .stopMicrophone {
            #expect(await session.time.advanceUntil(within: .seconds(10)) { await session.microphone.isOpen })
        }
        await session.passTheLimit()
        #expect(await waitUntil { await session.voice.begun == [Self.notice] })
        switch cut {
        case .anotherRequest: await session.coordinator.runTurn(transcript: LoopTestFixtures.transcript("abre o notas"))
        case .listening: await session.coordinator.beginListening()
        case .stopSaid: await session.coordinator.runTurn(transcript: LoopTestFixtures.transcript("para"))
        case .stopMicrophone: await session.microphone.hearStop()
        case .escape:
            let now = Date()
            await session.coordinator.handleUserInputEvent(.escapePressed(now))
            await session.coordinator.handleUserInputEvent(.escapePressed(now.addingTimeInterval(0.25)))
        case .speakingOver: await session.coordinator.handleVoiceEvent(.bargeInDetected)
        }
        // No time passes: the cut is the person's.
        #expect(await waitUntil { await session.voice.cut == [Self.notice] })
        await turn.value
        #expect(await session.voice.whole.isEmpty)
        if cut == .listening { #expect(await session.coordinator.state == .listening) }
        await session.coordinator.stop()
    }

    @Test("a voice that never ends is cut after its own time, and holds nothing")
    func voiceThatNeverEnds() async {
        let session = Session(sentence: .seconds(600))
        let turn = session.start()
        await session.passTheLimit()
        #expect(await waitUntil { await session.voice.begun == [Self.notice] })
        session.time.advance(by: SessionCoordinator.noticeLimit)
        await turn.value
        #expect(await session.voice.cut == [Self.notice])
        #expect(await session.coordinator.state == .idle)
        await session.coordinator.stop()
    }

    @Test("a request that has told how it ended is told of no limit")
    func alreadyOver() async {
        let session = Session(answers: [.action(LoopTestFixtures.step(.wait(milliseconds: 1))), .control(.done)])
        let time = session.time, past = Self.pastTheLimit
        // The request is over and the pill is being told so when its alarm rings.
        await session.overlay.onShow { state in
            guard state == .idle, !Task.isCancelled else { return }
            time.jump(by: past)
            time.advance(by: .zero)
            while !Task.isCancelled { await Task.yield() }
        }
        let events = await EventCollector(bus: session.bus)
        let turn = session.start()
        await turn.value
        #expect(await waitUntil { await session.observer.endCount == 1 })
        for _ in 0..<200 { await Task.yield() }
        #expect(await session.errorsOnThePill.isEmpty)
        #expect(await session.voice.begun.isEmpty)
        #expect(await !events.events.contains { if case .assistantSpeech = $0 { true } else { false } })
        await events.stop()
        await session.coordinator.stop()
    }
}
