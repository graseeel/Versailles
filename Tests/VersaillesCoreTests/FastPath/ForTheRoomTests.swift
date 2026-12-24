import Testing
@testable import VersaillesCore

/// Words the filter refused, said right after something was done: the ones here do not even reach the model.
@Suite("Words that are clearly for somebody in the room")
struct ForTheRoomTests {
    private func isForTheRoom(_ text: String, after last: [String] = ["abre o Safari", "open \"Safari\""]) -> Bool {
        OpenMicrophoneFilter.isForTheRoom(text, after: .init(of: last))
    }

    @Test("a relative, the house, the body, who is called, who listens and who is sent", arguments: [
        "mãe, cadê a toalha", "tchau, gente, até amanhã", "meu pai ligou agora", "pai", "fala pro seu irmão descer", "fala pra ele que eu chego às oito",
        "põe a panela no fogão", "leva o lixo pra fora", "abre um pouco a janela", "você viu meu casaco?", "depois eu te ligo", "vamos sair daqui a pouco",
        "a gente almoça fora", "lava a mão antes", "tá doendo o joelho", "vai buscar a encomenda", "querem suco?", "que fome", "tô com sede", "onde tá o controle",
        "mom, where's the towel", "hey, honey, I'm home", "my dad called", "ask your sister", "tell them I'll be there at eight",
        "put the pan on the stove", "take out the trash", "did you lock it", "we should get going", "wash your hands first", "my knee hurts", "go get the package",
        "want some juice?", "I'm so hungry", "I can't find the remote",
        "liga pro encanador e pergunta se ele vem hoje", "fecha a janela do quarto antes de sair", "call the plumber and ask if he can come", "close the bedroom window before you go",
    ])
    func staysOnThisMac(_ text: String) { #expect(isForTheRoom(text)) }

    /// None of them says whom it is for: the model, that is told of the last exchange, does.
    @Test("words that may go on with what was done", arguments: [
        "que horas sai o trem?", "não ficou bom, desfaz", "manteiga também", "quem canta isso?", "mais vivo", "vai nevar?", "joga isso no lixo",
        "vamos pro seguinte", "marca jantar na sexta", "bem, tira esse", "reabre a janela", "quer dizer, o de baixo?", "onde fica a sede?", "onde tá o controle de volume",
        "when does the train leave?", "put it back", "butter too", "who sings this?", "throw it in the trash", "add dinner on Friday", "go further down",
        "move it to the next window", "close the other window", "is it remote",
    ])
    func mayGoOn(_ text: String) { #expect(!isForTheRoom(text)) }

    @Test("a you that is asked for one more, or about what is there, is no more than a question", arguments: [
        ("você conhece um sinônimo disso?", false), ("você sabe se tem outro?", false), ("do you know a shorter word for it?", false), ("do you know another one?", false),
        ("do you have any other?", false), ("do you know how to spell it?", false),
        ("você conhece o Paulo?", true), ("você conhece um bom dentista?", true), ("você sabe onde tá a chave?", true), ("você sabe se ele vem?", true),
        ("do you know a good dentist?", true), ("do you have a pen?", true), ("do you know where my keys are?", true),
    ])
    func aQuestionToWhoeverKnows(_ text: String, _ isTheirs: Bool) { #expect(isForTheRoom(text) == isTheirs) }

    @Test func whatIsToldAfterAMessageMaySendAnybody() {
        for text in ["avisa ela que eu já cheguei e vem jantar", "tell him it's ready and come home"] {
            #expect(!OpenMicrophoneFilter.isForTheRoom(text, after: .init(isAMessage: true)) && isForTheRoom(text), "\(text)")
        }
    }

    @Test func halfAnHourIsNoSock() {
        for text in ["muda pras sete e meia", "falta meia hora", "às dez e meia"] { #expect(!isForTheRoom(text), "\(text)") }
        #expect(isForTheRoom("cadê a meia"))
    }

    @Test("after a message, who is told may be who reads it", arguments: [
        ("fala pra ele que eu chego às oito", ["responde o Bruno", "press return"]), ("fala pra ele que o jantar é aqui", ["manda oi pro Bruno", "press return"]),
        ("avisa que o ônibus quebrou", ["abre a conversa do Bruno", "click \"Bruno\""]), ("e pro meu pai também", ["manda oi pro Bruno", "press return"]),
        ("tell them I'll be there at eight", ["text Bruno I'm out", "press return"]), ("and to my dad too", ["send Bruno an email", "press return"]),
    ])
    func whoATextIsFor(_ text: String, _ last: [String]) {
        #expect(!isForTheRoom(text, after: last))
        // "Your sister" is a relative of who listens, and nobody writes to the assistant's sister.
        #expect(isForTheRoom("fala pra sua irmã que tá pronto", after: last) && isForTheRoom("tell your sister it's ready", after: last))
    }

    @Test func aMessageIsReadInWhatWasSaidAndInWhatWasDone() {
        for told in [["abre o Telegram"], ["ok", "open \"Mail\""], ["reply that I agree"], ["text Bruno hello"], ["e manda pro Bruno"]] {
            #expect(OpenMicrophoneFilter.Subject(of: told).isAMessage, "\(told)")
        }
        // "Text" is also what is on a page.
        for told in [["make the text bold"], ["seleciona o texto"], []] { #expect(!OpenMicrophoneFilter.Subject(of: told).isAMessage, "\(told)") }
    }

    /// "Take the rice off the kitchen list" is not said to somebody there.
    @Test func aListOfTheHouseMayGoOnBeingAboutTheHouse() {
        #expect(isForTheRoom("tira o sabão da cozinha") && isForTheRoom("take the soap out of the kitchen"))
        #expect(!isForTheRoom("tira o sabão da cozinha", after: ["anota sabão e papel pra cozinha"]))
        #expect(!isForTheRoom("take the soap out of the kitchen", after: ["note soap for the kitchen"]))
        // Even then a relative and "you" are for the room.
        #expect(isForTheRoom("você tirou o sabão da cozinha?", after: ["anota sabão e papel pra cozinha"]))
    }

    /// "Faz" opens an order, and also tells how long it has been. The filter took both for the assistant.
    @Test func whatOnlyTellsAsksForNothing() {
        for text in ["faz tempo já", "faz uns dois anos", "faz mais de vinte dias", "faz sentido"] {
            #expect(!OpenMicrophoneFilter.isForTheAssistant(text, route: .ignore) && isForTheRoom(text), "\(text)")
        }
        for text in ["faz um resumo", "faz uma lista dos dias da semana", "faz duas cópias", "faz isso de novo no fim"] {
            #expect(OpenMicrophoneFilter.isForTheAssistant(text, route: .ignore) && !isForTheRoom(text), "\(text)")
        }
    }
}
