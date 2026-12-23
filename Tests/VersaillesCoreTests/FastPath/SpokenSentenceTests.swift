import Testing
@testable import VersaillesCore

@Suite("Whether the words so far can be a whole sentence")
struct SpokenSentenceTests {
    @Test(arguments: [
        "Abre as notas.", "coloca um alarme para as sete", "fecha a janela", "manda um e-mail para a Paula", "rola a página para baixo",
        "qual é a previsão do tempo", "scroll down", "turn it on", "open the calculator", "what is on my calendar tomorrow", "para", "stop",
        "pausa", "escreve que eu chego às nove", "remind me to call my brother", "sim", "pode mandar", "traduz isso",
    ])
    func whole(_ text: String) {
        #expect(SpokenSentence.isComplete(text))
    }

    @Test(arguments: [
        "", "  ", "Abre as.", "abre", "abre o Safari e", "manda um e-mail para", "marca uma reunião com", "escreve", "manda um recado dizendo",
        "open the", "open notes and", "send an email to", "search for", "abre as notas,", "procura passagens de", "rola a página até",
        "e", "create an event called", "abre as notas e depois",
    ])
    func goingOn(_ text: String) {
        #expect(!SpokenSentence.isComplete(text))
    }

    @Test("what is short but whole keeps nobody waiting", arguments: [
        "Fecha essa", "Abre esse", "Lê esse", "Pode apagar esta", "Clica no A", "Seleciona a opção A", "Por quê?", "What is this for?", "Manda", "Envia",
    ])
    func shortButWhole(_ text: String) {
        #expect(!SpokenSentence.stopsInTheMiddle(text))
    }

    @Test(arguments: ["Vai pro", "Go to the", "Vai pro meio do", "Abre", "Vai pra essa", "Abre a", "Manda um e-mail para"])
    func cutShort(_ text: String) {
        #expect(SpokenSentence.stopsInTheMiddle(text))
    }
}
