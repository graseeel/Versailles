import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Right after the web was searched for something, or something was answered, what is said of the same place or of another day goes on
/// with it, and gets an answer or is told that there is none.
@Suite("The same subject, with no name", .timeLimit(.minutes(5)))
struct SameSubjectTests {
    typealias Room = ConversationTurnTests.Room

    private static let forecast = "open-url https://www.google.com/search?q=previs%C3%A3o+do+tempo+Cambar%C3%A1+do+Sul"
    private static let start = ContinuousClock.now

    private func goesOn(_ said: String, _ seconds: Double = 5, after exchange: RecentConversation.Exchange, locale: String = "pt-BR") -> Bool? {
        let conversation = RecentConversation()
        conversation.note(exchange, at: Self.start)
        return conversation.goesOn(said, locale: locale, now: Self.start.advanced(by: .milliseconds(Int(seconds * 1000))))
    }

    /// The recognizer left the "?" out of both.
    @Test("a search is a subject, whatever its words", arguments: [
        ("e em Cambará do Sul", "Lá venta amanhã"), ("e em Cambará do Sul", "e amanhã"), ("e em Cambará do Sul?", "lá faz frio em julho?"), ("previsão do tempo em Lages", "e no fim de semana"),
        ("pesquisa hotel em Gramado", "tem estacionamento lá?"), ("vai chover em Curitiba amanhã?", "e lá faz frio à noite"),
    ])
    func afterASearch(_ before: String, _ said: String) {
        let exchange = RecentConversation.Exchange(said: before, outcome: .did([Self.forecast]))
        #expect(goesOn(said, after: exchange) == true)
        #expect(goesOn(said, 20, after: exchange) == true && goesOn(said, 20.1, after: exchange) == nil)
    }

    @Test("so is an answer", arguments: [
        ("Lá venta amanhã", "pt-BR"), ("e no sábado?", "pt-BR"), ("nessa cidade faz calor em janeiro", "pt-BR"), ("does it snow there in July", "en-US"), ("and tomorrow?", "en-US"),
    ])
    func afterAnAnswer(_ said: String, _ locale: String) {
        #expect(goesOn(said, after: .init(said: "Qual é a capital da Austrália?", outcome: .answered("Camberra.")), locale: locale) == true)
    }

    private static let rain = RecentConversation.Exchange(said: "Vai chover em Gramado no sábado?", outcome: .answered("Sim, à tarde."))
    private static let capital = RecentConversation.Exchange(said: "Qual é a capital da Austrália?", outcome: .answered("Camberra."))
    private static let here = RecentConversation.Exchange(said: "Vai chover amanhã?", outcome: .answered("Não."))

    /// Somebody tells the person beside them about the same trip: with no "?" and nothing of the sky, only the model can tell.
    @Test("what is told of the place to somebody there is in doubt", arguments: [
        "vai ficar cheio lá no sábado", "lá tem jogo amanhã", "vai ter show lá amanhã", "tem missa lá no domingo", "lá tem promoção hoje", "tá fechado lá hoje", "lá tem prova na segunda",
        "nessa cidade tem rodeio em maio", "lá fica lotado no feriado", "it's packed there on Saturday", "is it full there on Sunday", "vai ser corrido lá na sexta", "lá é bonito no outono",
    ])
    func whatIsToldOfThePlace(_ said: String) {
        for before in [Self.rain, Self.capital] { #expect(goesOn(said, after: before) == nil, "\(before.said)") }
    }

    /// The sky of a place needs one to have been asked about: "lá chove amanhã" is of somewhere else after "vai chover amanhã?".
    @Test("the sky is only of a place that was named", arguments: ["lá chove amanhã", "vai fazer sol lá no domingo", "lá faz frio em julho", "tá frio lá hoje", "nessa cidade neva em julho", "will it rain there tomorrow"])
    func theSkyOfAPlace(_ said: String) {
        for before in [Self.rain, Self.capital] { #expect(goesOn(said, after: before) == true, "\(before.said)") }
        for before in [Self.here, .init(said: "quem escreveu Dom Casmurro?", outcome: .answered("Machado de Assis."))] {
            #expect(goesOn(said, after: before) == nil && goesOn(said + "?", after: before) == true, "\(before.said)")
        }
    }

    /// "E sexta" goes on with what has a day: the weather, the hours of something, what happens somewhere.
    @Test("another day is only of what has one", arguments: ["e sexta", "e amanhã", "e no fim de semana", "e em julho", "and tomorrow", "and on Sunday morning"])
    func anotherDay(_ said: String) {
        for before in [
            Self.rain, Self.here, .init(said: "que horas abre o mercado municipal?", outcome: .answered("Às 7h.")), .init(said: "o museu do centro abre hoje?", outcome: .answered("Abre.")),
            .init(said: "What time does the library close?", outcome: .answered("At 8 pm.")), .init(said: "tem feira em Olinda?", outcome: .answered("Tem.")),
        ] { #expect(goesOn(said, after: before) == true, "\(before.said)") }
        for before in [
            Self.capital, .init(said: "quem escreveu Dom Casmurro?", outcome: .answered("Machado de Assis.")), .init(said: "o que é fotossíntese?", outcome: .answered("É como a planta faz energia.")),
            .init(said: "What is the capital of Australia?", outcome: .answered("Canberra.")),
        ] {
            #expect(goesOn(said, after: before) == nil, "\(before.said)")
            #expect(goesOn(said + "?", after: before) == true, "\(before.said)")
        }
    }

    /// The place stays the one asked about while the questions lean on it.
    @Test func thePlaceIsKeptThroughTheQuestions() {
        let conversation = RecentConversation()
        for exchange in [Self.rain, .init(said: "e no domingo?", outcome: .answered("Não."))] { conversation.note(exchange, at: Self.start) }
        let now = Self.start.advanced(by: .seconds(5))
        #expect(conversation.goesOn("lá venta muito", locale: "pt-BR", now: now) == true && conversation.goesOn("e segunda", locale: "pt-BR", now: now) == true)
    }

    /// In doubt, and not lost: the model is asked, and may say that it is for somebody there.
    @Test("what is in doubt is still asked about", arguments: ["lá tem jogo amanhã", "tem missa lá no domingo", "e sexta", "lá é bonito no outono"])
    func inDoubtItIsAsked(_ said: String) {
        let conversation = RecentConversation()
        conversation.note(Self.capital, at: Self.start)
        #expect(conversation.mayGoOn(said, locale: "pt-BR", now: Self.start.advanced(by: .seconds(5))))
    }

    @Test("a sum, the time and a page that was only opened are none", arguments: ["Lá venta amanhã", "e amanhã", "tem estacionamento lá?"])
    func afterAnythingElse(_ said: String) {
        #expect(goesOn(said, after: .init(said: "quanto é 20 vezes 30", outcome: .answered("20 × 30 = 600"), thread: .sum(.init(value: 600)))) != true)
        for exchange in [
            RecentConversation.Exchange(said: "abre o YouTube", outcome: .did(["open-url https://www.youtube.com/"])), .init(said: "abre o Google", outcome: .did(["open-url https://www.google.com/"])),
            .init(said: "nova aba", outcome: .did(["press cmd+t"])), .init(said: "pesquisa hotel e fecha a aba", outcome: .did([Self.forecast, "press cmd+w"])),
        ] { #expect(goesOn(said, after: exchange) == nil, "\(exchange.said)") }
        #expect(RecentConversation().goesOn(said, locale: "pt-BR") == nil)
    }

    @Test("nor is what is for somebody there", arguments: ["sei lá", "vai lá", "deixa pra lá", "lá em casa tá chovendo", "lá fora tá frio", "e amanhã você trabalha?", "ela mora lá?", "lá é legal"])
    func theRoom(_ said: String) {
        #expect(goesOn(said, after: .init(said: "e em Cambará do Sul", outcome: .did([Self.forecast]))) == nil)
    }

    // MARK: In a session

    private func afterTheForecast(_ replies: [String]) async -> Room {
        let room = Room([Self.forecast + "\n"] + replies)
        let told = await room.say("e em Cambará do Sul", origin: .wakePhrase)
        #expect(told.steps == [Self.forecast], "\(told)")
        room.time.advance(by: .seconds(6))
        return room
    }

    @Test("it is answered, and the model is told what came before")
    func itIsAnswered() async {
        let room = await afterTheForecast(["answer \"Sim, amanhã venta à tarde.\""])
        #expect(room.recent.conversation.goesOn("Lá venta amanhã", locale: "pt-BR", now: room.time.source.now()) == true)
        let told = await room.say("Lá venta amanhã", origin: .openMicrophone)
        #expect(told.answers.last == "Sim, amanhã venta à tarde.")
        #expect(room.prompt(1).contains { $0.contains("<earlier>") && $0.contains("Cambar") })
    }

    /// Never silence: it is searched for, with the place that was asked about.
    @Test("what the model does not know is searched for there", arguments: ["answer \"Não sei.\"", "answer \"Não tenho essa informação.\""])
    func itIsSearchedFor(_ reply: String) async throws {
        for (said, query) in [("Lá venta amanhã", "previsão do tempo Cambará do Sul venta amanhã"), ("e no sábado", "previsão do tempo Cambará do Sul no sábado")] {
            let room = await afterTheForecast([reply])
            let told = await room.say(said, origin: .openMicrophone), step = try #require(told.steps.last)
            let page = try #require(URLComponents(string: String(step.dropFirst("open-url ".count))))
            #expect(page.queryItems?.first { $0.name == "q" }?.value?.replacingOccurrences(of: "+", with: " ") == query, "\(step)")
        }
    }

    @Test("and what the model says it cannot find is told", arguments: ["nessa cidade venta amanhã", "Lá venta amanhã", "e amanhã"])
    func itIsTold(_ said: String) async {
        let room = await afterTheForecast(["cannot \"Não achei isso na tela.\""])
        _ = await room.say(said, origin: .openMicrophone)
        #expect(room.model.requests.count == 2 && room.said.contains("Não achei isso na tela."), "\(room.said)")
    }

    /// "Lá é caro" may be a remark: the model tells, and what it answers is said.
    @Test("words in doubt after a search get the answer the model gives them", arguments: [
        ("answer \"Em média, R$ 300 a diária.\"", ["Em média, R$ 300 a diária."]), ("not-for-me", []), ("answer \"Não sei.\"", []),
    ])
    func inDoubt(_ reply: String, _ answers: [String]) async {
        let room = await afterTheForecast([reply])
        #expect(room.recent.conversation.goesOn("lá é caro", locale: "pt-BR", now: room.time.source.now()) == nil)
        #expect(room.recent.conversation.mayGoOn("lá é caro", locale: "pt-BR", now: room.time.source.now()))
        let told = await room.say("lá é caro", origin: .openMicrophone, goesOn: .perhaps)
        #expect(told.answers == answers && told.steps.isEmpty)
    }

    /// "Lá" is the last place that was named, and not the first.
    @Test("the place is the last one that was asked about")
    func theLastPlace() throws {
        let earlier = [RecentConversation.Exchange(said: "vai chover em Curitiba hoje?", outcome: .answered("Não.")), .init(said: "e em Cambará do Sul?", outcome: .answered("Sim."))]
        func query(_ said: String, _ earlier: [RecentConversation.Exchange]) throws -> String? {
            try URLComponents(url: #require(UncertainAnswer.searchPage(for: said, after: earlier)), resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "q" }?.value
        }
        #expect(try query("lá venta amanhã", earlier) == "em Cambará do Sul venta amanhã")
        #expect(try query("e quantos habitantes ela tem?", [.init(said: "Qual é a capital da Austrália?", outcome: .answered("Camberra.")), .init(said: "e a população?", outcome: .answered("470 mil."))])?
            .contains("capital da Austrália") == true)
    }
}
