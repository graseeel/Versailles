import Foundation
import Testing
@testable import VersaillesCore

private struct Running: FastPathApplicationResolving {
    var open: Set<String> = ["com.apple.Safari", "com.apple.Notes"]
    private let apps = ["safari": "com.apple.Safari", "notas": "com.apple.Notes", "notes": "com.apple.Notes", "fotos": "com.apple.Photos"]

    func resolveApplication(named name: String) -> FastPathApplication? { resolveExactApplication(named: name) }
    func resolveExactApplication(named name: String) -> FastPathApplication? {
        apps[name].map { FastPathApplication(displayName: name.capitalized, bundleID: $0) }
    }
    func isApplicationRunning(bundleID: String) -> Bool? { open.contains(bundleID) }
}

/// "Esconde o Safari" brought the app to the front and left it there.
@Suite("Hiding an app")
struct HideAppTests {
    private func decide(_ text: String, resolver: Running = Running(), on system: HostSystem = .current) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let transcript = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                    providerID: FastPathEngine.typedProviderID)
        return FastPathEngine(appResolver: resolver, system: system).evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
    }

    @Test(arguments: [
        ("Esconde o Safari", "Safari"), ("esconda o Safari, por favor", "Safari"), ("oculta o Safari", "Safari"), ("Hide Safari", "Safari"),
        ("hide the Safari app", "Safari"), ("esconde o app Notas", "Notas"), ("hide Notes", "Notes"),
    ])
    func thatAppComesToTheFrontAndIsHidden(text: String, app: String) throws {
        #expect(decide(text, on: .mac).actions == [.openApplication(name: app), .press(try KeyCombo(key: "h", modifiers: [.command]))], "\(text)")
        // Ctrl+H is the history of a browser: no key goes out there.
        #expect(decide(text, on: .windows).actions == [.openApplication(name: app), .press(KeyCombo(.hideApp))], "\(text)")
    }

    @Test(arguments: [
        "esconde a barra lateral", "esconde as fotos", "hide the photos", "esconde os comentários", "hide the comments", "esconde a janela do Safari",
        "esconde o Safari e abre as notas", "esconde",
    ])
    func whatIsOnTheScreenIsNotAnApp(text: String) {
        for system in HostSystem.allCases {
            let decision = decide(text, on: system)
            #expect(decision.actions.isEmpty, "\(text)")
            #expect(decision.route != .local || decision.clarification == nil, "\(text)")
        }
    }

    @Test func anAppThatIsNotRunningIsNotOpenedToBeHidden() {
        #expect(decide("esconde o Safari", resolver: Running(open: [])).actions.isEmpty)
        #expect(decide("hide Fotos").actions.isEmpty)
    }
}
