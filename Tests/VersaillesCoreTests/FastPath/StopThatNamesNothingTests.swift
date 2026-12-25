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
        "para o que você está fazendo", "pare o que você tá fazendo", "para o que tá fazendo agora", "stop what you're doing",
    ]
    static let requests = [
        "para baixo", "para cima", "para trás", "para frente", "para a direita", "para baixo mais um pouco", "para o que serve isso", "para o que você quiser", "para o topo", "para o vídeo", "pare o vídeo", "pare a música", "pare o cronômetro", "pare agora o cronômetro",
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

    /// What runs is stopped in silence by any of these, however it is said.
    static let ofTheWork = stops + [
        "cancela isso", "cancela tudo", "cancela, por favor", "cancela, por gentileza", "cancela isso, se puder", "cancele isso", "pode cancelar isso", "cancela esse pedido", "cancela isso aí", "cancela",
        "cancela o pedido", "cancela o pedido que eu fiz", "cancela esse pedido, desisti", "cancela o pedido, deu errado", "cancela o pedido, esquece", "cancela o pedido em andamento", "cancela a operação de apagar tudo", "pode cancelar o pedido pra mim", "cancela tudo, para",
        "cancela, não quero mais", "cancela isso que eu errei", "cancela isso que eu pedi", "cancela o que você está fazendo", "cancela tudo agora", "por favor, cancela isso", "Versailles, cancela isso",
        "interrompe isso", "interrompa isso, por gentileza", "interrompe", "interrompe o que você está fazendo", "aborta", "aborta isso",
        "espera um pouco", "espera", "espera aí", "espera só um pouquinho", "espere um momento", "espera um minutinho, por favor", "aguarde um instante", "segura aí", "aguenta um pouco", "peraí",
        "cancel that", "cancel", "cancel it, please", "cancel everything", "cancel what you're doing", "can you cancel that", "interrupt that", "abort", "hold on", "hold on a second", "hang on", "wait", "wait a minute", "never mind",
        "cancel this request", "cancel the request in progress", "cancel the request that I made", "cancel this request, forget it", "cancel that, stop",
    ]
    /// A request of its own, or somebody else's words.
    static let notOfTheWork = requests + goOnWithAnOrder + [
        "cancela a reunião de amanhã", "cancela o alarme", "cancela aí a reunião", "cancela a consulta da Lia", "cancela tudo da minha agenda", "cancela tudo que eu tenho amanhã", "cancela esse com a Lia",
        "cancela o pedido da pizza", "cancela isso e abre o Notas", "cancela, abre o Notas", "cancela isso, toca o segundo vídeo", "cancela isso e a reunião das três", "interrompe a música", "interrompe o download",
        // Theirs, whatever the assistant is doing.
        "cancela o pedido 12", "cancela o pedido de ontem", "cancela o pedido na Amazon", "cancela o pedido para amanhã", "cancela meu pedido", "cancela a tarefa comprar pão", "cancela a minha assinatura", "pode cancelar o pedido 12",
        "cancel my order", "cancel the order", "can you cancel my order", "cancel task 3", "cancel my subscription", "cancel the 3 pm meeting",
        // It stops, and something else is asked for.
        "cancela o pedido e abre o Notas", "cancela esse pedido, abre o Notas", "cancela o que você está fazendo e abre o Notas", "cancela isso, não quero mais, abre o Notas", "para tudo e abre o Notas", "cancel the request and open Safari", "stop what you're doing and open Safari",
        "espera que eu vou te mostrar", "espera o vídeo acabar", "espera a Lia chegar", "segura o botão", "pausa", "pausa, por gentileza", "pause", "pode pausar", "pausa o vídeo",
        "cancel tomorrow's meeting", "cancel the alarm", "cancel my two o'clock", "cancel everything I have tomorrow", "cancel that and open Safari", "cancel the pizza order", "wait for the video to end", "hold the door", "abort the download",
        "rola para baixo", "abre o Notas", "não cancela", "o vídeo para", "",
    ]

    @Test(arguments: ofTheWork)
    func stopsTheWork(text: String) {
        for said in withAndWithoutTheComma(text) { #expect(StopPhrases.onlyStopsTheWork(said), "\(said)") }
    }

    @Test(arguments: notOfTheWork)
    func leavesTheWork(text: String) {
        for said in [text, text.prefix(1).uppercased() + text.dropFirst() + "."] { #expect(!StopPhrases.onlyStopsTheWork(said), "\(said)") }
    }

    @Test("asked politely, what is theirs is still theirs", arguments: ["pode cancelar o pedido 12", "você pode cancelar a minha assinatura?", "pode cancelar meu pedido", "can you cancel my order", "could you cancel the 3 pm meeting, please"])
    func askedPolitely(text: String) {
        let normalized = TextNormalizer.normalize(text)
        #expect(!StopPhrases.isAboutWhatRuns(normalized: normalized) && !StopPhrases.asksOnlyToCancel(normalized: normalized))
    }

    /// Over sound only the bare word counts: a video may have said the rest.
    @Test("with no proof of who said it, courtesy or a longer stop is none", arguments: ["cancela isso", "espera um pouco", "para o que você está fazendo", "para, por gentileza", "pare, se puder", "stop, if you can"])
    func withNoProof(text: String) { #expect(!StopPhrases.stopsTheAssistant(text)) }

    @Test("a bare pause, however politely", arguments: ["pausa", "pausa, por favor", "pausa, por gentileza", "pausa, se puder", "por gentileza, pausa", "se não for incômodo, pausa", "pausa quando puder", "Versailles, pausa, por gentileza", "pause, if you can", "pause if you don't mind"])
    func barePause(text: String) {
        #expect(StopPhrases.isBarePause(normalized: TextNormalizer.normalize(text), config: .default))
        #expect(!StopPhrases.isBareAssistantStop(normalized: TextNormalizer.normalize(text), config: .default))
    }

    @Test("a pause of something, or with another order", arguments: ["pausa o vídeo, por gentileza", "pausa e abre o Notas", "pausa quando acabar", "se puder pausar depois", "pausa se der problema", "pause the timer, please"])
    func noBarePause(text: String) { #expect(!StopPhrases.isBarePause(normalized: TextNormalizer.normalize(text), config: .default)) }

    @Test("what begins with another word is not this", arguments: ["rola para baixo", "cancela a reunião", "não para", "a música para já", ""])
    func others(text: String) { #expect(!StopPhrases.stopsAndNamesNothing(text)) }
}
