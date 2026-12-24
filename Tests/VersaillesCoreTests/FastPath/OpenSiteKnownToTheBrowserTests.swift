import Foundation
import Testing
@testable import VersaillesCore

/// An installed-app catalog plus the sites this Mac's browsers already know (their history), as the Mac target
/// injects them. No site is named in the product: the fake history is the only list.
private struct InstalledWithHistory: FastPathApplicationResolving {
    var apps: [String: FastPathApplication] = [
        "safari": FastPathApplication(displayName: "Safari", bundleID: "com.apple.Safari"),
        "notas": FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes"),
    ]
    var history: [String: URL] = [:]

    func resolveApplication(named name: String) -> FastPathApplication? { apps[TextNormalizer.normalize(name)] }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    func knownSite(named name: String) -> URL? { history[name] }
}

/// "Abre o X para mim" looked for an app called X and said it found none (voice test, 21/12/2026), while the
/// browser knew the site well. A short name that is no installed app, and that the browser's history knows as a
/// site, opens that site.
@Suite("Opening a site the browser knows, by its short name")
struct OpenSiteKnownToTheBrowserTests {
    private func evaluate(_ text: String, _ apps: InstalledWithHistory, typed: Bool) -> FastPathDecision {
        let now = Date()
        return FastPathEngine(appResolver: apps).evaluate(
            transcript: Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now,
                                   updatedAt: now, providerID: typed ? FastPathEngine.typedProviderID : "parakeet-local"),
            sessionOpen: true, snapshot: nil, lastActionLine: nil
        )
    }

    private static let site = URL(string: "https://x.com")!

    @Test(arguments: ["Abre o X para mim.", "abre o x", "Abra o X.", "open X", "abre o X, por favor"])
    func aShortNameTheHistoryKnowsOpensTheSite(text: String) {
        var apps = InstalledWithHistory()
        apps.history["x"] = Self.site
        for typed in [false, true] {
            let decision = evaluate(text, apps, typed: typed)
            #expect(decision.route == .local, "\(text) typed=\(typed): \(decision.route)")
            #expect(decision.actions == [.openURL(Self.site)], "\(text) typed=\(typed): \(decision.actions)")
            #expect(decision.clarification == nil, "\(text)")
        }
    }

    /// "Melhor" and "mais" are in many names too: one the browser knows is not only pointed at.
    @Test(arguments: ["melhor frete", "mais frete"])
    func aNameThatComparesIsStillAName(name: String) {
        var apps = InstalledWithHistory()
        apps.history[name] = Self.site
        for typed in [false, true] {
            #expect(evaluate("abre o \(name.capitalized)", apps, typed: typed).actions == [.openURL(Self.site)], "\(name) typed=\(typed)")
        }
    }

    @Test func theSameInEnglish() {
        var apps = InstalledWithHistory()
        for name in ["best deals", "red 1"] { apps.history[name] = Self.site }
        for text in ["open the Best Deals", "open the Red One"] {
            #expect(evaluate(text, apps, typed: false).actions == [.openURL(Self.site)], "\(text)")
        }
        apps.apps["front page"] = FastPathApplication(displayName: "Front Page", bundleID: "dev.test.frontpage")
        #expect(evaluate("open the Front Page", apps, typed: false).actions == [.openApplication(name: "Front Page")])
    }

    /// With no site or app of that name, it is something on the screen.
    @Test(arguments: ["abre o maior", "abre o melhor", "abre o mais barato", "abre o melhor preço", "open the best one", "open the cheapest", "open the red one"])
    func whatOnlyComparesIsPointedAt(text: String) {
        var apps = InstalledWithHistory()
        apps.history["melhor frete"] = Self.site
        let decision = evaluate(text, apps, typed: false)
        #expect(decision.route == .decision && decision.actions.isEmpty && decision.clarification == nil, "\(text)")
    }

    @Test func anInstalledAppOfThatNameStillWins() {
        var apps = InstalledWithHistory()
        apps.history["notas"] = URL(string: "https://notas.com")!
        let decision = evaluate("abre as notas", apps, typed: false)
        #expect(decision.actions == [.openApplication(name: "Notas")])
    }

    @Test func aNameTheHistoryDoesNotKnowStillSaysTheAppIsMissing() {
        let decision = evaluate("abre o Zorblax", InstalledWithHistory(), typed: false)
        #expect(decision.actions.isEmpty)
        #expect(decision.clarification == .applicationNotFound(name: "Zorblax"))
    }

    /// Only a short name: a longer object ("abre o primeiro e-mail do x") is never looked up as a site.
    @Test func aLongerObjectIsNeverLookedUp() {
        var apps = InstalledWithHistory()
        apps.history["primeiro email do x"] = Self.site
        apps.history["primeiroemaildox"] = Self.site
        let decision = evaluate("abre o primeiro email do x", apps, typed: false)
        #expect(!decision.actions.contains(.openURL(Self.site)))
    }
}
