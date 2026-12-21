import Foundation
import Testing
@testable import VersaillesCore

private struct Installed: FastPathApplicationResolving {
    var apps: [String: FastPathApplication] = [
        "safari": FastPathApplication(displayName: "Safari", bundleID: "com.apple.Safari"),
        "notas": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes"),
    ]

    func resolveApplication(named name: String) -> FastPathApplication? { apps[TextNormalizer.normalize(name)] }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
}

/// "abre o YouTube" names a site of the table that is no installed app: its home page opens in the default browser,
/// locally. It never waits for the window in front to be read (field test, 21/12/2026: with an app whose window
/// could not be read in front, the request ended in "Não consegui ler a janela em frente").
@Suite("Opening a site of the table by its name")
struct OpenKnownSiteTests {
    private func evaluate(_ text: String, apps: Installed = Installed(), typed: Bool = true) -> FastPathDecision {
        let now = Date()
        return FastPathEngine(appResolver: apps).evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now,
                                   updatedAt: now, providerID: typed ? FastPathEngine.typedProviderID : "apple"),
            sessionOpen: true, snapshot: nil, lastActionLine: nil
        )
    }

    @Test(arguments: [
        ("abre o YouTube", "https://www.youtube.com"), ("Abre o YouTube.", "https://www.youtube.com"),
        ("open YouTube", "https://www.youtube.com"), ("abre a Wikipédia", "https://pt.wikipedia.org"),
        ("abre o GitHub, por favor", "https://github.com"),
    ])
    func aSiteOfTheTableOpensItsHomePageLocally(text: String, home: String) {
        for typed in [true, false] {
            let decision = evaluate(text, typed: typed)
            #expect(decision.route == .local, "\(text) typed=\(typed): \(decision.route)")
            #expect(decision.actions.count == 1, "\(text)")
            guard case let .openURL(url)? = decision.actions.first else {
                Issue.record("\(text): expected open-url, got \(decision.actions)")
                continue
            }
            #expect(url.absoluteString.hasPrefix(home), "\(text): \(url)")
            #expect(decision.clarification == nil)
        }
    }

    @Test func anInstalledAppOfThatNameStillWins() {
        var apps = Installed()
        apps.apps["youtube"] = FastPathApplication(displayName: "YouTube", bundleID: "dev.test.youtube")
        #expect(evaluate("abre o YouTube", apps: apps).actions == [.openApplication(name: "YouTube")])
    }

    @Test(arguments: ["abre o site do banco", "abre o bloco de notas", "abre o primeiro e-mail", "abre a conversa com a Maria"])
    func otherObjectsGoOnAsBefore(text: String) {
        let decision = evaluate(text)
        #expect(!decision.actions.contains { if case .openURL = $0 { true } else { false } }, "\(text)")
    }
}
