import Foundation
import Testing
@testable import VersaillesCore

/// "Escreve X" types X at once. What only says what to write, where, or that it is not to be sent yet is never typed.
@Suite("Dictated words, and what is said about them")
struct DictatedWordsTests {
    private func decision(_ said: String) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return FastPathEngine().evaluate(
            transcript: Transcript(id: UUID(), text: said, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test"),
            sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    private func typed(_ said: String) -> String? {
        let read = decision(said)
        guard read.route == .local, read.actions.count == 1, case let .typeText(text, nil)? = read.actions.first else { return nil }
        return text
    }

    /// Whether the words go to the model, whole.
    private func isLeft(_ said: String) -> Bool {
        let read = decision(said)
        return read.route == .planner && read.actions.isEmpty && read.remainder == nil
    }

    // MARK: - Told

    @Test("what somebody is to be told is for the model to put in words", arguments: [
        "Escreve pra ela que eu chego mais tarde", "escreve que eu chego mais tarde", "Escreve aí que a obra atrasou", "escreve aqui que eu topo", "Escreva para a minha mãe que eu chego às oito",
        "escreve pro João que o portão abriu", "escreve pro pessoal da obra que amanhã não tem expediente", "digita pra eles que a chave tá na portaria", "escreve no chat que eu tô chegando",
        "escreve dizendo que eu não vou", "Escreve pra Marina avisando que a entrega atrasou", "escreve perguntando se ela vem", "escreve à minha irmã que deu certo", "digita aí que eu já saí",
        "escreve pra ela parabéns pelo prêmio", "escreve agradecendo o convite", "escreve pra mim que a feira mudou",
        "escreve uma resposta dizendo que eu topo", "escreve um comentário curto agradecendo a visita", "escreve no fim que eu topo", "escreve numa linha nova que o prazo mudou",
        "Write her that I'm running late", "write that I'm in", "write him in the box that the gate is open", "write to my boss that I'm sick", "type here that we agree", "write them that dinner is ready",
        "write to Nora that the train left", "write in the chat that I'm on my way", "write asking if she can come",
        "write a reply saying that I'm in", "write at the end that we agree",
    ])
    func whatIsToldIsNotDictated(_ said: String) { #expect(isLeft(said), "\(decision(said).actionLines)") }

    /// With no colon, only the sense tells where the place ends and the text begins.
    @Test(arguments: [
        "escreve no canal reunião às dez", "escreve no chat tô chegando", "escreve aí no grupo todo mundo topa", "escreve embaixo, ligar pro João", "escreve embaixo ligar pro João",
        "digita em cima, Compras", "escreve numa linha nova, comprar pão", "write in the chat I'm on my way", "write below, call John", "type in the message box hello",
        "escreve oi no chat", "escreve oi gente no grupo", "digita reunião às dez no canal", "escreve bom dia em inglês", "type hello in the chat", "write good morning in Spanish",
    ])
    func aPlaceWithNoColonIsForTheModel(_ said: String) { #expect(isLeft(said), "\(decision(said).actionLines)") }

    @Test(arguments: [
        "no final, deu tudo certo", "no começo, eu tinha medo", "embaixo da mesa tem um gato", "no caderno de receitas", "no sábado eu viajo", "at the end, we won", "below the bridge there is a boat",
        "in the garden it rains", "a festa é no canal", "a aula é em inglês", "the party is in the channel", "um cara dizendo que vai chover", "a sign saying stop", "inglês", "chat",
    ])
    func aSentenceThatOpensWithAPlaceIsStillTheText(_ text: String) {
        #expect(typed("escreve \(text)") == text && typed("write \(text)") == text, "\(decision("escreve \(text)").actionLines)")
    }

    /// "Back" and "aqui" only lead to what is told or pointed at.
    @Test(arguments: ["write back that I can't make it, but don't send it", "write back to her that it's fine", "escreve de volta que eu topo", "escreve aqui o valor da luz", "escreve aí o total", "write here the total"])
    func whatOnlyLeadsToItIsNoText(_ said: String) {
        let words = said.split(separator: " ", maxSplits: 1).map(String.init)
        #expect(DictatedWords.read(words[1], isWriting: true) == .told, "\(said)")
    }

    @Test(arguments: ["está bom", "aqui jaz o rei", "lá em casa tudo bem", "back to work", "back in five", "de volta ao trabalho"])
    func whatOpensLikeItIsStillTheText(_ text: String) { #expect(DictatedWords.read(text, isWriting: true) == .words(text, at: nil)) }

    /// What is typed when there is no model to put it better.
    @Test(arguments: [
        ("escreve que eu chego mais tarde", "Eu chego mais tarde"), ("Escreve pra ela que eu chego mais tarde, mas não manda", "Eu chego mais tarde"), ("escreve aí dizendo que a obra atrasou", "A obra atrasou"),
        ("write her that I'm late", "I'm late"), ("escreve que pena", nil), ("escreve pra ela parabéns", nil), ("escreve acho que sim", nil), ("abre as notas que eu fiz", nil),
    ] as [(String, String?)])
    func withNoModelTheClauseIsTyped(_ said: String, _ text: String?) {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(FastPathEngine().wordsTold(in: Transcript(id: UUID(), text: said, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test")) == text)
    }

    /// The same words in the text itself: a clause of it, an exclamation, a question.
    @Test(arguments: [
        ("escreve que pena", "que pena"), ("Escreve que dia lindo", "que dia lindo"), ("escreve que horas são?", "que horas são?"), ("escreve acho que sim", "acho que sim"),
        ("escreve a casa que eu comprei é linda", "a casa que eu comprei é linda"), ("digita quero que você venha", "quero que você venha"), ("escreve logo que eu chegar eu aviso", "logo que eu chegar eu aviso"),
        ("escreve para de chorar", "para de chorar"), ("escreve para que todos saibam", "para que todos saibam"), ("digita para ela tudo é festa", "para ela tudo é festa"), ("escreve falando sério, gostei", "falando sério, gostei"),
        ("escreve: que dia lindo", "que dia lindo"), ("Escreve: pra ela, com carinho", "pra ela, com carinho"),
        ("type that sounds good", "that sounds good"), ("write to be or not to be", "to be or not to be"), ("write I think that works", "I think that works"), ("type her eyes are blue", "her eyes are blue"),
        ("write now that I think about it, yes", "now that I think about it, yes"),
    ])
    func theSameWordsInATextAreDictated(_ said: String, _ text: String) { #expect(typed(said) == text) }

    /// It opens or ends like an order about the text, and is a sentence as people say it.
    @Test("a plain sentence is typed at once, with all its words", arguments: [
        "te vejo no grupo", "tô no grupo", "avisei no canal", "manda no grupo", "no grupo tem gente nova", "na caixa tem seis ovos", "abaixo segue a lista",
        "João que bom te ver", "aí que susto", "Ana disse que vem", "Pedro acha que sim", "lembrando que amanhã não tem aula", "confirmando nossa reunião de amanhã", "pra semana que vem tá ótimo", "pra mim tá bom", "pra mim tanto faz",
        "o que você quer jantar", "o que a gente faz amanhã", "o que ele disse não é verdade", "minha irmã disse que vem", "a foto que você mandou ficou linda",
        "o link que você mandou não abre", "esse fim de semana a gente se vê", "esse tipo de coisa me irrita", "o preço do aluguel aumentou", "tô chegando mas espera", "eu ia falar mas deixa",
        "see you in the chat", "I'm in the group", "we talked in English", "in the group there is a rule", "what we need is time", "what you did was amazing", "my friend said that he can't come",
        "the photo you sent is great", "I was going to say it but wait",
    ])
    func aPlainSentenceIsTyped(_ text: String) {
        #expect(typed("escreve \(text)") == text && typed("write \(text)") == text, "\(decision("escreve \(text)").actionLines)")
    }

    // MARK: - Pointed at

    @Test("what is only pointed at is on the screen, and is not the text", arguments: [
        "Escreve isso do lado do total", "escreve essa conta", "escreve o valor", "digita o total", "escreve aquilo que eu falei", "escreve o valor da conta", "escreve o nome dela", "escreve isso embaixo da foto",
        "escreve esse número aqui", "digita o endereço que ela mandou", "escreve a mesma coisa embaixo", "escreve a hora", "escreve o que eu falei", "escreve o que tá na tela", "escreve essa frase no título", "escreve o preço total", "digita isso",
        "write the total", "write that next to the total", "type this number", "write what I said", "write the price of the ticket", "write the address she sent", "type that", "write those", "write today's date", "type the client's name", "write the same thing below",
    ])
    func whatIsPointedAtIsNotDictated(_ said: String) { #expect(isLeft(said), "\(decision(said).actionLines)") }

    @Test(arguments: [
        ("escreve isso não dá certo", "isso não dá certo"), ("escreve isso é um absurdo", "isso é um absurdo"), ("escreve o valor subiu", "o valor subiu"), ("escreve essa conta venceu ontem", "essa conta venceu ontem"),
        ("digita meu nome é Ana", "meu nome é Ana"), ("escreve o total deu cinquenta", "o total deu cinquenta"), ("escreve o que é fotossíntese", "o que é fotossíntese"), ("escreve a versão final", "a versão final"),
        ("escreve o jardim da praça", "o jardim da praça"), ("escreve a hora chegou", "a hora chegou"), ("escreve a mesma rua", "a mesma rua"), ("type it's text", "it's text"), ("write Nora's garden", "Nora's garden"), ("digita esse dia foi lindo", "esse dia foi lindo"), ("escreve isso não", "isso não"),
        ("write this is a test", "this is a test"), ("type it works", "it works"), ("write the total is ten", "the total is ten"), ("write what a day", "what a day"), ("type that's fine", "that's fine"),
        ("write these shoes are new", "these shoes are new"),
    ])
    func aSentenceAboutItIsDictated(_ said: String, _ text: String) { #expect(typed(said) == text) }

    // MARK: - A place, and a colon

    @Test("only what comes after the colon is typed, in the place that was said", arguments: [
        ("Escreve no canal: reunião às dez", "reunião às dez", nil), ("escreve no chat: tô chegando", "tô chegando", nil), ("escreve no campo: Ana", "Ana", nil), ("escreve na conversa: oi", "oi", nil),
        ("Escreve isso aqui: leite", "leite", nil), ("digita aqui: leite", "leite", nil), ("escreve o seguinte: vou sair às três", "vou sair às três", nil), ("escreve a seguinte frase: o mar secou", "o mar secou", nil),
        ("escreve aí no grupo: cheguei", "cheguei", nil), ("escreve aí: que dia lindo", "que dia lindo", nil), ("escreve aqui: não manda isso pra ninguém", "não manda isso pra ninguém", nil),
        ("Escreve embaixo: ligar pro João", "ligar pro João", .atEnd), ("escreve no fim: obrigado", "obrigado", .atEnd), ("escreve lá no final do texto: até logo", "até logo", .atEnd),
        ("escreve aqui embaixo: pão", "pão", .atEnd), ("escreve na última linha: fim", "fim", .atEnd), ("escreve em cima: Receitas", "Receitas", .atTop), ("escreve no começo: Aviso", "Aviso", .atTop),
        ("digita numa linha nova: leite", "leite", .ownLine),
        ("Write in the channel: meeting at ten", "meeting at ten", nil), ("write here: milk", "milk", nil), ("type in the text box: hello", "hello", nil), ("write the following: see you soon", "see you soon", nil),
        ("write below: call John", "call John", .atEnd), ("write at the end: thanks", "thanks", .atEnd), ("write at the top: Recipes", "Recipes", .atTop), ("type on a new line: bread", "bread", .ownLine),
    ] as [(String, String, TextPlacement?)])
    func aPlaceBeforeAColonIsNotTyped(_ said: String, _ text: String, _ place: TextPlacement?) {
        #expect(typed(said) == text)
        #expect(decision(said).textPlacement == place)
    }

    @Test("any other place is for who sees the screen", arguments: [
        "escreve no assunto: reunião", "escreve no título: Receitas", "escreve do lado do total: pago", "escreve embaixo do total: pago", "escreve pra ela: chego já", "escreve na lista: leite",
        "escreve no grupo da família: cheguei", "write in the subject: meeting", "write in the title: Recipes", "write next to the total: paid", "write to Nora: on my way",
    ])
    func anotherPlaceIsLeft(_ said: String) { #expect(isLeft(said), "\(decision(said).actionLines)") }

    @Test("a colon of the text takes nothing away", arguments: [
        ("escreve lista: arroz e feijão", "lista: arroz e feijão"), ("escreve no sábado: praia", "no sábado: praia"), ("digita obs: chegar cedo", "obs: chegar cedo"), ("escreve reunião 10:30", "reunião 10:30"),
        ("escreve para a festa: bolo e suco", "para a festa: bolo e suco"), ("escreve no fim do dia: descansar", "no fim do dia: descansar"), ("escreve em casa: limpar a cozinha", "em casa: limpar a cozinha"),
        ("write shopping: rice and beans", "shopping: rice and beans"), ("type on monday: gym", "on monday: gym"), ("write at home: clean the kitchen", "at home: clean the kitchen"),
    ])
    func aColonOfTheTextStays(_ said: String, _ text: String) {
        #expect(typed(said) == text)
        #expect(decision(said).textPlacement == nil)
    }

    // MARK: - Not to be sent

    @Test("an order not to send it yet is not of the text", arguments: [
        ("Escreve eu topo, mas não manda", "eu topo"), ("escreve chego às nove mas não envia ainda", "chego às nove"), ("escreve eu topo, não manda", "eu topo"), ("digita oi, tudo bem? Mas segura", "oi, tudo bem?"),
        ("escreve bom dia sem enviar", "bom dia"), ("escreve até amanhã, mas não manda pra ela ainda", "até amanhã"), ("escreve eu topo, só não manda", "eu topo"), ("escreve cheguei, mas deixa sem enviar", "cheguei"),
        ("escreve oi, mas não aperta enter", "oi"), ("Escreve \"eu topo\", mas não manda", "eu topo"), ("escreve no chat: já vou, mas não manda", "já vou"),
        ("write I'm in, but don't send it", "I'm in"), ("type see you soon but do not send it yet", "see you soon"), ("write good morning without sending it", "good morning"), ("write on my way, don't send", "on my way"),
        ("type I agree, but hold off", "I agree"),
    ])
    func theOrderNotToSendIsNotTyped(_ said: String, _ text: String) { #expect(typed(said) == text) }

    @Test("told and not to be sent, it is still for the model", arguments: ["Escreve aí que eu topo, mas não manda", "write her that I'm in, but don't send it", "escreve já recebi, não precisa mandar", "escreve oi e manda", "escreve tô chegando, manda pra ela"])
    func whatIsMoreThanTypingIsLeft(_ said: String) { #expect(isLeft(said), "\(decision(said).actionLines)") }

    @Test(arguments: [
        ("Escreve: não manda isso pra ninguém", "não manda isso pra ninguém"), ("escreve não manda isso pra ninguém", "não manda isso pra ninguém"), ("escreve \"não manda\"", "não manda"),
        ("digita ele não manda em mim", "ele não manda em mim"), ("escreve eu sei que não manda nada", "eu sei que não manda nada"), ("escreve não consegui entrar sem enviar o documento", "não consegui entrar sem enviar o documento"),
        ("escreve tô indo, espera", "tô indo, espera"), ("escreve quem manda", "quem manda"),
        ("write: don't send it to anyone", "don't send it to anyone"), ("type don't send flowers", "don't send flowers"),
    ])
    func whatOnlySoundsLikeThatOrderIsTyped(_ said: String, _ text: String) { #expect(typed(said) == text) }

    // MARK: - An answer to be kept

    @Test func aQuestionIsNotWhatIsKeptInANote() {
        for asked in ["anota nas notas quanto custa a obra", "anota nas notas que horas começa", "write down in my notes when it starts"] { #expect(FastPathEngine().textPlace(in: asked) == nil, "\(asked)") }
        for (kept, words) in [("anota nas notas: quanto custa a obra", "quanto custa a obra"), ("anota nas notas comprar pão", "comprar pão")] {
            #expect(FastPathEngine().textPlace(in: kept)?.content == .words(words), "\(kept)")
        }
    }

    /// "Como" and "when" say how it is saved, and what was copied is pasted.
    @Test(arguments: ["salva como PDF", "coloca como papel de parede", "adiciona como contato", "salva quando terminar", "save when done", "coloca o que eu copiei na nota", "put what I copied in the note"])
    func howToSaveItIsNoAnswerToKeep(_ said: String) { #expect(!WritingRequest.keepsAnAnswer(said)) }

    // MARK: - Longer than the grammar takes

    @Test func aLongDictationIsReadTheSameWay() {
        let long = "bom dia, amanhã a reunião começa às nove e a Ana vai mostrar os números do mês", now = Date(timeIntervalSince1970: 1_700_000_000)
        func read(_ text: String) -> String? {
            FastPathEngine().longDictation(in: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test"))
        }
        #expect(read("digita \(long)") == long && read("digita: \(long)") == long && read("digita \(long) no grupo") == long + " no grupo")
        for told in ["digita aí que \(long)", "digita pra ela que \(long)", "digita embaixo: \(long)", "digita \(long), mas não manda"] { #expect(read(told) == nil, "\(told)") }
    }
}
