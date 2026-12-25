import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Nobody said that these words are for the assistant. What is in front may then be none of the model's business, and this Mac has
/// nothing of its own to answer.
@Suite("What words in doubt must not do", .timeLimit(.minutes(5)))
struct WordsInDoubtTests {
    typealias Room = ConversationTurnTests.Room

    /// Something was done a moment ago.
    private func room() async -> Room {
        let room = Room(["not-for-me", "not-for-me"])
        #expect(await room.say("nova aba").steps == ["press cmd+t"])
        return room
    }

    /// The real router over a made-up model: words in doubt owe their first line in seconds, which a loaded machine outlasts.
    private static func patientRouter(_ model: PausePlanner) -> TurnRouterEngine {
        var engine = TurnRouterEngine(fastPath: FastPathEngine(), generator: model)
        engine.textModelWait = WritingRouter.patient
        return engine
    }

    // MARK: The screen in front

    @Test("the screen of a password manager or of a terminal is shown to no model", arguments: [
        AppRef(bundleID: "com.example.bitwarden", name: "Bitwarden", pid: 4), AppRef(bundleID: "com.apple.Passwords", name: "Passwords", pid: 4),
        AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 4),
    ])
    func whatIsInFrontStaysHere(_ app: AppRef) async {
        let room = await room()
        room.snapshot.app = app
        // The second one comes after a turn that has already seen that screen.
        for _ in 1 ... 2 {
            let told = await room.say("que barulho foi esse", origin: .openMicrophone, goesOn: .perhaps)
            #expect(told.answers.isEmpty && told.steps.isEmpty)
        }
        #expect(room.model.requests.isEmpty)
    }

    @Test("nor is one with the focus in a secure field")
    func aSecureFieldInFocus() async {
        let room = await room()
        let field = ScreenElement(
            id: ElementID(rawValue: "s"), role: .textField, rawRole: "AXTextField", subrole: "AXSecureTextField", label: "Senha",
            frame: Rect(x: 0, y: 40, width: 200, height: 20), isFocused: true)
        room.snapshot.elements.append(field)
        room.snapshot.focusedElement = field.id
        _ = await room.say("que barulho foi esse", origin: .openMicrophone, goesOn: .perhaps)
        #expect(room.model.requests.isEmpty)
    }

    @Test("nor is the page of a bank or a checkout, and what was said before is forgotten there", arguments: [
        (SensitiveFlow.banking, "que barulho foi esse", "pt-BR"), (.checkout, "what was that noise", "en-US"),
    ])
    func aPageAboutMoney(_ flow: SensitiveFlow, _ said: String, _ locale: String) async {
        let room = await room()
        room.flows = [flow]
        let told = await room.say(said, locale: locale, origin: .openMicrophone, goesOn: .perhaps)
        #expect(told.answers.isEmpty && told.steps.isEmpty && room.shown.isEmpty && room.model.requests.isEmpty)
        #expect(kept(in: room).isEmpty)
    }

    @Test("a headline with a word of money keeps them from no model, and a bank does all the same")
    func aHeadline() async {
        let room = await room()
        (room.flows, room.hinted, room.headlines) = ([.checkout], [.checkout], [.checkout])
        _ = await room.say("que barulho foi esse", origin: .openMicrophone, goesOn: .perhaps)
        #expect(room.model.requests.count == 1)
        room.flows = [.checkout, .banking]
        _ = await room.say("que barulho foi esse", origin: .openMicrophone, goesOn: .perhaps)
        #expect(room.model.requests.count == 1)
    }

    @Test("over a page only named like one the model is still not asked, and nothing is forgotten")
    func aPageOnlyNamedLikeOne() async {
        let room = await room()
        (room.flows, room.hinted) = ([.checkout], [.checkout])
        let told = await room.say("que barulho foi esse", origin: .openMicrophone, goesOn: .perhaps)
        #expect(told.answers.isEmpty && told.steps.isEmpty && room.model.requests.isEmpty)
        #expect(kept(in: room) == ["nova aba"])
    }

    /// The picture is of the whole display, and only password managers are left out of it (`CaptureExclusion`). A terminal or a bank's
    /// page beside the window in front is in it, and nobody asked for anything.
    @Test("nor is the picture of what is beside the window in front")
    func whatIsBesideItStaysHere() async {
        let model = PausePlanner([.text("not-for-me\n")]), observer = FakeObserver()
        await observer.setObservation(ObservationUpdate(
            snapshot: LoopTestFixtures.snapshot(),
            image: ImagePayload(data: Data([1]), mimeType: "image/png", pixelWidth: 10, pixelHeight: 10), generation: 1))
        let router = Self.patientRouter(model)
        let harness = LoopTestHarness(
            observer: observer, router: FakeTurnRouter(routeHandler: { try await router.route(transcript: $0, context: $1) }))
        var said = LoopTestFixtures.transcript("que barulho foi esse")
        (said.origin, said.soundWhileSaid, said.goesOn) = (.openMicrophone, false, .perhaps)
        await harness.coordinator.runTurn(transcript: said)
        #expect(model.starts == 1, "the model is asked, with the window in front in words")
        #expect(model.images.isEmpty)
    }

    @Test("nor when an answer that could not be read is asked for again")
    func whatIsBesideItStaysHereTheSecondTime() async {
        let model = PausePlanner([.text("drag @e1 @e1\n"), .text("not-for-me\n")]), observer = FakeObserver()
        await observer.setObservation(ObservationUpdate(
            snapshot: LoopTestFixtures.snapshot(),
            image: ImagePayload(data: Data([1]), mimeType: "image/png", pixelWidth: 10, pixelHeight: 10), generation: 1))
        let router = Self.patientRouter(model)
        let harness = LoopTestHarness(observer: observer, router: FakeTurnRouter(
            routeHandler: { try await router.route(transcript: $0, context: $1) },
            continueHandler: {
                #expect($1.isInDoubt, "it has no longer to answer than the first had")
                return try await router.continuePlanner(transcript: $0, context: $1)
            }))
        var said = LoopTestFixtures.transcript("mais uma também")
        (said.origin, said.soundWhileSaid, said.goesOn) = (.openMicrophone, false, .perhaps)
        await harness.coordinator.runTurn(transcript: said)
        #expect(model.starts == 2 && model.images.isEmpty)
        // It is told that nothing could be read, and may still say that they are for somebody else.
        #expect(model.prompts.last?.contains("could be read") == true && model.prompts.last?.contains("WHOM <user> IS FOR") == true)
        #expect(model.prompts.last?.contains("Words that are not for you are still not-for-me.") == true)
    }

    /// "Versailles, the coffee is over, open the site": a video says such things too, and only silence tells that somebody called.
    @Test("a remark after the name, and the order only then, is no call over the sound of this Mac", arguments: [
        (true, nil, false), (true, .room, true), (true, .silence, true), (false, nil, true),
    ] as [(Bool, MeasuredVoice?, Bool)])
    func anOrderPastARemarkOverSound(_ sound: Bool, _ measured: MeasuredVoice?, _ isHeard: Bool) async {
        for text in ["acabou o café aqui em casa, abre o site do mercado.", "tô atrasado pra reunião, manda uma mensagem pro Caio."] {
            let model = PausePlanner([.text("done\n")]), router = TurnRouterEngine(fastPath: FastPathEngine(), generator: model)
            let harness = LoopTestHarness(router: FakeTurnRouter(routeHandler: { try await router.route(transcript: $0, context: $1) }))
            var said = LoopTestFixtures.transcript(text)
            (said.origin, said.soundWhileSaid, said.measured) = (.wakePhrase, sound, measured)
            await harness.coordinator.runTurn(transcript: said)
            #expect((model.starts > 0) == isHeard, "\(text)")
        }
    }

    @Test("once the model takes them, what comes after the first step has the picture as any request")
    func thePictureOnceTaken() async {
        let model = PausePlanner([.text("press cmd+t\n"), .text("done\n")]), observer = FakeObserver()
        await observer.setObservation(ObservationUpdate(
            snapshot: LoopTestFixtures.snapshot(),
            image: ImagePayload(data: Data([1]), mimeType: "image/png", pixelWidth: 10, pixelHeight: 10), generation: 1))
        let router = Self.patientRouter(model)
        let harness = LoopTestHarness(observer: observer, router: FakeTurnRouter(
            routeHandler: { try await router.route(transcript: $0, context: $1) },
            continueHandler: { try await router.continuePlanner(transcript: $0, context: $1) }))
        var said = LoopTestFixtures.transcript("mais uma também")
        (said.origin, said.soundWhileSaid, said.goesOn) = (.openMicrophone, false, .perhaps)
        await harness.coordinator.runTurn(transcript: said)
        #expect(await harness.executor.executedSteps.count == 1)
        #expect(model.starts == 2 && model.images.count == 1)
    }

    /// The same words over any other screen: the rule is of the place, and not of them.
    @Test("over anything else the model is asked, and tells")
    func elsewhere() async {
        let room = await room()
        room.flows = [.messaging]
        _ = await room.say("que barulho foi esse", origin: .openMicrophone, goesOn: .perhaps)
        #expect(room.model.requests.count == 1 && kept(in: room) == ["nova aba"])
    }

    /// What nobody knows whom it is for is no answer to the model, and its question still waits for theirs.
    @Test("nor do they answer what the model asked", arguments: [
        ("Manda o recado de sempre", "Para quem?", "que barulho foi esse", "Para a Ana", "pt-BR"), ("Send the usual message", "To whom?", "what was that noise", "To Ana", "en-US"),
    ])
    func theyAnswerNothing(asked: String, question: String, doubt: String, answer: String, locale: String) async throws {
        let apps = [ItemMac.browser], room = ItemRoom(ItemMac(front: "Ardia", apps), installed: apps, plans: ["ask \"\(question)\"", "not-for-me", "done"])
        await room.say(asked, locale: locale)
        var heard = ItemRoom.heard(doubt, locale: locale, origin: .openMicrophone)
        heard.goesOn = .perhaps
        await room.coordinator.runTurn(transcript: heard)
        await room.say(answer, locale: locale)
        let told = room.model.requests.map(WritingByVoiceTests.Model.says)
        func answered(_ words: String) -> String { PlannerRoundPolicy.answeredQuestionNote([.init(question: question, answer: words)]) ?? "-" }
        try #require(told.count == 3)
        #expect(!told[1].contains(answered(doubt)) && told[2].contains(answered(answer)) && told[2].contains(asked))
    }

    private func kept(in room: Room) -> [String] { room.recent.conversation.exchanges(now: room.time.source.now()).map(\.said) }

    // MARK: What was said before such a place

    /// Nobody waits for the screen after a last step of this Mac's own, and the session is over long before that one is read.
    @Test("a request that ends there leaves nothing to go on with, not even one that no model saw", arguments: [
        AppRef(bundleID: "com.example.bitwarden", name: "Bitwarden", pid: 4), AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 4),
    ])
    func aStepOfItsOwn(_ app: AppRef) async {
        let room = await room(), reading = LoopLatch()
        (room.snapshot.app, room.reading) = (app, reading)
        #expect(await room.say("nova aba").steps == ["press cmd+t"])
        #expect(kept(in: room).isEmpty)
        await reading.open()
    }

    @Test("nor on a page about money", arguments: [SensitiveFlow.banking, .checkout])
    func aStepOverMoney(_ flow: SensitiveFlow) async {
        let room = await room(), recent = room.recent, reading = LoopLatch()
        (room.flows, room.reading) = ([flow], reading)
        room.time.advance(by: .seconds(1))
        #expect(await room.say("nova aba").steps == ["press cmd+t"])
        #expect(await waitUntil { recent.conversation.lastKept == nil })
        await reading.open()
    }

    /// What the page is about is told behind the request, and may come with another one done somewhere else.
    @Test("what is said after it, somewhere else, is not forgotten with it")
    func whatComesAfterIt() async {
        let room = await room(), telling = LoopLatch(), reading = LoopLatch()
        (room.flows, room.flowsUnderTheStep, room.telling, room.reading) = ([.banking], [], telling, reading)
        _ = await room.say("nova aba")
        await reading.open()
        #expect(await telling.waitUntilEntered())
        room.flows = []
        room.time.advance(by: .seconds(1))
        _ = await room.say("última aba")
        await telling.open()
        for _ in 0..<200 { await Task.yield() }
        #expect(kept(in: room).last == "última aba")
    }

    @Test("nor when all that was heard there was a talk", arguments: [true, false])
    func aTalkOverThem(_ isMoney: Bool) async {
        let room = await room()
        if isMoney { room.flows = [.banking] } else { room.snapshot.app = AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 4) }
        // A sound asks for nothing: the turn ends as "ignored", and no model sees it.
        let told = await room.say("aham")
        #expect(told.answers.isEmpty && told.steps.isEmpty && room.model.requests.isEmpty)
        let recent = room.recent
        #expect(await waitUntil { recent.conversation.lastKept == nil })
    }

    /// Asked for from the terminal, and somewhere else by the end.
    @Test("one that leaves such a place is remembered")
    func whatLeavesIt() async {
        let room = Room(), reading = LoopLatch()
        room.snapshot.app = AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 4)
        room.reading = reading
        _ = await room.say("abre o youtube.com")
        #expect(kept(in: room) == ["abre o youtube.com"])
        await reading.open()
    }

    @Test("one that leads to such a place is, until that screen is read")
    func whatLeadsThere() async {
        let room = Room(), recent = room.recent, reading = LoopLatch()
        (room.flows, room.flowsUnderTheStep, room.reading) = ([.banking], [], reading)
        _ = await room.say("abre o youtube.com")
        #expect(kept(in: room) == ["abre o youtube.com"])
        await reading.open()
        #expect(await waitUntil { recent.conversation.lastKept == nil })
    }

    // MARK: What is said

    @Test("a document stays on this Mac in both languages", arguments: [
        ("my social security number ends in twelve", "en-US"), ("my driver's license ends in twelve", "en-US"),
        ("minha identidade termina em doze", "pt-BR"), ("minha carteira de motorista termina em doze", "pt-BR"),
    ])
    func aDocument(_ said: String, _ locale: String) {
        let conversation = RecentConversation(), start = ContinuousClock.now
        conversation.note(.init(said: "abre a carta", outcome: .did(["open \"Pages\""])), at: start)
        #expect(!conversation.mayGoOn(said, locale: locale, now: start.advanced(by: .seconds(1))))
    }

    @Test("nor does the number make a difference, in digits or in words", arguments: [
        ("SSN one two three", "en-US"), ("the SSN is 123", "en-US"), ("the passport number is twelve", "en-US"), ("my identity card says twelve", "en-US"),
        ("my bank account number is twelve", "en-US"), ("identidade doze trinta e quatro", "pt-BR"), ("a identidade é 12", "pt-BR"),
        ("agência doze e conta trinta e quatro", "pt-BR"), ("agência e conta", "pt-BR"), ("a agência é a doze, a conta é a trinta", "pt-BR"),
        ("CNH doze trinta e quatro", "pt-BR"), ("a carteira de habilitação é doze", "pt-BR"),
    ])
    func aDocumentByItsNumber(_ said: String, _ locale: String) {
        let conversation = RecentConversation(), start = ContinuousClock.now
        conversation.note(.init(said: "abre a carta", outcome: .did(["open \"Pages\""])), at: start)
        #expect(!conversation.mayGoOn(said, locale: locale, now: start.advanced(by: .seconds(1))))
    }

    /// Of a request nobody doubts, only what surely names one: "a identidade visual" and "a conta de luz" are of any work.
    @Test("and is not kept from a request that names it", arguments: [
        ("escreve que a minha identidade é doze", false), ("escreve o número da conta doze", false), ("write my social security number", false),
        ("write that the driver's license is twelve", false), ("escreve sobre a identidade visual da marca", true), ("escreve que a conta de luz venceu", true),
        ("write a note about the identity of the brand", true),
    ])
    func whatIsKeptOfARequest(_ said: String, _ isKept: Bool) {
        let conversation = RecentConversation(), now = ContinuousClock.now
        conversation.note(.init(said: said, outcome: .did(["type \"x\""])), at: now)
        #expect(conversation.exchanges(now: now).isEmpty == !isKept)
    }

    /// The interjection before it makes it no less of one. After a question it may still be an answer.
    @Test("a greeting is only a greeting, whatever comes before it", arguments: [
        ("Ah, oi!", "pt-BR"), ("Ei, tudo bem?", "pt-BR"), ("Opa, tudo bem?", "pt-BR"), ("Ah, valeu!", "pt-BR"), ("Oh, hello!", "en-US"), ("Oh, thanks!", "en-US"),
    ])
    func aGreeting(_ said: String, _ locale: String) {
        let conversation = RecentConversation(), start = ContinuousClock.now
        conversation.note(.init(said: "abre a carta", outcome: .did(["open \"Pages\""])), at: start)
        #expect(!conversation.mayGoOn(said, locale: locale, now: start.advanced(by: .seconds(1))))
    }

    /// Whatever let them in, the session has no answer of its own for them: neither to small talk nor to what goes on with a sum.
    @Test("only the model answers them, even what this Mac would know how to", arguments: [
        ("Ah, oi!", "pt-BR"), ("Opa, tudo bem?", "pt-BR"), ("Oh, hello!", "en-US"), ("menos 200", "pt-BR"), ("minus 200", "en-US"),
    ])
    func noAnswerOfItsOwn(_ said: String, _ locale: String) async {
        let room = Room(["not-for-me"])
        #expect(await room.say("Quanto é 20 vezes 30?").answers.last == "20 × 30 = 600")
        let told = await room.say(said, locale: locale, origin: .openMicrophone, goesOn: .perhaps)
        #expect(told.answers.isEmpty && told.steps.isEmpty && room.shown.isEmpty, "\(told.answers)")
        #expect(room.model.requests.count == 1)
        // Said to the assistant, they are answered here as always.
        #expect(await room.say(said, locale: locale).answers.isEmpty == false)
        #expect(room.model.requests.count == 1)
    }

    /// Some recognizers leave the "?" out, and the verb asks as well as any question word.
    @Test("an answer is said when they ask something, with a question word or with none, and only then", arguments: [
        ("tem como ver o preço", "pt-BR", true), ("conhece um sinônimo disso", "pt-BR", true), ("ficou caro, quanto custa o outro", "pt-BR", true),
        ("know a shorter word for it", "en-US", true), ("is there a way to see the price", "en-US", true),
        ("dá pra ver que cansou", "pt-BR", false), ("sabe, o jogo foi ontem", "pt-BR", false), ("tem dias que não dá", "pt-BR", false), ("it was so loud", "en-US", false),
    ])
    func whatIsAnswered(_ said: String, _ locale: String, _ isAnswered: Bool) async {
        let room = Room(["answer \"R$ 40\""])
        #expect(await room.say("nova aba").steps == ["press cmd+t"])
        let told = await room.say(said, locale: locale, origin: .openMicrophone, goesOn: .perhaps)
        #expect(room.model.requests.count == 1 && told.steps.isEmpty)
        #expect(told.answers == (isAnswered ? ["R$ 40"] : []), "\(told.answers)")
    }

    /// The model sorts a joke as talk, and it is still what was asked for.
    @Test("so it is when they order something that words fulfil, and not when they order anything else", arguments: [
        ("me conta uma piada", "pt-BR", true), ("ficou comprido, resume em duas linhas", "pt-BR", true), ("inventa um nome pra esse gato", "pt-BR", true),
        ("compara os dois pra mim", "pt-BR", true), ("vê se tem vaga amanhã", "pt-BR", true), ("me dá uma dica de presente", "pt-BR", true),
        ("explain the second one again", "en-US", true), ("it's too long, sum it up for me", "en-US", true), ("suggest a shorter title", "en-US", true),
        ("fecha a porta", "pt-BR", false), ("nossa, que frio", "pt-BR", false), ("fala sério", "pt-BR", false), ("diz pra ela que eu já vou", "pt-BR", false),
        ("close the door", "en-US", false), ("tell her I'm late", "en-US", false),
    ])
    func whatIsTold(_ said: String, _ locale: String, _ isAnswered: Bool) async {
        for sort in ["# fact", "# talk"] {
            let room = Room([sort + "\nanswer \"O segundo é menor.\""])
            #expect(await room.say("nova aba").steps == ["press cmd+t"])
            let told = await room.say(said, locale: locale, origin: .openMicrophone, goesOn: .perhaps)
            #expect(room.model.requests.count == 1 && told.steps.isEmpty)
            #expect(told.answers == (isAnswered ? ["O segundo é menor."] : []), "\(sort): \(told.answers)")
        }
    }

    @Test("asked for words, one that says it cannot is still for nobody", arguments: ["cannot \"Não consigo ler isso.\"", "answer \"Não sei.\"", "not-for-me"])
    func whatIsNotTold(_ reply: String) async {
        let room = Room([reply])
        #expect(await room.say("nova aba").steps == ["press cmd+t"])
        let told = await room.say("me explica o segundo", origin: .openMicrophone, goesOn: .perhaps)
        #expect(room.model.requests.count == 1 && told.answers.isEmpty && told.steps.isEmpty && !room.shown.contains(.error))
    }

    /// Either they do not go on, or only the model says something back.
    @Test("somebody who comes in is not answered by this Mac alone", arguments: [
        ("Ah, oi!", "pt-BR", 1), ("Ei, tudo bem?", "pt-BR", 1), ("Opa, tudo bem?", "pt-BR", 1), ("Oh, hello!", "en-US", 1),
        ("Nossa, que incrível!", "pt-BR", 16),
    ])
    func whoComesIn(_ said: String, _ locale: String, _ seconds: Int) async {
        let room = await room()
        room.time.advance(by: .seconds(seconds))
        guard room.recent.conversation.mayGoOn(said, locale: locale, now: room.time.source.now()) else { return }
        let told = await room.say(said, locale: locale, origin: .openMicrophone, goesOn: .perhaps)
        #expect(told.answers.isEmpty, "\(told.answers)")
    }
}
