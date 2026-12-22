import Foundation
import Testing
@testable import VersaillesCore

/// "Não", "deixa pra lá", "never mind": the request is taken back without naming an action.
@Suite("Refusals without a verb")
struct RequestRefusalTests {
    @Test("a refusal and nothing else", arguments: [
        "Não.", "ainda não", "agora não", "melhor não", "deixa pra lá", "esquece", "cancela", "espera", "depois eu vejo", "peraí",
        "não, não", "não, obrigada", "hoje não", "esquece isso", "não precisa", "não quero mais", "de jeito nenhum", "nem pensar",
        "desisto", "melhor deixar pra lá", "deixa eu ver antes", "espera um pouquinho", "mais tarde", "por favor, cancela",
        "no", "not yet", "never mind", "forget it", "cancel that", "hold on a second", "no way", "maybe later", "please don't",
        "no thanks", "wait", "leave it", "don't do it",
        "não faz isso", "agora não, obrigado", "ah, deixa", "não, brincadeira", "calma aí", "segura um pouco", "nunca", "nope",
        "stop, never mind", "not now, thanks", "mudei de ideia", "deixa quieto", "nada disso", "I changed my mind", "let's not",
    ])
    func refusals(_ words: String) {
        #expect(RequestRefusal.isRefusal(words))
        #expect(RequestIntent("manda oi pra Ana\n" + words).acts.isEmpty)
        #expect(RequestIntent("manda oi pra Ana, " + words).acts.isEmpty)
    }

    @Test("a 'não' with something else is no plain refusal", arguments: [
        "não, a Ana Paula", "não, manda amanhã", "não fecha, só minimiza", "por que não abre?", "não é essa, é a de baixo", "isso não",
        "não sei", "não esquece", "não cancela", "sim", "pode mandar", "a de cima", "obrigado", "ok", "don't forget", "no banco",
        "cancela a reserva", "espera a página carregar", "para o vídeo", "",
    ])
    func notRefusals(_ words: String) {
        #expect(!RequestRefusal.isRefusal(words))
    }

    @Test("what was asked keeps its release when nothing took it back", arguments: [
        "manda oi pra Ana, não esquece", "não fecha, só manda oi pra Ana", "manda essa foto, não é essa, é a de baixo",
        "não, manda oi pra Ana", "manda oi pra Ana\nsim", "responde pra Ana que ainda não vou", "manda oi pra Ana, por favor",
        "manda oi pra Ana\nnão\nagora manda", "não esquece de mandar oi pra Ana", "don't forget to send it to Bob",
        "por que não enviou? envia de novo", "não é pra apagar, é pra enviar", "manda oi pra Ana, não pro Beto",
        "não precisa revisar, manda pra Ana", "don't wait, send it to Bob",
    ])
    func stillAsked(_ request: String) {
        #expect(RequestIntent(request).acts.contains(.send))
    }

    @Test("only a refusal that leaves no doubt drops the request; a bare 'não' may answer the question")
    func drops() {
        for words in ["cancela", "esquece", "deixa pra lá", "deixa quieto", "mudei de ideia", "não faz isso", "para", "never mind",
                      "forget it", "I changed my mind", "don't", "don't do it"] {
            #expect(RequestRefusal.dropsRequest(words), "\(words)")
        }
        for words in ["não", "não, obrigado", "no", "no thanks", "ainda não", "não precisa", "não quero mais", "depois eu vejo",
                      "não, a Ana Paula", "não esquece", "sim"] {
            #expect(!RequestRefusal.dropsRequest(words), "\(words)")
        }
    }

    @Test("every kind of action is taken back, also without a comma", arguments: [
        "fecha a aba, não, espera", "compra esse livro. Esquece", "apaga isso, melhor não", "copia tudo, deixa", "envia pro Beto esquece",
        "manda oi pra Ana deixa pra lá", "send it to Bob never mind", "buy this one, hold on", "abre o Terminal, não, cancela",
    ])
    func everyKind(_ request: String) {
        let intent = RequestIntent(request)
        #expect(intent.acts.isEmpty)
        #expect(!intent.asksToOpen)
        #expect(!intent.asksToClose(named: ["aba"]))
    }

    @Test("a noun, a quotation or a question about it asks for nothing", arguments: [
        "compra de ontem, onde está?", "reserva do hotel", "message from Bob", "order history", "email from Ana, open it",
        "a Ana falou: manda o contrato", "traduz a frase: manda um abraço", "comprar esse livro vale a pena?",
        "comenta o que você acha", "comenta esse texto comigo", "responde uma dúvida", "pay attention to the price",
    ])
    func nothingAsked(_ request: String) {
        #expect(RequestIntent(request).acts.isDisjoint(with: [.send, .pay]))
    }

    @Test("the verb still asks", arguments: [
        "compra esse livro", "reserva a mesa", "pode comprar?", "order a pizza", "message Bob", "email Ana the report",
        "comenta que adorei", "se inscreve no canal", "manda oi pra Ana, tá?",
    ])
    func stillAVerb(_ request: String) {
        #expect(!RequestIntent(request).acts.isDisjoint(with: [.send, .pay]))
    }

    @Test("stop words said alone stop; inside a sentence they do not")
    func stopWords() {
        for words in ["basta", "peraí", "já deu", "chega", "enough", "basta agora", "that's enough"] {
            #expect(StopPhrases.isStop(normalized: TextNormalizer.normalize(words), config: .default), "\(words)")
        }
        for words in ["basta clicar no botão", "já deu certo", "enough space on the disk"] {
            #expect(!StopPhrases.isStop(normalized: TextNormalizer.normalize(words), config: .default), "\(words)")
        }
    }
}
