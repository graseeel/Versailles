import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

@Suite("Small talk with the assistant")
struct SmallTalkTests {
    @Test(arguments: [
        ("Muito bom.", SmallTalk.Kind.praise, true), ("valeu!", .thanks, true), ("Muito obrigado", .thanks, true), ("obrigada pela ajuda", .thanks, true),
        ("mandou bem", .praise, true), ("Parabéns, Versailles", .praise, true), ("você é demais", .praise, true), ("Você é incrível!", .praise, true),
        ("ficou ótimo", .praise, true), ("nossa, que incrível", .praise, true), ("good job", .praise, false), ("Thanks!", .thanks, false),
        ("thank you so much", .thanks, false), ("that's great", .praise, false), ("well done", .praise, false),
        ("não era isso", .notThat, true), ("errou", .notThat, true), ("não foi isso que eu pedi", .notThat, true), ("that's not it", .notThat, false),
        ("that’s not what I asked", .notThat, false), ("Versailles, oi", .greeting, true), ("bom dia", .greeting, true), ("hello", .greeting, false),
        ("tudo bem?", .howItIs, true), ("oi, tudo bem?", .howItIs, true), ("how are you?", .howItIs, false), ("quem é você?", .whoItIs, true),
        ("quem te fez?", .whoMadeIt, true), ("Quem criou você?", .whoMadeIt, true), ("who made you?", .whoMadeIt, false), ("qual modelo você usa?", .itsModel, true),
        ("qual é o seu modelo?", .itsModel, true), ("which model do you use?", .itsModel, false), ("what's your model?", .itsModel, false),
        ("você é o ChatGPT?", .whoItIs, true), ("are you Siri?", .whoItIs, false), ("você é um robô?", .whoItIs, true), ("are you human?", .whoItIs, false), ("qual é o seu nome?", .itsName, true), ("what's your name?", .itsName, false),
        ("o que você sabe fazer?", .whatItDoes, true), ("what can you do?", .whatItDoes, false),
    ])
    func theWholeRequestIsIt(_ said: String, _ kind: SmallTalk.Kind, _ portuguese: Bool) {
        #expect(SmallTalk.read(said) == SmallTalk(kind: kind, portuguese: portuguese), "\(said)")
    }

    @Test(arguments: [
        "muito bom esse bolo", "obrigado por ter vindo, viu", "valeu, mano, até amanhã", "parabéns pelo aniversário!", "thanks for dinner, honey", "bom",
        "good", "obrigado, pode parar", "escreve obrigado", "manda valeu pra Marina", "open good news", "write thanks", "quem é você na foto?", "bom dia pessoal",
        "errou a senha", "que horas são", "o que você sabe sobre vulcões", "what can you do about the noise", "para", "chega", "abre o Que Bom",
        "não é isso que está escrito na página", "demais arquivos", "qual modelo de carro você usa", "quem fez o bolo?", "qual é o modelo", "who made this",
    ])
    func anythingMoreIsNot(_ said: String) { #expect(SmallTalk.read(said) == nil, "\(said)") }

    /// People thank and praise in one breath, with or without a comma from the recognizer, and close with "só isso".
    @Test(arguments: [
        ("valeu, ficou perfeito", SmallTalk.Kind.thanks, true), ("Valeu ficou perfeito", .thanks, true), ("perfeito, obrigada", .thanks, true), ("tá ótimo, valeu", .thanks, true),
        ("muito bom, obrigado mesmo", .thanks, true), ("obrigado, tá perfeito", .thanks, true), ("mandou bem, valeu", .thanks, true), ("show, brigadão", .thanks, true),
        ("era só isso, obrigado", .thanks, true), ("é isso, valeu", .thanks, true), ("nossa, que incrível, muito obrigada pela ajuda", .thanks, true),
        ("arrasou, ficou perfeito", .praise, true), ("não era isso, mas valeu", .notThat, true), ("não era isso, obrigado", .notThat, true),
        ("great, thank you", .thanks, false), ("Thanks, that's perfect", .thanks, false), ("that's all, thanks", .thanks, false), ("awesome job, thank you so much", .thanks, false),
        ("I love it, thanks", .thanks, false), ("perfect, well done", .praise, false), ("that's it, thank you", .thanks, false),
    ])
    func oneAfterTheOther(_ said: String, _ kind: SmallTalk.Kind, _ portuguese: Bool) {
        #expect(SmallTalk.read(said) == SmallTalk(kind: kind, portuguese: portuguese), "\(said)")
    }

    @Test(arguments: [
        "valeu, ficou perfeito o bolo", "obrigado, mãe", "perfeito, obrigada, agora abre a janela", "valeu, ficou perfeito?", "obrigado, até amanhã", "valeu, te vejo lá",
        "ficou ótimo o seu cabelo, obrigada", "é isso", "só isso", "that's all", "that's it", "thanks, mom", "great, thank you for coming", "perfect, see you tomorrow", "ficou ótimo, mas e o outro", "valeu e boa viagem",
        "awesome game, thanks", "thanks, all of you were great", "bom", "show",
    ])
    func andWithAnythingElseIsNot(_ said: String) { #expect(SmallTalk.read(said) == nil, "\(said)") }

    /// Short, in the language it was said in, and never the same twice; nobody's name but its own.
    @Test func theReplies() {
        for kind in SmallTalk.Kind.allCases {
            for portuguese in [true, false] {
                let talk = SmallTalk(kind: kind, portuguese: portuguese), told = (0..<6).map(talk.reply)
                #expect(told.allSatisfy { !$0.isEmpty && $0.count <= 130 })
                if kind.isCourtesy { #expect(told[0] != told[1] && told.allSatisfy { $0.count <= 40 }) }
                for maker in ["Anthropic", "OpenAI", "Google", "Claude", "GPT", "Gemini"] { #expect(!told.contains { $0.contains(maker) }) }
            }
        }
        #expect(SmallTalk(kind: .whoItIs, portuguese: true).reply(0).contains("Não sou uma pessoa"))
        #expect(SmallTalk(kind: .whoMadeIt, portuguese: true).reply(0) == "Sou um projeto de código aberto, feito por quem contribui no GitHub.")
        #expect(SmallTalk(kind: .itsModel, portuguese: false).reply(0).hasPrefix("I use the models you chose in Settings."))
        #expect(SmallTalk(kind: .whoItIs, portuguese: false).reply(0).contains("not a person"))
    }

    @Test func toBeToldSomethingIsNotOfThePeopleThere() {
        for said in ["me conta uma piada", "Me explica como funciona um motor a jato", "me conta uma curiosidade sobre baleias", "tell me a joke", "explain photosynthesis",
                     "O que você acha de música clássica?", "what do you think of jazz?"] { #expect(SmallTalk.asksToTalk(said), "\(said)") }
        for said in ["me conta como foi na escola", "me diz onde você deixou o carro", "tell me what your sister said", "me conta tudo", "me fala a verdade",
                     "o que você acha desse sofá?", "o que você acha da minha roupa?", "what do you think of her?", "me explica isso", "me conta", "me diz quando você chega",
                     "me mostra uma piada", "eu quero uma pizza"] { #expect(!SmallTalk.asksToTalk(said), "\(said)") }
    }

    /// With no name: only right after an exchange. A greeting always needs one.
    @Test func withNoNameItIsForTheAssistantForAMoment() async {
        let start = ContinuousClock.now
        func passes(_ said: String, _ seconds: Double) async -> Bool? {
            let conversation = RecentConversation()
            conversation.note(.init(said: "abre o Safari", outcome: .did(["open \"Safari\""])), at: start)
            return conversation.goesOn(said, locale: "pt-BR", now: start.advanced(by: .milliseconds(Int(seconds * 1000))))
        }
        #expect(await passes("valeu", 15) == true)
        #expect(await passes("valeu", 15.1) == nil)
        #expect(await passes("quem é você?", 20) == true)
        #expect(await passes("quem é você?", 20.1) == nil)
        #expect(await passes("me conta uma piada", 20) == true)
        #expect(await passes("me conta uma piada", 20.1) == nil)
        for said in ["oi", "bom dia", "tudo bem?"] { #expect(await passes(said, 1) == nil, "\(said)") }
        #expect(RecentConversation().goesOn("valeu", locale: "pt-BR") == nil)
    }

    /// "Quem é você?" is no exchange to go on from, and it was answered: the thanks are for whoever told.
    @Test func afterTalkingAboutItselfToo() {
        let start = ContinuousClock.now
        func passes(_ said: String, _ seconds: Double, after kind: SmallTalk.Kind = .whoItIs, locale: String = "pt-BR") -> Bool? {
            let conversation = RecentConversation()
            _ = conversation.reply(to: SmallTalk(kind: kind, portuguese: true), now: start)
            return conversation.goesOn(said, locale: locale, now: start.advanced(by: .milliseconds(Int(seconds * 1000))))
        }
        for said in ["obrigado", "valeu, ficou perfeito", "muito bom!", "ah, valeu"] {
            #expect(passes(said, 15) == true, "\(said)")
            #expect(passes(said, 15.1) == nil, "\(said)")
        }
        #expect(passes("thank you", 5, after: .whatItDoes, locale: "en-US") == true)
        #expect(passes("o que você sabe fazer?", 20) == true)
        #expect(passes("o que você sabe fazer?", 20.1) == nil)
        #expect(passes("me conta uma piada", 20) == true && passes("me conta uma piada", 20.1) == nil)
        // Nothing was said that these could go on with, and a greeting still needs the name.
        for said in ["e em Londres?", "menos 200", "e quantos habitantes tem?", "lá venta amanhã", "bom dia", "tudo bem?", "obrigado por ter vindo, viu", "que barulho foi esse"] {
            #expect(passes(said, 1) == nil, "\(said)")
        }
        // The thanks were answered, and people who thank each other go on.
        #expect(passes("valeu", 1, after: .thanks) == nil && passes("valeu", 1, after: .praise) == nil)
    }

    @Test func untilTheConversationIsOver() {
        let conversation = RecentConversation(), now = ContinuousClock.now
        _ = conversation.reply(to: SmallTalk(kind: .whoItIs, portuguese: true), now: now)
        // A page that lets nothing be kept has nothing to do with it.
        conversation.forgetExchanges()
        #expect(conversation.goesOn("obrigado", locale: "pt-BR", now: now) == true)
        conversation.forget()
        #expect(conversation.goesOn("obrigado", locale: "pt-BR", now: now) == nil)
    }
}

@Suite("Small talk in a session")
struct SmallTalkTurnTests {
    typealias Room = ConversationTurnTests.Room

    @Test func itIsAnsweredWithNoModelAndNoScreen() async {
        let room = Room()
        #expect(await room.say("Muito obrigado.").answers == ["De nada!"])
        #expect(await room.say("thanks", locale: "en-US").answers == ["Anytime!"])
        #expect(await room.say("quem é você?").answers.last?.contains("Versailles") == true)
        #expect(await room.say("bom dia, Versailles", origin: .wakePhrase).answers.count == 1)
        #expect(room.model.requests.isEmpty)
        #expect(room.recent.conversation.exchanges(now: room.time.source.now()).isEmpty, "it is no exchange")
    }

    /// "600", "muito bom", "menos 200": the sum still goes on.
    @Test func theConversationGoesOnAfterIt() async {
        let room = Room()
        _ = await room.say("Quanto é 20 vezes 30?")
        #expect(await room.say("muito bom", origin: .openMicrophone).answers.count == 1)
        #expect(await room.say("menos 200", origin: .openMicrophone).answers.last == "600 − 200 = 400")
        #expect(room.model.requests.isEmpty)
    }

    /// The application goes on listening after a turn it saw think or act (`requestMade`), and closes after any other. What the app
    /// answers alone is an answer like the rest.
    @Test("whatever is answered leaves the window open", arguments: [
        ("quem é você?", "pt-BR", nil), ("o que você sabe fazer?", "pt-BR", nil), ("obrigado", "pt-BR", nil), ("valeu, ficou perfeito", "pt-BR", nil),
        ("bom dia", "pt-BR", nil), ("não era isso", "pt-BR", nil), ("what can you do?", "en-US", nil), ("thanks", "en-US", nil),
        ("menos 200", "pt-BR", "Quanto é 20 vezes 30?"), ("e em Londres?", "pt-BR", "Que horas são em Tóquio?"), ("minus 200", "en-US", "What is 20 times 30?"),
    ] as [(String, String, String?)])
    func theWindowStaysOpen(_ said: String, _ locale: String, _ before: String?) async {
        let room = Room()
        if let before { #expect(await room.say(before, locale: locale).answers.count == 1) }
        for origin in [RequestOrigin.wakePhrase, .openMicrophone] {
            #expect(await room.say(said, locale: locale, origin: origin).answers.count == 1)
            #expect(room.shown.first == .thinking && room.shown.last == .idle, "\(room.shown)")
        }
        #expect(room.model.requests.isEmpty)
    }

    /// "Versailles recebeu visitantes" is about the name, and "Versailles, arrasou" is said to it. Over the sound of this Mac it may be a
    /// video's, as before.
    @Test("praise after the name is for it, unless this Mac plays something", arguments: [
        ("arrasou", false, 1), ("valeu, ficou perfeito", false, 1), ("mandou bem", false, 1), ("recebeu dez milhões de visitantes", false, 0),
        ("ficou ótimo depois da obra", false, 0), ("arrasou", true, 0), ("valeu, ficou perfeito", true, 0),
    ])
    func praiseAfterTheName(_ said: String, _ sound: Bool, _ answers: Int) async {
        let model = PausePlanner([.text("not-for-me\n")]), router = TurnRouterEngine(fastPath: FastPathEngine(), generator: model)
        let harness = LoopTestHarness(router: FakeTurnRouter(routeHandler: { try await router.route(transcript: $0, context: $1) }))
        var heard = LoopTestFixtures.transcript(said)
        (heard.origin, heard.soundWhileSaid) = (.wakePhrase, sound)
        await harness.coordinator.runTurn(transcript: heard)
        #expect(await harness.overlay.answers.count == answers && model.starts == 0)
    }

    /// In the open window, right after "quem é você?": heard, answered in a word or two and asked of no model.
    @Test("the thanks for it are heard and answered", arguments: [
        ("quem é você?", "obrigado", "pt-BR", ["De nada!", "Imagina!", "Por nada!"]), ("o que você sabe fazer?", "valeu, ficou perfeito", "pt-BR", ["De nada!", "Imagina!", "Por nada!"]),
        ("who are you?", "great, thank you", "en-US", ["You’re welcome!", "Anytime!", "No problem!"]),
    ])
    func theThanksAreAnswered(_ asked: String, _ thanks: String, _ locale: String, _ replies: [String]) async {
        let room = Room()
        _ = await room.say(asked, locale: locale, origin: .wakePhrase)
        room.time.advance(by: .seconds(8))
        #expect(room.recent.conversation.goesOn(thanks, locale: locale, now: room.time.source.now()) == true)
        let told = await room.say(thanks, locale: locale, origin: .openMicrophone).answers
        #expect(told.count == 1 && replies.contains(told.last ?? ""), "\(told)")
        #expect(room.model.requests.isEmpty)
    }

    /// "Era só isso, obrigada" may be for whoever is at the door. With no name and no shortcut, the word back is only shown.
    @Test("a courtesy is answered aloud only to who called", arguments: [
        ("era só isso, obrigada", "pt-BR"), ("tá bom, obrigada", "pt-BR"), ("ficou ótimo, obrigada", "pt-BR"), ("boa, obrigada, viu", "pt-BR"), ("não era isso, mas obrigada", "pt-BR"),
        ("valeu", "pt-BR"), ("arrasou", "pt-BR"), ("great, thank you", "en-US"), ("that's all, thanks", "en-US"),
    ])
    func aCourtesyInTheRoom(_ said: String, _ locale: String) async {
        for origin in RequestOrigin.allCases {
            let router = TurnRouterEngine(fastPath: FastPathEngine()), harness = LoopTestHarness(router: FakeTurnRouter(routeHandler: { try await router.route(transcript: $0, context: $1) }))
            var heard = LoopTestFixtures.transcript(said)
            (heard.locale, heard.origin, heard.soundWhileSaid, heard.isJudgedRequest) = (locale, origin, false, origin == .openMicrophone)
            await harness.coordinator.runTurn(transcript: heard)
            #expect(await harness.overlay.answers.count == 1, "\(origin)")
            #expect(await harness.voice.spokenTexts.count == (origin == .openMicrophone ? 0 : 1), "\(origin)")
        }
    }

    /// What was asked is told as any answer is, and so is a courtesy with the name in it.
    @Test("in the room, a question and the name get a word aloud", arguments: ["quem é você?", "valeu, Versailles", "Versailles, era só isso, obrigada"])
    func aQuestionInTheRoomIsAnsweredAloud(_ said: String) async {
        let router = TurnRouterEngine(fastPath: FastPathEngine()), harness = LoopTestHarness(router: FakeTurnRouter(routeHandler: { try await router.route(transcript: $0, context: $1) }))
        var heard = LoopTestFixtures.transcript(said)
        (heard.origin, heard.soundWhileSaid, heard.isJudgedRequest) = (.openMicrophone, false, true)
        await harness.coordinator.runTurn(transcript: heard)
        #expect(await harness.voice.spokenTexts.count == 1)
    }

    @Test func aJokeIsTheModels() async {
        let room = Room(["# talk\nanswer \"O que o zero disse ao oito? Belo cinto!\""])
        #expect(await room.say("me conta uma piada").answers.last == "O que o zero disse ao oito? Belo cinto!")
        #expect(room.prompt(0)[0].contains("If it is talk"))
    }

    @Test func withNoTextModelItSaysWhatIsMissing() async throws {
        let engine = TurnRouterEngine(fastPath: FastPathEngine(), decisionProvider: JevOnlyFixtures.jev(picks: nil)), now = Date()
        for (said, missing) in [("me conta uma piada", SpokenMessages.talkNeedsTextModel()), ("escreve um poema no Notas", nil)] {
            let request = Transcript(id: UUID(), text: said, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: .shortcut)
            let decision = try await engine.route(transcript: request, snapshot: JevOnlyFixtures.resultsPage(), screenImage: nil,
                                                  context: RouterSessionContext(sessionOpen: true), speculated: nil)
            if case let .unableToDecide(told, _) = decision { #expect((told == SpokenMessages.talkNeedsTextModel()) == (missing != nil)) }
            else { #expect(missing == nil, "\(said): \(decision)") }
        }
        #expect(SpokenMessages.talkNeedsTextModel(preferredLanguages: ["pt-BR"], on: .mac).contains("conecte um em Ajustes"))
    }
}
