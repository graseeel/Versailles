import Foundation
import Testing
@testable import VersaillesCore

/// A silent room with the microphone left open: requests with no name, and what the people there say to each other.
@Suite("Words with no name, in a silent room")
struct OpenMicrophoneFilterTests {
    private func passes(_ text: String) -> Bool { Self.passes(text) }
    static func passes(_ text: String) -> Bool {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let heard = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech",
                               origin: .openMicrophone)
        let route = FastPathEngine().evaluate(transcript: heard, sessionOpen: true, snapshot: nil, lastActionLine: nil).route
        return OpenMicrophoneFilter.isForTheAssistant(text, route: route)
    }

    /// Written apart from the rule and read only once it was finished. The limits are what it got.
    @Test func sentencesTheRuleWasNotMadeWith() {
        let ignored = Self.requests.filter { !passes($0) }, taken = Self.talk.filter(passes)
        #expect(ignored.count <= 6, "\(ignored)")
        #expect(taken.count <= 4, "\(taken)")
    }

    @Test func sentencesTheRuleWasMadeWith() {
        #expect(Self.knownRequests.filter { !passes($0) } == [])
        #expect(Self.knownTalk.filter(passes) == [])
    }

    /// With nothing running, "pode cancelar" is said to whoever is there, or on the phone. What names a thing is asked. Longer
    /// ones ("can you cancel it?") are told where the name is known: by the ear of the open window, and by the session.
    @Test func withNothingToCancelItIsForSomebodyThere() {
        for text in ["Pode cancelar", "Pode cancelar isso", "Você pode cancelar?", "Can you cancel?", "Could you cancel?"] { #expect(!passes(text), "\(text)") }
        for text in ["Pode cancelar a reunião das três", "Can you cancel my meeting", "Pode cancelar, Versailles"] { #expect(passes(text), "\(text)") }
    }

    private static let requests = [
        "o que tá escrito nesse aviso que apareceu", "add lunch with Priya to my calendar on Friday", "move this window to the other monitor",
        "mais formal, por favor", "corrige os erros de português aí", "bold the heading and center it", "empty the spam folder",
        "no, the one underneath", "make the screen a bit brighter", "turn the volume down a notch", "e manda com cópia pra Juliana",
        "toca a próxima música", "tem alguma coisa na minha agenda amanhã de manhã", "fecha essa aba que ficou tocando propaganda",
        "silencia as notificações por uma hora", "traduz isso aqui pro espanhol", "what time is it in Tokyo right now",
        "anexa o contrato nessa mensagem", "que dia da semana cai o primeiro de maio", "rename this tab to quarterly numbers", "arquiva esse e-mail",
        "coloca as duas janelas lado a lado", "aumenta um pouquinho o volume", "cancela, deixa como estava",
        "read me the latest message from accounting", "troca a palavra cliente por parceiro no texto inteiro", "when was the Eiffel Tower finished",
        "muda pro modo escuro", "Quanto é dezoito por cento de dois mil e quatrocentos?", "close everything except the spreadsheet",
        "skip this track", "o brilho tá muito forte, diminui", "abre o último download", "responde que eu confirmo até sexta", "zoom in on the chart",
        "rola a página um pouco mais pra baixo", "apaga o último parágrafo", "me lembra disso daqui a vinte minutos",
        "find the photo I saved yesterday", "How many ounces are in a liter?",
    ]
    private static let talk = [
        "o carro tá fazendo um barulho esquisito de novo", "não, obrigado, já comi", "então, o que o médico falou", "traz pão quando voltar",
        "so what did the landlord say", "coloca o feijão na geladeira", "para de mexer no seu irmão", "my manager moved the deadline up",
        "não esquece de pagar o boleto", "se chover a gente não vai", "tira o tênis antes de entrar", "Domingo é aniversário da vó Cida.",
        "meu chefe quer o relatório até sexta", "grab me a towel would you", "don't forget the permission slip",
        "responde sua irmã que ela tá esperando", "did anybody feed the cat", "leave the dishes, I've got them", "ninguém merece esse trânsito",
        "fecha a porta que tá entrando mosquito", "call your dad back when you get a chance", "essa conta de luz veio um absurdo",
        "amanhã eu não vou poder buscar as crianças", "Grandma's flight lands Sunday night.", "what time are you getting home",
        "acho que o encanador só vem semana que vem", "alô, oi, tô te ouvindo mal", "mas aí ele pegou e falou que não ia mais",
        "finish your homework first", "the water bill doubled again", "pick up some oat milk on the way", "nah, I already ate",
        "hey, can you hear me now, you're breaking up", "aham, pode ser", "ask Devon if he's still driving", "liga pro seu pai quando der",
        "peraí que eu já volto", "a gente podia pedir uma pizza", "put your shoes by the door", "fala pro pessoal da obra que o piso chegou",
    ]
    private static let knownRequests = [
        "quantos quilômetros tem de São Paulo a Curitiba", "Actually, put that in Portuguese.", "reply saying I'll be there at noon",
        "amplia essa imagem", "delete that last sentence", "coloca isso em tópicos", "minimiza todas as janelas", "and copy the link",
        "desfaz o que você acabou de fazer", "tira um print só dessa parte", "quem escreveu Dom Casmurro", "seleciona tudo e copia",
        "what's seventeen times forty three", "summarize this page for me", "procura a planilha de orçamento do ano passado",
        "paste it below the signature", "Cria uma pasta chamada notas fiscais na mesa.", "scroll back up to the top", "abre o navegador pra mim",
        "send it", "make it shorter and friendlier", "lê pra mim o que a Fernanda mandou", "pausa o vídeo", "open the downloads folder",
        "não, a outra janela", "renomeia o arquivo pra versão final", "highlight the second row", "volta pra página anterior",
        "escreve obrigado pela atenção no final", "um pouco menor a fonte", "qual é a capital da Austrália", "play something mellow while I work",
        "agora salva como PDF", "switch to the mail app", "what does the error on my screen mean", "resume esse documento em três linhas",
        "deixa esse título em negrito", "marca uma reunião com o Renato na quinta às três", "esvazia a lixeira", "undo that",
    ]
    private static let knownTalk = [
        "text your mom that we're running late", "turn off the porch light before bed", "o arroz tá quase pronto",
        "and then she goes, no way I'm paying that", "senta direito pra comer", "pass the pepper", "você viu onde eu deixei a chave",
        "I can't do pickup on Thursday", "yeah, that's exactly what I meant", "dinner's in ten", "we could just order Thai",
        "tell your sister to come downstairs", "vai tomar banho agora", "pega a toalha lá no varal", "apaga a luz da cozinha",
        "que horas você chega hoje", "manda um beijo pra sua mãe", "read your brother a story while I fold these",
        "desce com o lixo antes do caminhão passar", "termina a lição e depois pode jogar", "close the fridge, it's beeping", "quer café?",
        "segura aqui um instantinho", "have you seen my glasses anywhere", "pergunta pro Marcelo se ele vai de carro", "hold this for a sec",
        "o dentista é às quatro e meia", "a reunião de condomínio ficou pra quarta", "mm hmm, sounds good", "stop kicking the chair",
        "já deu comida pro cachorro?", "me passa o sal", "deixa que eu lavo depois", "diminui essa televisão, menino", "tá, tá bom, te ligo depois",
        "take the dog out, he's scratching at the door", "é, foi isso mesmo que eu disse", "aí eu falei assim, olha",
        "abre a janela um pouco, tá abafado", "isso aí você resolve com o síndico",
    ]
}
