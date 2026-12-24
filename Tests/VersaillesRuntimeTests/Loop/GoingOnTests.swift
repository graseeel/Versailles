import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders
import VersaillesTestSupport
@testable import VersaillesRuntime

private let start = ContinuousClock.now
private func after(_ seconds: Double) -> ContinuousClock.Instant { start.advanced(by: .milliseconds(Int(seconds * 1000))) }

/// "Center it", "when does the train leave?" right after something was done: the filter of the open window takes them for nobody's
/// request, and the model says whether they are.
@Suite("Words with no name that may go on with the last exchange")
struct MayGoOnTests {
    private func conversation(_ exchanges: RecentConversation.Exchange..., at: ContinuousClock.Instant = start) -> RecentConversation {
        let conversation = RecentConversation()
        for exchange in exchanges { conversation.note(exchange, at: at) }
        return conversation
    }
    private let opened = RecentConversation.Exchange(said: "abre a carta", outcome: .did(["open \"Pages\""]))
    private let asked = RecentConversation.Exchange(said: "abre a carta", outcome: .asked("Qual delas?"))

    @Test(arguments: [
        ("Alinha pela esquerda.", "pt-BR"), ("Que horas sai o trem?", "pt-BR"), ("Não ficou bom, desfaz.", "pt-BR"), ("Manteiga também.", "pt-BR"),
        ("Line it up on the left.", "en-US"), ("When does the train leave?", "en-US"), ("Put it back.", "en-US"), ("Butter too.", "en-US"),
    ])
    func forTwentyFiveSeconds(_ said: String, _ locale: String) {
        #expect(!RecentConversation().mayGoOn(said, locale: locale, now: start), "nothing to go on with")
        for outcome in [.did(["press cmd+a"]), .answered("São três."), .asked("Qual delas?"), .notDone] as [RecentConversation.Exchange.Outcome] {
            let conversation = conversation(.init(said: "abre a carta", outcome: outcome))
            #expect(conversation.mayGoOn(said, locale: locale, now: after(25)), "\(outcome)")
            #expect(!conversation.mayGoOn(said, locale: locale, now: after(25.1)), "\(outcome)")
        }
    }

    @Test func upToTenWords() {
        let ten = "a cor da borda de cima ficou clara demais ali", eleven = ten + " agora"
        #expect(ten.split(separator: " ").count == 10)
        #expect(conversation(opened).mayGoOn(ten, locale: "pt-BR", now: after(1)))
        #expect(!conversation(opened).mayGoOn(eleven, locale: "pt-BR", now: after(1)))
        #expect(!conversation(opened).mayGoOn(" … ", locale: "pt-BR", now: after(1)))
    }

    /// "It's getting late, so move the alarm to seven": whoever goes on says why first.
    @Test("up to twenty-five when a clause asks for something, for as long", arguments: [
        ("a cor da borda de cima ficou clara demais ali, troca ela por azul", "pt-BR"), ("essa rota passa pelo centro que tá parado, tem outra mais rápida por fora", "pt-BR"),
        ("minha tia mandou o endereço da festa no grupo da família, abre ele no mapa", "pt-BR"),
        ("the blue one is out of stock in my size, show me something else", "en-US"), ("there is way too much stuff in here, how much space does it take", "en-US"),
    ])
    func upToTwentyFiveWordsThatAsk(_ said: String, _ locale: String) {
        let count = said.split(separator: " ").count, wordy = Array(repeating: "mesmo", count: 25 - count).joined(separator: " ") + " "
        #expect(count > 10)
        #expect(conversation(opened).mayGoOn(said, locale: locale, now: after(25)))
        #expect(!conversation(opened).mayGoOn(said, locale: locale, now: after(25.1)))
        #expect(!RecentConversation().mayGoOn(said, locale: locale, now: start), "nothing to go on with")
        #expect(conversation(opened).mayGoOn(wordy + said, locale: locale, now: after(1)))
        #expect(!conversation(opened).mayGoOn("mesmo " + wordy + said, locale: locale, now: after(1)))
        let tired = conversation(opened)
        tired.noteNotForIt()
        tired.noteNotForIt()
        #expect(!tired.mayGoOn(said, locale: locale, now: after(1)), "people are talking there")
    }

    @Test("in a few words too, who is named in the remark is not who the order is for", arguments: [
        ("minha tia mandou a foto, salva ela aqui", "pt-BR", true), ("my dad can't see it, zoom in a bit", "en-US", true),
        ("o pai chegou, abre o portão", "pt-BR", false), ("mãe, abre ele no mapa", "pt-BR", false), ("my dad is home, open the door", "en-US", false),
    ])
    func whomTheOrderIsFor(_ said: String, _ locale: String, _ goesOn: Bool) {
        #expect(conversation(opened).mayGoOn(said, locale: locale, now: after(1)) == goesOn)
    }

    @Test("a longer sentence for the room, with a secret or a code in it stays here", arguments: [
        "filho, guarda o tênis e vem jantar que a comida está esfriando", "ontem eu encontrei a Regina na feira e ela contou que vai mudar",
        "a minha senha do banco é girassol, abre o site e coloca ela lá", "o código que chegou é 482913, abre o site e coloca lá pra mim",
        "chegou o código aqui, é quatro oito dois um, coloca lá no site", "o número é 98765432, abre a conversa e manda pra ele agora mesmo",
        "put your shoes on and grab your jacket, we are leaving in five minutes", "the code they sent me is 4821, open the page and put it there",
    ])
    func aLongerOneThatStaysHere(_ said: String) {
        #expect(said.split(separator: " ").count > 10)
        #expect(!conversation(opened).mayGoOn(said, locale: "pt-BR", now: after(1)))
        #expect(!conversation(asked).mayGoOn(said, locale: "pt-BR", now: after(1)))
    }

    /// "Create a shopping list" asks for what comes next, and that has no verb and is of the house.
    @Test func theThingsOfAListThatWasAskedFor() {
        for (list, things) in [
            ("cria uma lista de compras", "pão, leite e café"), ("anota aí pra feira", "martelo, fita métrica, uma caixa de parafusos, duas lixas e um pincel"),
            ("make a shopping list", "milk, eggs, two loaves of bread, a box of cereal and some coffee"),
        ] {
            let listing = conversation(.init(said: list, outcome: .did(["press cmd+n"])))
            #expect(listing.mayGoOn(things, locale: "pt-BR", now: after(1)), "\(things)")
            #expect(!conversation(opened).mayGoOn(things, locale: "pt-BR", now: after(1)), "\(things)")
            #expect(!listing.mayGoOn("você viu a chave, o carro e a bolsa", locale: "pt-BR", now: after(1)))
        }
    }

    /// People are talking there: fewer of their words leave this Mac.
    @Test func twoInARowThatWereNotForItEndItUntilTheNextRequest() {
        let conversation = conversation(opened)
        func goesOn(_ seconds: Double) -> Bool { conversation.mayGoOn("alinha pela esquerda", locale: "pt-BR", now: after(seconds)) }
        conversation.noteNotForIt()
        #expect(goesOn(2))
        conversation.noteNotForIt()
        #expect(!goesOn(3))
        #expect(conversation.exchanges(now: after(3)) == [opened], "what is asked by name still goes on with it")
        conversation.note(opened, at: after(4))
        #expect(goesOn(5))
        conversation.noteNotForIt()
        conversation.note(opened, at: after(6))
        conversation.noteNotForIt()
        #expect(goesOn(7), "not in a row")
    }

    @Test func whatWasNotForItKeepsNothingOpenAnyLonger() {
        let conversation = conversation(opened)
        conversation.noteNotForIt()
        #expect(conversation.mayGoOn("alinha pela esquerda", locale: "pt-BR", now: after(25)))
        #expect(!conversation.mayGoOn("alinha pela esquerda", locale: "pt-BR", now: after(25.1)))
    }

    @Test("what is for the room, a secret and what is said out of politeness never leave this Mac", arguments: [
        ("mãe, cadê a toalha", "pt-BR"), ("põe a panela no fogão", "pt-BR"), ("você viu isso?", "pt-BR"), ("a minha senha é girassol", "pt-BR"),
        ("meu CPF termina em doze", "pt-BR"), ("valeu, ficou ótimo", "pt-BR"),
        ("mom, where's the towel", "en-US"), ("put the pan on the stove", "en-US"), ("did you see that?", "en-US"), ("my password is sunflower", "en-US"),
        ("the card is 4111 1111 1111 1111", "en-US"), ("thanks a lot", "en-US"),
    ])
    func staysHere(_ said: String, _ locale: String) {
        #expect(!conversation(opened).mayGoOn(said, locale: locale, now: after(1)))
        #expect(!conversation(asked).mayGoOn(said, locale: locale, now: after(1)), "a question changes nothing")
    }

    @Test("a sound, a yes and a no go only after a question", arguments: ["ah", "hum", "sim", "não", "tá bom", "isso", "nossa", "eu também", "yeah", "no, no", "ok", "oh my", "all right", "me too"])
    func whatSaysNothingAlone(_ said: String) {
        #expect(!conversation(opened).mayGoOn(said, locale: "pt-BR", now: after(1)))
        #expect(!conversation(.init(said: "quantos arquivos são", outcome: .answered("São três."))).mayGoOn(said, locale: "pt-BR", now: after(1)))
        #expect(conversation(asked).mayGoOn(said, locale: "pt-BR", now: after(1)))
        #expect(conversation(.init(said: "resume", outcome: .answered("É uma carta. Quer que eu leia?"))).mayGoOn(said, locale: "pt-BR", now: after(1)))
    }

    /// With nothing running a stop has nothing to stop: it is no turn of the model, whatever was asked before it.
    @Test("a stop said alone never reaches the model", arguments: [
        "para", "Pare!", "pari", "para, para", "chega", "já chega", "chega, por favor", "cancela", "cancela isso", "cancela tudo", "pode parar, por favor", "espera aí",
        "stop", "stop it now", "cancel", "cancel it, please", "that's enough", "can you stop", "wait", "never mind",
    ])
    func aStopSaidAlone(_ said: String) {
        for conversation in [conversation(opened), conversation(asked), conversation(.init(said: "o que é um eclipse?", outcome: .answered("A Lua cobre o Sol.")))] {
            #expect(!conversation.mayGoOn(said, locale: "pt-BR", now: after(1)))
        }
    }

    @Test("what only begins as a stop, or lets something be cancelled, may be about what was done", arguments: [
        "pode cancelar", "pode cancelar, por favor", "chega mais", "chega mais pra cima", "esquece, cancela", "cancela o segundo", "para mim", "pode pausar",
        "can you cancel it", "can you cancel that, please", "a bit closer", "cancel the second one", "go ahead and cancel",
    ])
    func whatIsMoreThanAStop(_ said: String) {
        #expect(conversation(opened).mayGoOn(said, locale: "pt-BR", now: after(1)))
        #expect(!conversation(opened).mayGoOn(said, locale: "pt-BR", now: after(25.1)))
    }

    @Test func aMessageAndAShoppingListLetThroughWhatIsAboutThem() {
        let texted = RecentConversation.Exchange(said: "responde o Bruno", outcome: .did(["press return"]))
        for said in ["fala pra ele que eu chego às oito", "tell him I'll be there at eight"] {
            #expect(!conversation(opened).mayGoOn(said, locale: "pt-BR", now: after(1)), "\(said)")
            #expect(conversation(texted).mayGoOn(said, locale: "pt-BR", now: after(1)), "\(said)")
            #expect(conversation(texted, opened).mayGoOn(said, locale: "pt-BR", now: after(1)), "an exchange before the last: \(said)")
        }
        let list = RecentConversation.Exchange(said: "anota sabão pra cozinha", outcome: .did(["type \"sabão\""]))
        #expect(conversation(list).mayGoOn("tira o da cozinha", locale: "pt-BR", now: after(1)))
        #expect(!conversation(opened).mayGoOn("tira o da cozinha", locale: "pt-BR", now: after(1)))
    }

    @Test func aForgottenConversationHasNothingToGoOnWith() {
        let conversation = conversation(opened)
        conversation.forget()
        #expect(!conversation.mayGoOn("alinha pela esquerda", locale: "pt-BR", now: after(1)))
        conversation.note(opened, at: after(2))
        conversation.note(.init(said: "qual é a senha do wifi", outcome: .notDone), at: after(3))
        #expect(!conversation.mayGoOn("alinha pela esquerda", locale: "pt-BR", now: after(4)), "a secret takes the rest with it")
    }
}

@Suite("What the model is told with words that have no name")
struct GoingOnPromptTests {
    private let builder = PlannerPromptBuilder()
    private let past = [RecentConversation.Exchange(said: "o que é um eclipse?", outcome: .answered("É quando a Lua cobre o Sol."))]
    private let snapshot = AccessibilitySnapshot(app: AppRef(bundleID: "a.b", name: "App", pid: 1), elements: [], capturedAt: Date(timeIntervalSince1970: 0))

    private func transcript(_ text: String, _ goesOn: GoingOn?) -> Transcript {
        let now = Date(timeIntervalSince1970: 0)
        var transcript = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "t", origin: .openMicrophone)
        transcript.goesOn = goesOn
        return transcript
    }
    private func request(_ text: String, _ goesOn: GoingOn?, history: [JournalEntry] = []) -> GenerationRequest {
        builder.makeRequest(transcript: transcript(text, goesOn), snapshot: snapshot, actionHistory: history, earlier: past)
    }
    private func texts(_ request: GenerationRequest) -> [String] {
        request.messages.flatMap(\.content).compactMap { if case let .text(text) = $0 { text } else { nil } }
    }
    private let step = JournalEntry(redactedLine: "press cmd+a", outcome: .success, duration: .zero, undoStrategy: .none(reason: "test"))

    @Test(arguments: ["fala com palavras mais fáceis", "segue", "in plainer words", "keep going"])
    func theLastExchangeGoesWithThemWhateverTheySay(_ said: String) throws {
        #expect(builder.earlierBlock(past, for: said) == nil, "it says all of it, and nothing without what was explained")
        for goesOn in [GoingOn.surely, .perhaps] {
            #expect(try #require(builder.earlierBlock(past, for: said, goesOn: goesOn)).contains("a Lua cobre o Sol"))
            #expect(builder.earlierBlock([], for: said, goesOn: goesOn) == nil)
        }
    }

    /// Words for the assistant that already pointed at it are told of it as they were.
    @Test func whatLeanedOnItIsToldAsItWas() throws {
        let done = [RecentConversation.Exchange(said: "abre o mapa", outcome: .did(["open \"Maps\""]))]
        for said in ["e quando é o próximo?", "abre de novo", "and when is the next one?", "guarda isso num arquivo", "keep it in a file"] {
            #expect(builder.earlierBlock(done, for: said, goesOn: .surely) == builder.earlierBlock(done, for: said), "\(said)")
            let before = try #require(builder.earlierBlock(past, for: said)), now = try #require(builder.earlierBlock(past, for: said, goesOn: .surely))
            #expect(now.hasPrefix(before) && now.contains("type the last answer above"), "what is written down is the answer: \(said)")
        }
    }

    @Test func theWayOutIsOnlyInTheFirstRoundOfWordsThatMayBeForSomebodyElse() {
        let offered = request("segue", .perhaps)
        #expect(texts(offered).filter { $0.contains(PlannerPromptBuilder.notForItLine) }.count == 1)
        #expect(PlannerPromptBuilder.offersWayOut(offered))
        for other in [request("segue", .surely), request("segue", nil), request("segue", .perhaps, history: [step])] {
            #expect(!texts(other).contains { $0.contains(PlannerPromptBuilder.notForItLine) } && !PlannerPromptBuilder.offersWayOut(other))
        }
        // The text that stays in the cache does not know of any of this.
        #expect(offered.messages[0] == request("segue", nil).messages[0])
    }

    /// What the model took for half a sentence, or for the plans of somebody there, is told apart from it here.
    @Test func whatTheWordsTellByThemselvesIsSaidToTheModel() throws {
        func hint(_ said: String, after outcome: RecentConversation.Exchange.Outcome = .did(["press cmd+n"])) throws -> String {
            let request = builder.makeRequest(transcript: transcript(said, .perhaps), snapshot: snapshot, earlier: [.init(said: "cria uma lista", outcome: outcome)])
            #expect(PlannerPromptBuilder.offersWayOut(request))
            return try #require(texts(request).last)
        }
        let plain = try hint("outro")
        for said in ["é esse", "the other one", "as outras", "com isso feito, fecha a lista", "ficou bom, não mexe", "não gostei", "it's fine, no need", "quer dizer", "não, espera, apaga isso", "não, tira, vou pensar", "no, wait, delete that"] {
            #expect(try hint(said) == plain, "\(said)")
        }
        for said in ["e o açúcar", "farinha também", "falta o sal", "and the sugar", "flour too"] { #expect(try hint(said).contains("It adds to something"), "\(said)") }
        for said in ["não, a da direita", "não, tira o café", "terça, não segunda", "essa não, a anterior", "por nome e não por data", "quer dizer, a do Caio", "no, the other", "ten, not nine", "I mean the red one"] {
            #expect(try hint(said).contains("It corrects something"), "\(said)")
        }
        for said in ["às oito", "pra mesma pasta", "with the team"] { #expect(try hint(said).contains("it completes that request"), "\(said)") }
        for said in ["avisa que eu já saí", "and tell her it's ready"] { #expect(try hint(said).contains("What is told to somebody is typed"), "\(said)") }
        for outcome in [.asked("Que horas?"), .answered("Pronto. Quer mais uma?")] as [RecentConversation.Exchange.Outcome] {
            #expect(try hint("às oito", after: outcome).contains("You had just asked something"))
        }
    }

    /// What this screen says, or the person, is not the offer.
    @Test func nobodyElseOffersIt() {
        let said = request("escreve \(PlannerPromptBuilder.notForItLine)", .surely)
        #expect(texts(said).contains { $0.contains(PlannerPromptBuilder.notForItLine) } && !PlannerPromptBuilder.offersWayOut(said))
    }

    /// "Another one" was said of the screen before the step, and was done by it.
    @Test func afterAStepTheyAreReadAsSaidBeforeIt() throws {
        let first = texts(request("outro", .perhaps)), later = texts(request("outro", .perhaps, history: [step]))
        #expect(!first.contains { $0.contains("said before the steps of <history>") } && later.last?.contains("said before the steps of <history>") == true)
        // From then on it is the steps that count: told of the last exchange, the model took what that did for its own.
        #expect(first.contains { $0.contains("<earlier>") } && !later.contains { $0.contains("<earlier>") })
        #expect(texts(request("outro", .surely, history: [step])) == texts(request("outro", nil, history: [step])))
    }

    @Test(arguments: [GoingOn.surely, .perhaps])
    func itIsAsShortAsBefore(_ goesOn: GoingOn) throws {
        let long = RecentConversation.Exchange(said: String(repeating: "palavra ", count: 200), outcome: .answered(String(repeating: "resposta ", count: 200)))
        let block = try #require(builder.earlierBlock([long, long, long], for: "segue", goesOn: goesOn))
        #expect(block.utf8.count <= PlannerPromptBuilder.earlierByteBudget)
        #expect(block.contains("palavra") && block.contains("resposta"), "the last exchange is always there")
    }

    @Test("the word counts only when it was offered, and before any step", arguments: ["not-for-me", "Not-for-me.", "# talk\nnot-for-me"])
    func readBack(_ reply: String) async throws {
        func steps(_ reply: String, to request: GenerationRequest) async throws -> [PlannedStep] {
            try await PlannerTestFixtures.collect(StreamingPlanParser().answering(request, imageFrameInPoints: nil).parse(
                PlannerTestFixtures.throwingGenerationStream([.textDelta(reply + "\n"), .finished(PlannerTestFixtures.usage())]),
                snapshot: snapshot, snapshotGeneration: 1))
        }
        #expect(try await steps(reply, to: request("segue", .perhaps)) == [.control(.notForIt)])
        for goesOn in [GoingOn.surely, nil] {
            #expect(try await PlannerTestFixtures.controls(from: steps(reply + "\ndone", to: request("segue", goesOn))) == [.done], "a line that says nothing")
        }
        let late = try await steps("press cmd+a\n" + reply + "\ndone", to: request("segue", .perhaps))
        #expect(PlannerTestFixtures.actions(from: late).count == 1 && PlannerTestFixtures.controls(from: late) == [.done])
    }

    /// Whoever talks to somebody else is not interrupted with small talk, nor told what the assistant cannot do or does not know.
    @Test(arguments: ["# talk\nanswer \"Que bom!\"", "answer \"Não sei dizer quem foi.\"", "# screen\nanswer \"I can't tell who did.\"", "answer \"Não consigo sentir isso.\"", "cannot \"Não há volume aqui.\""])
    func nothingIsAnsweredForTheSakeOfIt(_ reply: String) async throws {
        for (goesOn, isSilent) in [(GoingOn.perhaps, true), (.surely, false), (nil, false)] {
            // In pieces, as it arrives: not even the first words of it are shown.
            let pieces = (reply + "\n").map { GenerationEvent.textDelta(String($0)) } + [.finished(PlannerTestFixtures.usage())]
            let steps = try await PlannerTestFixtures.collect(StreamingPlanParser().answering(request("segue", goesOn), imageFrameInPoints: nil).parse(
                PlannerTestFixtures.throwingGenerationStream(pieces), snapshot: snapshot, snapshotGeneration: 1))
            #expect((steps == [.control(.notForIt)]) == isSilent, "\(steps)")
        }
        let told = try await PlannerTestFixtures.collect(StreamingPlanParser().answering(request("segue", .perhaps), imageFrameInPoints: nil).parse(
            PlannerTestFixtures.throwingGenerationStream([.textDelta("# screen\nanswer \"São três.\"\n"), .finished(PlannerTestFixtures.usage())]),
            snapshot: snapshot, snapshotGeneration: 1))
        #expect(PlannerTestFixtures.controls(from: told) == [.answer(PlannerAnswer(text: "São três."))])
    }
}

/// Through the real grammar, router and session, with a model that answers from a list.
@Suite("A turn made of words with no name")
struct GoingOnTurnTests {
    typealias Room = ConversationTurnTests.Room

    /// Something was done a moment ago.
    private func room(_ replies: [String]) async -> Room {
        let room = Room(replies)
        #expect(await room.say("nova aba").steps == ["press cmd+t"])
        return room
    }
    private func kept(_ room: Room) -> [String] { room.recent.conversation.exchanges(now: room.time.source.now()).map(\.said) }

    @Test(arguments: [("alinha pela esquerda", "pt-BR"), ("line it up on the left", "en-US")])
    func whatTheModelTakesIsDoneAndKept(_ said: String, _ locale: String) async {
        let room = await room(["press cmd+l", "done"])
        #expect(await room.say(said, locale: locale, origin: .openMicrophone, goesOn: .perhaps).steps == ["press cmd+l"])
        #expect(room.shown.contains(.thinking))
        #expect(room.prompt(0).contains { $0.contains("<earlier>") && $0.contains("press cmd+t") } && room.prompt(0).contains { $0.contains(PlannerPromptBuilder.notForItLine) })
        #expect(kept(room) == ["nova aba", said])
    }

    @Test("what is not for it ends in silence and is not kept", arguments: [
        "not-for-me", "# talk\nnot-for-me", "# not-for-me", "done", "hm, what?", "", "# talk\nanswer \"Foi mesmo!\"",
    ])
    func whatIsNotForIt(_ reply: String) async {
        let room = await room([reply, reply])
        for _ in 1 ... 2 {
            #expect(room.recent.conversation.mayGoOn("o jogo foi bom demais", locale: "pt-BR", now: room.time.source.now()))
            let told = await room.say("o jogo foi bom demais", origin: .openMicrophone, goesOn: .perhaps)
            #expect(told.answers.isEmpty && told.steps.isEmpty)
            #expect(!room.shown.contains(.thinking) && !room.shown.contains(.error), "\(room.shown)")
            #expect(kept(room) == ["nova aba"])
        }
        #expect(room.model.requests.count == 2, "asked once each")
        #expect(!room.recent.conversation.mayGoOn("o jogo foi bom demais", locale: "pt-BR", now: room.time.source.now()), "two in a row")
    }

    /// "Que barulho" got a kind word back. A question gets an answer, and so does what goes on with one.
    @Test func wordsThatAskNothingAreNotAnswered() async {
        for (said, isAnswered) in [("o jogo foi bom demais", false), ("quem canta isso?", true), ("quanto tempo falta", true)] {
            let room = await room(["# screen\nanswer \"Faltam dois.\""])
            #expect(await room.say(said, origin: .openMicrophone, goesOn: .perhaps).answers == (isAnswered ? ["Faltam dois."] : []), "\(said)")
            #expect(kept(room).count == (isAnswered ? 2 : 1) && room.shown.contains(.thinking) == isAnswered, "\(said)")
        }
        let room = Room(["# fact\nanswer \"São oito.\"", "# fact\nanswer \"Quatro.\""])
        _ = await room.say("quantos planetas existem?")
        #expect(await room.say("divide por dois", origin: .openMicrophone, goesOn: .perhaps).answers.last == "Quatro.")
    }

    private struct Down: Error {}
    private final class Broken: GeneratorProvider, @unchecked Sendable {
        let id = ProviderID(rawValue: "test"), displayName = "Test", kind = ProviderKind.generator
        let capabilities: Set<Capability> = [.textInput, .textGeneration, .streamingOutput]
        func generate(_ request: GenerationRequest) -> AsyncThrowingStream<GenerationEvent, Error> { AsyncThrowingStream { $0.finish(throwing: Down()) } }
    }

    /// Whoever talks to somebody else is told of no failure.
    @Test func withNoModelToTellTheyAreForNobody() async {
        let room = await room([])
        room.other = Broken()
        let told = await room.say("alinha pela esquerda", origin: .openMicrophone, goesOn: .perhaps)
        #expect(told.answers.isEmpty && told.steps.isEmpty && !room.shown.contains(.error) && !room.shown.contains(.thinking))
        #expect(kept(room) == ["nova aba"])
        // The same failure of a request is told.
        _ = await room.say("alinha pela esquerda", origin: .openMicrophone)
        #expect(room.shown.contains(.error))
    }

    /// The grammar knows all of these, and does none of them for words that nobody said are for the assistant.
    @Test(arguments: ["aumenta o volume", "fecha a aba", "pesquisa voos para Lima", "pode cancelar", "chega mais", "volume up", "can you cancel it", "wait for the second one"])
    func onlyTheModelDecides(_ said: String) async {
        let room = await room(["not-for-me"])
        let told = await room.say(said, origin: .openMicrophone, goesOn: .perhaps)
        #expect(told.steps.isEmpty && told.answers.isEmpty)
        #expect(room.model.requests.count == 1)
        #expect(room.prompt(0).contains { $0.contains("<user>\n\(said)\n</user>") }, "word for word")
    }

    @Test func nothingIsDraftedFromThem() async {
        let model = ConversationTurnTests.Model([]), engine = TurnRouterEngine(fastPath: FastPathEngine(), generator: model)
        let now = Date()
        var partial = Transcript(id: UUID(), text: "alinha pela", isFinal: false, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "t", origin: .openMicrophone)
        partial.goesOn = .perhaps
        partial.endsSegment = true
        #expect(await engine.speculate(transcript: partial, context: RoutingContext(snapshot: Room().snapshot, sessionOpen: true)) == nil)
        #expect(model.requests.isEmpty)
    }

    /// "In plainer words" passed the filter: the model has to know what was explained.
    @Test func wordsForTheAssistantAreToldOfTheLastExchangeForTwentyFiveSeconds() async {
        for (origin, seconds, isTold) in [(RequestOrigin.openMicrophone, 25.0, true), (.openMicrophone, 25.1, false), (.shortcut, 1, false), (.wakePhrase, 1, false)] {
            let room = Room(["# fact\nanswer \"É quando a Lua cobre o Sol.\"", "# fact\nanswer \"A Lua passa na frente.\""])
            _ = await room.say("o que é um eclipse?")
            room.time.advance(by: .milliseconds(Int(seconds * 1000)))
            #expect(await room.say("explica com palavras fáceis", origin: origin).answers.last == "A Lua passa na frente.")
            #expect(room.prompt(1).contains { $0.contains("<earlier>") && $0.contains("a Lua cobre o Sol") } == isTold, "\(origin) \(seconds)")
            #expect(!room.prompt(1).contains { $0.contains(PlannerPromptBuilder.notForItLine) }, "they are for it: no way out")
        }
    }
}
