import Foundation
import Testing
@testable import VersaillesCore

/// Requests that seven voices said and the recognizers wrote right, or almost, and that were ignored or opened something else:
/// "Abre o Notas" as "Abriu notas", "Vai para o meio" opening Mail, "Nova janela" set aside as talk.
@Suite("Orders heard as something that sounds the same")
struct HeardOrderTests {
    /// As the catalog of a Mac answers: whole names, and near ones by ear.
    private struct Apps: FastPathApplicationResolving {
        static let names = ["safari": "Safari", "notas": "Notas", "mail": "Mail", "tempo": "Tempo", "casa": "Casa", "loja": "Loja", "google chrome": "Google Chrome"]
        static let near = ["meio": "Mail", "app": "Mail", "gmail": "Mail", "aula": "Mail", "notchas": "Notas"]
        private static func app(_ name: String?) -> FastPathApplication? { name.map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") } }
        func resolveApplication(named name: String) -> FastPathApplication? { application(wholeNamed: name) ?? Self.app(Self.near[name]) }
        func resolveExactApplication(named name: String) -> FastPathApplication? { Self.app(Self.names[name.lowercased()]) }
        func application(wholeNamed name: String) -> FastPathApplication? { Self.app(Self.names[name == "chrome" ? "google chrome" : name]) }
        func isApplicationRunning(bundleID: String) -> Bool? { true }
    }
    private let engine = FastPathEngine(appResolver: Apps())

    private func said(_ text: String, _ origin: RequestOrigin, sound: Bool? = false) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "parakeet-local",
                          origin: origin, soundWhileSaid: sound)
    }
    private func evaluate(_ transcript: Transcript, after line: String? = nil) -> FastPathDecision {
        engine.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: line)
    }
    private func passes(_ text: String) -> Bool {
        OpenMicrophoneFilter.isForTheAssistant(text, route: evaluate(said(text, .openMicrophone)).route)
    }
    private func lines(_ decision: FastPathDecision) -> [String] { decision.actions.compactMap { try? $0.line } }

    // MARK: - The command it was

    /// The same with the shortcut, by the name, and in the open window with nothing playing.
    @Test(arguments: [
        ("Abriu notas.", "abre o Notas"), ("Abriu Notas.", "abre o Notas"), ("Abriu o Safari.", "abre o Safari"), ("Abriu o Chrome", "abre o Chrome"),
        ("Abri o YouTube.", "abre o YouTube"), ("Abriu o YouTube.", "abre o YouTube"), ("Abriu o Gmail", "abre o Gmail"), ("Abriu uma nova aba.", "nova aba"),
        ("abriu o notas", "abre o Notas"), ("Fecham notas.", "fecha o Notas"), ("Fecha-o notas.", "fecha o Notas"),
        ("Fecha um notas.", "fecha o Notas"), ("Abre um Safari.", "abre o Safari"), ("Abre um Gmail.", "abre o Gmail"),
        ("Abriu notas e cria uma nova nota.", "abre o Notas e cria uma nova nota"),
        ("Tirar o som.", "tira o som"), ("Tocar a próxima música", "toca a próxima música"), ("É criar uma nova nota", "cria uma nova nota"),
        ("Fechar a aba.", "fecha a aba"), ("Pausar o vídeo", "pausa o vídeo"),
        ("Des faz.", "desfaz"), ("Disfaz", "desfaz"), ("Sirá a legenda.", "tira a legenda"), ("Será a legenda.", "tira a legenda"),
        ("Attualiza a página.", "atualiza a página"),
        ("Nova Ava.", "nova aba"), ("Nova Abba.", "nova aba"), ("Ava anterior.", "aba anterior"), ("A da anterior.", "aba anterior"),
        ("Vai para a terceira água.", "vai para a terceira aba"), ("Abre uma nova água.", "abre uma nova aba"), ("Última Ava", "última aba"),
    ])
    func isDoneAsTheCommand(heard: String, command: String) {
        for origin in [RequestOrigin.shortcut, .wakePhrase, .openMicrophone] {
            let wanted = evaluate(said(command, .shortcut)), found = evaluate(said(heard, origin))
            #expect(found.route == .local && (!found.actions.isEmpty || found.intent != nil), "\(heard) \(origin)")
            #expect(found.actions == wanted.actions && found.intent == wanted.intent, "\(heard) \(origin)")
        }
        #expect(passes(heard), "\(heard)")
    }

    @Test func aVerbThatIsNoWordIsWrittenRight() {
        #expect(engine.restored(said("Attualiza a página.", .openMicrophone)).text == "Atualiza a página.")
        #expect(engine.restored(said("Pauza.", .shortcut)).text == "Pausa.")
        #expect(engine.restored(said("Atualiza a página.", .openMicrophone)).text == "Atualiza a página.")
        #expect(passes("Attualiza a página."))
    }

    @Test func theNameStaysInFront() {
        #expect(engine.restored(said("Versailles, abriu notas.", .openMicrophone)).text == "Versailles, abre notas.")
        #expect(engine.isAnOrderHeardWrong("abriu notas") && engine.isAnOrderHeardWrong("fecham notas."))
        #expect(!engine.isAnOrderHeardWrong("abriu as portas") && !engine.isAnOrderHeardWrong("abriu o tempo") && !engine.isAnOrderHeardWrong("abre o Notas"))
    }

    // MARK: - What had no rule

    @Test(arguments: ["Nova janela.", "nova janela", "New window."])
    func aNewWindowIsAskedForInTheRoomToo(text: String) {
        #expect(lines(evaluate(said(text, .openMicrophone))) == ["press cmd+n"])
        #expect(passes(text))
        #expect(evaluate(said(text, .openMicrophone, sound: true)).route == .ignore)
    }

    @Test(arguments: [
        "Reabre a aba fechada.", "reabre aba fechada", "reabre a aba", "Reabre a última aba.", "abre de novo a aba que eu fechei", "abre a última aba fechada",
        "reopen the closed tab", "reopen the last tab", "open the tab I closed",
    ])
    func theClosedTabComesBack(text: String) {
        for origin in [RequestOrigin.shortcut, .wakePhrase, .openMicrophone] {
            #expect(evaluate(said(text, origin)).actions == [TabCommands.reopening], "\(text) \(origin)")
        }
        #expect(passes(text))
        // Something plays: it needs the name or the shortcut, as before.
        #expect(!evaluate(said(text, .openMicrophone, sound: true)).onlyMovesTheScreen(saying: text))
    }

    @Test(arguments: ["reabre a aba do banco", "abre de novo a aba", "reabre a loja", "abre a aba"])
    func onlyTheLastClosedTabIsMeant(text: String) {
        #expect(evaluate(said(text, .shortcut)).actions != [TabCommands.reopening], "\(text)")
    }

    @Test func aWordThatResemblesAnAppOpensNone() {
        for text in ["Vai para o meio.", "Abre um app.", "abre o app", "vai para a aula", "abre um negócio"] {
            for origin in [RequestOrigin.shortcut, .openMicrophone] { #expect(evaluate(said(text, origin)).actions.isEmpty, "\(text) \(origin)") }
        }
        #expect(lines(evaluate(said("Abre o Mail.", .shortcut))) == ["open \"Mail\""])
        #expect(lines(evaluate(said("abre a casa", .shortcut))) == ["open \"Casa\""])
        // A name that only sounds like one still opens.
        #expect(lines(evaluate(said("abre o Notchas", .shortcut))) == ["open \"Notas\""])
    }

    @Test func gmailIsThePage() {
        #expect(lines(evaluate(said("Abre o Gmail.", .shortcut))) == ["open-url https://mail.google.com"])
        #expect(!lines(evaluate(said("fecha o Gmail", .shortcut))).contains { $0.contains("Mail\"") })
    }

    @Test(arguments: ["Próxima.", "A anterior."])
    func theNextOfNothingLeavesTheMediaAlone(text: String) throws {
        #expect(evaluate(said(text, .openMicrophone)).route == .ignore)
        #expect(evaluate(said(text, .wakePhrase)).route == .planner)
        // Right after a change of tab, or with something playing, it is what it was.
        let action = try #require(TabCommands.actions(offset: 1).first)
        let tab = try action.line
        #expect(!evaluate(said(text, .openMicrophone), after: tab).actions.isEmpty)
        #expect(evaluate(said(text, .wakePhrase, sound: true)).intent != nil)
    }

    @Test(arguments: [
        "Me lembra de ligar para o banco amanhã.", "me lembra de comprar leite", "Pesquisa receita de pão de queijo.", "Pesquisa a receita de pão de queijo.",
        "pesquisa como se faz arroz", "Copiar isso.",
        // What it ends in is also the house or the street, but it is of the screen.
        "criar uma pasta chamada Escola", "criar uma pasta chamada Trabalho", "abrir a pasta Trabalho", "abrir a pasta Escola", "abrir o site da escola",
        "baixar o arquivo da aula", "mudar o título para Minha casa", "fechar a aba do trabalho", "criar uma nota sobre a escola",
        "abre o Casa", "abra o Casa", "abrir o Casa", "fecha o Casa",
        "me lembra de pôr o lixo na rua", "me lembra de ver o contrato", "me lembra de ir ao banco",
    ])
    func isForTheAssistant(text: String) { #expect(passes(text), "\(text)") }

    // MARK: - Limits

    @Test func whatTheLoudspeakerMayHaveSaidIsLeft() {
        for text in ["Abriu notas.", "Fecham notas.", "Tirar o som.", "Nova Ava.", "Disfaz."] {
            #expect(engine.restored(said(text, .openMicrophone, sound: true)).text == text)
        }
    }

    @Test(arguments: ["Enviar a mensagem", "Apagar a nota", "Pagar a conta", "Abriu o Safari?", "Fecha a água", "Fecha a aula", "Próxima aula", "Aula anterior",
                      "Fechou o Safari", "Fechou o Mail", "Fechou notas", "Fechou o YouTube", "Fechou o Safari e abre o Mail",
                      "Será a legenda?", "Des faz?", "Rifas", "Rifas da escola", "Rifas para a formatura", "Rifas a dez reais"])
    func isNeverProposed(text: String) {
        for origin in [RequestOrigin.shortcut, .openMicrophone] { #expect(engine.restored(said(text, origin)).text == text) }
    }

    /// Said in a room with the window open and nothing playing. None is a request.
    @Test(arguments: [
        "abriu a loja nova ontem", "ele abriu notas", "fecham às seis", "tirar o som da rua", "a janela nova chegou", "voltar para casa", "a próxima",
        "vai para o meio da sala", "abre um negócio", "será a legenda do outro filme", "abriu o tempo", "abriu a casa", "abriu a bolsa em alta",
        "abriu notas fiscais demais", "fecham a loja às seis", "fecham o mercado cedo", "fechou negócio", "fechou a conta",
        "abriu mercado novo aqui perto", "abriu uma nova padaria", "abriram uma nova loja", "nova janela da sala chegou", "nova água com gás",
        "a água anterior estava boa", "fecha a água", "fecha a aula", "próxima aula", "aula anterior", "nova aula de inglês", "abre a água pra mim",
        "vai para a água", "vai para a aula", "a primeira aula foi boa", "me lembra a escola", "isso me lembra de viajar", "ela me lembra de ligar",
        "me lembra muito você", "me lembra de quando eu era criança", "pesquisa eleitoral saiu hoje", "a pesquisa mostrou outra coisa",
        "fechar a janela do quarto", "abrir a porta", "passar a roupa", "mudar de casa", "será que chove", "será a festa amanhã", "pausa para o café",
        "reabre a loja amanhã", "reabriu a padaria", "abriu o olho", "abri a porta", "abri o mercado hoje", "abriu fotos do casamento",
        "fecham as portas às dez", "próxima semana eu vejo", "a próxima é minha", "início de conversa", "trocar a água", "última água do mês",
        "ava é minha sobrinha", "a Ada chegou", "me lembra de te contar", "quinta água que eu bebo", "fechou o tempo", "fecham aos domingos",
        "fecham para o almoço", "abri o vinho", "abriu o sinal", "abriu a porteira", "abriu vaga na empresa", "fechou o tempo de vez",
        "a janela nova é linda", "janela nova custa caro", "vai pra casa", "volta para casa logo", "a segunda aula é melhor", "última aula do ano",
        "me lembra o meu avô", "me lembra de você", "pesquisa boa é cara", "será a legenda certa", "sera que tem pão", "reabre na segunda",
        "reabriram a estrada", "atualizou a página dele",
        "me lembra de amor antigo", "me lembra de favor", "me lembra de calor de verão", "me lembra de lugar nenhum", "me lembra de mulher brava",
        "me lembra de professor chato", "me lembra de interior", "me lembra de par de meia", "me lembra de bar antigo", "me lembra de mar",
        "me lembra de colher de pau", "me lembra de celular velho", "me lembra de açúcar queimado", "me lembra de altar de igreja",
        "me lembra de colar de pérola", "me lembra de pilar de ponte", "me lembra de dólar barato", "me lembra de popular dos anos 80",
        "me lembra de familiar distante", "me lembra de particular dele", "me lembra de regular a dez", "me lembra de escolar antigo",
        "fechou o Safari", "fechou o Mail", "fechou o YouTube", "fechou o Gmail", "será a legenda?", "rifas", "rifas para a formatura",
        "abre a casa", "abrir a casa", "fechar a janela da sala", "tirar o som da casa",
    ])
    func talkIsStillIgnored(text: String) { #expect(!passes(text), "\(text)") }
}
