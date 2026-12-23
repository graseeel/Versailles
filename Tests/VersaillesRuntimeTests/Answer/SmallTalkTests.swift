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
        #expect(SpokenMessages.talkNeedsTextModel(preferredLanguages: ["pt-BR"]).contains("conecte um em Ajustes"))
    }
}
