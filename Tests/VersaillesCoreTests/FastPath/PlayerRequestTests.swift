import Foundation
import Testing
@testable import VersaillesCore

@Suite("Words that are of the media where a player is")
struct PlayerRequestTests {
    private func read(_ text: String, origin: RequestOrigin = .openMicrophone) -> PlayerRequest? {
        let now = Date(timeIntervalSince1970: 0)
        return FastPathEngine().playerRequest(Transcript(
            id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech", origin: origin))
    }

    private func intent(_ request: PlayerRequest?) -> ScreenIntent? {
        request.flatMap { FastPathEngine().evaluate(transcript: $0.whole, sessionOpen: true, snapshot: nil, lastActionLine: nil).intent }
    }

    @Test(arguments: ["Vai pro meio.", "vai para o meio", "vai pra metade", "Coloca no meio", "põe na metade", "leva pro meio", "agora vai pro meio",
                      "Versailles, vai pro meio", "vai pro meio, por favor", "go to the middle", "Take it to the middle.", "volta pro meio"])
    func theMiddle(text: String) {
        let request = read(text)
        #expect(intent(request) == .seek(fraction: 0.5))
        #expect(request?.needsUse == false)
    }

    @Test(arguments: [("vai pro começo", 0), ("volta pro início", 0), ("go to the beginning", 0), ("go back to the start", 0),
                      ("vai pro final", 1), ("vai para o fim", 1), ("go to the end", 1)])
    func theEndsNeedThePlayerInUse(text: String, fraction: Double) {
        let request = read(text)
        #expect(intent(request) == .seek(fraction: fraction))
        #expect(request?.needsUse == true)
    }

    @Test(arguments: [("Pula 10.", 10), ("pula dez", 10), ("avança 30", 30), ("volta 15", -15), ("volta mais 20", -20), ("pula 10 pra frente", 10),
                      ("skip 10", 10), ("skip ahead 30", 30), ("go back 15", -15), ("jump 45", 45), ("pula 5", 5), ("rewind 10", -10)])
    func aNumberAloneIsSeconds(text: String, seconds: Int) {
        let request = read(text)
        #expect(intent(request) == .skip(seconds: seconds))
        #expect(request?.needsUse == false)
    }

    @Test("closed by the grammar, with or without a player", arguments: ["vai pro meio do vídeo", "coloca no meio da música", "skip to the middle",
                                                                          "pula 10 segundos", "pula pra metade", "pausa", "próxima música"])
    func whatTheGrammarKnowsStaysThere(text: String) { #expect(read(text) == nil) }

    @Test("talk and other requests", arguments: [
        "vai pro meio da sala", "vai pro meio da página", "vai pro meio da rua", "coloca no meio da mesa", "coloca a mesa no meio da sala",
        "põe no meio do prato", "vai pro meio do mato", "leva pro meio do quintal", "vai pro meio?", "ele foi pro meio", "divide no meio",
        "corta no meio", "deixa no meio", "deixa pela metade", "vai pro começo da fila", "vai pro final da fila", "volta pro começo da conversa",
        "vai pro fim do corredor", "vai pra casa", "vai meio devagar",
        "pula 10 casas", "pula 2 reais", "pula 2", "pula 3", "pula 10 vezes", "pula 20 linhas", "volta 10 páginas", "avança 5 casas", "volta às 10",
        "volta dia 15", "volta daqui a 10", "passa 10", "me passa 10", "passa 20 pra mim", "mais 10", "menos 10", "another 10", "10", "10 pra frente", "pula pra 10", "pula corda 10 minutos",
        "não vai pro meio", "não pula 10", "pula",
        "go to the middle of the room", "go to the middle of the page", "put it in the middle", "cut it in half", "go to the end of the line",
        "meet me in the middle", "go half", "go 10", "go to 10", "skip 10 pages", "skip 2", "skip lunch", "jump 10 times", "go back in 10 minutes",
        "go to the start of the race", "skip school", "10 more people",
    ])
    func nothingElseIs(text: String) {
        #expect(read(text) == nil, "\(read(text)?.whole.text ?? "")")
    }

    @Test("the open microphone lets them through in silence", arguments: ["Vai pro meio.", "Pula 10.", "volta 15", "avança 30", "coloca no meio",
                                                                          "go to the middle", "skip 10", "go back 15"])
    func theyAreHeard(text: String) {
        let now = Date(timeIntervalSince1970: 0)
        let heard = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech",
                               origin: .openMicrophone)
        let route = FastPathEngine().evaluate(transcript: heard, sessionOpen: true, snapshot: nil, lastActionLine: nil).route
        #expect(OpenMicrophoneFilter.isForTheAssistant(text, route: route), "\(route)")
    }
}
