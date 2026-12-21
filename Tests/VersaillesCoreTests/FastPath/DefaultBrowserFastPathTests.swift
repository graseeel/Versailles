import Foundation
import Testing
@testable import VersaillesCore

/// Installed apps: Safari and Ardia; Ardia is the system's default browser.
private struct BrowserCatalog: FastPathApplicationResolving {
    let apps: [String: FastPathApplication] = [
        "ardia": FastPathApplication(displayName: "Ardia", bundleID: "dev.test.ardia"),
        "safari": FastPathApplication(displayName: "Safari", bundleID: "com.apple.Safari"),
        "notas": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes"),
    ]

    func resolveApplication(named name: String) -> FastPathApplication? {
        apps[TextNormalizer.normalize(name)]
    }

    func resolveExactApplication(named name: String) -> FastPathApplication? {
        resolveApplication(named: name)
    }
}

/// L8 (field test, 21/12/2026): "abre o navegador e pesquisa receita de pão no Google" opened Safari, which was not even
/// running, while Ardia was the default browser.
@Suite("“O navegador” is the system's default browser")
struct DefaultBrowserFastPathTests {
    private func engine(defaultBrowser: FastPathApplication?) -> FastPathEngine {
        FastPathEngine(appResolver: DefaultBrowserApplicationResolver(base: BrowserCatalog()) { defaultBrowser })
    }

    private func evaluate(_ text: String, defaultBrowser: FastPathApplication?) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return engine(defaultBrowser: defaultBrowser).evaluate(
            transcript: Transcript(
                id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                startedAt: now, updatedAt: now, providerID: "keyboard"
            ),
            sessionOpen: true, snapshot: nil, lastActionLine: nil
        )
    }

    private let ardia = FastPathApplication(displayName: "Ardia", bundleID: "dev.test.ardia")

    @Test(arguments: ["abre o navegador", "abre o navegador padrão", "abra o meu navegador", "open the browser"])
    func openingTheBrowserOpensTheDefaultOne(_ text: String) {
        let decision = evaluate(text, defaultBrowser: ardia)
        #expect(decision.route == .local)
        #expect(decision.actions == [.openApplication(name: "Ardia")])
    }

    @Test func theSearchAfterItGoesToTheModelWithTheDefaultBrowserOpen() {
        let decision = evaluate("abre o navegador e pesquisa receita de pão no Google", defaultBrowser: ardia)
        #expect(decision.actions.first == .openApplication(name: "Ardia"))
        #expect(!decision.actions.contains(.openApplication(name: "Safari")))
    }

    /// The default browser is named the way the catalog names it, so the step opens the same app.
    @Test func theCatalogNameWins() {
        let resolver = DefaultBrowserApplicationResolver(base: BrowserCatalog()) {
            FastPathApplication(displayName: "ardia", bundleID: "dev.test.ardia")
        }
        #expect(resolver.defaultBrowser() == ardia)
    }

    /// With no platform answer nothing is guessed: the request goes on as before.
    @Test func withoutTheDefaultBrowserNothingIsGuessed() {
        let decision = evaluate("abre o navegador", defaultBrowser: nil)
        #expect(!decision.actions.contains { if case .openApplication = $0 { true } else { false } })
    }

    /// A browser named by the person is the one opened.
    @Test func aNamedBrowserStaysTheNamedOne() {
        let decision = evaluate("abre o Safari", defaultBrowser: ardia)
        #expect(decision.actions == [.openApplication(name: "Safari")])
    }
}
