import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

@Suite("The question of which one, kept for its answer")
struct ItemQuestionTests {
    private func question(_ said: String = "Dá RT nesse post", by speaker: RequestSpeaker = .person,
                          on screen: AccessibilitySnapshot = PostScreens.feed()) throws -> ItemQuestion {
        let request = try #require(ItemRequest.read(said))
        guard case let .several(items) = ItemButtonFinder(screen).find(request) else {
            Issue.record("nothing was asked")
            throw CancellationError()
        }
        return try #require(ItemQuestion(request, said: said, by: speaker, items: items, on: screen))
    }

    private func chosen(_ text: String, open: Bool = true) throws -> String? {
        switch try question().reply(to: text, isOpen: open) {
        case let .picks(.item(item)): item.name
        case .picks(.pointed): "pointed"
        case let .doubts(items): items.map(\.name).joined(separator: ", ")
        case .refuses: "none"
        case nil: nil
        }
    }

    @Test(arguments: [
        ("o do Caio", "Caio Prado"), ("Caio", "Caio Prado"), ("Caio's", "Caio Prado"), ("o de Débora Lima", "Débora Lima"), ("o da Débora", "Débora Lima"),
        ("o primeiro", "Débora Lima"), ("o segundo", "Davi Rocha"), ("the second one", "Davi Rocha"), ("o último", "Caio Prado"),
        ("o de cima", "Débora Lima"), ("o do meio", "Davi Rocha"), ("o de baixo", "Caio Prado"), ("the top one", "Débora Lima"),
        ("the bottom one", "Caio Prado"), ("esse", "pointed"), ("nenhum", "none"),
    ])
    func anAnswerChooses(_ text: String, _ name: String) throws { #expect(try chosen(text) == name, "\(text)") }

    /// What recognizers write for the same name.
    @Test(arguments: [("o do David", "Davi Rocha"), ("David", "Davi Rocha"), ("David's", "Davi Rocha"), ("the one by David", "Davi Rocha"),
                      ("o do Kaio", "Caio Prado"), ("Kaio", "Caio Prado"), ("Kaio's post", "Caio Prado"), ("o da Debora", "Débora Lima")])
    func aNameIsHeardAsItSounds(_ text: String, _ name: String) throws { #expect(try chosen(text) == name, "\(text)") }

    @Test func theSameNameWinsOverOneThatSoundsLikeIt() throws {
        var posts = PostScreens.posts
        (posts[0].author, posts[0].handle) = ("David Lima", "dlima")
        let both = try question(on: PostScreens.feed(posts))
        #expect(both.reply(to: "o do Davi", isOpen: true) == .picks(.item(both.items[1])))
        #expect(both.reply(to: "David's", isOpen: true) == .picks(.item(both.items[0])))
    }

    @Test func twoThatSoundTheSameAreNotChosenFrom() throws {
        var posts = PostScreens.posts
        (posts[0].author, posts[0].handle) = ("Kaio Lima", "klima")
        (posts[1].author, posts[1].handle) = ("Caio Rocha", "crocha")
        (posts[2].author, posts[2].handle) = ("Davi Prado", "dprado")
        let asked = try question(on: PostScreens.feed(posts))
        #expect(asked.reply(to: "o do Cayo", isOpen: true) == nil)
        #expect(asked.reply(to: "Cayo's", isOpen: true) == nil)
        #expect(asked.reply(to: "o do David", isOpen: true) == .picks(.item(asked.items[2])))
    }

    @Test func whoCountsIsTheLessTrusted() throws {
        let order: [RequestSpeaker] = [.person, .caller, .anyone, .overheard, .loudspeaker]
        for (first, asking) in order.enumerated() {
            for (second, answering) in order.enumerated() {
                let asked = try question(by: asking)
                let answered = ItemAnswered(question: asked, reply: .picks(.pointed), heard: LoopTestFixtures.transcript("o segundo"))
                #expect(answered.speaker(answering) == order[max(first, second)])
            }
        }
    }

    /// A list with no "@": what opens each item is the text of the post itself.
    private func withNoAuthors(_ texts: [String]) -> AccessibilitySnapshot {
        PostScreens.screen("Mural", texts.enumerated().map { index, text in
            let top = 120 + Double(index) * 250
            return PostScreens.group("item.\(index)", Rect(x: 400, y: top, width: 600, height: 230), subrole: "AXDocumentArticle", [
                PostScreens.text("first.\(index)", text, at: 420, top + 10), PostScreens.button("like.\(index)", "Curtir", at: 420, top + 180),
            ])
        })
    }

    private func question(over screen: AccessibilitySnapshot, for request: ItemRequest = ItemRequest(action: .like)) throws -> ItemQuestion {
        let items = ItemButtonFinder(screen).items(for: request.action)
        return try #require(ItemQuestion(request, said: "curte esse post", by: .person, items: items, on: screen))
    }

    private func question(withOneBy author: String) throws -> ItemQuestion {
        var posts = PostScreens.posts
        (posts[1].author, posts[1].handle) = (author, "conta")
        return try question(over: PostScreens.feed(posts))
    }

    /// Thanks, praise and greetings are nobody's name, with the shortcut too.
    @Test(arguments: [("Bom Dia Brasil", "Bom dia!"), ("Bom Dia Brasil", "Bom."), ("Obrigado Rio", "Obrigado."), ("Good Morning Rio", "Good morning."), ("Good Morning Rio", "Good."),
                      ("Valeu Natalina", "Valeu!"), ("Thanks Giving", "Thanks."), ("Perfeito Souza", "Perfeito."), ("Pausa Dramática", "Pausa."), ("Stop Motion", "Stop.")])
    func courtesyAndPausesAreNoName(_ author: String, _ talk: String) throws {
        let asked = try question(withOneBy: author)
        for isOpen in [true, false] { #expect(asked.reply(to: talk, isOpen: isOpen) == nil, "\(talk)") }
        #expect(asked.reply(to: "o do \(author)", isOpen: true) == .picks(.item(asked.items[1])), "\(author)")
    }

    /// In an open microphone, a name with no "do" is the first one or the whole.
    @Test func onlyTheFirstOrTheWholeNameIsSaidAlone() throws {
        let asked = try question(withOneBy: "Ana da Luz"), hers = ItemQuestion.Reply.picks(.item(asked.items[1]))
        for text in ["Ana", "Ana da Luz", "a Ana", "o da Luz", "the one by Luz", "Luz's"] { #expect(asked.reply(to: text, isOpen: true) == hers, "\(text)") }
        for text in ["A luz.", "Luz", "conta"] { #expect(asked.reply(to: text, isOpen: true) == nil, "\(text)") }
        #expect(asked.reply(to: "Luz", isOpen: false) == hers)
    }

    @Test(arguments: [("Obrigado a todos pelos parabéns", "Obrigado."), ("Bom dia pessoal do bairro", "Bom dia pessoal"), ("O jantar de ontem na serra", "Jantar!"), ("Thanks for the birthday wishes", "Thanks."),
                      ("Volta às aulas na serra", "volta"), ("Pausa para o café", "pausa"), ("O próximo passo da obra", "próximo"), ("Volta às aulas na serra", "o da volta")])
    func aWordOfThePostIsNoName(_ text: String, _ said: String) throws {
        let asked = try question(over: withNoAuthors(["Choveu bastante na praia", text, "Terminei de ler um livro"]))
        for isOpen in [true, false] { #expect(asked.reply(to: said, isOpen: isOpen) == nil, "\(said)") }
        #expect(asked.reply(to: "o segundo", isOpen: true) == .picks(.item(asked.items[1])))
    }

    /// A product is called by its own name.
    @Test func aProductIsCalledByItsName() throws {
        let asked = try question(over: PostScreens.shop(), for: ItemRequest(action: .save, thing: .product))
        #expect(asked.reply(to: "o prato", isOpen: false) == .picks(.item(asked.items[2])))
        #expect(asked.reply(to: "a caneca", isOpen: false) == nil)
    }

    @Test(arguments: [("Caio", true), ("o Caio", true), ("esse", true), ("this", true), ("o do Caio", false), ("Caio's", false), ("o segundo", false), ("the top one", false), ("esse post", false)])
    func aLooseAnswerIsAnybodys(_ text: String, _ isLoose: Bool) throws {
        let asked = try question()
        func counts(_ origin: RequestOrigin) throws -> RequestSpeaker {
            var heard = LoopTestFixtures.transcript(text)
            heard.origin = origin
            return ItemAnswered(question: asked, reply: try #require(asked.reply(to: text, isOpen: origin == .openMicrophone)), heard: heard).speaker(.person)
        }
        #expect(try counts(.openMicrophone) == (isLoose ? .overheard : .person), "\(text)")
        #expect(try counts(.shortcut) == .person, "\(text)")
    }

    /// Said in the room while the question waits.
    @Test(arguments: [
        "o do vizinho", "o Caio chegou", "o segundo tempo começou", "Caio, vem jantar", "fala com o Caio", "o Davi e o Caio", "o do Caio eu já vi", "o do Caio?",
        "na segunda", "um segundo", "isso", "não", "o quarto", "o último ônibus já foi", "a Débora ligou pra você", "esse menino não para", "deixa o Caio dormir",
        "o de cima fez barulho ontem", "Caio's dad is here", "the second half started", "the top shelf", "do meio pra lá", "a mãe do Caio", "o irmão do Davi",
        "é", "o post", "the neighbor's",
    ])
    func talkChoosesNothing(_ text: String) throws { #expect(try chosen(text) == nil, "\(text)") }

    @Test func itLastsThirtySecondsAndOneAnswer() throws {
        let recent = RecentRequest(), start = ContinuousClock.now
        recent.ask(try question(), at: start)
        #expect(recent.question(now: start + .seconds(30)) != nil)
        #expect(recent.question(now: start + .seconds(31)) == nil)
        #expect(recent.takeQuestion(now: start + .seconds(31), wasOpen: false) == nil)

        recent.ask(try question(), at: start)
        #expect(recent.takeQuestion(now: start + .seconds(5), wasOpen: false) != nil)
        #expect(recent.question(now: start + .seconds(5)) == nil)
    }

    @Test func closingTheConversationOrLockingTheScreenEndsIt() throws {
        let recent = RecentRequest(), now = ContinuousClock.now
        recent.ask(try question(), at: now)
        recent.forgetLine()
        #expect(recent.question(now: now) != nil)
        recent.forget()
        #expect(recent.question(now: now) == nil)
        recent.ask(try question(), at: now)
        recent.conversation.forget()
        // Counted for good, and not only while there was something said.
        #expect(recent.conversation.exchanges(now: now).isEmpty)
        #expect(recent.question(now: now) == nil)
    }

    /// A page of money lets nothing said on it be kept, by a request still running either. What it asked is still to be answered.
    @Test func aPageThatKeepsNothingLeavesTheQuestion() throws {
        let recent = RecentRequest(), now = ContinuousClock.now, conversation = recent.conversation, begun = conversation.timesForgotten
        conversation.note(.init(said: "Abre as notas", outcome: .did(["open \"Notas\""])), at: now)
        recent.ask(try question(), at: now)
        conversation.forgetWhatWasSaid()
        conversation.note(.init(said: "Paga 350 para a Lia", outcome: .notDone), at: now, begun: begun)
        #expect(conversation.exchanges(now: now).isEmpty)
        #expect(recent.question(now: now) != nil)
        conversation.forget()
        #expect(recent.question(now: now) == nil)
    }

    /// By the distance from the middle, Davi would come first: "o segundo" has to be the second said and the second shown.
    @Test func theQuestionNamesThemInTheOrderOfTheScreen() throws {
        #expect(try question().items.map(\.name) == ["Débora Lima", "Davi Rocha", "Caio Prado"])
    }

    @Test func sideBySideNoneIsAbove() throws {
        var screen = PostScreens.shop()
        screen.windowTitle = "Loja"
        let items = ItemButtonFinder(screen).items(for: .save)
        let asked = try #require(ItemQuestion(ItemRequest(action: .save, thing: .product), said: "salva esse produto", by: .person, items: items, on: screen))
        #expect(asked.reply(to: "o de cima", isOpen: false) == nil)
        #expect(asked.reply(to: "o segundo", isOpen: false) == .picks(.item(asked.items[1])))
    }

    // MARK: - The screen, read again

    private func again(_ change: (inout [PostScreens.Post]) -> Void) throws -> ItemButtonFinder.Found {
        let asked = try question()
        var posts = PostScreens.posts
        change(&posts)
        return ItemButtonFinder(PostScreens.feed(posts, generation: 2)).find(chosen: asked.items[2], for: asked.request)
    }

    @Test func theChosenOneIsFoundWhereverItWent() throws {
        guard case let .press(item) = try again({ posts in
            posts.removeFirst()
            for index in posts.indices { posts[index].top -= 270 }
        }) else {
            Issue.record("not found")
            return
        }
        #expect(item.name == "Caio Prado")
    }

    @Test func anotherInItsPlaceIsNotIt() throws {
        #expect(try again { $0[2] = .init(author: "Ana Luz", handle: "ana", words: "Bom dia para quem acordou agora", top: 660) } == .none)
        // Another one by the same person is not it either.
        #expect(try again { $0[2].words = "Bom dia para quem acordou agora" } == .none)
        #expect(try again { $0.removeLast() } == .none)
    }

    @Test(arguments: [("Dia 12 do desafio", "Dia 13 do desafio"), ("Gol do Brasil agora", "Gol do Chile agora"), ("Corri 5 h hoje", "Corri 6 h hoje"), ("3 dias", "2 dias"), ("Vol. 1", "Vol. 2")])
    func oneWordOrNumberIsAnotherPost(_ old: String, _ new: String) throws {
        var posts = PostScreens.posts
        posts[2].words = old
        let asked = try question(on: PostScreens.feed(posts)), chosen = asked.items[2]
        posts[2].words = new
        #expect(ItemButtonFinder(PostScreens.feed(posts, generation: 2)).still(chosen, for: .repost) == nil)
        // A new one above it, in its old place: the old one is followed.
        posts[1] = posts[2]
        posts[1].top = 390
        (posts[2].words, posts[2].top) = (old, 930)
        #expect(ItemButtonFinder(PostScreens.feed(posts, generation: 3)).still(chosen, for: .repost)?.frame?.minY == 930)
    }

    /// The time goes by and the counts go up in the same post.
    @Test(arguments: ["3 h", "5min", "há 2 minutos", "agora", "3 days ago"])
    func theTimeOfThePostChangesByItself(_ time: String) throws {
        var posts = PostScreens.posts
        let asked = try question()
        (posts[2].time, posts[2].top) = (time, 700)
        #expect(ItemButtonFinder(PostScreens.feed(posts, generation: 2)).still(asked.items[2], for: .repost) != nil, "\(time)")
    }

    @Test func whatThePageWritesIsNoOtherPost() {
        let old = ItemContent(label: nil, texts: ["Caio Prado", "2 h", "A lua está linda", "488 curtidas"])
        #expect(old == ItemContent(label: nil, texts: ["Caio Prado", "3 h", "A lua está linda", "1,2 mil curtidas"]))
        let grown = ItemContent(label: nil, texts: ["Caio Prado", "2 h", "A lua está linda", "Mostrar mais", "Imagem"])
        #expect(old != grown && old.isLoosely(grown))
        #expect(!old.isLoosely(ItemContent(label: nil, texts: ["Caio Prado", "2 h", "A lua está cheia"])))
    }

    @Test func anotherPageIsNotTheOneAskedAbout() throws {
        var screen = PostScreens.feed()
        (screen.windowTitle, screen.pageFingerprint) = ("(3) Início", 1)
        let asked = try question(on: screen)
        screen.windowTitle = "(4) Início"
        #expect(asked.isAbout(screen))
        screen.pageFingerprint = 2
        #expect(!asked.isAbout(screen))
        screen.pageFingerprint = nil
        #expect(asked.isAbout(screen))
        screen.windowTitle = "Mensagens"
        #expect(!asked.isAbout(screen))
        screen = PostScreens.feed()
        screen.app = AppRef(bundleID: "dev.test.other", name: "Other", pid: 4)
        #expect(!asked.isAbout(screen))
    }
}
