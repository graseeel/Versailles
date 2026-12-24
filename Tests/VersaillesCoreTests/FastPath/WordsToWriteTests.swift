import Foundation
import Testing
@testable import VersaillesCore

@Suite("What is dictated, as it is written")
struct WordsToWriteTests {
    private func typed(_ said: String) -> String? {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let read = FastPathEngine().evaluate(
            transcript: Transcript(id: UUID(), text: said, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test"),
            sessionOpen: true, snapshot: nil, lastActionLine: nil)
        guard read.actions.count == 1, case let .typeText(text, nil)? = read.actions.first else { return nil }
        return text
    }

    // MARK: - "Escreve: que…"

    /// With no colon it is told, and a model puts it in words (`DictatedWordsTests`).
    @Test(arguments: [
        ("Escreve: que eu ligo mais tarde.", "Eu ligo mais tarde."), ("escreve: que a versão nova sai amanhã", "A versão nova sai amanhã"), ("Digita: que cheguei", "Cheguei"),
        ("escreva: que não vou", "Não vou"), ("escreve: que Ana chegou", "Ana chegou"), ("escreve: que dia 10 eu viajo", "Dia 10 eu viajo"), ("escreve no chat: que isso não dá certo", "Isso não dá certo"),
        ("Write: that I'll call later.", "I'll call later."), ("write: that the meeting moved", "The meeting moved"), ("type: that we are late", "We are late"), ("write here: that Bia called", "Bia called"),
    ])
    func theWordThatTiesTheTextToTheOrderGoes(_ said: String, _ text: String) { #expect(typed(said) == text) }

    /// Of the text itself: an exclamation, a question, a thing.
    @Test(arguments: [
        ("escreve que pena", "que pena"), ("Escreve que bom que você veio", "que bom que você veio"), ("escreve que horas são?", "que horas são?"), ("digita que saudade de você", "que saudade de você"),
        ("escreve que dia lindo", "que dia lindo"), ("escreve que isso", "que isso"), ("escreve que confusão!", "que confusão!"), ("escreve quero café", "quero café"),
        ("type that sounds good", "that sounds good"), ("write that's fine", "that's fine"), ("Escreve \"que eu saiba\"", "que eu saiba"),
    ])
    func whatIsOfTheTextStays(_ said: String, _ text: String) { #expect(typed(said) == text) }

    /// To be made, and not dictated; the same things told of are.
    @Test(arguments: [
        ("Escreve uma lista de compras", nil), ("escreve uma lista de filmes pra ver", nil), ("escreve um convite pra minha festa", nil), ("escreve uma mensagem de aniversário", nil),
        ("Write a packing list for the beach", nil), ("write an invitation to my party", nil), ("write a birthday message", nil),
        ("escreve: que a lista de compras tá pronta", "A lista de compras tá pronta"), ("escreve: que mandei um convite", "Mandei um convite"), ("write: that the packing list is ready", "The packing list is ready"),
    ] as [(String, String?)])
    func whatIsToBeMadeIsNotDictated(_ said: String, _ text: String?) { #expect(typed(said) == text) }

    // MARK: - Signs

    @Test(arguments: [
        ("Escreve pauta, dois pontos, orçamento, prazo e equipe.", "pauta: orçamento, prazo e equipe."), ("escreve oi Ana vírgula tudo bem", "oi Ana, tudo bem"),
        ("digita oi, vírgula, tudo bem, ponto de interrogação", "oi, tudo bem?"), ("escreve cheguei ponto final vou dormir", "cheguei. Vou dormir"), ("Escreve até amanhã, ponto final.", "até amanhã."),
        ("escreve leite nova linha pão", "leite\nPão"), ("escreve oi Ana, novo parágrafo, vou de noite", "oi Ana\n\nVou de noite"), ("digita que legal exclamação", "que legal!"),
        ("escreve ele disse abre aspas vou fecha aspas e foi", "ele disse \"vou\" e foi"), ("escreve pão ponto e vírgula leite", "pão; leite"), ("escreve deu 3 vírgula 5", "deu 3,5"),
        ("escreve: que eu vou vírgula sim", "Eu vou, sim"),
        ("Write agenda, colon, budget and team.", "agenda: budget and team."), ("type hi Bia comma how are you question mark", "hi Bia, how are you?"), ("write see you tomorrow, period.", "see you tomorrow."),
        ("write milk new line bread", "milk\nBread"), ("type he said open quote yes close quote", "he said \"yes\""), ("write great exclamation point", "great!"), ("write stop full stop go", "stop. Go"),
    ])
    func aSignSaidByItsNameIsWritten(_ said: String, _ text: String) { #expect(typed(said) == text) }

    /// The word itself, and the thing it names.
    @Test(arguments: [
        ("escreve ganhei dois pontos no jogo", "ganhei dois pontos no jogo"), ("escreve ganhei dois pontos, e você", "ganhei dois pontos, e você"), ("escreve falta uma vírgula aqui", "falta uma vírgula aqui"),
        ("escreve desci no ponto final", "desci no ponto final"), ("escreve a nova linha de produtos chegou", "a nova linha de produtos chegou"), ("escreve nova linha de ônibus", "nova linha de ônibus"),
        ("escreve ele abre aspas demais", "ele abre aspas demais"), ("digita vírgula", "vírgula"), ("escreve sem vírgula", "sem vírgula"),
        ("write a new line of products", "a new line of products"), ("type the period of time", "the period of time"), ("write colon cancer", "colon cancer"), ("write put a comma there", "put a comma there"),
        ("write during that time period", "during that time period"), ("Escreve \"pauta, dois pontos, prazo\"", "pauta, dois pontos, prazo"),
    ])
    func theWordItselfStays(_ said: String, _ text: String) { #expect(typed(said) == text) }

    // MARK: - The order, typed by a model

    @Test(arguments: [
        ("Chama de Viagem", "Chama de Viagem.", "Viagem"), ("chama a pasta de Fotos da praia", "Chama a pasta de Fotos da praia", "Fotos da praia"), ("Dá o nome de Viagem", "Dá o nome de Viagem", "Viagem"),
        ("Call it Trip", "Call it Trip.", "Trip"), ("rename the folder to Beach photos", "Rename the folder to Beach photos", "Beach photos"), ("Renomeia para Contas", "Cria uma pasta. Renomeia para Contas", "Contas"),
        ("que eu topo", "Responde que eu topo.", "Eu topo"), ("que eu chego às nove", "Manda pra Ana dizendo que eu chego às nove", "Eu chego às nove"), ("that I'm in", "Reply that I'm in", "I'm in"),
    ])
    func nothingOfTheOrderIsTyped(_ typed: String, _ request: String, _ text: String) { #expect(WordsToWrite.withoutTheOrder(typed, asked: request) == text) }

    /// A name or a text that only looks like one of those.
    @Test(arguments: [
        ("Viagem", "Chama de Viagem."), ("Chama de Viagem", "Escreve uma frase sobre a pasta"), ("Chama a Ana", "Chama a Ana"), ("que bom te ver", "Escreve que bom te ver"), ("que eu saiba, não", "Responde alguma coisa"),
        ("Call me later", "Write call me later"), ("Oi, Ana!", "Manda oi pra Ana"), ("", "Chama de Viagem"),
    ])
    func whatIsNotTheOrderIsTypedAsItIs(_ typed: String, _ request: String) { #expect(WordsToWrite.withoutTheOrder(typed, asked: request) == typed) }
}
