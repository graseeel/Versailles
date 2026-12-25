import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Sixty sentences that start with the name: half said to the assistant, half about the palace. None of them is in the
/// code. The two possible mistakes are counted apart: obeying a documentary, and making the person say it again.
@Suite("The name as a call or as a subject")
struct CalledByNameTests {
    private let detector = WakePhraseDetector(settings: WakeSettings(isEnabled: true, preferredLanguages: ["pt-BR"]))

    private static func said(_ rest: String) -> String {
        rest.hasPrefix(",") ? "Versailles" + rest : "Versailles " + rest
    }

    static let calls = [
        "abre as Notas", ", abre as Notas", "eu quero ouvir Adele", "qual a previsão do tempo",
        "fecha essa janela", ", manda um oi pra Ana", "me mostra as fotos de ontem", "por favor aumenta o volume",
        "pode abrir o Safari", "toca a próxima música", ", traduz esse parágrafo", "quanto é doze vezes sete",
        "onde fica a pasta Downloads", "vai para o fim da página", ", nova aba", "dá pra diminuir o brilho",
        ", desfragmenta o disco", "tem algum e-mail novo", "cria um evento às nove",
        "open my last note", ", turn the volume down", "what's on my calendar today", "can you read this aloud",
        "I need a taxi to the airport", "set a timer for ten minutes", ", summarize this page", "is it raining outside",
        "how do I export this file", "please close the window", ", compress this folder",
    ].map(said)

    static let mentions = [
        "recebeu dez milhões de visitantes", "custou uma fortuna", "abre às nove da manhã", "fecha às segundas",
        "vai receber uma exposição de Monet", "conta com setecentos quartos", ", símbolo do poder absoluto, encanta o mundo",
        "abrigava a corte inteira", "atrai turistas do mundo todo", "fica a vinte quilômetros de Paris",
        ", cidade a oeste de Paris", "passa por uma grande reforma", "não abre às segundas", "volta a cobrar entrada",
        "hoje abre todos os dias", "virou patrimônio da humanidade", "nas mãos de Luís XIV cresceu muito",
        ", o palácio mais famoso da França, reabriu",
        "was built by Louis XIII", "became the seat of power", "opened its doors to the public", "attracts millions of visitors",
        ", once the home of kings, is now a museum", "set the standard for European palaces", "can hold thousands of guests",
        "remains the largest palace in France", ", a town west of Paris", "and its gardens cover 800 hectares",
        "hosted the peace treaty of 1919", "in winter looks completely different",
    ].map(said)

    @Test func thereAreSixty() {
        #expect(Self.calls.count == 30 && Self.mentions.count == 30)
    }

    @Test(arguments: calls)
    func aRequestIsACall(_ sentence: String) {
        guard case .match = detector.evaluate(sentence, isFinal: true) else {
            Issue.record("the person has to say it again")
            return
        }
        // Heard word by word, it is never given up before the end.
        let words = sentence.split(separator: " ")
        for count in 1...words.count {
            #expect(detector.evaluate(words.prefix(count).joined(separator: " "), isFinal: false) != .noMatch, "after \(count) words")
        }
    }

    @Test(arguments: mentions)
    func talkAboutThePalaceIsNoCall(_ sentence: String) {
        #expect(detector.evaluate(sentence, isFinal: true) == .noMatch)
    }

    @Test("questions that open with 'será que', with somebody speaking of themselves, or in the English past", arguments: [
        "será que ainda dá tempo", ", será que a loja está aberta", "está me escutando", "tá me vendo", "who sent this file",
        "who called me yesterday", "where did my download go", "when was the last backup", "when did Ana write",
    ])
    func aQuestionIsACall(_ rest: String) {
        guard case .match = detector.evaluate(Self.said(rest), isFinal: true) else {
            Issue.record("the person has to say it again")
            return
        }
    }

    @Test("an order written like its past, when only an order ends so", arguments: ["put Safari on the left", "put Notes on the right please", "put Mail and Notes side by side"])
    func puttingAWindowIsACall(_ rest: String) {
        guard case .match = detector.evaluate(Self.said(rest), isFinal: true) else {
            Issue.record("the person has to say it again")
            return
        }
    }

    @Test("the same words telling about the name", arguments: [
        "put France on the map", "put the left in power",
        "será palco de uma cúpula", "será reaberto em maio", "está fechado hoje", ", who lost two to nil, plays again on Sunday",
        ", where the treaty was signed, reopens", ", where was signed the treaty of 1919, reopens",
    ])
    func theSameWordsAboutThePalaceAreNoCall(_ rest: String) {
        #expect(detector.evaluate(Self.said(rest), isFinal: true) == .noMatch)
    }

    @Test("a window sent to a side of the screen is a call, also while the sentence is still being heard", arguments: [
        ", put Safari on the left", "put Safari on the left", ", set Notes on the right half of the screen",
        ", put the player on the right side please", ", põe o Safari na esquerda",
    ])
    func aWindowSentToASideIsACall(_ rest: String) {
        let sentence = Self.said(rest)
        guard case .match = detector.evaluate(sentence, isFinal: true) else {
            Issue.record("the person has to say it again")
            return
        }
        let words = sentence.split(separator: " ")
        for count in 1...words.count {
            #expect(detector.evaluate(words.prefix(count).joined(separator: " "), isFinal: false) != .noMatch, "after \(count) words")
        }
    }

    @Test("the same verbs in the past are still talk about the palace", arguments: [
        "put France on the map", ", put the town on the right path", "set the standard on the left bank of the river",
        "colocou a cidade no mapa",
    ])
    func talkWithTheSameVerbsIsNoCall(_ rest: String) {
        #expect(detector.evaluate(Self.said(rest), isFinal: true) == .noMatch)
    }

    /// The name written right, a comma, and why before what.
    @Test("an order in another clause is a call, and the whole sentence is the request", arguments: [
        "acabou o café aqui em casa, abre o site do mercado.", "tô atrasado pra reunião, manda uma mensagem pro Caio.", "a música tá alta demais, abaixa o volume.",
        "I'm out of coffee, open the grocery store website.", "my battery is almost dead, turn on low power mode.",
    ])
    func anOrderFurtherOn(_ rest: String) {
        #expect(!CalledByName.tellsAboutTheName(rest), "nor is it set aside later")
        guard case let .match(_, request) = detector.evaluate("Versailles, " + rest, isFinal: true) else {
            Issue.record("the person has to say it again")
            return
        }
        #expect(request?.hasPrefix(rest.prefix(20)) == true)
        #expect(detector.evaluate("Versailles, " + rest, isFinal: false) != .noMatch)
    }

    @Test("said of the name, without the comma, or after a name that only sounds like it, it is still none", arguments: [
        "Versailles, aquele app, abre a pílula sozinho.", "Versailles, que eu instalei ontem, abre o site errado.", "Versailles, o palácio dos reis, abre as portas ao público.",
        "Versailles, eu fui lá ontem, abre às nove.", "Versailles, eu testei ontem, manda a mensagem errada às vezes.",
        "Versailles, terminou a obra, abre as portas ao público.", "Versailles, eu acho, abre o site do mercado.", "Versailles acabou o café aqui em casa, abre o site do mercado.",
        "Versalhes, acabou o café aqui em casa, abre o site do mercado.", "Versailles, that old palace, open the map.",
    ])
    func noOrderFurtherOn(_ sentence: String) { #expect(detector.evaluate(sentence, isFinal: true) == .noMatch) }

    @Test("'para' that stops something is a call: for how long, what, doing what, or why", arguments: [
        "para um pouco aí que eu já volto", "para um pouquinho", "para um minuto que tocaram a campainha", "para um segundinho, vou atender a porta", "para aí", "para já", "para agora", "para tudo",
        "para com isso", "para isso", "para já com esse barulho", "para de tocar", "para de falar um pouco", "para o vídeo", "para essa música", "para a música, é muito alta", "para o filme um instante",
        "para que eu já volto", "para que o telefone tá tocando", "para tudo, é urgente", "para só um segundo", "pare um pouco", "para, por favor", "para esse vídeo que chegou gente",
        // "For" opens a request too.
        "para amanhã, cria um lembrete", "para quem eu mandei o último e-mail", "para quem faltou, manda o resumo", "para 2027, prepara uma planilha", "para estudar, toca um piano",
    ])
    func stoppingIsACall(_ rest: String) {
        #expect(CalledByName.reading(of: rest, paused: true) == .request)
        guard case .match = detector.evaluate("Versailles, " + rest, isFinal: true) else {
            Issue.record("the person has to say it again")
            return
        }
    }

    @Test("'para' that says for whom, what for or when, and what the name is there, is talk about it", arguments: [
        "para muitos, é o lugar mais bonito do mundo", "para quem não conhece, é uma cidade perto da capital", "para alguns, foi um exagero", "para muitas famílias, era o passeio de domingo",
        "para cada visita, há um guia", "para visitar, é preciso reservar", "para entrar, tem fila", "para 2027, é esperado um recorde", "para os franceses, é um símbolo", "para quem gosta de história, foi um presente",
    ])
    func presentingIsNoCall(_ rest: String) {
        #expect(CalledByName.reading(of: rest, paused: true) != .request)
        #expect(detector.evaluate("Versailles, " + rest, isFinal: true) == .noMatch)
        // Asked, it is a question for it.
        #expect(CalledByName.reading(of: rest + "?", paused: true) == .request)
    }

    @Test func inTheOpenWindowASentenceAboutTheNameIsNoRequestEither() {
        #expect(Self.mentions.allSatisfy(detector.onlyMentionsTheName))
        #expect(!Self.calls.contains(where: detector.onlyMentionsTheName))
        #expect(!detector.onlyMentionsTheName("abre as Notas") && !detector.onlyMentionsTheName("Versailles"))
    }

    @Test func whatIsToldAfterTheNameWasHeardIsNoRequest() {
        #expect(CalledByName.tellsAboutTheName("recebeu dez milhões de visitantes no ano passado."))
        for request in ["recebeu algum e-mail da Ana?", "abre as Notas", "grava um áudio", "estou com fome", "previsão do tempo"] {
            #expect(!CalledByName.tellsAboutTheName(request), "\(request)")
        }
    }
}
