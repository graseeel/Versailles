import Foundation
import Testing
@testable import VersaillesCore

/// Use of 22/12/2026: "Resume o que está escrito nesta página" came out "Resumo que está escrito nesta página." and was
/// ignored; "é… cria uma nova nota" came out "Ele cria uma nova nota." and went to the model. The rest was measured with
/// recorded requests (`bench/WordsBench/pedidos.tsv`).
@Suite("Requests as people say them")
struct SaidRequestTests {
    private struct Apps: FastPathApplicationResolving {
        static let names = ["safari": "Safari", "notas": "Notas", "loja": "Loja", "mercado": "Mercado"]
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            Self.names[name.lowercased()].map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
        }
    }
    private let engine = FastPathEngine(appResolver: Apps())

    private func said(
        _ text: String, _ origin: RequestOrigin, conversation: ConversationSound? = nil, sound: Bool? = false
    ) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "parakeet-local",
                          origin: origin, conversation: conversation, soundWhileSaid: sound)
    }

    private func evaluate(_ transcript: Transcript) -> FastPathDecision {
        engine.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    /// The window left open, in silence, with no name.
    private func passes(_ text: String) -> Bool {
        OpenMicrophoneFilter.isForTheAssistant(text, route: evaluate(said(text, .openMicrophone)).route)
    }

    // MARK: - What the model and the grammar read

    @Test(arguments: [
        ("Resumo que está escrito nesta página.", "Resume o que está escrito nesta página."),
        ("Traduzo que está escrito nesta página.", "Traduz o que está escrito nesta página."),
        ("Leio que está escrito na tela.", "Lê o que está escrito na tela."), ("Explico que está na tela.", "Explica o que está na tela."),
        ("Mostro que tem na tela", "Mostra o que tem na tela"), ("Copio que está escrito aí", "Copia o que está escrito aí"),
        ("Traduzo o texto para inglês.", "Traduz o texto para inglês."), ("Resumo a página.", "Resume a página."),
        ("Pulo o anúncio.", "Pula o anúncio."), ("explico o texto da página", "explica o texto da página"), ("Ó, resume a página.", "resume a página."),
        ("Ah, show me the last email.", "show me the last email."), ("Um, read what's on the screen.", "read what's on the screen."),
        ("Deixa eu ver, traduz o texto da página.", "traduz o texto da página."), ("Ah, traduzo o texto da página.", "Traduz o texto da página."),
    ])
    func theRequestIsPutBack(heard: String, asked: String) {
        for transcript in [said(heard, .shortcut), said(heard, .wakePhrase), said(heard, .openMicrophone)] {
            #expect(engine.restored(transcript).text.lowercased() == asked.lowercased(), "\(heard) \(transcript.origin)")
        }
        #expect(passes(heard), "\(heard)")
        // Read again, it is what it is.
        #expect(engine.restored(said(asked, .shortcut)).text == asked)
    }

    @Test(arguments: [
        "Ele cria uma nova nota.", "Ele abre o YouTube.", "Ele rola a página para baixo.", "Ó, fecha a aba.", "Um, close the tab.", "Ó, fecha o YouTube.",
        "Abro o YouTube", "Abro YouTube.", "Abro as notas", "Pauso o vídeo", "Ó, abre o YouTube.", "Ó, pausa o vídeo.", "Ó, abaixa o volume.",
        "Hã, abre o Safari.", "1, abre o Safari.", "An, rola a tela para cima.", "Deixa eu ver, abre as notas.", "Deixa eu ver, cria uma nova nota.",
        "É, ele cria uma nova nota.", "Let me see, open Safari.", "Ah, pause the video.", "Let me see. Open a new tab.",
    ])
    func isDoneAtOnce(text: String) {
        for origin in [RequestOrigin.shortcut, .wakePhrase, .openMicrophone] {
            let decision = evaluate(said(text, origin))
            #expect(decision.route == .local && (!decision.actions.isEmpty || decision.intent != nil), "\(text) \(origin): \(decision.route)")
        }
        #expect(passes(text), "\(text)")
    }

    /// Said of somebody as often as heard for "é…": only when the assistant was called.
    @Test(arguments: [
        "Ele fecha a aba.", "Ele pausa a música.", "Ela rola a página para baixo.", "Eu abre o YouTube", "Ela abre o Safari", "Ela salva o arquivo",
        "Ele salva o arquivo", "Ele seleciona tudo", "Ela cria uma nova nota",
    ])
    func whatSomebodyDoesNeedsTheCall(text: String) {
        #expect(evaluate(said(text, .shortcut)).route == .local, "\(text)")
        #expect(evaluate(said(text, .wakePhrase)).route == .local, "\(text)")
        #expect(evaluate(said("Versailles, " + text, .openMicrophone)).route == .local, "\(text)")
        #expect(engine.restored(said(text, .openMicrophone)).text == text)
        #expect(!passes(text), "\(text)")
    }

    /// The window may be the one of the room, and the rest has a consequence.
    @Test(arguments: [
        "Ó, fecha a janela", "Ó, fecha a janela e a aba", "Ó, fecha a porta", "Ó, fecha tudo", "Ó, apaga a nota", "Ó, envia o e-mail",
        "Ó, paga a conta no site", "Ó, sai do app",
    ])
    func aSoundBeforeItChangesNothingElse(text: String) {
        #expect(engine.restored(said(text, .openMicrophone)).text == text)
        #expect(evaluate(said(text, .openMicrophone)).route != .local, "\(text)")
        #expect(engine.restored(said(text, .shortcut)).text != text)
    }

    @Test func theNameStaysInFront() {
        #expect(engine.restored(said("Versailles, resumo que está escrito nesta página", .openMicrophone)).text
            == "Versailles, resume o que está escrito nesta página")
    }

    // MARK: - What is left alone

    @Test(arguments: [
        "Ele envia o e-mail.", "Ele apaga a nota.", "Ele manda a mensagem", "Ela paga a conta no site", "Ele compra o app", "Ele limpa a lista",
        "Ele sai do app", "Ele instala o app", "Envio o e-mail.", "Apago a nota.", "Pago a conta", "Compro o app", "Fecho a aba", "Baixo o som",
        "Deixa eu ver o vídeo", "Deixa eu ver, qual é a capital da França", "Resumo da ópera, não deu certo.", "Resumo que ele me mandou ontem",
        "Resumo da reunião", "Abro mão disso", "Pauso o vídeo?", "Ele abre a loja às nove", "Ele fecha o mercado às dez",
        "Ele abre o app toda vez que ligo o Mac", "eu abro as notas todo dia", "Pausou a música", "Criou uma nota", "O resumo que está na mesa é seu",
        "Resumo que está no e-mail é antigo", "I open YouTube every day",
        "Pauso o vídeo e a tela fica preta, por quê", "Pauso o vídeo e a tela fica preta", "Abro as notas e ele trava, o que eu faço", "Traduzo o texto, por que sai errado",
        "Copio o texto mas não cola", "Pauso o vídeo por quê", "Ele pausa a música toda hora, por que isso acontece",
    ])
    func isLeftAsItIs(text: String) {
        #expect(engine.restored(said(text, .shortcut)).text == text)
    }

    // MARK: - "Anota"

    /// Use of 23/12/2026: the first and the third were ignored, in silence.
    @Test(arguments: [
        ("A nota comprar leite.", "Anota comprar leite."), ("A nota, comprar leite.", "Anota: comprar leite."),
        ("A nota da minha lista de compras, comprar leite.", "Anota na minha lista de compras: comprar leite."),
        ("A nota da minha lista de compras comprar leite", "Anota na minha lista de compras comprar leite"),
        ("A nota na lista de compras, leite e pão.", "Anota na lista de compras: leite e pão."),
        ("A nota da lista, ligar pro dentista", "Anota na lista: ligar pro dentista"),
        ("A nota para mim, pagar a conta de luz.", "Anota para mim: pagar a conta de luz."), ("A nota aí, ligar para o dentista.", "Anota aí: ligar para o dentista."),
        ("A note, comprar leite.", "Anote: comprar leite."), ("A noti, comprar leite.", "Anote: comprar leite."),
        ("É, a nota comprar leite.", "Anota comprar leite."),
        // Heard right, but for the colon.
        ("Anota, comprar leite.", "Anota: comprar leite."), ("Anota na minha lista de compras, comprar leite.", "Anota na minha lista de compras: comprar leite."),
        ("Toma nota, comprar leite.", "Toma nota: comprar leite."), ("Take a note, buy milk.", "Take a note: buy milk."),
    ])
    func wordsToKeepAreKept(heard: String, asked: String) {
        for transcript in [said(heard, .shortcut), said(heard, .wakePhrase), said(heard, .openMicrophone)] {
            #expect(engine.restored(transcript).text == asked, "\(transcript.origin)")
            #expect(evaluate(transcript) == evaluate(said(asked, transcript.origin)))
        }
        #expect(passes(heard), "\(heard)")
        // What is written down is not asked for.
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: asked).isEmpty, "\(asked)")
        #expect(engine.restored(said(asked, .shortcut)).text == asked)
    }

    /// What may be said of a note, too, is written down only when the assistant was called.
    @Test(arguments: [
        ("A nota que a reunião mudou para sexta.", "Anota que a reunião mudou para sexta."), ("A nota o telefone da Paula", "Anota o telefone da Paula"),
        ("A nota passar no banco", "Anota passar no banco"), ("A nota sair mais cedo na sexta", "Anota sair mais cedo na sexta"),
        ("A nota pôr gasolina", "Anota pôr gasolina"), ("A nota ver o preço do pneu", "Anota ver o preço do pneu"), ("A nota isso.", "Anota isso."),
        ("A nota vencer o prazo do imposto", "Anota vencer o prazo do imposto"),
    ])
    func whatMayBeANounNeedsTheCall(heard: String, asked: String) {
        for origin in [RequestOrigin.shortcut, .wakePhrase] { #expect(engine.restored(said(heard, origin)).text == asked) }
        #expect(engine.restored(said(heard, .openMicrophone)).text == heard)
        #expect(!passes(heard))
    }

    /// One that exists, and what to do with it.
    @Test(arguments: [
        "A nota que eu escrevi hoje, apaga", "A nota que eu criei ontem, abre", "A nota que está aberta, resume pra mim", "A nota que fala do contrato, encontra pra mim",
        "A nota que a professora mandou, procura", "A nota que eu criei ontem, me mostra", "A nota que fala do contrato, lê", "A nota comprar leite, abre ela",
        "A nota comprar leite, risca", "A nota comprar leite, marca como feita", "A nota comprar leite, muda para comprar pão",
        "A nota que o João mandou, cadê", "A nota que eu escrevi ontem, quero ver", "A nota que eu escrevi ontem, onde está",
        "A nota que fala do contrato, preciso dela", "A nota que eu escrevi ontem, é aquela",
        "A nota comprar leite, apaga", "A nota da minha lista de compras, abre", "A nota que eu criei abre", "A nota um pouco maior",
    ])
    func aNoteThatExistsIsNotWrittenAgain(text: String) {
        for origin in [RequestOrigin.shortcut, .wakePhrase, .openMicrophone] { #expect(engine.restored(said(text, origin)).text == text) }
    }

    @Test func theListIsWhereTheyGo() {
        #expect(NoteRequest.reading("Anota na minha lista de compras: comprar leite.") == .somewhere)
        #expect(NoteRequest.reading("Anota: comprar leite.") == .newNote)
    }

    @Test(arguments: [
        "A nota da prova saiu.", "A nota fiscal chegou.", "A nota do João foi boa.", "A nota está errada.", "A nota de 100 reais.", "A nota, por favor",
        "A nota escolar dele caiu", "A nota sair hoje já ajuda", "A nota ser boa não garante nada", "A nota da lista de exercícios, oito e meio",
        "A nota da lista de compras sumiu", "A nota da minha lista, cadê", "A nota da lista de presença, tá errada", "A nota para mim foi injusta",
        "A nota pra mim é sete", "A nota dela, gente", "A nota final é amanhã", "A nota máxima", "A nota dez", "A nota no boletim", "A nota do restaurante, você pagou",
        "A nota tirada na prova", "A nota comprar leite?", "À nota, comprar leite", "A note from the teacher", "A note to my sister", "A noite comprar leite",
        "A nota da farmácia ficou no carro", "A nota que o professor deu foi baixa", "A nota popular da turma",
        "A nota da lista de chamada, professora", "A nota da lista, gente", "A nota da lista de compras, gente", "A nota da lista de compras, a do mercado",
        "A nota da minha lista de exercícios, uma vergonha", "A nota aumentar não muda nada", "A nota melhorar depende dele", "A note, remember",
        "A nota vencer amanhã complica tudo", "A nota tocar mais forte no refrão", "A nota mandar pro contador ainda hoje", "A nota pedir no caixa antes de sair",
        "A nota bater com o pedido já me basta", "A nota entrar no sistema demora dois dias", "A nota soar desafinada estraga a música",
        "A nota durar quatro tempos", "A nota demorar assim me irrita", "A nota pagar depois complica tudo", "A nota, guardar na gaveta",
        "A nota cobrir a outra não dá", "A nota pra mim, dormir vale mais",
    ])
    func aNoteTalkedAboutIsLeftAlone(text: String) {
        #expect(engine.restored(said(text, .openMicrophone)).text == text)
        #expect(!passes(text), "\(text)")
    }

    @Test func thePastIsReadOnlyWhereItCanOnlyBeTheOrder() {
        #expect(engine.restored(said("Leu o primeiro parágrafo.", .shortcut)).text == "Lê o primeiro parágrafo.")
        #expect(engine.restored(said("Resumiu que está escrito na tela", .shortcut)).text == "Resume o que está escrito na tela")
        // Right after the name it tells about it, and in the room it tells about somebody.
        #expect(engine.restored(said("leu o primeiro parágrafo", .wakePhrase)).text == "leu o primeiro parágrafo")
        #expect(engine.restored(said("Leu o primeiro parágrafo.", .openMicrophone)).text == "Leu o primeiro parágrafo.")
        #expect(!passes("Leu o e-mail."))
    }

    @Test func whatTheLoudspeakerMayHaveSaidIsNotTouched() {
        for text in ["Ele cria uma nova nota.", "Resumo que está escrito nesta página.", "Ó, pausa o vídeo.", "Pauso o vídeo", "A nota comprar leite."] {
            for heard in [said(text, .openMicrophone, sound: true), said(text, .openMicrophone, conversation: .playing, sound: nil)] {
                #expect(engine.restored(heard).text == text)
                #expect(evaluate(heard).route != .local, "\(text)")
            }
        }
        #expect(engine.restored(said("Ó, pausa o vídeo.", .typed)).text == "Ó, pausa o vídeo.")
    }

    @Test func noVerbWithAConsequenceIsWritten() {
        let written = Set(SaidRequest.present.values).union(SaidRequest.past.values).map { TextNormalizer.normalize($0) }
        #expect(SaidRequest.withConsequence.union(ActionVerbs.close).isDisjoint(with: written))
        #expect(SaidRequest.withConsequence.isSuperset(of: ["envia", "manda", "apaga", "exclui", "compra", "paga", "sai", "send", "delete", "buy", "pay", "quit"]))
    }

    @Test(arguments: [("Resume o vídeo.", false), ("Resume essa música", false), ("Resume the video.", true), ("resume playback", true)])
    func tellingAVideoShortIsNotPlayingIt(text: String, plays: Bool) {
        #expect((evaluate(said(text, .shortcut)).intent == .media(.play)) == plays, "\(text)")
    }

    // MARK: - Talk

    @Test(arguments: [
        // The words of a request, about somebody's day.
        "Resumo da ópera, não deu certo.", "Resumo que ele me mandou ontem", "Resumo do jogo: perdemos", "O resumo que está na mesa é seu",
        "Resumo que está no e-mail é antigo", "Abro mão disso", "Abro a loja às nove", "Abro a janela pra ventilar", "Abro a janela",
        "Abro uma exceção pra ela", "Leio o e-mail depois", "Leio toda noite antes de dormir", "Leio que está escrito e não acredito",
        "Mostro a foto pra ela amanhã", "Mostro as fotos pra minha mãe", "Explico o texto pros alunos", "Explico depois", "Traduzo textos pra uma editora",
        "Traduzo o contrato amanhã", "Copio o link e te mando", "Procuro o documento quando chegar", "Salvo o arquivo todo dia",
        "Crio uma playlist pra festa", "Crio galinha no sítio", "Pauso o vídeo quando ele chora", "Pulo o anúncio sempre que dá", "Pulo corda de manhã", "Pulo o café da manhã",
        "Subo a escada devagar", "Subo a foto mais tarde", "Desço em dois minutos", "Desço a serra no domingo", "Seleciono os alunos na quinta",
        "Coloco a mesa hoje", "Coloco a música que você gosta", "Corrijo as provas no sábado", "Aumento o aluguel em janeiro", "Verifico a pressão dele",
        "Copio a lista de compras", "Copio a senha num papel", "Salvo as fotos num HD", "Crio um app em casa", "Resumo o livro numa frase",
        "Traduzo a legenda por dinheiro", "Mostro o resumo na reunião", "Verifico as mensagens de hora em hora", "Coloco a música alta",
        // Somebody, and what they do.
        "Ele abre a loja às nove", "Ele fecha o mercado às dez", "Ela abre o mercado cedo", "Ele abre a porta", "Ele cria cachorro", "Ele cria caso com todo mundo",
        "Ela cria os filhos sozinha", "Ele pausa o vídeo toda hora", "Ela mostra o vídeo pra todo mundo", "Ele manda mensagem toda hora",
        "Ela lê a mensagem e não responde", "Ele cola na prova", "Ela traduz livro", "Ele toca violão", "Ela volta amanhã", "Ele liga mais tarde",
        "Ele apaga a mensagem", "Ela envia o e-mail", "Ele fecha a janela", "Ela copia tudo que eu faço", "Eu mostro depois", "Eu leio pra ela",
        "Ele leu o e-mail", "Leu a mensagem e sumiu", "Abriu a loja nova", "Mostrou a foto pra todo mundo",
        "Ela cria a apresentação", "Ele cria a apresentação", "Ela salva o arquivo", "Ele seleciona tudo", "Ele pausa a música", "Ele toca a música", "Ele pula a música",
        "Ela traduz o texto", "Ela copia o texto", "Ela abre o Safari", "Eu abro o e-mail", "Crio a apresentação", "Salvo a foto", "Ele abre a página e dá erro",
        // Thinking aloud, to somebody there.
        "Ó, fecha a porta", "Ó, traz a toalha", "Ó, abre a janela da sala", "Uh, open the window please", "Ó, abre a geladeira", "Ah, coloca o feijão na geladeira", "Ah, liga pro seu pai", "Ah, para com isso",
        "Hum, traz pão quando voltar", "Hã, o que você falou?", "Deixa eu ver, onde eu deixei a chave", "Deixa eu ver isso aí", "Deixa eu ver, segura aqui",
        "Ah, vai tomar banho", "Ó, pega a mochila", "É, foi isso mesmo que eu disse", "Um, dois, três",
        "Let me see, where did I put my keys", "Let me see that", "Let me think, call your mom", "Um, close the door", "Uh, pass the salt",
        "Ah, turn off the porch light", "Uh, I open the store at nine", "He opens the store at nine", "He closes the shop at ten", "I read the email yesterday",
        "I open YouTube every day", "She sends me messages all day", "Um, take the dog out", "Oh, wash your hands", "Let's see, who wants pizza",
    ])
    func talkIsStillIgnored(text: String) {
        #expect(!passes(text), "\(text)")
    }
}
