import Testing
@testable import VersaillesCore

/// Who writes down what was heard seldom puts the comma: "pare já entendi" is "pare, já entendi", and "pare, o cronômetro" is "pare o cronômetro".
@Suite("A stop that names nothing")
struct StopThatNamesNothingTests {
    static let stops = [
        "pare já entendi", "para já entendi", "pare isso", "para com isso", "pare por favor", "pare agora que eu já vi", "para que eu já vi", "para tudo",
        "para para para", "pare chega", "pari já entendi", "para tá bom assim", "pare assim tá bom", "pare não é isso", "pare eu errei", "para entendi", "pare imediatamente",
        "pare de rolar", "para de rolar a página", "pare tudo o que você está fazendo", "por favor para já entendi", "pode parar já entendi",
        "stop I got it", "stop that's fine", "stop it's fine", "stop thats enough", "stop right there", "stop doing that", "stop everything", "stop we're good",
        "please stop I got it", "stop got it", "can you stop it",
    ]
    static let requests = [
        "para baixo", "para cima", "para o topo", "para o vídeo", "pare o vídeo", "pare a música", "pare o cronômetro", "pare agora o cronômetro",
        "para de seguir a Ana Luz", "para a próxima aba", "para na próxima aba", "para mim abre o Safari", "para ela não", "para onde foi a janela",
        "para quando é a entrega", "para abrir o Safari", "para me lembrar amanhã", "para casa", "para eu ver melhor aumenta a letra", "para não esquecer anota o leite", "para isso funcionar abre o Safari",
        "stop the timer", "stop now the timer", "stop my alarm", "stop sharing", "stop the music", "stop at the next one", "stop on the next song",
    ]
    /// The stop is theirs, and so is what was asked after it.
    static let goOnWithAnOrder = ["pare abre o Safari", "pare rola para baixo", "stop open Safari", "pare me mostra as notas"]

    private func withAndWithoutTheComma(_ text: String) -> [String] {
        var words = text.split(separator: " ").map(String.init)
        guard let verb = words.firstIndex(where: ["para", "pare", "pari", "parar", "stop"].contains), verb + 1 < words.count else { return [text] }
        words[verb] += ","
        return [text, words.joined(separator: " "), text.prefix(1).uppercased() + text.dropFirst() + "."]
    }

    @Test(arguments: stops)
    func stopsWhatRuns(text: String) {
        for said in withAndWithoutTheComma(text) { #expect(StopPhrases.stopsAndNamesNothing(said), "\(said)") }
    }

    @Test(arguments: requests + goOnWithAnOrder)
    func asksForSomething(text: String) {
        for said in withAndWithoutTheComma(text) { #expect(!StopPhrases.stopsAndNamesNothing(said), "\(said)") }
    }

    @Test("a question is no stop, with its mark written")
    func questions() {
        #expect(!StopPhrases.stopsAndNamesNothing("Para que serve isso?"))
        #expect(StopPhrases.stopsAndNamesNothing("Para, tá?"))
    }

    @Test("what begins with another word is not this", arguments: ["rola para baixo", "cancela a reunião", "não para", "a música para já", ""])
    func others(text: String) { #expect(!StopPhrases.stopsAndNamesNothing(text)) }
}
