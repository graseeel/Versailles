import Foundation
import Testing
@testable import VersaillesCore

/// "Volta a página" went to the model and took two seconds. In a browser or in the Finder it is the page before.
@Suite("One page back or ahead")
struct PageHistoryTests {
    private struct Front: FastPathApplicationResolving {
        var bundle: String?
        func resolveApplication(named name: String) -> FastPathApplication? { nil }
        func resolveExactApplication(named name: String) -> FastPathApplication? { nil }
        func frontBundleID() -> String? { bundle }
    }
    private func said(_ text: String, _ origin: RequestOrigin = .shortcut) -> Transcript {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        return Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "parakeet-local", origin: origin,
                          soundWhileSaid: false)
    }
    private func lines(_ text: String, _ origin: RequestOrigin = .shortcut, front: String?, on screen: AccessibilitySnapshot? = nil) -> [String] {
        FastPathEngine(appResolver: Front(bundle: front)).evaluate(transcript: said(text, origin), sessionOpen: true, snapshot: screen, lastActionLine: nil)
            .actions.compactMap { try? $0.line }
    }
    private func screen(_ bundle: String, title: String?, address: String? = nil) -> AccessibilitySnapshot {
        let app = AppRef(bundleID: bundle, name: "App", pid: 1)
        let bar = address.map { [ScreenElement(id: ElementID(rawValue: "bar"), role: .textField, rawRole: "AXTextField", value: $0, app: app)] } ?? []
        return AccessibilitySnapshot(app: app, windowTitle: title, elements: bar, capturedAt: Date(timeIntervalSince1970: 0))
    }
    private static func line(_ key: String) -> String {
        (try? KeyCombo(key: key, modifiers: [.command])).flatMap { try? Action.press($0).line } ?? "no such key"
    }
    private static let back = line("left-bracket"), ahead = line("right-bracket")

    @Test(arguments: [("Volta a página.", back), ("volta à página", back), ("Volta uma página", back), ("volte a página", back), ("go back a page", back),
                      ("Go back one page.", back), ("avança a página", ahead), ("Avança uma página.", ahead), ("go forward", ahead), ("go forward a page", ahead)])
    func isAKeyInABrowserAndInTheFinder(text: String, line: String) {
        for front in ["com.google.Chrome", "com.apple.Safari", "com.apple.finder", #"c:\windows\explorer.exe"#] {
            for origin in [RequestOrigin.shortcut, .wakePhrase, .openMicrophone] { #expect(lines(text, origin, front: front) == [line], "\(text) \(front) \(origin)") }
            #expect(lines(text, front: nil, on: screen(front, title: "Notícias")) == [line])
        }
    }

    @Test(arguments: ["volta a página", "volta à página", "avança uma página", "go back a page"])
    func aDocumentHasPagesOfItsOwn(text: String) {
        for front in ["com.apple.Preview", "com.apple.TextEdit", nil] { #expect(lines(text, front: front).isEmpty, "\(text)") }
        #expect(lines(text, front: "com.google.Chrome", on: screen("com.apple.Preview", title: "Contrato.pdf")).isEmpty, "what was read is what counts")
        #expect(lines(text, front: nil, on: screen("com.google.Chrome", title: "contrato.pdf - Google Chrome")).isEmpty)
        #expect(lines(text, front: nil, on: screen("com.google.Chrome", title: "Contrato", address: "https://example.com/contrato.pdf")).isEmpty)
        #expect(lines(text, front: nil, on: screen("com.google.Chrome", title: "Contrato", address: "https://docs.google.com/document/d/1")).isEmpty)
    }

    @Test(arguments: ["volta a página 12", "volta à página do João", "volta 10 páginas", "avança a página do banco", "go back a page or two", "volta a aula",
                      "não volta a página"])
    func aPageThatIsNamedIsAnotherThing(text: String) {
        #expect(!lines(text, front: "com.google.Chrome").contains { [Self.back, Self.ahead].contains($0) }, "\(text)")
    }

    @Test func aloneTheyStayAsTheyWere() {
        for front in ["com.google.Chrome", "com.apple.Preview"] {
            #expect(lines("volta", front: front) == [Self.back] && lines("avança", front: front) == [Self.ahead])
        }
    }
}
