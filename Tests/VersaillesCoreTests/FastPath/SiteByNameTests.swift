import Foundation
import Testing
@testable import VersaillesCore

private struct Apps: FastPathApplicationResolving {
    var apps: [String: FastPathApplication] = [
        "notas": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes"),
        "wikipedia": FastPathApplication(displayName: "Wikipedia", bundleID: "dev.test.wikipedia"),
    ]
    var history: [String: String] = ["exemplar": "https://exemplar.example", "notas": "https://notas.example"]

    func resolveApplication(named name: String) -> FastPathApplication? { apps[TextNormalizer.normalize(name)] }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    func knownSite(named name: String) -> URL? { history[name].flatMap(URL.init(string:)) }
}

/// "abre o site da X" asks for a site: its address when the table or the history knows it, else the planner, with
/// the screen. Never an item of the screen, and never an app of that name.
@Suite("A site asked for by name")
struct SiteByNameTests {
    private func evaluate(_ text: String, apps: Apps = Apps()) -> FastPathDecision {
        let now = Date()
        return FastPathEngine(appResolver: apps).evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now,
                                   updatedAt: now, providerID: FastPathEngine.typedProviderID),
            sessionOpen: true, snapshot: nil, lastActionLine: nil
        )
    }

    private func opened(_ decision: FastPathDecision) -> String? {
        guard decision.actions.count == 1, case let .openURL(url)? = decision.actions.first else { return nil }
        return url.absoluteString
    }

    @Test("a known site opens, even with an app of the same name installed", arguments: [
        "abre o site da wikipedia", "abre o site do Wikipédia", "abre o site de wikipedia",
        "abre a página da wikipedia", "abre o site wikipedia", "open the wikipedia website",
        "open wikipedia's site", "open the website of wikipedia", "vai para o site da wikipedia",
        "abre o site da wikipedia, por favor", "entra no site da wikipedia",
    ])
    func knownSite(text: String) {
        let decision = evaluate(text)
        #expect(decision.route == .local, "\(text): \(decision.route)")
        #expect(opened(decision) == "https://pt.wikipedia.org", "\(text): \(decision.actions)")
    }

    @Test("a site only the history knows opens too", arguments: [
        "abre o site da exemplar", "abre a página do exemplar", "open the exemplar website", "open exemplar's site",
    ])
    func historySite(text: String) {
        #expect(opened(evaluate(text)) == "https://exemplar.example", "\(text)")
    }

    @Test("with no known address the planner gets it, not the choice of a screen item", arguments: [
        "abre o site do banco", "abre a página da escola", "open the bank website", "open the school's site",
        "abre o site que mostra o tempo", "abre a página de configurações", "abre o site do primeiro resultado",
    ])
    func unknownSite(text: String) {
        let decision = evaluate(text)
        #expect(decision.route == .planner, "\(text): \(decision.route)")
        #expect(decision.actions.isEmpty, "\(text): \(decision.actions)")
        #expect(decision.clarification == nil, "\(text)")
    }

    #if os(Windows)
    @Test("a site asked for in the browser", arguments: [
        "abre a wikipedia no navegador", "abra o site da wikipedia no navegador.", "open wikipedia in the browser",
    ])
    func knownSiteInTheBrowser(text: String) { knownSite(text: text) }

    @Test func historySiteInTheBrowser() { historySite(text: "abre o exemplar no meu navegador") }

    @Test("in the browser, with no known address", arguments: ["abre o spotify no navegador", "abre o arquivo relatório no navegador"])
    func unknownSiteInTheBrowser(text: String) { unknownSite(text: text) }

    @Test("YouTube Music is not YouTube", arguments: ["Abra o YT Music no navegador.", "abre o youtube music", "entra no YouTube Music"])
    func youTubeMusic(text: String) {
        #expect(opened(evaluate(text)) == "https://music.youtube.com", "\(text)")
    }
    #endif

    @Test("without 'site' the installed app still wins, and an address still opens as written")
    func unchanged() {
        #expect(evaluate("abre a wikipedia").actions == [.openApplication(name: "Wikipedia")])
        #expect(evaluate("abre o site example.com").actions == evaluate("abre example.com").actions)
        var apps = Apps()
        apps.apps["pro site"] = FastPathApplication(displayName: "Pro Site", bundleID: "dev.test.pro")
        #expect(evaluate("abre o Pro Site", apps: apps).actions == [.openApplication(name: "Pro Site")])
    }
}
