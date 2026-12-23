import Foundation
import Testing
@testable import VersaillesCore

/// Captions, notes, searches that say where, and sums with units: said with no name to an open conversation, and what
/// people say to each other with the same words.
@Suite("Common requests with no name")
struct CommonRequestsTests {
    private static func decision(_ text: String, conversation: ConversationSound? = nil) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let heard = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech",
                               origin: .openMicrophone, conversation: conversation)
        return FastPathEngine().evaluate(transcript: heard, sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    private static func passes(_ text: String) -> Bool {
        OpenMicrophoneFilter.isForTheAssistant(text, route: decision(text).route)
    }

    static let captionsOn = [
        "Coloca legenda", "coloca a legenda", "Ativa as legendas", "liga a legenda do vídeo", "bota legenda aí", "mostra as legendas", "põe legenda",
        "deixa com legenda", "turn on captions", "turn the captions on", "Turn on closed captions", "show subtitles", "enable subtitles", "subtitles on",
        "turn on the sub titles",
    ]
    static let captionsOff = [
        "Tira a legenda", "desativa as legendas", "desliga a legenda", "esconde as legendas", "deixa sem legenda", "tira a legenda do filme",
        "Subtitles off", "turn off the subtitles", "turn captions off", "hide the captions", "take the subtitles off", "closed captions off",
    ]
    static let notes = [
        "Anota aí: comprar pão", "anota ai comprar pão", "Anota que a reunião é às 3", "Toma nota: comprar leite", "toma nota que a reunião mudou",
        "tome nota, ligar para o banco", "nota aí comprar pão", "anote ligar para o encanador", "agora anota aí que o voo é às nove",
        "pode anotar que a consulta é na terça?", "Take a note: buy bread", "take a note that the meeting moved", "Write this down: call the bank",
        "write down buy milk", "jot this down buy milk", "note down the gate is B12", "make a note to call the plumber",
        "Take this down: the code is 4417",
        // What is kept may name a place, or something to write on.
        "Anota: pendurar o quadro na parede", "Anota aí que a chave está na mão do João", "Write this down: hang the picture on the wall",
        "Take a note: the keys are in my hand", "anota que o contrato está na pasta do João", "anota mãe chega às três",
        "quero anotar que a consulta é na terça", "preciso anotar o número do protocolo", "note down that the deadline is Friday",
        "anota pra segunda: levar o carro", "anota pra mim o telefone da loja", "anota o que eu preciso comprar",
        "Anota pro Réveillon comprar champanhe", "Anota pra Black Friday comprar a TV", "Anota seu José ligou às três", "anota que seu voo é às três",
        "anota o que falta explicar", "Anota: pro João levar os documentos", "anota que pra Ana falta o remédio", "Take a note for Monday: call the bank",
    ]
    static let searches = [
        "Pesquisa receita de pão no Google", "pesquise receita de pão no google", "Procura tênis na Amazon", "pesquisa cadeira no Mercado Livre",
        "procura luz do banheiro no Google", "busca passagem no Google", "pesquisa preço de geladeira na internet", "pesquisa sofá na Shopee",
        "pode pesquisar receita de pão no Google", "pesquisa no YouTube como trocar torneira", "Search for flights on Google",
        "search for bread recipes on Google", "find shoes on Amazon", "look up flights on Google", "look up coffee makers on Etsy",
        "search Google for bread recipes", "Pode pesquisar receita de pão no Google?", "Can you look up bread recipes on Google?",
        "Pesquisa cama no Google Shopping", "look up pillows on Google Shopping please",
        "Pesquisa fogão nas Casas Bahia", "procura fogão nas Casas Bahia", "procura uma mesa no OLX", "pesquisa hotel nos Estados Unidos",
        "pesquisa pousada em Gramado", "pesquisa tutorial de violão", "pesquisa personal trainer", "pesquisa dívida ativa",
        "Pesquisa comida no iFood", "pesquisa salada na Tastemade", "pesquisa eleitoral no Google", "pesquisa material escolar na Kalunga", "pesquisa Nova York no Google",
    ]
    static let sums = [
        "Quanto é 10% de 87 reais?", "15% de 200 dólares", "três quartos de 2 quilos", "dois mil e quinhentos dividido por três", "metade de 37",
        "5 reais mais 3 reais", "R$ 87 mais R$ 10", "um terço de 90 reais", "15% of 200 dollars", "half of 37", "three quarters of 2 pounds",
        "two thousand five hundred divided by three", "what is $30 plus $12.50",
    ]

    static let talk = [
        // Captions named, not asked for.
        "Legendas", "legenda", "a legenda tá atrasada", "tem legenda?", "essa legenda tá errada", "captions", "the subtitles are wrong",
        "nice caption", "captions on the wall looked great",
        // Notes for somebody there, and told.
        "Anotou?", "eu anotei", "Anota o placar do jogo?", "você anotou o telefone?", "ela anota tudo", "anotei no papel", "anota no caderno o que falta",
        "anota aí, filho", "a nota dele foi baixa", "toma nota", "toma", "toma o remédio", "did you write that down?", "I wrote it down",
        "Anota pra ela o telefone do médico", "Anota aí, filho, o telefone da escola", "Anota, amor, o que falta comprar",
        "Anota o placar do jogo das 3:30?", "Take this down before 3:30", "write it on the whiteboard down there?", "take this down before it falls", "he took a note", "note?",
        // Looked for with the hands.
        "Procura a chave na gaveta", "procura o casaco no carro", "busca o pão no mercado", "busca as crianças na escola", "procura a meia no quarto",
        "find your shoes in the garage", "look for the keys in the kitchen", "search the car for my jacket", "ele pesquisou no Google",
        "look for my brother in Boston", "você procura cadeira na Amazon?", "eu vi no Google", "look up at the light in the bathroom", "search for the keys in the garage",
        // Numbers in a talk.
        "metade da turma faltou", "metade de mim quer ir", "três quartos e dois banheiros", "cinco reais", "dois mil e quinhentos",
        "um quarto de 12 metros", "meio quilo de carne", "half of them left", "uns 10% do pessoal faltou", "três quilos de arroz",
        "I paid 200 dollars", "dez por cento de chance", "ten percent of the people left", "anota pra ela", "nota aí que ele não respondeu",
        // Said in a meeting, or for whoever writes there.
        "Note that the deadline is Friday", "note that he already left", "anotar tudo é importante", "tomar nota ajuda a lembrar",
        "Anota pro seu pai o endereço", "anota pra sua mãe que o remédio acabou", "anota aí pra Ana o telefone", "anota para o João o recado",
        "write down for your brother the address", "anota tudo que ele falar", "anota tudo o que ela disser", "take note of what he says",
        "toma nota do que o professor disser",
        "preciso anotar seu telefone", "quero anotar o seu email", "anota seu nome aqui", "write down your phone number",
        "anota o que a professora explicar", "take note of everything he explains",
        // Somebody goes there.
        "busca o fogão nas Casas Bahia", "busca as crianças no Magazine Luiza",
        // A study.
        "Pesquisa mostra queda da inflação no Brasil", "pesquisa aponta aumento do desemprego na Europa",
        "Pesquisa eleitoral no Brasil", "pesquisa feita na USP", "pesquisa realizada na Bahia", "pesquisa nacional no IBGE", "pesquisa divulgada na Folha",
        "procura as chaves nas gavetas", "procura o gato nos quartos", "1/2 de 2024",
    ]

    @Test func everyRequestCounts() {
        let requests = Self.captionsOn + Self.captionsOff + Self.notes + Self.searches + Self.sums
        #expect(requests.count >= 40)
        #expect(requests.filter { !Self.passes($0) } == [])
    }

    @Test(arguments: ["elimina essa nota", "apaga essa nota", "elimina os arquivos"]) func everyVerbThatDeletesIsAnOrder(text: String) {
        #expect(Self.passes(text))
    }

    @Test func talkInTheRoomDoesNot() {
        #expect(Self.talk.count >= 40)
        #expect(Self.talk.filter(Self.passes) == [])
    }

    // MARK: Captions

    @Test(arguments: captionsOn) func captionsAreTurnedOn(text: String) {
        #expect(Self.decision(text).intent == .captions(on: true))
        #expect(Self.decision(text, conversation: .playing).onlyMovesTheScreen(saying: text))
    }

    @Test(arguments: captionsOff) func captionsAreTurnedOff(text: String) {
        #expect(Self.decision(text).intent == .captions(on: false))
        #expect(Self.decision(text, conversation: .playing).onlyMovesTheScreen(saying: text))
    }

    @Test("a language, another thing, or somebody's copy is the model's", arguments: [
        "coloca legenda em inglês", "legenda em inglês", "ativa a legenda em português", "turn on Spanish subtitles", "coloca legenda na foto",
        "escreve uma legenda", "put Ana in cc", "tira a legenda da foto", "show captions for the picture", "aumenta a legenda", "legendas", "put captions off",
        "coloca o João em cc",
    ])
    func otherCaptionsAreNot(text: String) {
        if case .captions = Self.decision(text, conversation: .silence).intent { Issue.record("\(text)") }
    }

    @Test func aLanguageMayStillFollow() {
        var live = LiveSpeechCoordinator()
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let partial = Transcript(id: UUID(), text: "coloca legenda", isFinal: false, locale: "pt-BR", startedAt: now, updatedAt: now,
                                 providerID: "apple-speech", origin: .shortcut)
        #expect(live.ingest(partial).isEmpty)
        #expect(live.poll().isEmpty)
    }

    // MARK: Notes

    @Test(arguments: notes) func aNoteGoesTheWayOfANewNote(text: String) {
        for conversation in [nil, ConversationSound.silence] {
            let decision = Self.decision(text, conversation: conversation), asked = Self.decision("cria uma nota com comprar pão", conversation: conversation)
            #expect(decision.route == .planner)
            #expect(decision.route == asked.route && decision.actions == asked.actions && decision.remainder == asked.remainder)
        }
        #expect(NewItemKind.requested(in: text) == .note)
        #expect(!Self.decision(text, conversation: .playing).onlyMovesTheScreen(saying: text), "over sound, only with the proof")
    }

    @Test("written where the person says, not in a new note", arguments: [
        "anota na lista de compras: leite", "anota leite na lista de compras", "write this down in my shared doc: call Ana", "anota a reunião na agenda",
    ])
    func aPlaceIsKept(text: String) {
        #expect(NewItemKind.requested(in: text) == nil)
        #expect(Self.passes(text))
    }

    @Test(arguments: ["Anotou?", "eu anotei", "Anota o placar do jogo?", "anota no caderno o que falta", "anota isso", "toma nota"])
    func noNoteIsAskedFor(text: String) {
        #expect(NewItemKind.requested(in: text) == nil)
    }

    @Test("with the shortcut, words for a note are never typed as they were said", arguments: [
        "Write this down: hang the picture on the wall", "Write that down for him", "write it down on paper",
    ])
    func neverTyped(text: String) {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let said = Transcript(id: UUID(), text: text, isFinal: true, locale: "en-US", startedAt: now, updatedAt: now, providerID: "apple-speech", origin: .shortcut)
        let decision = FastPathEngine().evaluate(transcript: said, sessionOpen: true, snapshot: nil, lastActionLine: nil)
        #expect(decision.route == .planner && decision.actions.isEmpty)
    }

    // MARK: Searches

    @Test func aSearchGoesWhereItGoesWithTheName() {
        func called(_ text: String) -> FastPathDecision {
            let now = Date(timeIntervalSince1970: 1_700_000_000)
            return FastPathEngine().evaluate(
                transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech",
                                       origin: .wakePhrase), sessionOpen: true, snapshot: nil, lastActionLine: nil)
        }
        for text in Self.searches {
            let heard = Self.decision(text, conversation: .silence), named = called(text)
            #expect(heard.route == named.route && heard.actions == named.actions, "\(text)")
        }
        #expect(Self.decision("Pesquisa receita de pão no Google").actions
            == [Action(line: "open-url https://www.google.com/search?q=receita%20de%20p%C3%A3o")])
    }
}
