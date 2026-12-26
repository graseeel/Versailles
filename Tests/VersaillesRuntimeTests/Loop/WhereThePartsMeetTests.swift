import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

/// Reads up to the first post, as a reading that ran out of time does.
func cutAfterTheFirst(_ screen: AccessibilitySnapshot) -> AccessibilitySnapshot {
    var cut = screen
    cut.elements = Array(screen.elements.prefix { PostScreens.name($0.id) != "item.1" })
    cut.truncated = true
    return cut
}

/// Three posts, or another page that never changes, and what is pressed there.
actor ThreePosts: Observer {
    private(set) var posts: [PostScreens.Post]
    private(set) var pressed: [String] = []
    /// "now" for a reading made at once, and the name of each button pressed.
    private(set) var log: [String] = []
    private var other: AccessibilitySnapshot?
    /// The readings run out of time after the first post, until something is pressed.
    private var isCut: Bool
    private var menu: Int?
    private var isDrawing = false
    private var generation = 0

    init(_ posts: [PostScreens.Post], other: AccessibilitySnapshot?, isCut: Bool) { (self.posts, self.other, self.isCut) = (posts, other, isCut) }

    func run(_ action: Action) {
        let id: ElementID
        switch action {
        case let .performElementAction(element, _), let .click(.element(element), _, _): id = element
        case let .click(.point(point), _, _):
            guard let button = next().snapshot.elements.last(where: { $0.role != .group && $0.frame?.contains(point) == true }) else { return }
            id = button.id
        default: return
        }
        pressed.append(PostScreens.name(id))
        log.append(PostScreens.name(id))
        isCut = false
        let parts = PostScreens.name(id).split(separator: ".")
        switch parts[0] {
        case "repost": menu = parts.last.flatMap { Int($0) }
        case "choose":
            if let menu { posts[menu].reposted.toggle() }
            menu = nil
        default: break
        }
    }

    /// One more came in on top and the others went down: the place of each button is now of another post.
    func receive(_ post: PostScreens.Post) {
        for index in posts.indices { posts[index].top += 270 }
        posts.insert(post, at: 0)
    }

    func change(_ change: @Sendable (inout [PostScreens.Post]) -> Void) { change(&posts) }

    func show(_ screen: AccessibilitySnapshot) { other = screen }

    private func next() -> ObservationUpdate {
        generation += 1
        if let other { return ObservationUpdate(snapshot: other, generation: UInt64(generation)) }
        var nodes = posts.enumerated().map { PostScreens.article($0, $1) }
        if menu != nil {
            let frame = Rect(x: 500, y: 300, width: 200, height: 40)
            nodes.append(PostScreens.group("menu", frame, raw: "AXMenu", [
                PostScreens.Node(id: "choose", role: .menuItem, raw: "AXMenuItem", label: "Repostar", frame: frame),
            ]))
        }
        let screen = PostScreens.screen("Página inicial", nodes, generation: generation)
        return ObservationUpdate(snapshot: isCut ? cutAfterTheFirst(screen) : screen, generation: UInt64(generation))
    }

    func beginActiveObservation() async {}
    func endActiveObservation() async {}
    func listenBeforeAction() async {}
    func readiness(of app: AppRef, forTyping: Bool) async -> StepReadiness? { nil }
    func currentObservation() async throws -> ObservationUpdate { next() }
    func reobserve(after action: Action) async throws -> ObservationUpdate { next() }
    func readNow() async throws -> ObservationUpdate {
        log.append("now")
        defer { isDrawing = false }
        guard isDrawing else { return next() }
        generation += 1
        return ObservationUpdate(snapshot: PostScreens.screen("Página inicial", [], generation: generation), generation: UInt64(generation))
    }

    /// The next reading made at once finds nothing on the page yet.
    func draw() { isDrawing = true }
}

/// The same page, for a model that clicks by position: it tells what is drawn at a point, as the application's own does.
private actor PointedPosts: DetailedObserver {
    private let page: ThreePosts
    private var shown: ObservationUpdate?

    init(_ page: ThreePosts) { self.page = page }

    private func showing(_ update: ObservationUpdate) -> ObservationUpdate {
        shown = update
        return update
    }

    func hitTest(_ point: Point) -> ObservedHit? {
        shown?.snapshot.elements.last { $0.role != .group && $0.frame?.contains(point) == true }.map {
            ObservedHit(id: $0.id, owner: PostScreens.app, isOwnVersaillesUI: false, isSecure: false, role: $0.role, rawRole: $0.rawRole, generation: currentGeneration())
        }
    }

    func currentGeneration() -> UInt64 { shown?.generation ?? 0 }
    func validateElementReferences(in action: Action, generation: UInt64) throws {
        guard generation != currentGeneration() else { return }
        throw ScreenObserverError.staleElementReference(element: ElementID(rawValue: ""), referenceGeneration: generation, currentGeneration: currentGeneration())
    }
    func currentObservation() async throws -> ObservationUpdate { showing(try await page.currentObservation()) }
    func reobserve(after action: Action) async throws -> ObservationUpdate { showing(try await page.reobserve(after: action)) }
    func readNow() async throws -> ObservationUpdate { showing(try await page.readNow()) }
    func currentDetailedObservation() async throws -> ScreenObservation { detailed(try await currentObservation()) }
    func reobserveDetailed(after action: Action) async throws -> ScreenObservation { detailed(try await reobserve(after: action)) }
    nonisolated func measurementEvents() -> AsyncStream<ObservationMeasurement> { AsyncStream { _ in } }

    private func detailed(_ update: ObservationUpdate) -> ScreenObservation {
        let now = ContinuousClock.now
        return ScreenObservation(update: update, generation: update.generation ?? 0, metadata: ObservationMetadata(), measurement: ObservationMeasurement(
            kind: .current, generation: update.generation ?? 0, operationStartedAt: now, operationFinishedAt: now, snapshotStartedAt: now, snapshotFinishedAt: now,
            snapshotDuration: .zero, emittedElementCount: update.snapshot.elements.count, snapshotTruncated: update.snapshot.truncated, imageIncluded: false))
    }
}

/// The application's router. `model`: the button that the model behind it presses, when this Mac does not know which.
struct LocalRouter: TurnRouter, ScreenlessRouting {
    var model: String?
    /// What it does with the button: a click where it is on the picture does not say which button that is.
    enum Way { case presses, points, scrolls }
    var way = Way.presses
    private let engine = TurnRouterEngine()
    /// The words a plan was drafted from while they were being said.
    let drafted = Box<[String]>([])
    /// The words of each request that came to be decided.
    let routed = Box<[String]>([])

    init(model: String?, way: Way = .presses) { (self.model, self.way) = (model, way) }

    func screenNeed(_ transcript: Transcript, context: RoutingContext) -> ScreenNeed { engine.screenNeed(transcript, context: context) }
    func hasLocalPath(_ transcript: Transcript) -> Bool { engine.hasLocalPath(transcript) }
    func needsNoModel(_ transcript: Transcript, on snapshot: AccessibilitySnapshot, context: RoutingContext) -> Bool {
        engine.needsNoModel(transcript, on: snapshot, context: context)
    }
    func warmUp() async {}
    func speculate(transcript: Transcript, context: RoutingContext) async -> PreparedRoute? {
        drafted.update { $0.append(transcript.text) }
        return nil
    }
    func cancelSpeculation() async {}
    func route(transcript: Transcript, context: RoutingContext) async throws -> TurnRoute {
        routed.update { $0.append(transcript.text) }
        return switch try await engine.route(transcript: transcript, snapshot: context.snapshot, context: RouterSessionContext(context)) {
        case let .unableToDecide(message, _): chosen(in: context).map { .planner(stream: makePlannedStream([.action($0)])) }
            ?? .local(steps: [], spokenReply: message)
        case let .steps(steps, _, _): .local(steps: steps)
        case let .planned(stream, _): .planner(stream: stream)
        case .ignored: .ignore
        case let .continuous(request, _): .continuous(request)
        }
    }
    func continuePlanner(transcript: Transcript, context: RoutingContext) async throws -> AsyncThrowingStream<PlannedStep, Error>? {
        makePlannedStream([.control(.cannot("nada"))])
    }
    private func chosen(in context: RoutingContext) -> ActionStep? {
        guard let model, let element = context.snapshot?.elements.first(where: { PostScreens.name($0.id) == model }) else { return nil }
        let button = element.id
        if way == .points, let place = element.frame?.center { return LoopTestFixtures.step(.click(target: .point(place), button: .left, count: 1)) }
        return LoopTestFixtures.step(
            way == .scrolls ? .scroll(target: .element(button), dx: 0, dy: -400) : .performElementAction(button, name: "AXPress"),
            provenance: StepProvenance(referencedElementIDs: [button], textFromScreen: false, snapshotGeneration: context.snapshotGeneration ?? 0))
    }
}

/// Every page is a checkout's.
private struct Checkout: StepGateContextEnrichmentProvider {
    func enrichment(for step: ActionStep, snapshot: AccessibilitySnapshot?) async -> StepGateContextEnrichment {
        StepGateContextEnrichment(sensitiveFlows: [.checkout])
    }
}

/// Passes the loop's short waits at once.
final class PassedWaits: @unchecked Sendable {
    private let lock = NSLock()
    private var now = ContinuousClock.now

    var time: ContinuousClock.Instant { lock.withLock { now } }
    func pass(_ time: Duration) { lock.withLock { now += time } }

    var source: TextModelWaitClock {
        TextModelWaitClock(
            now: { [self] in lock.withLock { now } },
            sleep: { [self] deadline in
                let short = lock.withLock { () -> Bool in
                    guard now.duration(to: deadline) <= .seconds(1) else { return false }
                    now = max(now, deadline)
                    return true
                }
                guard short else { return try await Task.sleep(for: .seconds(3_600)) }
                await Task.yield()
                try Task.checkCancellation()
            })
    }
}

/// The microphone that hears an answer while a question waits, and reads it as the real one does.
actor AnswerMicrophone: StopOnlyListening {
    /// What the session says of the answers it gets.
    nonisolated let lines = Box<[String]>([])
    private(set) var question: ExpectedAnswer?
    private var commands: AsyncStream<ContinuousVoiceCommand>.Continuation?

    var isListening: Bool { commands != nil }

    func open(locale: String) async -> AsyncStream<ContinuousVoiceCommand> {
        let (stream, commands) = AsyncStream.makeStream(of: ContinuousVoiceCommand.self)
        self.commands = commands
        return stream
    }

    func expectAnswer(_ question: ExpectedAnswer?) async { self.question = question }

    func close() async {
        commands?.finish()
        commands = nil
    }

    func hear(_ text: String, at time: ContinuousClock.Instant) {
        switch RequestStopSpotter.reading(of: text, isFinal: true, names: WakePhraseDetector(phrases: ["Versailles"]), question: question) {
        case let .command(command): commands?.yield(command)
        case let .answer(answer, _): commands?.yield(.answer(SpokenAnswer(words: answer.words, isByName: answer.isByName, began: time)))
        case .unfinished, .nothing: break
        }
    }

    func give(_ answer: SpokenAnswer) { commands?.yield(.answer(answer)) }
}

@Suite("Where the parts meet: the session", .timeLimit(.minutes(5)))
struct WhereThePartsMeetTests {
    struct Session {
        let page: ThreePosts
        let overlay: LoopFakeOverlay
        let coordinator: SessionCoordinator
        let router: LocalRouter
        let recent = RecentRequest()
        let waits = PassedWaits()
        let microphone = AnswerMicrophone()

        init(posts: [PostScreens.Post] = PostScreens.posts, other: AccessibilitySnapshot? = nil, isCut: Bool = false,
             answers: LoopFakeOverlay.ConfirmationBehavior = .approve(), clock: TextModelWaitClock? = nil, model: String? = nil,
             way: LocalRouter.Way = .presses, isCheckout: Bool = false, hears: Bool = false, voice: MeasuredVoice? = nil,
             gate: any StepGate = SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore())) {
            let page = ThreePosts(posts, other: other, isCut: isCut)
            self.page = page
            router = LocalRouter(model: model, way: way)
            overlay = LoopFakeOverlay(confirmationBehavior: answers)
            coordinator = SessionCoordinator(
                dependencies: SessionCoordinator.Dependencies(
                    router: router, gate: gate,
                    executor: FakeStepExecutor(customHandler: { step in
                        await page.run(step.action)
                        return ActionExecutionResult(step: step, outcome: .success, duration: .zero, effectApplied: true)
                    }),
                    observer: way == .points ? PointedPosts(page) : page, voice: FakeVoiceIO(), overlay: overlay, journal: ActionJournal(),
                    eventBus: EventBus(), gateContextEnrichmentProvider: isCheckout ? Checkout() : nil,
                    diagnostics: { [microphone] line in microphone.lines.update { $0.append(line) } }, stopListener: hears ? microphone : nil, recentRequest: recent,
                    measureVoice: { _, _ in voice }),
                configuration: SessionCoordinatorConfiguration(interruptedDisplayDuration: .milliseconds(80)), timeSource: clock ?? waits.source)
        }

        func transcript(_ text: String, _ origin: RequestOrigin, by voice: MeasuredVoice? = nil) -> Transcript {
            var transcript = LoopTestFixtures.transcript(text)
            transcript.origin = origin
            transcript.measured = voice
            if origin == .openMicrophone { transcript.conversation = voice == nil ? .silence : .playing }
            // Called by name over music: what other people will see is asked about.
            if origin == .wakePhrase { transcript.soundWhileSaid = true }
            return transcript
        }

        func say(_ text: String, _ origin: RequestOrigin, by voice: MeasuredVoice? = nil) async {
            await coordinator.runTurn(transcript: transcript(text, origin, by: voice))
        }

        /// The words so far, with the shortcut still held.
        func hear(_ text: String) async {
            var said = transcript(text, .shortcut)
            said.isFinal = false
            await coordinator.handleTranscript(said)
        }

        /// The listening for the name, as the application makes it: it knows what is being asked.
        var names: WakePhraseDetector {
            WakePhraseDetector(phrases: ["Versailles"], isOrder: { [recent, waits] in recent.isAnswered(byName: $0, now: waits.time) })
        }

        /// As the application does it: what is no answer runs as a request of the person's.
        func answerWithTheShortcut(_ text: String) async throws {
            let question = try #require(await coordinator.beginHeldAnswer()), said = transcript(text, .shortcut)
            let ending = await coordinator.answer(said, to: question)
            await coordinator.endHeldAnswer()
            if ending == .request { await coordinator.runTurn(transcript: said) }
        }

        /// Asks by name, waits for the question and answers it. True when the question stays and says how to answer: nothing is lost.
        func ask(_ text: String, thenAnswer answer: String) async throws -> Bool {
            let turn = Task { await say(text, .wakePhrase) }
            #expect(await waitUntil { await coordinator.hasPendingConfirmation })
            try await answerWithTheShortcut(answer)
            let stays = await !overlay.hints.isEmpty
            if stays { await coordinator.interrupt(source: .escapeKey) }
            await turn.value
            return stays
        }

        /// Asks in a microphone left open, where anybody may have spoken, and answers over `sound` as `origin` hears it. True when the
        /// question stays.
        func ask(_ text: String, thenHear answer: String, from origin: RequestOrigin, over sound: ConversationSound?) async -> Bool {
            var heard = LoopTestFixtures.transcript(answer)
            (heard.origin, heard.conversation) = (origin, sound)
            let turn = Task { await coordinator.runTurn(transcript: LoopTestFixtures.transcript(text)) }
            #expect(await waitUntil { await coordinator.hasPendingConfirmation })
            await coordinator.handleTranscript(heard)
            let stays = await !overlay.hints.isEmpty
            if stays { await coordinator.interrupt(source: .escapeKey) }
            await turn.value
            return stays
        }

        var reposted: [Bool] { get async { await page.posts.map(\.reposted) } }
    }

    /// Only the first post is whole on the screen: a request about "this post" is about it.
    private var onlyTheFirstInSight: [PostScreens.Post] {
        var posts = PostScreens.posts
        (posts[1].height, posts[2].top) = (800, 1_200)
        return posts
    }

    // MARK: - Which one, answered by name

    /// Whoever called it by name answers it by name. "Versailles, sim" answers a confirmation already.
    @Test(arguments: ["Versailles, o do Caio", "Versailles, o último", "Versailles, the third one", "Versailles, Caio's"],
          [RequestOrigin.shortcut, .openMicrophone])
    func theAnswerMayCarryTheName(_ answer: String, _ origin: RequestOrigin) async {
        let session = Session()
        await session.say("Dá RT nesse post", origin)
        #expect(await session.reposted == [false, false, false])
        await session.say(answer, origin)
        let reposted = await session.reposted
        #expect(reposted == [false, false, true])
    }

    /// With the window closed nothing opens for "o do Caio", but for the seconds the question waits.
    @Test(arguments: [
        ("Versailles, o do Caio", "o do Caio"), ("Versailles o do Caio", "o do Caio"), ("Versailles, Caio", "Caio"), ("Versailles o último post", "o último post"),
        ("Versailles, o de baixo", "o de baixo"), ("Versailles, the last one", "the last one"), ("Versailles the one by Caio", "the one by Caio"),
        ("Versailles, Caio's", "Caio's"), ("Versailles the post by Caio Prado", "the post by Caio Prado"),
    ])
    func theNameOpensTheAnswerWithTheWindowClosed(_ said: String, _ answer: String) async {
        let session = Session(), names = session.names
        #expect(names.evaluate(said, isFinal: true) == .noMatch)
        await session.say("Dá RT nesse post", .shortcut)
        // Heard word by word, it is never given up before the end.
        let words = said.split(separator: " ")
        for count in 1...words.count {
            #expect(names.evaluate(words.prefix(count).joined(separator: " "), isFinal: false) != .noMatch, "after \(count) words")
        }
        #expect(names.evaluate(said, isFinal: true) == .match(phrase: "Versailles", request: answer))
        // Heard inside the 30 seconds, it may get here a moment after them.
        session.waits.pass(.milliseconds(30_500))
        #expect(names.evaluate(said, isFinal: true) == .noMatch)
        await session.say(answer, .wakePhrase)
        #expect(await session.reposted == [false, false, true])
    }

    /// The name is also that of a palace and a town, and somebody may be talking about it.
    @Test(arguments: [
        "Versailles não abre às segundas", "Versailles não", "Versailles de cima parece um jardim", "Versailles este ano recebeu mais gente", "Versailles Caio",
        "Versailles, o segundo tempo começou", "Versailles, o do vizinho", "Versailles, símbolo do poder", "Versailles in the middle of the season",
        "Versailles, the second half started", "Versailles, the neighbor's", "Versailles top of the table",
    ])
    func talkAboutTheNameAnswersNothing(_ said: String) async {
        let session = Session()
        await session.say("Dá RT nesse post", .shortcut)
        #expect(session.names.evaluate(said, isFinal: true) == .noMatch)
    }

    @Test(arguments: ["Versailles, nenhum", "Versailles, none of them", "Versailles, cancela"], [RequestOrigin.shortcut, .openMicrophone])
    func theNameMayComeBeforeARefusal(_ answer: String, _ origin: RequestOrigin) async {
        let session = Session()
        await session.say("Dá RT nesse post", .shortcut)
        await session.say(answer, origin)
        #expect(await session.reposted == [false, false, false])
        #expect(session.recent.question(now: session.waits.time) == nil)
    }

    /// The name says who the answer is for, and not who said it: what would be asked about without the name still is.
    @Test(arguments: [RequestOrigin.shortcut, .wakePhrase, .openMicrophone], ["o do Caio", "Caio", "Caio's", "Caio?"])
    func theNameMakesNobodyMoreTrusted(_ asking: RequestOrigin, _ answer: String) async {
        for answering in [RequestOrigin.shortcut, .wakePhrase, .openMicrophone] {
            let session = Session()
            await session.say("Dá RT nesse post", asking)
            await session.say("Versailles, \(answer)", answering)
            #expect(await session.reposted == [false, false, true], "\(answering)")
            // Only the person, with the shortcut or clearly in a silent room, is not asked.
            let isLoose = answering == .openMicrophone && ["Caio", "Caio?"].contains(answer)
            let isAsked = asking == .wakePhrase || answering == .wakePhrase || isLoose
            #expect(await session.overlay.confirmationRequests.count == (isAsked ? 1 : 0), "\(answering)")
        }
    }

    @Test(arguments: [RequestOrigin.wakePhrase, .openMicrophone])
    func aVideoAnswersNothingWithTheNameEither(_ origin: RequestOrigin) async {
        let session = Session()
        await session.say("Dá RT nesse post", .shortcut)
        await session.say("Versailles, o do Caio", origin, by: .loudspeaker)
        #expect(await session.reposted == [false, false, false])
    }

    /// The answer goes on with the request that asked: a plan drafted from its words alone would never be used.
    @Test(arguments: ["o do Caio", "Versailles, o do Caio"]) func anAnswerIsWorthNoDraft(_ answer: String) async {
        let session = Session()
        await session.say("Dá RT nesse post", .shortcut)
        await session.hear(answer)
        #expect(session.router.drafted.value == [])
        await session.hear("Resume essa página")
        #expect(session.router.drafted.value == ["Resume essa página"])
    }

    // MARK: - Which one, asked of who typed

    /// The typing field stays open under a question only when the turn says that it ended asking.
    @Test func aTypedRequestThatAsksWhichOneEndsAsking() async throws {
        let session = Session()
        let timing = await session.coordinator.subscribeTiming()
        await session.say("Dá RT nesse post", .typed)
        var detail: String?
        for await event in timing where event.stage == .turnFinished {
            detail = event.detail
            break
        }
        #expect(detail == "ask")
        // Nor does the model, given an answer this Mac does not understand, know what was asked.
        guard case .asked? = session.recent.conversation.exchanges(now: session.waits.time).last?.outcome else {
            Issue.record("the conversation keeps no question")
            return
        }
    }

    /// The conversation forgets everything over a document, a password or a checkout. The question still waits for its answer.
    @Test(arguments: [("Passaporte Carimbado", false), ("Débora Lima", true)])
    func whatTheConversationNeverKeepsLeavesTheQuestion(_ author: String, _ isCheckout: Bool) async {
        var posts = PostScreens.posts
        posts[0].author = author
        let session = Session(posts: posts, isCheckout: isCheckout)
        await session.say("Dá RT nesse post", .typed)
        #expect(!session.recent.conversation.exchanges(now: session.waits.time).contains { if case .asked = $0.outcome { true } else { false } })
        await session.say("o do Caio", .typed)
        #expect(await session.reposted == [false, false, true])
    }

    /// Nothing asked at a checkout is kept, and what was said before goes with it, whenever the page is found to be one. The question is not
    /// of the conversation, and waits for its answer until the screen is locked.
    @Test(arguments: ["Débora Lima", "Passaporte Carimbado"], ["o do Caio", "Versailles, the third one"])
    func aCheckoutForgetsTheConversationAndNotTheQuestion(_ author: String, _ answer: String) async {
        var posts = PostScreens.posts
        posts[0].author = author
        let session = Session(posts: posts, isCheckout: true)
        session.recent.conversation.note(.init(said: "Quanto custa a casa?", outcome: .notDone), at: session.waits.time)
        await session.say("Dá RT nesse post", .typed)
        await session.coordinator.lateLook?.value
        #expect(session.recent.conversation.exchanges(now: session.waits.time).isEmpty)
        #expect(session.recent.question(now: session.waits.time) != nil)
        await session.say(answer, .typed)
        await session.coordinator.lateLook?.value
        #expect(await session.reposted == [false, false, true])
        #expect(session.recent.conversation.exchanges(now: session.waits.time).isEmpty)

        let locked = Session(posts: posts, isCheckout: true)
        await locked.say("Dá RT nesse post", .typed)
        await locked.coordinator.lateLook?.value
        locked.recent.conversation.forget()
        await locked.say(answer, .typed)
        #expect(await locked.reposted == [false, false, false])
    }

    // MARK: - Asking to unfollow

    /// The same is asked before it and the same button is pressed as for "deixa de seguir".
    @Test(arguments: [("Para de seguir esse canal", "Deixa de seguir esse canal"), ("Stop following this channel", "Unfollow this channel")],
          [RequestOrigin.shortcut, .wakePhrase, .openMicrophone])
    func theWordThatStopsUnfollowsAsTheOthersDo(_ words: (String, String), _ origin: RequestOrigin) async {
        var done: [(pressed: [String], questions: Int)] = []
        for text in [words.0, words.1] {
            let session = Session(other: PostScreens.video(following: true))
            await session.say(text, origin)
            done.append((await session.page.pressed, await session.overlay.confirmationRequests.count))
        }
        #expect(done[0].pressed.first == "follow")
        #expect(done[0].pressed == done[1].pressed && done[0].questions == done[1].questions)
    }

    /// Said to a question about something else it is a request, and to the one about following her it is a no.
    @Test(arguments: [("Dá RT no post do Davi", "Para de seguir a Ana Luz", true), ("Se inscreve nesse canal", "Para de seguir a Oficina da Lia", false)])
    func whileAQuestionWaits(_ asked: String, _ answer: String, _ isARequest: Bool) async throws {
        let session = isARequest ? Session(answers: .hang) : Session(other: PostScreens.video(), answers: .hang)
        #expect(try await !session.ask(asked, thenAnswer: answer))
        #expect(await session.page.pressed.isEmpty)
        // The turn the answer interrupted may be kept after it: what counts is that the words were kept as a request.
        let said = session.recent.conversation.exchanges(now: session.waits.time).map(\.said)
        #expect(said.contains(answer) == isARequest)
    }

    // MARK: - Called by name, in both languages

    /// The grammar of the items reads all of these.
    @Test(arguments: [
        ("segue a Ana Luz", "follow Ana Luz"), ("segue ela", "follow her"), ("se inscreve nesse canal", "subscribe to this channel"),
        ("curte o vídeo da Ana", "like Ana's video"), ("deixa de seguir a Ana Luz", "unfollow Ana Luz"),
    ])
    func theNameOpensTheSameRequestInBothLanguages(_ portuguese: String, _ english: String) {
        #expect(ItemRequest.read(portuguese)?.action == ItemRequest.read(english)?.action)
        for request in [portuguese, english] {
            #expect(ItemRequest.read(request) != nil, "\(request)")
            let heard = WakePhraseDetector(phrases: ["Versailles"]).evaluate("Versailles, \(request)", isFinal: true)
            #expect(heard == .match(phrase: "Versailles", request: request), "\(request)")
        }
    }

    // MARK: - A yes in the words of the request

    /// The question is about the second post, and only the first one is whole on the screen: taken for a new "repost this", the answer
    /// is about that one, and the shortcut asks nothing. "Pode comentar" does approve a comment.
    @Test(arguments: ["pode repostar", "pode retuitar", "pode dar RT", "dá RT", "retweet it"])
    func aYesInTheWordsOfTheRequestIsNoOtherRequest(_ answer: String) async throws {
        let session = Session(posts: onlyTheFirstInSight, answers: .hang)
        let stays = try await session.ask("Dá RT no post do Davi", thenAnswer: answer)
        let reposted = await session.reposted
        #expect(reposted == [false, !stays, false])
    }

    /// "Follow this channel?", and the verb of the question back: the question goes away, nothing is followed, and the words are a
    /// request that says nothing by itself.
    @Test(arguments: ["pode seguir", "pode se inscrever", "yes, follow", "yes, subscribe"])
    func theVerbOfTheQuestionApprovesIt(_ answer: String) async throws {
        let session = Session(other: PostScreens.video(), answers: .hang)
        let stays = try await session.ask("Se inscreve nesse canal", thenAnswer: answer)
        let pressed = await session.page.pressed
        #expect(pressed == (stays ? [] : ["follow"]))
    }

    /// The words of the act and the word on the button count from the same voices, and the question waits for one that does.
    @Test(arguments: [
        (RequestOrigin.openMicrophone, ConversationSound.silence, true), (.openMicrophone, .playing, false), (.wakePhrase, .silence, true),
        (.wakePhrase, .playing, false), (.shortcut, nil, true), (.typed, nil, true),
    ] as [(RequestOrigin, ConversationSound?, Bool)], ["confirmar", "pode repostar", "dá RT", "retweet it"])
    func theActCountsFromWhoeverAYesDoes(_ voice: (RequestOrigin, ConversationSound?, Bool), _ answer: String) async {
        let session = Session(posts: onlyTheFirstInSight, answers: .hang)
        let stays = await session.ask("Dá RT no post do Davi", thenHear: answer, from: voice.0, over: voice.1)
        #expect(stays == !voice.2)
        #expect(await session.reposted == [false, voice.2, false])
    }

    @Test(arguments: ["Versailles, dá RT", "Versailles, reposta o do Davi", "Versailles, retweet it"])
    func theActAfterTheNameCounts(_ answer: String) async {
        let session = Session(posts: onlyTheFirstInSight, answers: .hang)
        #expect(await !session.ask("Dá RT no post do Davi", thenHear: answer, from: .openMicrophone, over: .silence))
        #expect(await session.reposted == [false, true, false])
    }

    /// Nothing is reposted, not even the one in front, and the question says how to answer it.
    @Test(arguments: ["reposta esse post", "pode repostar esse", "repost this post", "yes, retweet this one"])
    func whatMayBeAboutAnotherPostLeavesTheQuestion(_ answer: String) async throws {
        let session = Session(posts: onlyTheFirstInSight, answers: .hang)
        #expect(try await session.ask("Dá RT no post do Davi", thenAnswer: answer))
        #expect(await session.reposted == [false, false, false])
    }

    private static func asked(_ name: String) -> String {
        ConfirmationQuestion.text(for: ItemRequest(action: .repost), named: name, isPerson: true, opens: false)
    }

    /// Nobody of that name is found, and the model presses the button of Davi's post: the question says whose it is, as when no model
    /// is needed, and what answers it is the same.
    @Test(arguments: [("dá RT", true), ("retweet it", true), ("reposta esse post", false), ("repost this one", false)])
    func whatTheModelChoseIsAskedAboutAsAPost(_ answer: String, approves: Bool) async throws {
        let session = Session(posts: onlyTheFirstInSight, answers: .hang, model: "repost.1")
        #expect(try await session.ask("Dá RT no post da Joana", thenAnswer: answer) == !approves)
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [Self.asked("Davi Rocha")])
        #expect(await session.page.pressed == (approves ? ["repost.1"] : []))
    }

    /// What a follow charges is only on its button: the question about the one that the model chose goes on showing it.
    @Test(arguments: [("Segue o canal da Joana", "pode seguir", "Inscrever-se por R$ 9,90/mês"), ("Follow Joana's channel", "yes, follow", "Subscribe for $9.99/month")])
    func whatTheModelFollowsStillShowsItsPrice(_ text: String, _ answer: String, _ label: String) async throws {
        var channel = PostScreens.video()
        let button = try #require(channel.elements.firstIndex { PostScreens.name($0.id) == "follow" })
        channel.elements[button].label = label
        let session = Session(other: channel, answers: .hang, model: "follow")
        #expect(try await session.ask(text, thenAnswer: answer))
        #expect(await session.overlay.confirmationRequests.map { $0.summary.contains(label) } == [true])
        #expect(await session.page.pressed == [])
    }

    /// The question only says which button: the act is no yes to it, and no request for the post in front either.
    @Test(arguments: ["dá RT", "retweet it", "reposta esse post", "repost this one"])
    func aQuestionAboutAButtonIsNoOtherRequest(_ answer: String) async throws {
        let session = Session(posts: onlyTheFirstInSight, answers: .hang, model: "repost.1")
        #expect(try await session.ask("Aperta o botão de repostar do Davi", thenAnswer: answer))
        #expect(await session.page.pressed == [])
    }

    @Test(arguments: [("reposta o do Davi", [false, true, false]), ("yes, retweet Davi's post", [false, true, false]), ("não reposta", [false, false, false]),
                      ("don't retweet it", [false, false, false]), ("reposta o post do Caio", [false, false, true]), ("repost the post by Débora", [true, false, false])])
    func theNameSaysWhichPost(_ answer: String, _ reposted: [Bool]) async throws {
        let session = Session(posts: onlyTheFirstInSight, answers: .hang)
        #expect(try await !session.ask("Dá RT no post do Davi", thenAnswer: answer))
        #expect(await session.reposted == reposted)
    }

    /// The first question is refused and the same is asked about the post named: whoever asked, by name over music, still counts.
    @Test(arguments: ["não, o da Débora", "Não. O da Débora.", "não, reposta o da Débora", "não, o primeiro", "no, Débora's", "no, the first one", "no, the one by Débora"])
    func aNoThatNamesAnotherPostAsksAboutIt(_ answer: String) async throws {
        let session = Session(answers: .hang)
        let turn = Task { await session.say("Dá RT no post do Davi", .wakePhrase) }
        #expect(await waitUntil { await session.coordinator.hasPendingConfirmation })
        let answering = Task { try await session.answerWithTheShortcut(answer) }
        try #require(await waitUntil { await session.overlay.confirmationRequests.count == 2 })
        #expect(await session.overlay.confirmationRequests.last?.summary == Self.asked("Débora Lima"))
        #expect(await session.reposted == [false, false, false])
        try await session.answerWithTheShortcut("confirmar")
        try await answering.value
        await turn.value
        #expect(await session.reposted == [true, false, false])
    }

    @Test(arguments: ["não", "não, o do João", "não, o do Davi", "não, obrigado", "no, thanks"])
    func aNoThatNamesNoOtherPostOnlyRefuses(_ answer: String) async throws {
        let session = Session(answers: .hang)
        #expect(try await !session.ask("Dá RT no post do Davi", thenAnswer: answer))
        #expect(await session.overlay.confirmationRequests.count == 1)
        #expect(await session.page.pressed == [])
    }

    /// Thanks, the act itself and "the other one" are nobody's name: a post that only has those words in it was not asked for.
    @Test(arguments: ["não, obrigado", "no, thanks", "não reposta", "não, outro"])
    func theWordsOfAPostAreNobodysName(_ answer: String) async throws {
        var posts = PostScreens.posts
        posts[2].words = "Muito obrigado a quem reposta, thanks a quem veio de outro lugar"
        let session = Session(posts: posts, answers: .hang)
        let turn = Task { await session.say("Dá RT no post do Davi", .wakePhrase) }
        try #require(await waitUntil { await session.overlay.confirmationRequests.count == 1 })
        // Another question, if there is one, is refused at once: it does not hold the test.
        await session.overlay.setConfirmationBehavior(.deny())
        try await session.answerWithTheShortcut(answer)
        await turn.value
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [Self.asked("Davi Rocha")])
        #expect(await session.page.pressed == [])
    }

    /// The question may wait for seconds, and a list that uses its places again has somebody else's post behind the same button by then.
    /// The yes was for Davi's: it is reposted wherever it is now, or none is.
    @Test func aYesIsForThePostOfTheQuestion() async throws {
        let session = Session(answers: .hang)
        let turn = Task { await session.say("Dá RT no post do Davi", .wakePhrase) }
        try #require(await waitUntil { await session.overlay.confirmationRequests.count == 1 })
        await session.page.receive(PostScreens.Post(author: "Lia Souza", handle: "lia", words: "Bom dia para quem acordou cedo", top: 120))
        try await session.answerWithTheShortcut("confirmar")
        await turn.value
        let reposted = await session.reposted
        #expect(reposted == [false, false, true, false] || reposted == [false, false, false, false])
    }

    /// The time ran out while it was said: a yes to nothing, and no request about the post in front.
    @Test(arguments: ["pode repostar", "dá RT", "retweet it", "reposta esse post"])
    func aYesThatComesLateRepostsNothing(_ answer: String) async throws {
        let time = ManualTimeSource()
        let session = Session(posts: onlyTheFirstInSight, answers: .hang, clock: time.source)
        let turn = Task { await session.say("Dá RT no post do Davi", .wakePhrase) }
        #expect(await waitUntil { await session.coordinator.hasPendingConfirmation })
        let question = try #require(await session.coordinator.beginHeldAnswer())
        // Only the question's own limit: it may not be running yet on a busy machine, and the turn's would end the question another way.
        let limit = SessionCoordinatorConfiguration().confirmationTimeout
        #expect(await time.advanceUntil(within: limit) { await !session.coordinator.hasPendingConfirmation })
        await turn.value
        #expect(await session.coordinator.answer(session.transcript(answer, .shortcut), to: question) == .expired)
        await session.coordinator.handleAnswer(session.transcript(answer, .openMicrophone), to: question)
        await session.coordinator.endHeldAnswer()
        #expect(await session.page.pressed == [])
    }

    // MARK: - A page read halfway

    /// The first post is almost out of sight, and the second is the one being read.
    private var readingTheSecond: [PostScreens.Post] {
        var posts = PostScreens.posts
        (posts[0].top, posts[1].top, posts[1].height, posts[2].top) = (-170, 100, 500, 700)
        return posts
    }

    /// A post that nobody sees is not "esse post", and with the shortcut nothing asks before it is reposted.
    @Test(arguments: ["Dá RT nesse post", "Retweet this post"])
    func aPageReadHalfwayRepostsNoOtherPost(_ text: String) async {
        let whole = Session(posts: readingTheSecond), halfway = Session(posts: readingTheSecond, isCut: true)
        await whole.say(text, .shortcut)
        await halfway.say(text, .shortcut)
        let (expected, reposted) = (await whole.reposted, await halfway.reposted)
        #expect(expected == [false, true, false])
        #expect(!reposted[0], "it was not in sight")
    }

    /// The same, of what the finder tells.
    @Test(arguments: ["Dá RT nesse post", "Comenta nesse post: que lindo", "Retweet this post", "Comment on this post: so nice"])
    func theOnlyPostReadIsNotTheOneInSight(_ text: String) throws {
        let screen = PostScreens.feed(readingTheSecond), request = try #require(ItemRequest.read(text))
        func pressed(_ screen: AccessibilitySnapshot) -> String? {
            guard case let .press(item) = ItemButtonFinder(screen).find(request) else { return nil }
            return item.name
        }
        #expect(pressed(screen) == "Davi Rocha")
        let halfway = pressed(cutAfterTheFirst(screen))
        #expect(halfway == nil || halfway == "Davi Rocha")
    }

    /// Read halfway twice, the only button that the model gets to is of a post that nobody sees: the question says whose it is. On a whole
    /// page the model's choice asks nothing of who held the shortcut and named nobody.
    @Test(arguments: ["Dá RT nesse post", "Retweet this post"])
    func theModelAsksOnHalfAPageOnly(_ text: String) async {
        let halfway = Session(posts: readingTheSecond, isCut: true, answers: .deny(), model: "repost.0")
        await halfway.say(text, .shortcut)
        #expect(await halfway.overlay.confirmationRequests.map(\.summary) == [Self.asked("Débora Lima")])
        #expect(await halfway.page.pressed == [])

        let whole = Session(posts: readingTheSecond, answers: .deny(), model: "repost.1")
        await whole.say("Dá RT no post que fala de bolo", .shortcut)
        #expect(await whole.overlay.confirmationRequests.isEmpty)
        #expect(await whole.page.pressed == ["repost.1"])
    }

    /// Somebody was named, and the model presses the button of somebody else's post. With the shortcut held nothing but this question comes
    /// before everybody reads it.
    @Test(arguments: ["Dá RT no post da Joana", "Retweet the post by Joana"])
    func theModelAsksBeforeSomebodyElsesPost(_ text: String) async {
        let session = Session(posts: readingTheSecond, answers: .deny(), model: "repost.1")
        await session.say(text, .shortcut)
        #expect(await session.overlay.confirmationRequests.map(\.summary) == [Self.asked("Davi Rocha")])
        #expect(await session.page.pressed == [])
    }

    // MARK: - A reply being sent

    private func reply(_ value: String, field: Bool = true) -> AccessibilitySnapshot {
        let frame = Rect(x: 400, y: 200, width: 600, height: 300)
        let dialog = PostScreens.group("dialog", frame, label: "Criar post", subrole: "AXApplicationDialog", [
            PostScreens.Node(id: "dialog.field", role: .textArea, raw: "AXTextArea", label: "Postar sua resposta", value: value,
                             frame: Rect(x: 420, y: 260, width: 500, height: 100), isFocused: true),
            PostScreens.button("send", "Responder", at: 900, 460, enabled: !value.isEmpty),
        ])
        return PostScreens.screen("Página inicial", PostScreens.posts.enumerated().map { PostScreens.article($0, $1) } + (field ? [dialog] : []))
    }

    /// The field was not reached by a reading cut short: nothing says that the reply left.
    @Test func halfAPageDoesNotSayThatTheReplyWasSent() throws {
        let feed = PostScreens.feed(), button = try #require(feed.elements.first { PostScreens.name($0.id) == "reply.0" })
        var flow = try #require(ItemFlow(ItemRequest(action: .comment, text: "Que lindo"), button: button.id, on: feed))
        guard case .run(.typeText) = flow.read(reply("")), case .run(.performElementAction) = flow.read(reply("Que lindo")) else {
            Issue.record("the reply was not written and sent")
            return
        }
        // The site refused it, and the words are still there.
        #expect(flow.read(reply("Que lindo")) == .wait)
        #expect(flow.read(cutAfterTheFirst(reply("Que lindo"))) == .wait)
        // Another page came: nothing there tells what became of the reply.
        #expect(flow.read(PostScreens.feed(Array(PostScreens.posts.dropFirst()))) == .wait)
        #expect(flow.unfinishedMessage() == SpokenMessages.itemNotConfirmed())
        #expect(flow.read(reply("", field: false)) == .done)
    }

    /// Two fields in one dialog, and one button to send: it cannot be told which of them it sends.
    @Test(arguments: [("", true), ("Rascunho antigo", false)])
    func theDraftBesideTheReplyIsNotSent(_ draft: String, sends: Bool) throws {
        func screen(_ written: String) -> AccessibilitySnapshot {
            func field(_ id: String, _ label: String, _ value: String, y: Double) -> PostScreens.Node {
                PostScreens.Node(id: id, role: .textArea, raw: "AXTextArea", label: label, value: value,
                                 frame: Rect(x: 420, y: y, width: 500, height: 80), isFocused: id == "field")
            }
            let dialog = PostScreens.group("dialog", Rect(x: 400, y: 200, width: 600, height: 400), subrole: "AXApplicationDialog", [
                field("field", "Postar sua resposta", written, y: 240), field("other", "Adicione outro post", draft, y: 360),
                PostScreens.button("send", "Responder", at: 900, 540, enabled: !written.isEmpty),
            ])
            return PostScreens.screen("Página inicial", PostScreens.posts.enumerated().map { PostScreens.article($0, $1) } + [dialog])
        }
        let feed = PostScreens.feed(), button = try #require(feed.elements.first { PostScreens.name($0.id) == "reply.0" })
        var flow = try #require(ItemFlow(ItemRequest(action: .comment, text: "Que lindo"), button: button.id, on: feed))
        guard case .run(.typeText) = flow.read(screen("")) else {
            Issue.record("the reply was not written")
            return
        }
        var isSent = false
        if case .run(.performElementAction) = flow.read(screen("Que lindo")) { isSent = true }
        #expect(isSent == sends)
    }

    // MARK: - The same post, read again

    private func liking(_ index: Int, of posts: [PostScreens.Post]) throws -> ItemFlow {
        let feed = PostScreens.feed(posts), button = try #require(feed.elements.first { PostScreens.name($0.id) == "like.\(index)" })
        return try #require(ItemFlow(ItemRequest(action: .like), button: button.id, on: feed))
    }

    /// The list moved, and the post now in that place was liked before.
    @Test(arguments: ["Lia Souza", "Débora Lima"])
    func whatTookItsPlaceIsNotThePost(_ author: String) throws {
        var flow = try liking(0, of: PostScreens.posts), posts = PostScreens.posts
        posts[0] = PostScreens.Post(author: author, handle: "outra", words: "Bom dia para quem acordou cedo", liked: true, top: 120)
        #expect(flow.read(PostScreens.feed(posts, generation: 2)) == .wait)
    }

    @Test func aPostThatMovedIsFoundByWhatItSays() throws {
        var posts = PostScreens.posts
        (posts[1].author, posts[1].handle) = (posts[0].author, posts[0].handle)
        var flow = try liking(0, of: posts)
        #expect(flow.read(PostScreens.feed(posts, generation: 2)) == .wait)
        // One more came in on top. Two are by the same person, and the one that was pressed is where the other was.
        posts[0].liked = true
        for index in posts.indices { posts[index].top += 270 }
        posts.insert(PostScreens.Post(author: "Lia Souza", handle: "lia", words: "Bom dia para quem acordou cedo", top: 120), at: 0)
        #expect(flow.read(PostScreens.feed(posts, generation: 3)) == .done)
    }

    /// The page writes on it who liked it, and counts anew.
    @Test(arguments: ["Você curtiu.", "Curtido por você e outras 12 pessoas.", "You liked."])
    func whatThePageAddsMakesItNoOther(_ words: String) throws {
        var flow = try liking(0, of: PostScreens.posts), posts = PostScreens.posts
        (posts[0].liked, posts[0].time) = (true, "3 h")
        var after = PostScreens.feed(posts, generation: 2)
        let item = try #require(after.elements.firstIndex { PostScreens.name($0.id) == "item.0" })
        after.elements[item].label = "\(words) \(after.elements[item].label ?? "")"
        #expect(flow.read(after) == .done)
    }

    /// A row called by all that is written in it says what its button says, too, and that changes.
    @Test(arguments: [("Seguir", "Seguindo"), ("Follow", "Following")], [false, true])
    func theWordsOfItsButtonMakeARowNoOther(_ verbs: (String, String), isNamed: Bool) throws {
        func screen(_ who: String, isDone: Bool) -> AccessibilitySnapshot {
            PostScreens.screen("Quem seguir", [who, "Bia"].enumerated().map { index, name in
                let y = 200 + Double(index) * 80, verb = isDone && index == 0 ? verbs.1 : verbs.0
                let label = isNamed ? "\(verb) @\(name.lowercased())" : verb
                return PostScreens.group("row.\(index)", Rect(x: 0, y: y, width: 400, height: 70), label: "\(name) \(label)", raw: "AXRow", [
                    PostScreens.link("who.\(index)", name, at: 20, y), PostScreens.button("follow.\(index)", label, at: 300, y),
                ])
            })
        }
        let before = screen("Ana", isDone: false), button = try #require(before.elements.first { PostScreens.name($0.id) == "follow.0" })
        var flow = try #require(ItemFlow(ItemRequest(action: .follow), button: button.id, on: before))
        #expect(flow.read(before) == .wait)
        // Somebody followed before is in that place now.
        #expect(flow.read(screen("Lia", isDone: true)) == .wait)
        #expect(flow.read(screen("Ana", isDone: true)) == .done)
    }

    /// Under a post of few words the page takes back what it had written itself.
    @Test(arguments: [(ItemRequest.Action.like, "Seja a primeira pessoa a curtir"), (.like, "Be the first to like this"),
                      (.comment, "Nenhum comentário ainda"), (.comment, "Start the conversation")])
    func aPostOfFewWordsIsKnownByThem(_ action: ItemRequest.Action, _ hint: String) throws {
        func finder(_ words: String, by author: String = "Ana Luz", _ hint: String? = nil) -> ItemButtonFinder {
            ItemButtonFinder(PostScreens.screen("Mural", [PostScreens.group("item", Rect(x: 400, y: 120, width: 600, height: 300), subrole: "AXDocumentArticle", [
                PostScreens.link("author", author, at: 420, 130), PostScreens.text("words", words, at: 420, 160),
                PostScreens.button("like", "Curtir", at: 420, 380, pressed: hint == nil), PostScreens.button("reply", "Comentar", at: 500, 380),
            ] + (hint.map { [PostScreens.text("hint", $0, at: 420, 330)] } ?? []))]))
        }
        let item = try #require(finder("Bom dia a todos", hint).items(for: action).first)
        #expect(finder("Bom dia a todos").again(item, for: action)?.name == "Ana Luz")
        // In that same place, another one by the same person, and the same words by somebody else.
        #expect(finder("Boa noite, pessoal").again(item, for: action) == nil)
        #expect(finder("Bom dia a todos", by: "Lia Souza").again(item, for: action) == nil)
    }

    /// A list of comments under a field with an old draft. The button of the reply shows up a moment after its words.
    @Test func onlyTheButtonOfItsOwnFieldSendsTheReply() throws {
        func screen(_ written: String?, sends: Bool = false) -> AccessibilitySnapshot {
            let row = Rect(x: 0, y: 300, width: 900, height: 120)
            var kids = [PostScreens.link("who", "Lia Souza", at: 20, 300), PostScreens.text("words", "Consegui de primeira", at: 20, 330),
                        PostScreens.button("reply", "Responder", at: 20, 360)]
            if let written {
                kids.append(PostScreens.Node(id: "reply.field", role: .textArea, raw: "AXTextArea", label: "Adicionar uma resposta", value: written,
                                             frame: Rect(x: 100, y: 360, width: 500, height: 30), isFocused: true))
            }
            if sends { kids.append(PostScreens.button("reply.send", "Enviar", at: 700, 360)) }
            return PostScreens.screen("Como dobrar um origami", [PostScreens.group("main", Rect(x: 0, y: 80, width: 960, height: 820), [
                PostScreens.group("composer", Rect(x: 0, y: 100, width: 900, height: 100), [
                    PostScreens.Node(id: "composer.field", role: .textArea, raw: "AXTextArea", label: "Adicionar um comentário", value: "Rascunho antigo",
                                     frame: Rect(x: 20, y: 110, width: 600, height: 40)),
                    PostScreens.button("composer.send", "Comentar", at: 700, 110),
                ]),
                PostScreens.group("list", Rect(x: 0, y: 280, width: 900, height: 400), raw: "AXList", [PostScreens.group("row", row, kids)]),
            ])])
        }
        let before = screen(nil), button = try #require(before.elements.first { PostScreens.name($0.id) == "reply" })
        var flow = try #require(ItemFlow(ItemRequest(action: .comment, text: "Obrigado"), button: button.id, on: before))
        guard case .run(.typeText) = flow.read(screen("")) else {
            Issue.record("the reply was not written")
            return
        }
        #expect(flow.read(screen("Obrigado")) == .wait)
        guard case let .run(.performElementAction(pressed, _)) = flow.read(screen("Obrigado", sends: true)) else {
            Issue.record("Expected a press once the reply button was ready")
            return
        }
        #expect(PostScreens.name(pressed) == "reply.send")
    }
}
