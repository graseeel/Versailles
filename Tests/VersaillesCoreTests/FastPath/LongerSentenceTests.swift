import Testing
@testable import VersaillesCore

/// Why, and then what: people who go on with something say both in one breath.
@Suite("A remark and what is asked after it")
struct LongerSentenceTests {
    private func asks(_ text: String, after last: [String] = ["abre o Safari", "open \"Safari\""]) -> Bool {
        LongerSentence.asks(text, after: .init(of: last))
    }

    @Test("an order or a question in any of the clauses", arguments: [
        "Esqueci que vem visita no sábado, põe mais dois pacotes nessa lista.", "Tá ficando tarde, então muda o alarme pra tocar às sete e meia.",
        "Ficou bom mas tá seco no final, coloca uma frase de agradecimento.", "Já li essa ontem no jornal, fecha ela e volta pra aba de antes.",
        "Janeiro tá muito caro, vê se em março sai mais barato.", "Gostei do azul e agora troque a cor do título também.",
        "Essa barra atrapalha demais a leitura, some com ela por favor.", "Essa rota passa pelo centro, tem outra mais rápida por fora?",
        "Minha mãe mandou o endereço no grupo da família, abre ele no mapa.", "A gente vai viajar em julho com as crianças, procura um hotel na praia.",
        "Perdi o relógio de pulso ontem na praia, vê que horas são.", "Ficou caro demais pro que eu queria, quanto custa o outro", "Não achei nada nessa página até agora, dá pra ver o preço",
        "I forgot my sister is coming over, add two more bottles to that list.", "It's getting late so move the alarm to seven thirty please.",
        "The blue one is out of stock, show me what else they have.", "I don't have time to read all this, what are the main points?",
        "My mom can't read any of this, make the text a bit bigger.", "That's too expensive for me, is there a cheaper one",
    ])
    func whatIsAskedOfIt(_ text: String) { #expect(asks(text)) }

    @Test("the order is for somebody there, whatever else is said", arguments: [
        "Filho, guarda o caderno que a janta tá pronta.", "Desliga isso agora e vem jantar que a comida esfriou.", "Fecha a porta porque tá entrando muito vento aqui.",
        "Abaixa isso um pouco, amor, que eu tô no telefone.", "Procura direito, aposto que a chave caiu atrás do sofá.", "Manda o Davi descer logo, tá todo mundo esperando.",
        "Liga pro encanador e vê se ele vem ainda hoje.", "Eu tô com as mãos cheias, abre o portão pra mim.", "Já são quase nove horas, vai escovar os dentes.",
        "Para com isso agora, Marina, ele tá estudando pra prova de amanhã.", "Honey, turn that off and come eat before it gets cold.", "It's freezing in here, close the back door please.", "I'm running late today, ask your brother to help you.",
        "What time does your flight land, so I can plan the evening?",
    ])
    func whatIsForTheRoom(_ text: String) { #expect(!asks(text)) }

    @Test("a verb in the form of an order that only tells, and a question nobody asks", arguments: [
        "Ele disse que abre a loja às nove, mas ontem chegou depois das dez.", "A padaria abre às seis e fecha às oito durante a semana.",
        "Essa novela tá muito parada, antes acontecia alguma coisa, lembra?", "Quando ele trocou de emprego ficou outra pessoa, até voltou a jogar.",
        "Não entendi nada do bilhete dele, porque a letra estava horrível demais.", "Dá pra ver que ele cansou, porque nem quis ficar até o fim.", "Colocar tudo isso no carro vai dar trabalho, mas a gente consegue.",
        "She looked so tired last night that nobody even asked about it.", "I can't believe how much they charge for that now, it's ridiculous.",
        "He's been working from home since March and he seems a lot happier.",
    ])
    func whatAsksNothing(_ text: String) { #expect(!asks(text)) }

    @Test func whatIsToldAfterAMessageIsWhatToWrite() {
        for text in ["Tô preso no trabalho até tarde, avisa ela que eu chego depois das oito.", "Tô saindo do trabalho agora mesmo, avisa ela que eu tô chegando e vem jantar.", "She's probably driving right now, tell her there's no need to hurry."] {
            #expect(asks(text, after: ["abre a conversa da Bia"]) && !asks(text), "\(text)")
        }
    }

    @Test("in a few words too, it is whom the order is for that counts, and not who is named", arguments: [
        ("Minha tia mandou a foto, salva ela aqui.", true), ("Meu pai não enxerga direito, aumenta a letra.", true), ("My dad can't see it, zoom in a bit.", true),
        ("O pai chegou, abre o portão.", false), ("Mãe, abre ele no mapa.", false), ("Abre ele, minha mãe chegou.", false), ("My dad is home, open the door.", false),
        ("Minha irmã ligou agora.", false),
    ])
    func pastARemark(_ text: String, _ isAsked: Bool) { #expect(LongerSentence.asksPastARemark(text, after: .init()) == isAsked) }

    @Test("things, one after the other", arguments: [
        ("Martelo, fita métrica, uma caixa de parafusos e duas lixas.", true), ("Pão, leite e café.", true), ("Lavar o carro, pagar a luz e buscar o terno.", true),
        ("Milk, eggs, a box of cereal and two lemons.", true), ("Leite e ovos", true),
        ("Pão.", false), ("Pão, leite e café?", false), ("Você viu a chave, o carro e a bolsa.", false), ("Fecha a porta, a janela e a luz.", false),
        ("Chegou o pão, o leite e o café.", false), ("Ele é chato, feio e bobo.", false), ("Boa noite, durmam bem, filho.", false), ("I'm tired, hungry and late.", false),
    ])
    func things(_ text: String, _ isAList: Bool) { #expect(LongerSentence.listsThings(text) == isAList) }

    // MARK: With no question word

    @Test("a question whose verb asks, with no mark", arguments: [
        "Conhece um sinônimo disso", "tem como aumentar", "dá pra ver o preço", "consegue achar um mais barato", "pode me dizer o tamanho", "sabe o nome dessa fonte",
        "sabe se abre no domingo", "é possível mudar a cor", "existe outro igual", "será que cabe na página", "ficou caro, quanto custa o outro",
        "know a shorter word for it", "do you know how to spell it", "can you find a cheaper one", "is there a way to undo that", "any other colors",
    ])
    func whatAsks(_ text: String) { #expect(LongerSentence.hasAQuestion(text)) }

    @Test("the same verbs, telling or agreeing", arguments: [
        "sabe, o jogo foi ontem", "sabe que eu gostei", "dá pra ver que cansou", "pode ser", "pode deixar", "tem dias que não dá", "tem um cachorro na rua",
        "tem alguma coisa queimando", "conhece o Paulo", "é a vida", "ficou bonito", "que barulho", "can you believe it", "can you imagine that", "know what I mean", "is what it is",
    ])
    func whatDoesNotAsk(_ text: String) { #expect(!LongerSentence.hasAQuestion(text)) }

    // MARK: After the name

    @Test("an order after a remark that is not about the name", arguments: [
        "acabou o café aqui em casa, abre o site do mercado.", "tô atrasado pra reunião, manda uma mensagem pro Caio.", "esqueci o casaco em casa, vê a previsão de amanhã.",
        "a música tá alta demais, abaixa o volume.", "chegou a conta da internet, abre o site da operadora.", "I'm out of coffee, open the grocery store website.",
        "my battery is almost dead, turn on low power mode.", "it's getting dark in here, turn on dark mode.",
    ])
    func aCall(_ rest: String) { #expect(LongerSentence.asksAfterARemark(rest)) }

    @Test("what the name is, and what it does", arguments: [
        "aquele app, abre a pílula sozinho.", "que eu instalei ontem, abre o site errado.", "eu acho, abre o site do mercado.", "meu app favorito, abre o site do mercado.",
        "o app que eu te falei, abre as notas sozinho.", "eu instalei ontem, abre as notas sozinho.", "o palácio dos reis, abre as portas ao público no domingo.",
        "terminou a obra, abre as portas ao público.", "acabou a reforma, abre no sábado.", "está fechado hoje, abre amanhã.", "o time perdeu ontem, troca o técnico na segunda.",
        "acabou o café, filho, abre a porta.", "acabou o café aqui em casa.", "that old palace, open the map.", "that assistant, open the notes by itself.",
        "which I installed yesterday, open the wrong site.",
    ])
    func aMention(_ rest: String) { #expect(!LongerSentence.asksAfterARemark(rest)) }

    // MARK: Words asked for

    @Test("an order that words fulfil, however it is said and whatever comes before it", arguments: [
        "me conta uma piada", "conta a história do rio", "me fala mais sobre isso", "fala um número", "explica melhor", "lê o segundo parágrafo", "lê pra mim", "resume",
        "traduz isso", "compara os dois", "inventa um nome", "sugere um título", "recomenda um filme", "lista os três maiores", "descreve essa foto",
        "ficou difícil, explica de outro jeito", "eu não entendi nada, me diz o que mudou", "pode me explicar isso", "quero que você leia o primeiro", "quero saber quem ganhou",
        "vê se já saiu", "mostra quanto custa", "olha qual é o maior", "confere se bate", "me dá um exemplo", "faz um resumo", "dá mais uma ideia", "pensa num nome",
        "tell me a joke", "tell me more about it", "read the second one", "read it to me", "explain it again", "summarize this", "translate that", "compare the two", "suggest a name",
        "it's too long, sum up the main points", "can you describe the picture", "let me know what changed", "check if it's open", "see how much it costs", "give me an example",
        "think of a name", "make a summary",
    ])
    func asksForWords(_ text: String) { #expect(LongerSentence.asksForWords(text)) }

    @Test("a remark, an order for anything else, and what somebody else is told are none", arguments: [
        "fecha a porta", "abre o segundo", "que barulho", "nossa, que frio", "fala sério", "fala baixo", "diz aí", "conta comigo", "conta dez minutos", "conta de luz", "lista de compras",
        "diz pra ela que eu vou", "explica pro Caio", "fala com ela", "olha que lindo", "olha só", "olha como ficou", "mostra a pasta", "vê o segundo", "manda uma piada pro Caio",
        "faz um café", "me dá um copo", "me dá licença", "dá uma volta", "cria uma pasta", "ele conta uma história boa", "o livro explica tudo", "quero saber",
        "close the door", "what a noise", "tell her I'm late", "tell Ana to wait", "say hi", "look at that", "look who's here now that you say it", "show the folder", "resume the video",
        "give me a minute", "make a folder", "she told me a story",
    ])
    func asksForNoWords(_ text: String) { #expect(!LongerSentence.asksForWords(text)) }
}
