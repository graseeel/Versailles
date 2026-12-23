import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// "Ver-SIGH", as English says the name, is written "Versai", "Varasai", "Vereci" or "There's I".
@Suite("The name as each one says it")
struct NameAsItIsSaidTests {
    private let names = WakePhraseDetector(phrases: ["Versailles", "Hey Versailles"])

    private func request(_ text: String, _ detector: WakePhraseDetector? = nil) -> String? {
        if case let .match(_, request) = (detector ?? names).evaluate(text, isFinal: true) { return request ?? "" }
        return nil
    }

    @Test(arguments: ["Versai", "Varasai", "Varisai", "Versay", "Verasi", "Vereci", "There is I", "There's I", "There’s I", "Ver sai", "First eye", "First sigh", "Verse sign", "Berçalhes", "Versides", "Rsay", "Msay", "Versey", "Versy", "Vê sai", "Dersalles", "Versage"])
    func callsBeforeAnOrder(name: String) {
        for order in ["open YouTube", "next song", "go to Gmail", "abre o Safari", "what time is it?", "mute"] {
            #expect(request("\(name), \(order)") == order, "\(name) \(order)")
            #expect(request("Hey \(name), \(order)") == order, "\(name) \(order)")
        }
    }

    @Test func aloneOnlyWhatIsNoWord() {
        for name in ["Versai", "Varasai.", "Varisai"] { #expect(request(name) == "", "\(name)") }
        for name in ["Vereci", "Verasi", "There's I", "There is I", "Ver sai"] { #expect(request(name) == nil, "\(name)") }
    }

    /// With no pause: a thing opens nothing by itself, and what follows "I" here is no verb of "I".
    @Test func callsWithNoPauseWhereTheSentenceCannotGoOn() {
        for text in ["First eye open YouTube", "Verse sign close this tab", "Ver sai abre o Safari", "There's I next song"] {
            #expect(request(text) != nil, "\(text)")
        }
    }

    @Test(arguments: [
        "Versão nova do app", "Versão nova, abre aí", "Versa sobre o quê", "Verso três, lê em voz alta", "Versos lindos, copia pra mim", "Várias abas abertas, fecha uma",
        "Vários arquivos, apaga os velhos", "Vera, sai daí", "Vera sai e fecha a porta", "Vera sai, abre a porta", "Ver se aí abre o Safari", "Vai, sai da frente",
        "Verse two, read it out loud", "Verse I wrote last night", "Version two is out, open it", "Versus the other team, play the video", "Versace, open the store page",
        "There's ice in the fridge, open it", "There's. I open the door", "There is a problem, open the door", "There is, I think, a way", "Mercy, open the door",
        "Busy, call me later", "Vereci é lindo", "Versai é lindo", "Versai recebeu dez milhões de visitantes", "Vercy, what a place",
        "First I open the door", "First, I close the tab", "First side, play it", "For sales, open the dashboard", "First sales, call Ana", "Thus I open the book",
        "Bars I go to close early", "Beers I open get warm", "Wars I close my eyes to", "Theirs I close last", "Virus I delete comes back", "Verse I play is long",
        "There's I open the door", "There's Eye open early", "First eye, close it slowly", "First sigh, close your eyes", "Verse side, play it",
        "Barsi abre a carteira", "Barsi, abre a porta", "Warsi, open the door", "Bercy, abre a porta", "Vercy, open the door", "Bar sai, abre a conta",
        "Vir sai mais barato", "Bersai abre a porta", "Bersay, abre a porta", "Bersai",
        "Vê se sai, fecha a porta", "Ver se sai, abre a janela", "Vê, sai da frente", "Vê, sai, abre a porta", "Vê sai daí", "Vai sair, fecha a porta", "Ver aí, abre a janela", "Vê aí, abre a janela", "Ver, abre a porta",
        "Ver se abre o Safari", "Barcelos, abre a porta", "Versículo três, lê em voz alta", "Eye test, open the left one",
    ])
    func talkCallsNothing(text: String) {
        #expect(request(text) == nil, "\(text)")
        // Nor for a moment, while it is being said.
        let words = text.split(separator: " ")
        for count in 1...words.count where !text.hasPrefix("Versai ") {
            if case .match = names.evaluate(words.prefix(count).joined(separator: " "), isFinal: false) { Issue.record("\(words.prefix(count))") }
        }
    }

    @Test(arguments: ["Versai, open YouTube", "Vereci, open YouTube", "There's I, open YouTube", "There is I, open YouTube", "There's I open YouTube"])
    func isWaitedForWhileItIsSaid(text: String) {
        let words = text.split(separator: " ")
        for count in 1...words.count {
            #expect(names.evaluate(words.prefix(count).joined(separator: " "), isFinal: false) != .noMatch, "\(words.prefix(count))")
        }
    }

    @Test func isOnlyOfThisName() {
        let other = WakePhraseDetector(phrases: ["Computador", "Hey Vanessa"])
        for name in ["Versai", "Vereci", "There's I"] { #expect(request("\(name), open YouTube", other) == nil) }
    }

    @Test func exactStaysExact() {
        let exact = WakePhraseDetector(phrases: ["Versailles"], sensitivity: .strict)
        for name in ["Versai", "Vereci", "There's I"] { #expect(request("\(name), open YouTube", exact) == nil) }
        #expect(request("Versailles, open YouTube", exact) == "open YouTube")
    }

    /// "Contar como Versailles" makes a phrase of what was heard, and that one calls as any other.
    @Test func whatThePersonCountsAsTheNameCalls() {
        for sensitivity in WakeSensitivity.allCases {
            let counted = WakePhraseDetector(phrases: ["Versailles", "There's I", "Vereci"], sensitivity: sensitivity)
            for name in ["There's I", "Vereci"] {
                #expect(request(name, counted) == "", "\(name) \(sensitivity)")
                #expect(request("\(name), open YouTube", counted) == "open YouTube", "\(name) \(sensitivity)")
            }
        }
    }

    @Test func answersAQuestionAndIsTakenOffTheRequest() {
        #expect(names.wordsAfterTheName(in: "Versai, sim") == "sim")
        #expect(names.wordsAfterTheName(in: "There's I, yes") == nil)
        #expect(names.removingLeadingPhrase(from: "Vereci, open YouTube") == "open YouTube")
        #expect(names.onlyMentionsTheName("Versai é lindo"))
    }
}
