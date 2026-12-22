import Foundation
import Testing
@testable import VersaillesCore

/// "Abriu a loja" tells what happened. The recognizer also writes "abriu" for "abre", but then what follows is a name:
/// "Abriu um X.".
@Suite("A sentence in the past is no order")
struct PastIsNoOrderTests {
    private struct Apps: FastPathApplicationResolving {
        static let names = ["loja": "Loja", "notas": "Notas", "safari": "Safari", "mail": "Mail", "store": "Store", "notes": "Notes"]
        func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
        func resolveExactApplication(named name: String) -> FastPathApplication? {
            Self.names[name.lowercased()].map { FastPathApplication(displayName: $0, bundleID: "com.example.\($0)") }
        }
        func knownSite(named name: String) -> URL? {
            ["caminho", "x"].contains(name.lowercased()) ? URL(string: "https://\(name.lowercased()).com") : nil
        }
    }

    private func decision(_ text: String) -> FastPathDecision {
        let now = Date()
        return FastPathEngine(appResolver: Apps()).evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "test", origin: .shortcut),
            sessionOpen: false, snapshot: nil, lastActionLine: nil)
    }

    @Test(arguments: [
        "Abriu a loja", "abriu a loja", "Abriu as notas.", "abri as notas", "abriu o caminho", "Fechou a aba", "fechou a janela", "Mandou o e-mail",
        "Apagou a nota", "Pausou a música", "Tocou a música", "Rolou para baixo", "Opened the store", "Closed the tab", "Sent the email",
        "Paused the music", "Scrolled down", "Deleted the note",
    ])
    func runsNothing(_ text: String) {
        let result = decision(text)
        #expect(result.actions.isEmpty, "\(result.actions)")
        #expect(result.intent == nil)
    }

    @Test(arguments: [
        ("Abre a loja", "Loja"), ("abre as notas", "Notas"), ("abra o Safari", "Safari"), ("Abriu o Safari", "Safari"), ("Abreu o Safari", "Safari"),
        ("Abri o Safari.", "Safari"), ("open the store", "Store"), ("open Notes", "Notes"), ("Abriu o Mail.", "Mail"), ("abro o Mail", "Mail"),
    ])
    func stillOpens(_ example: (text: String, app: String)) {
        #expect(decision(example.text).actions == [.openApplication(name: example.app)])
    }

    @Test(arguments: ["Abriu um X.", "Abriu example.com", "abriu o site example.com"])
    func anAddressStillOpens(_ text: String) {
        #expect(decision(text).actions.count == 1)
    }

    /// The model may still propose it: the words release nothing.
    @Test(arguments: ["mandou o e-mail", "enviou a mensagem", "comprou o livro", "apagou a nota", "fechou a aba", "sent the email", "deleted the note"])
    func releasesNothing(_ text: String) {
        #expect(ConfirmationCategoryPolicy.requestedCategories(in: text).isEmpty)
    }
}
