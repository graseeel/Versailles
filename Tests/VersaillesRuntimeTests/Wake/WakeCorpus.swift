import Foundation
import Testing

/// Transcripts as the recognizer writes them, with what the wake check must decide. Replayed as
/// final text and, word by word, as growing partial text.
struct WakeCorpusCase: CustomTestStringConvertible, Sendable {
    var text: String
    /// The request expected after the phrase; `nil` for a bare call. Ignored for negatives.
    var request: String?
    var wakes: Bool
    var note: String = ""

    var testDescription: String { "\(wakes ? "+" : "-") \(text)" }

    static func call(_ text: String, _ request: String? = nil) -> WakeCorpusCase {
        WakeCorpusCase(text: text, request: request, wakes: true)
    }

    static func not(_ text: String, _ note: String = "") -> WakeCorpusCase {
        WakeCorpusCase(text: text, request: nil, wakes: false, note: note)
    }
}

enum WakeCorpus {
    /// The suggested phrases of each language, as Ajustes starts.
    static let portuguesePhrases = ["Versailles", "Oi Versailles"]
    static let englishPhrases = ["Versailles", "Hey Versailles"]

    static let portuguese: [WakeCorpusCase] = [
        .call("Versailles, abre o YouTube", "abre o YouTube"),
        .call("Versailles abre o YouTube", "abre o YouTube"),
        .call("Oi Versailles", nil),
        .call("Versailles", nil),
        .call("Versailles.", nil),
        .call("Oi Versailles, que horas são?", "que horas são?"),
        .call("Oi, Versailles, rola a página para baixo", "rola a página para baixo"),
        .call("ok Versailles fecha essa aba", "fecha essa aba"),
        .call("então Versailles manda um e-mail para a Ana", "manda um e-mail para a Ana"),
        .call("é Versailles abre o Safari", "abre o Safari"),
        // Usual recognizer spellings of the name.
        .call("Versalhes, abre o Finder", "abre o Finder"),
        .call("Versaille abre o Spotify", "abre o Spotify"),
        .call("Versales pausa a música", "pausa a música"),
        .call("Versalles, toca a próxima", "toca a próxima"),
        .call("oi Versalhes", nil),
        .call("Ver sailles abre o Mail", "abre o Mail"),
        // The name again inside the request is fine.
        .call("Versailles, abre a pasta Versailles", "abre a pasta Versailles"),
        // A pause mark makes it a call even before a word that would make it a mention.
        .call("Versailles, é verdade que vai chover?", "é verdade que vai chover?"),
        .call("Versailles: de novo", "de novo"),
    ]

    static let portugueseNegatives: [WakeCorpusCase] = [
        .not("o time do Versailles lançou a versão nova", "menção no meio"),
        .not("eu falei do Versailles ontem"),
        .not("vamos visitar o palácio de Versailles"),
        .not("Versailles é lindo na primavera", "nome como sujeito"),
        .not("Versailles fica perto de Paris"),
        .not("Versailles foi construído por Luís XIV"),
        .not("Versailles tem jardins enormes"),
        .not("Versailles e Paris são caros"),
        .not("o Versailles está aberto?"),
        .not("se eu disser Versailles abre o YouTube ele abre", "citação"),
        .not("conversa com a Ana amanhã", "palavra parecida"),
        .not("a versão nova saiu"),
        .not("Versace abriu uma loja nova", "nome parecido"),
        .not("vê se a versa ali"),
        .not("oi Ana tudo bem"),
        .not("oi"),
        .not("ok"),
        .not("bom dia"),
        .not("Vessel abre a porta"),
        .not("ver se sai logo"),
        .not("Versailles's jardim", "possessivo"),
    ]

    static let english: [WakeCorpusCase] = [
        .call("Versailles, open YouTube", "open YouTube"),
        .call("Hey Versailles", nil),
        .call("hey Versailles what time is it", "what time is it"),
        .call("okay Versailles scroll down", "scroll down"),
        .call("um Versailles close this tab", "close this tab"),
        .call("Versailles can you summarize this page", "can you summarize this page"),
        .call("Versaille open Safari", "open Safari"),
        .call("Versalles new tab", "new tab"),
        .call("hey Versailles, reply to that email", "reply to that email"),
        .call("Versailles, is it going to rain?", "is it going to rain?"),
    ]

    static let englishNegatives: [WakeCorpusCase] = [
        .not("the Versailles team shipped the update"),
        .not("I told Versailles about it yesterday"),
        .not("we visited the palace of Versailles"),
        .not("Versailles is beautiful in spring"),
        .not("Versailles was built in the 17th century"),
        .not("Versailles has huge gardens"),
        .not("Versailles and Paris are expensive"),
        .not("Versailles's gardens are open"),
        .not("if I say Versailles open YouTube it opens YouTube"),
        .not("there is an app called Versailles"),
        .not("hey Anna how are you"),
        .not("hey"),
        .not("versatile tools are nice"),
        .not("verses of a poem"),
        .not("the vessels left the harbor"),
        .not("Versace opened a new store"),
    ]
}
