import Testing
@testable import VersaillesCore

/// The name said "ver-SIGH", as in French and in English, and how recognizers write it.
@Suite("The name as it is said")
struct SpokenNameTests {
    @Test(arguments: ["versai", "varasai", "varisai", "versay", "versigh", "versaie", "bercalhes", "bersalhes", "bercalles", "berssiles", "versiles"])
    func isTheName(word: String) { #expect(SpokenName.likeness(of: word) == .whole) }

    @Test(arguments: ["verasi", "vereci", "versi", "versais", "versides", "bersides", "versei", "versey", "versy", "rsay", "msay", "rsalles", "dersalles", "dersides", "derssilles", "versage", "versages", "versares"])
    func mayBeTheName(word: String) { #expect(SpokenName.likeness(of: word) == .loose) }

    @Test(arguments: [
        "versao", "versa", "verso", "versos", "varias", "varios", "verse", "verses", "version", "versus", "versatil", "vassoura", "vera", "veras", "verei",
        "versace", "various", "very", "varsity", "vercel", "vasari", "virus", "universal", "conversa", "busy", "bercy", "barsi", "warsi", "vercy", "darcy", "bersai", "bersay", "mersai", "worsigh", "mercy", "percy", "farsi", "thursday",
        "theresa", "essay", "barcelos", "barcelona", "versiculo", "parcela", "besides", "versal", "essai", "ensaio", "ensaie", "mersey", "nersa", "deserto", "dersa", "mensal", "mensagem", "hearsay", "desaires", "bares", "varais", "marceles", "sai", "vai", "sair", "virar", "",
    ])
    func isAnotherWord(word: String) { #expect(SpokenName.likeness(of: word) == nil) }

    @Test(arguments: ["there's i", "there is i", "ver sai", "ve sai", "ver sigh", "verse i", "verse eye", "verse side", "verse sign", "first eye", "first sigh"])
    func isTheNameInPieces(words: String) { #expect(SpokenName.likeness(ofSplit: words.split(separator: " ").map(String.init)) != nil) }

    @Test(arguments: [
        "bars i", "wars i", "virus i", "theirs i", "versus i", "bar sai", "vir sai", "there's eye", "there i", "there's a", "there is a", "vera sai", "ver se", "ver se ai", "vai sai", "very i", "versao i", "there's ice", "where is i", "is i", "i", "that's i", "first i", "first side", "for sales", "first sales", "thus i", "their side", "ver se sai", "ver sair", "ve se sai", "ve se", "ver ai", "ve ai", "vai sair",
    ])
    func isSomethingElseInPieces(words: String) { #expect(SpokenName.likeness(ofSplit: words.split(separator: " ").map(String.init)) == nil) }

    @Test(arguments: ["open YouTube", "go to Gmail", "next song", "take a screenshot", "mute", "abre o Safari", "nova aba", "me mostra as fotos", "what time is it?"])
    func isAClearOrder(text: String) { #expect(CalledByName.isClearOrder(text)) }

    /// "I" may go on with a verb, so the order needs a pause before it; what is no verb of "I" does not.
    @Test func whatFollowsIIsAnOrderAfterAPause() {
        for text in ["open YouTube", "close this tab", "go back"] {
            #expect(CalledByName.isClearOrder(text, after: .subject, paused: true))
            #expect(!CalledByName.isClearOrder(text, after: .subject, paused: false), "\(text)")
            #expect(CalledByName.isClearOrder(text, after: .thing, paused: false) && CalledByName.isClearOrder(text, after: .loose, paused: false))
        }
        for text in ["next song", "full screen", "what time is it?"] { #expect(CalledByName.isClearOrder(text, after: .subject, paused: false), "\(text)") }
        for text in ["close it slowly", "close your eyes"] { #expect(!CalledByName.isClearOrder(text, after: .thing, paused: true), "\(text)") }
    }

    @Test(arguments: ["on the table", "wrote last night", "nova do app", "daí", "think so", "abre às nove", "é lindo", "was there", "what a place"])
    func isNoClearOrder(text: String) { #expect(!CalledByName.isClearOrder(text)) }
}
