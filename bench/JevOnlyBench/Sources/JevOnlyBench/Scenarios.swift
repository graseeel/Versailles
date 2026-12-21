import Foundation
import VersaillesCore
import VersaillesRuntime

/// One request the bench walks through the real coordinator, router and planner over a simulated world.
struct Scenario: Sendable {
    var id: String
    var request: String
    var start: Page
    var transition: Transition
    /// The page the world must end on (nil: the turn is expected to stop with a reason).
    var successPage: String?
    /// Action kinds expected, in order.
    var expectedKinds: [String]
    var expectsStop: Bool = false
}

enum Scenarios {
    static let apps: [InstalledApp] = [
        InstalledApp(displayName: "Ardia", bundleID: "dev.test.ardia", path: "/Applications/Ardia.app"),
        InstalledApp(displayName: "Notas", bundleID: "com.apple.Notes", path: "/System/Applications/Notes.app"),
        InstalledApp(displayName: "Mail", bundleID: "com.apple.mail", path: "/System/Applications/Mail.app"),
    ]

    private static func label(of id: ElementID, in page: Page) -> String {
        page.snapshot.elements.first { $0.id == id }?.label ?? ""
    }

    // R1: open the browser, search on YouTube, click the first video.
    static let r1 = Scenario(
        id: "R1",
        request: "Abre o Ardia e pesquisa no YouTube lo-fi e clica no primeiro vídeo",
        start: Page(name: "desktop", snapshot: Screens.desktop(), loading: nil, ready: .zero),
        transition: { action, page in
            switch action {
            case let .openApplication(name) where name.lowercased().contains("ardia"):
                return Page(name: "browser-start", snapshot: Screens.browserStart(), loading: nil, ready: .milliseconds(300))
            case let .openURL(url) where url.host?.contains("youtube.com") == true:
                return Page(name: "youtube-results", snapshot: Screens.youtubeResults(), loading: Screens.loading(), ready: .milliseconds(900))
            case let .click(.element(id), _, _) where page.name == "youtube-results" && label(of: id, in: page).contains("lofi hip hop radio"):
                return Page(name: "video", snapshot: Screens.videoPage(), loading: Screens.loading(), ready: .milliseconds(700))
            default: return nil
            }
        },
        successPage: "video", expectedKinds: ["open-app", "open-url", "click"]
    )

    // R2: Notes, new note, dictated text.
    static let r2 = Scenario(
        id: "R2",
        request: "Abre as notas e clica em nova nota e digita comprar leite e ovos",
        start: Page(name: "desktop", snapshot: Screens.desktop(), loading: nil, ready: .zero),
        transition: { action, page in
            switch action {
            case let .openApplication(name) where name.lowercased().contains("notas"):
                return Page(name: "notes", snapshot: Screens.notesEditor(), loading: nil, ready: .milliseconds(250))
            case let .click(.element(id), _, _) where page.name == "notes" && label(of: id, in: page) == "Nova nota":
                return Page(name: "new-note", snapshot: Screens.newNote(), loading: nil, ready: .milliseconds(100))
            default: return nil
            }
        },
        successPage: "new-note", expectedKinds: ["open-app", "click", "type"]
    )

    // R2b: the honest limit, a step that needs new text.
    static let r2b = Scenario(
        id: "R2b",
        request: "Abre as notas e escreve uma lista de compras",
        start: Page(name: "desktop", snapshot: Screens.desktop(), loading: nil, ready: .zero),
        transition: R2Transition.notesOnly,
        successPage: nil, expectedKinds: ["open-app"], expectsStop: true
    )

    // R3: search on Google, open the first result.
    static let r3 = Scenario(
        id: "R3",
        request: "Pesquisa no Google o clima de amanhã e abre o primeiro resultado",
        start: Page(name: "browser-start", snapshot: Screens.browserStart(), loading: nil, ready: .zero),
        transition: { action, page in
            switch action {
            case let .openURL(url) where url.host?.contains("google.com") == true:
                return Page(name: "google-results", snapshot: Screens.googleResults(), loading: Screens.loading(), ready: .milliseconds(600))
            case let .click(.element(id), _, _) where page.name == "google-results" && label(of: id, in: page).contains("Climatempo"):
                return Page(name: "article", snapshot: Screens.article(), loading: Screens.loading(), ready: .milliseconds(500))
            default: return nil
            }
        },
        successPage: "article", expectedKinds: ["open-url", "click"]
    )

    // R4: one step on a screen that is already there.
    static let r4 = Scenario(
        id: "R4",
        request: "Clica em entrar",
        start: Page(name: "youtube-results", snapshot: Screens.youtubeResults(), loading: nil, ready: .zero),
        transition: { action, page in
            if case let .click(.element(id), _, _) = action, label(of: id, in: page) == "Entrar" {
                return Page(name: "sign-in", snapshot: Screens.article(), loading: nil, ready: .milliseconds(200))
            }
            return nil
        },
        successPage: "sign-in", expectedKinds: ["click"]
    )

    static let all: [Scenario] = [r1, r2, r2b, r3, r4]
}

enum R2Transition {
    static let notesOnly: Transition = { action, _ in
        if case let .openApplication(name) = action, name.lowercased().contains("notas") {
            return Page(name: "notes", snapshot: Screens.notesEditor(), loading: nil, ready: .milliseconds(250))
        }
        return nil
    }
}
