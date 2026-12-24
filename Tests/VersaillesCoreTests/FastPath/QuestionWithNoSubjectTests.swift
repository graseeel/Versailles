import Testing
@testable import VersaillesCore

/// "When was it built?", with nothing said before: whoever hears it does not know what it is about, and neither does a search.
@Suite("A question that never says what it is about")
struct QuestionWithNoSubjectTests {
    private func leans(_ sentences: [String]) -> [String] { sentences.filter { StandaloneQuestion.searchWords($0).lean == .surely } }

    static let portuguese = [
        "Quando foi construído?", "Quando foi construído originalmente?", "Em que ano foi inaugurada?", "Por quem foi escrito?", "Quem inventou?", "Quem escreveu?",
        "Quanto custa?", "Quanto vai custar?", "Onde fica?", "Onde é que fica?", "Como funciona?", "Como se escreve?", "O que significa?", "O que é que significa?",
        "O que quer dizer?", "Quem ganhou?", "Quem foi que inventou?", "Quantos habitantes tem?", "Quantos anos tem?", "Que cor é?", "A que horas abre?", "Que horas fecha?",
        "Quanto tempo dura?", "Em que cidade nasceu?", "Qual é a moeda?", "Qual é a capital?", "Qual o placar?", "Você sabe quando foi construído?", "Me diz quem inventou",
        "Quando vai estrear?", "É caro?", "O que é?", "Quem é aquele ator?", "E quando foi construído?", "Por quê?",
    ]
    static let english = [
        "When was it built?", "When was it first built?", "When was it originally built?", "In what year was it opened?", "Who wrote it?", "Who invented it?", "Who won?",
        "How much does it cost?", "How much is it?", "How tall is it?", "How tall is it in feet?", "How old is it?", "How big is its army?", "What is its population?",
        "What does it mean?", "How does it work?", "Why isn't it working?", "What color is it?", "How many floors does it have?", "What time does it open?",
        "What is it called?", "What's it made of?", "Where is it?", "Is it expensive?", "Is it open today?", "How do I fix it?", "Can you tell me when it was built?",
        "Do you know who won?", "What is the capital?", "Which is better?", "Which one is it?", "What's the best one?", "What happened?", "Why?",
    ]

    @Test func inBothLanguagesTheSubjectIsMissed() {
        #expect(leans(Self.portuguese) == Self.portuguese)
        #expect(leans(Self.english) == Self.english)
    }

    /// Alike in how they open, and each says what it is about.
    static let whole = [
        "Quando foi construída a Torre Eiffel?", "Quando foi fundada Brasília?", "Em que ano foi construído o estádio?", "Quem inventou a lâmpada?", "Quem foi Machado de Assis?",
        "quem foi tiradentes", "Quanto custa uma agenda?", "Onde fica Paris?", "Como funciona um motor a jato?", "O que significa resiliência?", "O que é democracia?",
        "O que é mercado?", "O que é um estado?", "Quem ganhou o jogo ontem?", "Quem joga hoje?", "É feriado hoje?", "Quantos habitantes tem a Bahia?", "Quantos planetas existem?",
        "Que horas são?", "Que horas abre o mercado?", "Que dia é hoje?", "Quanto tempo dura um jogo de basquete?", "Em que cidade nasceu Pelé?", "Qual é a moeda do Japão?",
        "Qual a previsão do tempo para amanhã?", "Qual é o maior planeta?", "Por que o céu é azul?", "Por que chove?", "Por que bocejamos?", "Como emagrecer?", "Quando é a Páscoa?",
        "Quem é o presidente?", "Cadê o prefeito?", "Como se diz saudade em inglês?", "É verdade que vai chover amanhã?", "Vai chover?", "São Paulo", "Cotação do dólar",
        "When was the Eiffel Tower built?", "Who wrote Hamlet and when was it published?", "How does photosynthesis work and why is it important?", "Who won the game last night?",
        "How much does it cost to fly to Peru?", "How far is it from Boston?", "How long does it take to boil an egg?", "What does it mean to be stoic?", "Why is it called football?",
        "Is it safe to eat raw eggs?", "Is it raining in Paris?", "Is it cold outside?", "Will it rain tomorrow?", "Why does it rain?", "What time is it?", "What time is it in Paris?",
        "What year is it?", "What's the time?", "What is democracy?", "Who was Lincoln?", "When is Easter?", "What's inflation?", "Who plays today?", "What happened today?",
        "Is it a holiday today?", "How to meditate?", "Why do we dream?", "What animals hibernate?", "How do magnets work?", "What is another word for happy?",
        "Can you tell me when the bridge was built?", "What is the population of Peru?", "Is democracy good?",
    ]

    @Test func theOnesThatSayItStandAlone() { #expect(leans(Self.whole) == []) }
}
