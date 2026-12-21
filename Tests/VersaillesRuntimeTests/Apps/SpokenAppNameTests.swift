import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore

/// "Abre o <app> pra mim" said aloud (bug 1719): the recognizer writes brands and foreign names by ear, and a
/// name that matched no app went to the screen, where a tab called "Francine Ardia" was clicked instead.
/// Now it is the closest installed app, opened at once (product decision, 20/12/2026: no confirmation to
/// open an installed app), and never a click. With two equally close apps the likeliest opens and the pill
/// says which.
@Suite("SpokenAppName")
struct SpokenAppNameTests {
    private let catalog = InstalledAppsCatalog(initialApps: [
        InstalledApp(displayName: "Ardia", bundleID: "dev.test.ardia", path: "/Applications/Ardia.app"),
        InstalledApp(displayName: "Calculadora", bundleID: "com.apple.calculator", path: "/System/Applications/Calculadora.app",
                     alternateNames: ["Calculator"]),
        InstalledApp(displayName: "Google Chrome", bundleID: "com.google.Chrome", path: "/Applications/Google Chrome.app"),
        InstalledApp(displayName: "WhatsApp", bundleID: "net.whatsapp.WhatsApp", path: "/Applications/WhatsApp.app"),
        InstalledApp(displayName: "Raycast", bundleID: "com.raycast.macos", path: "/Applications/Raycast.app"),
        InstalledApp(displayName: "Adobe Photoshop 2025", bundleID: "com.adobe.Photoshop", path: "/Applications/Adobe Photoshop 2025.app"),
        InstalledApp(displayName: "Adobe Premiere Pro 2025", bundleID: "com.adobe.PremierePro", path: "/Applications/Adobe Premiere Pro 2025.app"),
        InstalledApp(displayName: "Obsidian", bundleID: "md.obsidian", path: "/Applications/Obsidian.app"),
        InstalledApp(displayName: "Figma", bundleID: "com.figma.Desktop", path: "/Applications/Figma.app"),
        InstalledApp(displayName: "Spotify", bundleID: "com.spotify.client", path: "/Applications/Spotify.app"),
        InstalledApp(displayName: "Telegram", bundleID: "ru.keepcoder.Telegram", path: "/Applications/Telegram.app"),
        InstalledApp(displayName: "Elyra", bundleID: "dev.elyra.app", path: "/Applications/Elyra.app"),
        InstalledApp(displayName: "Notion", bundleID: "notion.id", path: "/Applications/Notion.app"),
        InstalledApp(displayName: "Slack", bundleID: "com.tinyspeck.slackmacgap", path: "/Applications/Slack.app"),
        InstalledApp(displayName: "Zoom", bundleID: "us.zoom.xos", path: "/Applications/zoom.us.app"),
        InstalledApp(displayName: "Visual Studio Code", bundleID: "com.microsoft.VSCode", path: "/Applications/Visual Studio Code.app"),
        InstalledApp(displayName: "Arc", bundleID: "company.browser.Arc", path: "/Applications/Arc.app"),
    ])

    private func decide(_ text: String, catalog: InstalledAppsCatalog? = nil) -> FastPathDecision {
        let now = Date()
        let transcript = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR",
                                    startedAt: now, updatedAt: now, providerID: "apple-speech")
        return FastPathEngine(appResolver: catalog ?? self.catalog)
            .evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    // MARK: Heard right: the fast path opens it, with the capital letter and the full stop of a recognizer

    @Test(arguments: [
        ("Abre a Calculadora.", "Calculadora"),
        ("Abre o Ardia pra mim.", "Ardia"),
        ("Abre o Ardia, por favor.", "Ardia"),
        ("Abra o Ardia", "Ardia"),
        ("Pode abrir o Ardia pra mim?", "Ardia"),
        ("Open Spotify.", "Spotify"),
        ("Open the Calculator for me.", "Calculadora"),
        ("Abre o Photoshop.", "Adobe Photoshop 2025"),
        ("Abre o Premiere pra mim.", "Adobe Premiere Pro 2025"),
        ("Abre o Chrome.", "Google Chrome"),
        ("Abre o Zap.", "WhatsApp"),
    ])
    func heardRightOpensLocally(_ text: String, _ app: String) {
        let decision = decide(text)
        #expect(decision.route == .local, "\(text)")
        #expect(decision.actions == [.openApplication(name: app)], "\(text)")
        #expect(decision.clarification == nil, "\(text)")
    }

    // MARK: Heard with other spaces: the same letters, still one app

    @Test(arguments: [
        ("Abre o Ar dia pra mim.", "Ardia"),
        ("Abre o Whats app.", "WhatsApp"),
        ("Abre o Whats App pra mim.", "WhatsApp"),
        ("Open Raycast.", "Raycast"),
        // A spelling one letter away, or a word spoken in the pt-BR way, was already tolerated.
        ("Abre o Hardia.", "Ardia"),
        ("Abre o Uatsap.", "WhatsApp"),
        ("Abre o Espotifai.", "Spotify"),
        ("Abre o Obsidiane.", "Obsidian"),
    ])
    func otherSpacesOrOneLetterOpensLocally(_ text: String, _ app: String) {
        let decision = decide(text)
        #expect(decision.actions == [.openApplication(name: app)], "\(text)")
    }

    // MARK: Heard by ear: the closest app opens, with no question and never a click

    @Test(arguments: [
        ("Abre o Ardeya pra mim.", "Ardia"),
        ("Abre o Arde ia.", "Ardia"),
        ("Abre o Reicast.", "Raycast"),
        ("Abre o Rei cast pra mim.", "Raycast"),
        ("Abre o Uatizapi.", "WhatsApp"),
        ("Abre o Uats app.", "WhatsApp"),
        ("Abre o Noushon.", "Notion"),
        ("Abre o Nouchon pra mim.", "Notion"),
        ("Abre o Nóxon.", "Notion"),
        ("Abre o Slaque.", "Slack"),
        ("Abre o Zum.", "Zoom"),
        ("Abre o Viju al estúdio code.", "Visual Studio Code"),
        ("Abre o Elaira.", "Elyra"),
        ("Open Slec.", "Slack"),
        // What the on-device recognizer wrote for "Abre o Ardia" (probe, 20/12/2026).
        ("Abre o arde A.", "Ardia"),
    ])
    func misheardNameOpensTheClosestApp(_ text: String, _ app: String) throws {
        let decision = decide(text)
        #expect(decision.clarification == nil, "\(text): no question")
        #expect(decision.route == .local, "\(text)")
        #expect(decision.actions == [.openApplication(name: app)], "\(text)")
    }

    @Test func tiedNamesOpenTheMostProbableOne() throws {
        let twins = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Ardia", bundleID: "dev.test.ardia", path: "/Applications/Ardia.app"),
            InstalledApp(displayName: "Ardea", bundleID: "dev.test.ardea", path: "/Applications/Ardea.app"),
            InstalledApp(displayName: "Calculadora", bundleID: "com.apple.calculator", path: "/Applications/Calculadora.app"),
        ])
        let decision = decide("Abre o Ardeia pra mim.", catalog: twins)
        #expect(decision.clarification == nil)
        // The two sound the same: the one installed in the same place and spelled closest comes first, then the
        // name. Either way the pill says "Abrindo Ardea".
        #expect(decision.route == .local && decision.actions == [.openApplication(name: "Ardea")])
    }

    @Test func theLooselyInstalledCopyNeverWinsBySoundingTheSame() throws {
        let catalog = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Ardia", bundleID: "com.ardia.browser", path: "/Applications/Ardia.app"),
            InstalledApp(displayName: "Ardea", bundleID: "dev.ardea", path: "/Users/test/Downloads/Ardea.app"),
        ])
        let decision = decide("Abre o Ardeia.", catalog: catalog)
        #expect(decision.actions == [.openApplication(name: "Ardia")])
    }

    // MARK: Not an app at all: the screen still gets to answer (a message, a file, a tab)

    @Test(arguments: ["Abre o primeiro e-mail.", "Abre o arquivo de contas.", "Abre a conversa com a Maria."])
    func notSimilarToAnyAppStillGoesToTheScreen(_ text: String) {
        let decision = decide(text)
        #expect(decision.route == .decision || decision.route == .planner, "\(text)")
        #expect(decision.clarification == nil && decision.actions.isEmpty, "\(text)")
    }

    /// A name that is no installed app, not even by ear, is said not found (issue #90): never clicked for.
    @Test func aNameThatIsNoAppIsSaidNotFound() {
        let decision = decide("Abre o Fulano de Tal.")
        #expect(decision.route == .local && decision.actions.isEmpty)
        #expect(decision.clarification == .applicationNotFound(name: "Fulano de Tal"))
    }

    @Test(arguments: ["Abre o primeiro.", "Abre o próximo.", "Abre a última.", "Abre o primeiro e-mail e responde."])
    func aPositionWordIsNeverAnAppByEar(_ text: String) {
        // "primeiro" sounds like "Premiere": with no question left, it must not open the Adobe app.
        let decision = decide(text)
        #expect(!decision.actions.contains(.openApplication(name: "Adobe Premiere Pro 2025")), "\(text)")
        #expect(decision.route != .local || decision.actions.isEmpty, "\(text)")
    }

    @Test func shortUnrelatedWordsAreNotConfusedWithApps() {
        // Three letters tolerate no difference, and four only after the same first letter.
        let small = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Arc", bundleID: "company.browser.Arc", path: "/Applications/Arc.app"),
            InstalledApp(displayName: "Zoom", bundleID: "us.zoom.xos", path: "/Applications/zoom.us.app"),
        ])
        for (text, name) in [("Abre o mapa.", "mapa"), ("Abre o amor.", "amor"), ("Abre o arte.", "arte")] {
            let decision = decide(text, catalog: small)
            // No app opens by ear and none is offered: the name is said not found.
            #expect(decision.actions.isEmpty && decision.route == .local, "\(text)")
            #expect(decision.clarification == .applicationNotFound(name: name), "\(text)")
        }
        // A word that names a kind of thing (a photo), not an app, still goes on to the screen.
        let photo = decide("Abre a foto.", catalog: small)
        #expect(photo.clarification == nil && photo.route == .decision)
    }

    // MARK: The router opens the app and asks no model

    @Test func routerOpensAMisheardAppWithoutAsking() async throws {
        let router = TurnRouterEngine(fastPath: FastPathEngine(appResolver: catalog))
        let route = try await router.route(
            transcript: RoutingFixtures.transcript("Abre o Ardeya pra mim."),
            snapshot: nil, screenImage: nil,
            context: RouterSessionContext(sessionOpen: true), speculated: nil
        )
        guard case let .steps(steps, _, kind) = route else {
            Issue.record("expected one step to run, got \(route)")
            return
        }
        #expect(kind == .local)
        #expect(steps.map(\.action) == [.openApplication(name: "Ardia")])
        // The person asked for it by name: a fast-path open, which the safety gate lets through.
        #expect(steps.first?.origin == .fastPath)
        let evaluation = SafetyGate().evaluate(
            step: try #require(steps.first),
            context: SafetyContext(target: TargetContext(), now: Date()),
            taint: .clean,
            bundleIdentifier: "dev.test.ardia",
            applicationDisplayName: "Ardia",
            applicationNameFromUserRequest: false
        )
        #expect(evaluation.verdict == .allow)
    }

    @Test func routerOpensTheLikeliestWhenTiedAndNamesIt() async throws {
        let twins = InstalledAppsCatalog(initialApps: [
            InstalledApp(displayName: "Ardia", bundleID: "dev.test.ardia", path: "/Applications/Ardia.app"),
            InstalledApp(displayName: "Ardea", bundleID: "dev.test.ardea", path: "/Applications/Ardea.app"),
        ])
        let router = TurnRouterEngine(fastPath: FastPathEngine(appResolver: twins))
        let route = try await router.route(
            transcript: RoutingFixtures.transcript("Abre o Ardeia."),
            snapshot: nil, screenImage: nil,
            context: RouterSessionContext(sessionOpen: true), speculated: nil
        )
        guard case let .steps(steps, _, kind) = route else {
            Issue.record("expected one step to run, got \(route)")
            return
        }
        #expect(kind == .local)
        // The name in the step is what the pill shows ("Abrindo Ardea"): it says which one opened.
        #expect(steps.map(\.action) == [.openApplication(name: "Ardea")])
        #expect(steps.first?.origin == .fastPath)
    }

    // MARK: Messages follow the language of the system

    @Test func messagesFollowTheSystemLanguage() {
        let options = [FastPathApplication(displayName: "Ardea", bundleID: "a"),
                       FastPathApplication(displayName: "Ardia", bundleID: "b"),
                       FastPathApplication(displayName: "Arc", bundleID: "c")]
        #expect(SpokenMessages.chooseApplication(options: options, preferredLanguages: ["pt-BR", "en-US"])
            == "Qual: Ardea, Ardia ou Arc?")
        #expect(SpokenMessages.chooseApplication(options: options, preferredLanguages: ["en-US", "pt-BR"])
            == "Which one: Ardea, Ardia or Arc?")
        #expect(SpokenMessages.targetChanged(preferredLanguages: ["pt-BR"])
            == "A janela mudou enquanto eu ia clicar. Tente de novo.")
        #expect(SpokenMessages.targetChanged(preferredLanguages: ["de-DE"])
            == "The window changed while I was about to click. Try again.")
    }
}
