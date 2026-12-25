import Foundation
import Testing
@testable import VersaillesCore
import VersaillesTestSupport

@Suite("What is said only to be polite changes nothing of what is asked")
struct CourtesyTests {
    static let atTheEnd = [
        "por favor", "por gentileza", "faz favor", "fazendo o favor", "fazendo a gentileza", "se puder", "se você puder", "se der", "quando puder", "quando der", "assim que possível",
        "se não for incômodo", "se não for pedir demais", "se não se importar", "se tiver um tempinho",
        "please", "pretty please", "if you can", "if you could", "if you don't mind", "if it's not too much trouble", "when you have a minute", "when you get a chance", "if you would be so kind", "por favor, se puder",
    ] + thanks
    static let thanks = [
        "obrigado", "muito obrigada", "obrigado, viu", "desde já agradeço", "valeu", "valeu mesmo", "thanks", "thank you", "thank you so much", "many thanks", "please, thank you",
    ]
    static let atTheStart = [
        "por favor", "por gentileza", "faz favor", "faz o favor de", "você poderia fazer a gentileza de", "me faz um favor", "se puder", "se não for incômodo", "quando puder", "com licença",
        "please", "if you can", "if you don't mind", "excuse me", "could you do me a favor and", "would you be so kind as to", "when you get a chance",
    ]

    private func decided(_ text: String, _ origin: RequestOrigin = .shortcut) -> FastPathDecision {
        FastPathEngine().evaluate(transcript: said(text, origin), sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }
    private func said(_ text: String, _ origin: RequestOrigin = .shortcut, sound: Bool? = nil) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_000)
        return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: origin, soundWhileSaid: sound)
    }

    @Test("at the end, with a pause or with none", arguments: atTheEnd)
    func ends(_ courtesy: String) {
        for order in ["toca o segundo vídeo", "abre o Safari", "rola a página para baixo", "quero ver o vídeo da Lia", "play the second video", "open the last one", "me mostra a previsão do tempo"] {
            #expect(Courtesy.without("\(order), \(courtesy)") == order)
            #expect(Courtesy.without("\(order) \(courtesy)") == order)
            #expect(Courtesy.without("\(order). \(courtesy.prefix(1).uppercased() + courtesy.dropFirst()).") == order, "written as another sentence")
        }
    }

    @Test("at the start, with a pause or with none", arguments: atTheStart)
    func starts(_ courtesy: String) {
        for order in ["toca o segundo vídeo", "abre o Safari", "quero ver o vídeo da Lia", "play the second video"] {
            #expect(Courtesy.without("\(courtesy) \(order)") == order)
            #expect(Courtesy.without("\(courtesy.prefix(1).uppercased() + courtesy.dropFirst()), \(order).") == order + ".")
        }
    }

    @Test("the same is done here with it and without it", arguments: ["abre o Safari", "rola pra baixo", "aumenta o volume", "próxima aba", "fecha a aba", "tela cheia", "minimiza a janela", "página anterior", "open Safari", "scroll down", "volume up", "next tab"])
    func sameOrder(_ order: String) {
        let plain = decided(order)
        #expect(plain.route == .local)
        let polite = Self.atTheEnd.map { "\(order), \($0)" } + Self.atTheStart.map { "\($0) \(order)" }
        #expect(polite.filter {
            let decision = decided($0)
            return decision.route != .local || decision.actions != plain.actions || decision.intent != plain.intent
        } == [])
    }

    @Test("a search looks for the same", arguments: ["pesquisa receita de pão", "procura receita de pão", "search for bread recipes"])
    func sameSearch(_ order: String) {
        let engine = FastPathEngine(), plain = engine.webSearchQuery(in: said(order))
        #expect(plain != nil)
        #expect(Self.atTheEnd.filter { engine.webSearchQuery(in: engine.withoutCourtesy(said("\(order), \($0)"))) != plain } == [])
    }

    @Test("a stop is a stop", arguments: ["pausa", "para", "pare", "cancela", "stop", "pause"])
    func stops(_ order: String) {
        #expect(decided(order).stop)
        for courtesy in ["por favor", "por gentileza", "faz favor", "se puder", "se não for incômodo", "please", "if you don't mind"] {
            #expect(decided("\(order), \(courtesy)").stop, "\(order), \(courtesy)")
        }
    }

    @Test("what is written, sent, told or looked for keeps all of its words", arguments: [
        "escreve obrigado", "escreve muito obrigado", "manda um valeu pra Ana", "manda valeu", "pesquisa por favor em inglês", "anota ligar quando puder", "responde thanks", "responde que sim, por favor",
        "abre o Notas e escreve obrigado", "diz pra Ana que eu vou se der", "fala obrigado", "comenta valeu", "me lembra de ligar pra Ana quando der", "cria uma nota comprar pão, se puder", "faz uma nota com muito obrigado",
        "type thank you", "reply thanks", "send Ana a message saying thank you", "remind me to call Ana when you can", "write please", "tell Ana thanks",
        "toca Thank You", "toca Obrigado", "toca a música Quando Der", "play Thank You", "o que significa por favor", "como se diz obrigado em inglês", "como se escreve por favor", "traduz obrigado", "translate thank you",
        "pesquisa o que fazer quando der", "pesquisa a frase: por favor", "o que quer dizer muito obrigado", "que horas eu saio daqui quando der", "coloca no final: muito obrigado", "coloca no fim muito obrigado", "procura um valeu", "search for thank you",
    ])
    func content(_ text: String) {
        #expect(Courtesy.without(text) == text)
    }

    @Test("a condition is no courtesy", arguments: [
        "reinicia se der problema", "me avisa se não puder", "toca a próxima se não der", "fecha a janela quando terminar", "abre o Safari se eu pedir", "pausa quando for hora", "abre o Notas quando eu puder ver",
        "close it if there is a problem", "stop if it takes too much",
    ])
    func condition(_ text: String) {
        #expect(Courtesy.without(text) == text)
    }

    @Test("alone, or in an answer, it stays as it was said", arguments: [
        "obrigado", "por favor", "por gentileza", "valeu", "thank you", "please", "muito obrigado mesmo", "sim, por favor", "sim por gentileza", "não, obrigado", "pode, por gentileza", "pode sim, por favor", "claro, se puder", "yes, please", "no, thanks",
        "tudo bem, obrigado", "obrigado por tudo", "valeu pela ajuda", "thanks for everything", "ok, valeu", "isso, obrigado", "valeu, para mim está bom", "obrigado, me ajudou muito", "obrigado, eu já entendi", "quero sim, obrigado", "agora não, obrigado", "pode ser, valeu", "quero, por favor", "I do, thanks", "you can, please",
    ])
    func alone(_ text: String) {
        #expect(Courtesy.without(text) == text)
        #expect(decided(text).actions.isEmpty)
        #expect(!decided(text).stop)
    }

    @Test("thanks for what was done ask for nothing, whatever comes with them", arguments: [
        "that's all, thanks", "a página abriu, obrigado", "o vídeo ficou ótimo, obrigada", "agora deu certo, valeu", "você arrasou, valeu", "me ajudou muito, obrigado", "eu adorei, obrigada", "I love it, thanks",
        "now it works, thank you", "valeu, agora foi", "obrigado, você é demais", "thanks, it works", "tem tudo aqui, obrigado",
    ])
    func thanksForWhatWasDone(_ text: String) {
        #expect(Courtesy.without(text) == text)
    }

    @Test("with nothing left but the verb, the thanks are what was asked for", arguments: ["toca obrigado", "toca valeu", "abre obrigado"])
    func onlyTheVerb(_ text: String) {
        #expect(Courtesy.without(text, isWhole: true) == text)
    }

    @Test("the name stays in front, and the question is still one")
    func aroundIt() {
        #expect(Courtesy.without("Versailles, por favor, toca o segundo vídeo", name: 1) == "Versailles, toca o segundo vídeo")
        #expect(Courtesy.without("você pode abrir o Safari, por favor?") == "você pode abrir o Safari?")
        #expect(Courtesy.without("Can you open Safari, please?") == "Can you open Safari?")
        #expect(FastPathEngine().withoutCourtesy(said("Versailles, por gentileza, toca o segundo vídeo se puder", .wakePhrase)).text == "Versailles, toca o segundo vídeo")
    }

    @Test("words nobody called for, over the sound of this Mac, are left as they were heard")
    func overTheLoudspeaker() {
        let text = "toca o segundo vídeo, por gentileza"
        #expect(FastPathEngine().withoutCourtesy(said(text, .openMicrophone, sound: true)).text == text)
        #expect(FastPathEngine().withoutCourtesy(said(text, .openMicrophone)).text == text, "nobody knows whether it was silent")
        #expect(FastPathEngine().withoutCourtesy(said(text, .openMicrophone, sound: false)).text == "toca o segundo vídeo")
    }

    @Test("around what names a thing with no verb")
    func aroundAThing() {
        for thing in ["o segundo", "o segundo vídeo", "a do Bigodes TV", "the last one"] {
            #expect(Self.atTheEnd.filter { !Self.thanks.contains($0) && Courtesy.without("\(thing), \($0)") != thing } == [])
            #expect(["por gentileza", "se puder", "please", "if you don't mind"].filter { Courtesy.without("\($0), \(thing)") != thing } == [])
        }
        for told in ["o resto eu faço, obrigado", "a gente já viu, obrigado", "the rest I can do, thanks"] { #expect(Courtesy.without(told) == told) }
    }
}
