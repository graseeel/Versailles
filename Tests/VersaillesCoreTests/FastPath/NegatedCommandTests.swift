import Foundation
import Testing
@testable import VersaillesCore

/// "Não" before the verb asks for the opposite: nothing is to be done.
@Suite("An order that starts with no")
struct NegatedCommandTests {
    private func heard(_ text: String, isFinal: Bool = true) -> Transcript {
        Transcript(id: UUID(), text: text, isFinal: isFinal, locale: "pt-BR", startedAt: .distantPast, updatedAt: .distantPast, providerID: "", origin: .shortcut)
    }

    private func decision(_ text: String) -> FastPathDecision {
        FastPathEngine().evaluate(transcript: heard(text), sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    @Test(arguments: [
        "não rola pra baixo", "não rola pra cima", "não role a página para baixo", "não desce a página", "não sobe", "não rola a página",
        "não fica rolando pra baixo", "não quero que role pra baixo", "não precisa rolar pra baixo", "não, não rola pra baixo", "por favor não rola pra baixo",
        "Versailles, não rola pra baixo", "nunca rola pra baixo", "don't scroll down", "do not scroll down", "please don't scroll up",
        "não pausa", "não pausa a música", "não toca a próxima", "não pula 10 segundos", "não avança o vídeo", "não coloca em tela cheia", "não sai da tela cheia",
        "não aumenta o volume", "não abaixa o volume", "não tira o som", "não fecha a aba", "não fecha essa aba", "não abre uma aba", "não vai pra próxima aba",
        "não vai pra aba 2", "não fecha a janela", "não minimiza a janela", "não abre o site exemplo.com", "não abre o youtube", "não pesquisa gatos no youtube",
        "não cria uma nota", "não aperta enter", "não volta", "não salva o arquivo", "não seleciona tudo", "don't pause the music", "don't close the tab",
    ])
    func isNotDone(_ text: String) {
        let decision = decision(text)
        #expect(decision.actions.isEmpty && decision.intent == nil && !decision.stop)
    }

    @Test("a pause after the no makes it an answer, and what follows is an order", arguments: ["não, rola pra cima", "Não. Rola pra cima.", "no, scroll up"])
    func aCorrectionIsDone(_ text: String) {
        #expect(decision(text).actions == [.scroll(target: .focused, dx: 0, dy: 400)])
    }

    @Test("the no inside what is written or looked for is only a word")
    func aNoInTheContent() {
        #expect(decision("escreve não vou hoje").actions == [.typeText(text: "não vou hoje", into: nil)])
        #expect(!decision("pesquisa não me deixe no youtube").actions.isEmpty)
    }

    @Test("while it is still being said, none of it runs either", arguments: ["não rola pra baixo", "não desce a página", "abre o Safari e não rola pra baixo"])
    func notWhileSpeaking(_ text: String) {
        let time = Time()
        var speech = LiveSpeechCoordinator(fastPath: FastPathEngine(), now: { time.now })
        var ran: [String] = []
        let words = text.split(separator: " ")
        for count in 1...words.count {
            var requests = speech.ingest(heard(words.prefix(count).joined(separator: " "), isFinal: false))
            time.pass(count == words.count ? .seconds(2) : .milliseconds(400))
            requests += speech.poll()
            for case let .immediate(transcript) in requests.map(\.kind) { ran.append(transcript.text) }
        }
        #expect(!ran.contains { $0.contains("baixo") || $0.contains("desce") })
    }

    private final class Time: @unchecked Sendable {
        private let lock = NSLock()
        private var instant = ContinuousClock.now
        var now: ContinuousClock.Instant { lock.withLock { instant } }
        func pass(_ duration: Duration) { lock.withLock { instant += duration } }
    }
}
