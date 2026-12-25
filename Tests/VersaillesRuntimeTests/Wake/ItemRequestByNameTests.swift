import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// What is asked of a post or a profile calls by name as it does with the shortcut, in both languages. The names are invented.
@Suite("An item asked for by name")
struct ItemRequestByNameTests {
    private static let engine = FastPathEngine()
    private let plain = WakePhraseDetector(phrases: ["Versailles"])
    /// As in the app, where the words that may still be an order are waited for.
    private let inTheApp = WakePhraseDetector(phrases: ["Versailles"], isOrder: { engine.isAnOrderHeardWrong($0) })

    @Test(arguments: [
        "follow Ana Luz", "follow her", "follow this account", "like Ana's video", "like the photo by Ana", "unfollow Ana Luz", "subscribe to Ana Luz",
        "leave a comment on this post: great job, guys", "comment on this: great job, guys", "bookmark this article", "stop following Ana Luz",
        "segue a Ana Luz", "se inscreve nesse canal", "se inscreve no canal da Ana", "curte o vídeo da Ana", "salva o post do museu", "segue o perfil do museu",
        "comenta no post do museu: que lindo", "para de seguir a Ana Luz",
    ])
    func callsAsItDoesWithTheShortcut(_ request: String) {
        #expect(ItemRequest.read(request)?.isGuess == false)
        for said in ["Versailles, \(request)", "Versailles \(request)"] {
            #expect(plain.evaluate(said, isFinal: true) == .match(phrase: "Versailles", request: request), "\(said)")
            // Heard word by word, it is never given up before the end.
            let words = said.split(separator: " ")
            for count in 1...words.count {
                #expect(inTheApp.evaluate(words.prefix(count).joined(separator: " "), isFinal: false) != .noMatch, "\(said) after \(count) words")
            }
        }
    }

    /// The name is also that of a palace, a town and a team: what they do is told in the same words, and a verb heard for another is
    /// a guess that opens nothing.
    @Test(arguments: [
        "curtiu o vídeo da Ana", "curtiu a foto do rei", "guarda a imagem da rainha", "salva a imagem do jardim", "respondi nesse post: já vou", "discute o post do Davi", "descute esse post",
        "se inscreve na Copa do Mundo", "se inscreve na Lista da Unesco", "se inscreve em um campeonato", "segue o Paris Saint-Germain", "segue a Juventus no campeonato",
        "like many palaces, it was built by a king", "like Paris, it is old", "follow your heart", "saves the queen's picture", "subscribes to the treaty",
    ])
    func newsAndGuessesDoNot(_ told: String) {
        #expect(plain.evaluate("Versailles \(told)", isFinal: true) == .noMatch)
        #expect(inTheApp.evaluate("Versailles \(told)", isFinal: true) == .noMatch)
    }
}
