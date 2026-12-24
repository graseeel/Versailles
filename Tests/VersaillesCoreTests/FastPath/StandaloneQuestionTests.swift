import Foundation
import Testing
@testable import VersaillesCore

/// Questions said in a silent room to an assistant that listens, and questions the people there ask each other.
@Suite("A question that stands by itself")
struct StandaloneQuestionTests {
    private func missed(_ sentences: [String], _ wanted: StandaloneQuestion.Reading) -> [String] {
        sentences.filter { StandaloneQuestion.reading($0) != wanted }
    }

    /// Written apart from the rule and read only once it was finished.
    @Test func sentencesTheRuleWasNotMadeWith() {
        let ignored = missed(Self.forTheAssistant, .forTheAssistant)
        let taken = Self.forThePeople.filter { StandaloneQuestion.reading($0) == .forTheAssistant }
        #expect(ignored.count <= 4, "\(ignored)")
        #expect(taken.count <= 3, "\(taken)")
    }

    @Test func sentencesTheRuleWasMadeWith() {
        #expect(missed(Self.knownForTheAssistant, .forTheAssistant) == [])
        #expect(Self.knownForThePeople.filter { StandaloneQuestion.reading($0) == .forTheAssistant } == [])
    }

    @Test func eachOfThemSaysWhatItIsAbout() {
        #expect((Self.forTheAssistant + Self.knownForTheAssistant).filter { StandaloneQuestion.searchWords($0).lean == .surely } == [])
    }

    @Test("a request that is no question is left to the grammar", arguments: [
        "abre as Notas", "manda um oi pra Ana", "rola pra baixo", "nova aba", "não para", "o jogo de ontem foi bom demais",
        "pode abrir o Safari", "você pode fechar a janela", "can you open Safari", "manda esse vídeo para um amigo",
        "apaga essa mensagem", "você consegue organizar minhas fotos",
    ])
    func ordersAreNotReadHere(_ text: String) {
        #expect(StandaloneQuestion.reading(text) == .unclear)
    }

    @Test("a you, a we, a tag or nothing to ask about", arguments: [
        "que horas você chega?", "quanto você pagou?", "quem é?", "como assim?", "por quê?", "o quê?", "ficou bom, né?", "a gente vai de carro?",
        "sai às oito, tá bom?", "é por ali, entendeu?", "what are we doing", "what's your name", "it's cold, isn't it", "why?",
    ])
    func whatIsForAPerson(_ text: String) {
        #expect(StandaloneQuestion.reading(text) != .forTheAssistant)
    }

    private static let forTheAssistant = [
        "novecentos e três menos quatrocentos e sessenta e sete", "Qual é o ponto principal desse texto na tela?",
        "O que significa a palavra efêmero?", "quanto dá 1250 dividido por 8?", "do you know what year the telephone was invented",
        "who wrote Pride and Prejudice?", "me diz quem descobriu a penicilina", "se eu somar 89 com 156 e 42 dá quanto?",
        "converte 180 graus fahrenheit para celsius", "what's 64 times 27", "o que é fotossíntese", "que horas são agora em Tóquio",
        "lê pra mim o título dessa notícia", "qual a distância da Terra até o Sol?", "how many planets are in the solar system",
        "quantos dias faltam para o ano novo?", "que valor aparece no total dessa planilha?", "how do you say janela in English",
        "quem pintou a Mona Lisa", "quantos ossos tem o corpo humano", "define serendipity", "what is a black hole", "qual é a moeda da Suíça",
        "raiz quadrada de 729 é quanto", "que dia da semana caiu 7 de setembro de 1822", "summarize this page for me",
        "quanto é 3 quilos e meio em libras", "explica esse código que está aberto", "qual o resultado de 2 elevado a 12", "quem foi Santos Dumont",
        "tradução de obrigado pela paciência para espanhol", "em que ano o homem pisou na lua", "which column in this table has the highest number",
        "convert 75 kilograms to pounds", "what are the key points in the document on my screen?", "how much is 18 percent of 2450",
        "resume essa página pra mim", "what is the capital of Mongolia", "how many feet are in a mile", "what does this chart say",
    ]
    private static let forThePeople = [
        "lembra o nome daquela vizinha nossa", "could you turn that light off", "já deram comida pro cachorro?", "aquele rapaz da obra volta quando",
        "who even does that", "amanhã é dia de quem buscar as crianças", "how was your day", "who's picking up the kids tomorrow",
        "are we still on for Friday", "ficou chateada comigo?", "e aí, o que achou", "quem vai dar banho no bebê hoje",
        "já terminou ou ainda falta muito", "is that okay with everybody", "has anyone fed the cat", "what should we make for dinner tonight",
        "o menino já fez a lição de casa", "o que foi agora", "e a reunião, como foi?", "já mandou o relatório pro chefe", "o que tem pra jantar",
        "ready to go?", "entendeu o que eu falei?", "faz quanto tempo que a gente não visita a vó", "isn't it your turn to take out the trash",
        "should I just tell him the truth", "tão ouvindo esse barulho lá fora", "qual dos dois fica melhor em mim",
        "quantas vezes eu vou ter que pedir", "mas quem foi que disse que eu não ia", "who was that at the door", "tá bom assim ou não",
        "quem deixou a toalha molhada em cima da cama", "you know what I mean, right?", "esqueci de trancar o portão de novo, foi",
        "we're out of milk already?", "você já almoçou?", "será que vai dar tempo de passar no mercado", "can you grab the laundry",
        "a gente marcou pra sábado, né",
    ]
    private static let knownForTheAssistant = [
        "Que fuso horário usa Lisboa no verão?", "Como se fala guarda-chuva em francês?", "define inflação em poucas palavras",
        "quantos mililitros tem uma xícara?", "o que quer dizer deadline em português?", "sabe me dizer quantos jogadores tem um time de vôlei",
        "give me a synonym for stubborn", "can you explain the error message on the screen", "who was the first woman to win a Nobel Prize?",
        "quantos quilômetros são 26 milhas", "qual é a capital da Austrália", "tem algum erro de português nesse parágrafo aqui na tela",
        "qual é o rio mais extenso da América do Sul", "5 pés e 11 polegadas dá quantos metros", "when did the Berlin Wall fall",
        "what's the square root of 1444?", "How is the word necessary spelled?", "what does the Portuguese word cafuné mean",
        "traduz o que está escrito na tela", "quanto é quinze por cento de 340", "por que o céu é azul", "how tall is Mount Kilimanjaro",
        "What time is it in Sydney right now?", "translate good morning everyone into German", "what's 30 degrees celsius in fahrenheit",
        "qual o maior oceano do mundo?", "what is one thousand minus 377 divided by 7", "traduz para o inglês a reunião foi adiada para sexta-feira",
        "Quando começou a Segunda Guerra Mundial?", "o que esse gráfico está mostrando", "qual o símbolo químico do ouro",
        "qual a diferença entre vírus e bactéria?", "quantos habitantes tem o Japão", "Quem escreveu Dom Casmurro?", "como se diz saudade em inglês",
        "how many tablespoons make a cup?", "a que temperatura a água ferve no alto de uma montanha", "is 221 a prime number",
        "what's the boiling point of ethanol", "quanto é 37 vezes 48",
    ]
    private static let knownForThePeople = [
        "are these clean or dirty", "mas e o dinheiro, sai de onde", "how much did we spend this weekend", "de novo isso",
        "did the plumber ever show up", "does this shirt look weird on me", "sobrou arroz de ontem", "quer que eu faça um café?", "what do you mean",
        "quanto ficou a conta de luz esse mês", "wait, what happened then", "did mom call back?", "quem é?", "that makes sense, doesn't it",
        "não acha que tá na hora de dormir?", "did you eat yet?", "vocês vão querer sobremesa", "pode pegar um copo d'água pra mim",
        "any idea when your brother gets here", "why is the back door open", "onde é que nós paramos mesmo", "posso usar o carro mais tarde",
        "tá com frio?", "where did I put my glasses", "combinado então?", "so are we doing this or not", "precisava disso tudo?",
        "cê vai sair que horas amanhã", "como assim", "vamos pedir pizza hoje?", "want some more coffee?", "alguém viu minha chave",
        "onde foi parar o controle remoto", "sério que ele disse isso", "isso é hora de chegar?", "não era pra ter chegado já?",
        "dá pra falar mais baixo?", "tua mãe ligou de volta?", "por que ninguém lava essa louça", "seriously, again?",
    ]
}
