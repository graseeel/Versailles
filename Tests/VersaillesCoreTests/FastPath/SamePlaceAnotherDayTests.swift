import Testing
@testable import VersaillesCore

/// What people say next about the place or the matter they have just asked about, with the "?" the recognizer may leave out, and what
/// sounds like it and is for somebody there.
@Suite("The same place, another day")
struct SamePlaceAnotherDayTests {
    private func goesOn(_ said: String, after asked: String = "Vai chover em Gramado no sábado?") -> Bool { StandaloneQuestion.goesOnWithThePlaceOrTheDay(said, after: asked) }

    @Test(arguments: [
        "Lá venta amanhã", "lá venta amanhã?", "lá vai chover no sábado", "e lá faz frio em julho", "lá neva", "chove muito lá no inverno", "faz calor lá em janeiro",
        "nessa cidade faz calor em dezembro", "nesse lugar neva amanhã", "nesse lugar tem praia?", "e nesse país neva?", "lá não chove no verão", "lá é caro?", "é perigoso lá?",
        "tem estacionamento lá?", "tá fazendo frio lá hoje", "qual é a temperatura lá", "e quanto custa a passagem pra lá?", "vai fazer sol lá no domingo",
        "e amanhã", "E amanhã?", "e no fim de semana", "e na semana que vem?", "e depois de amanhã", "e sexta à noite", "e em julho", "e ontem?", "e no natal?",
        "e vai chover amanhã", "e tá frio hoje?", "e faz frio à noite?",
        "is it cold there", "does it snow there in July", "is it cold there tomorrow?", "will it rain there on Sunday", "how cold is it there", "what's the population there?",
        "is it safe there?", "does it rain in that city", "and tomorrow", "and next week?", "and on Sunday morning", "what about tomorrow", "how about the weekend?",
        "and will it rain tomorrow",
    ])
    func itGoesOn(_ said: String) { #expect(goesOn(said), "\(said)") }

    /// With no "?", what is not of the sky may be told to somebody there about the same place.
    @Test(arguments: [
        "vai ficar cheio lá no sábado", "lá tem jogo amanhã", "vai ter show lá amanhã", "tem missa lá no domingo", "tá fechado lá hoje", "nesse lugar tem praia", "e quanto custa a passagem pra lá",
        "is it safe there", "what's the population there", "is it full there on Sunday",
    ])
    func withNoMarkItMayBeForSomebodyThere(_ said: String) { #expect(!goesOn(said) && goesOn(said + "?"), "\(said)") }

    /// What it goes on with: the sky of a place that was named, another day of what has one.
    @Test(arguments: [
        ("Vai chover em Gramado no sábado?", true, true), ("e em Cambará do Sul", true, true), ("previsão do tempo Lages", true, true), ("Qual é a capital da Austrália?", true, false),
        ("What's the weather in Sydney?", true, true), ("How many people live in Oslo?", true, true), ("vai chover amanhã?", false, true), ("que horas abre a feira?", false, true),
        ("is it cold in July?", false, true), ("quem escreveu Dom Casmurro?", false, false), ("What is photosynthesis?", false, false), ("", false, false),
    ])
    func whatItGoesOnWith(_ asked: String, _ hasAPlace: Bool, _ hasADay: Bool) {
        for said in ["lá venta amanhã", "does it snow there in July", "e vai chover amanhã"] { #expect(goesOn(said, after: asked) == hasAPlace, "\(said)") }
        for said in ["e amanhã", "e sexta", "and tomorrow", "what about tomorrow"] { #expect(goesOn(said, after: asked) == hasADay, "\(said)") }
        for said in ["lá venta amanhã?", "e amanhã?", "and tomorrow?"] { #expect(goesOn(said, after: asked), "\(said)") }
    }

    @Test(arguments: [
        // What people end with "lá" to each other.
        "sei lá", "vamos lá", "vai lá", "vai lá amanhã", "olha lá", "deixa pra lá", "até lá", "espera lá", "calma lá", "bora lá", "tá lá", "tem lá", "é lá?", "cheguei lá",
        "eu fui lá ontem", "você já foi lá?", "foi bom lá?", "como foi lá?", "quando você vai lá", "ela mora lá?", "o Paulo mora lá?", "quem tá lá?", "quem mora lá?", "tem alguém lá?",
        "tem gente lá?", "tem pão lá?", "lá vem ele", "lá vem chuva", "põe lá", "leva pra lá amanhã",
        // Another place, or the house.
        "lá em casa tá chovendo", "lá fora tá frio", "tá frio lá fora", "lá no trabalho faz frio", "tá lá na mesa", "lá tem festa amanhã", "lá tem aula amanhã", "vai ter churrasco lá amanhã",
        // A remark, that only the model could tell, and one that waits for a nod.
        "lá é caro", "lá é legal", "tá caro lá", "nesse lugar tem de tudo", "lá chove muito, né?", "it's cold there, isn't it?",
        // Somebody tells of a trip.
        "lá chove demais em janeiro e dizem que em julho quase não venta", "lá faz frio em julho e o pessoal da agência falou que precisa levar casaco",
        // How it was, and what nobody expects an answer to.
        "quanto deu lá?", "que diabos tem lá?", "how was it there?",
        // Another day of theirs.
        "e amanhã você trabalha?", "e amanhã a gente vai?", "e no sábado tem churrasco?", "e o fim de semana?", "e a semana?", "e agora?", "e depois?", "amanhã", "no sábado", "mas amanhã",
        "e amanhã, amor?", "e hoje, mãe?", "e é hoje?", "e tem hoje?", "e aí, vamos?", "e o cachorro?", "e aí", "e lá", "e lá?", "até amanhã", "viajo amanhã",
        "there you go", "hi there", "over there", "who's there?", "is anyone there?", "are you there?", "there's a meeting tomorrow", "there is no milk", "is there milk",
        "I've been there", "put it there", "what's going on there?", "what's up there", "he lives there", "it's nice there", "and the weekend?", "and tomorrow you work?",
        "see you tomorrow", "and you?", "and then?",
    ])
    func itIsForSomebodyThere(_ said: String) { #expect(!goesOn(said), "\(said)") }
}
