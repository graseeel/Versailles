import Foundation
import Testing
import VersaillesCore
import VersaillesRuntime
@testable import VersaillesMac

/// Opening a site or an application does nothing to the window in front, so what is in front is no reason to ask.
@Suite("Opening a site or an application asks nothing because of the application in front")
struct OpenOverAnyAppTests {
    static let fronts: [(String, Set<SensitiveFlow>)] = [
        ("com.apple.Terminal", []), ("com.apple.systempreferences", []), ("com.1password.1password", []), ("com.example.shop", [.checkout]),
        ("com.example.setup", [.installation]), ("com.apple.TextEdit", []),
    ]
    static let search = "https://video.example/results?search_query=easy+on+me+adele"

    private func verdict(_ action: Action, front: String, _ flows: Set<SensitiveFlow>, opens bundle: String? = nil,
                         injection: Double? = nil) async -> String {
        let app = AppRef(bundleID: front, name: "App", pid: 7)
        let field = ScreenElement(id: ElementID(rawValue: "f"), role: .textArea, rawRole: "AXTextArea", value: "texto",
                                  frame: Rect(x: 0, y: 0, width: 600, height: 400), isFocused: true, app: app)
        let snapshot = AccessibilitySnapshot(app: app, windowTitle: "Janela", elements: [field], capturedAt: Date(), focusedElement: field.id)
        let decision = await SafetyStepGate(preferencesStore: InMemoryConfirmationPreferencesStore()).evaluate(
            step: ActionStep(id: UUID(), action: action, origin: .planner),
            input: SafetyStepGateInput(snapshot: snapshot, focusedApp: app, injectionProbability: injection, screenTextInPrompt: true,
                                       sensitiveFlows: flows, resolvedApplicationBundleID: bundle, userRequestText: "coloca a música"))
        switch decision {
        case .allow: return "allow"
        case .confirm: return "ask"
        default: return "block"
        }
    }

    @Test("a common site, an installed application, a switch and a wait", arguments: fronts)
    func opens(_ front: String, _ flows: Set<SensitiveFlow>) async throws {
        let url = try #require(URL(string: Self.search))
        #expect(await verdict(.openURL(url), front: front, flows) == "allow")
        #expect(await verdict(.openApplication(name: "Música"), front: front, flows, opens: "com.apple.Music") == "allow")
        #expect(await verdict(.activate(AppRef(bundleID: "com.apple.Music", name: "Música", pid: 9)), front: front, flows) == "allow")
        #expect(await verdict(.wait(milliseconds: 100), front: front, flows) == "allow")
    }

    @Test("the address and the application to open are still judged", arguments: fronts)
    func stillJudged(_ front: String, _ flows: Set<SensitiveFlow>) async throws {
        let bulk = String(repeating: "QUJDREVGR0hJSktMTU5PUFFSU1RVVldYWVo", count: 12)
        for (address, expected) in [
            ("https://site.example/?k=sk-test00000000000000000000000000000000", "block"), ("javascript:alert(1)", "block"),
            ("https://site.example/?e=ana.souza@example.com", "ask"), ("https://site.example/?d=" + bulk, "ask"),
        ] {
            #expect(await verdict(.openURL(try #require(URL(string: address))), front: front, flows) == expected, "\(address.prefix(40))")
        }
        for (name, bundle) in [("Terminal", "com.apple.Terminal"), ("1Password", "com.1password.1password"), ("Instalador", "com.apple.installer")] {
            #expect(await verdict(.openApplication(name: name), front: front, flows, opens: bundle) == "ask", "\(name)")
        }
    }

    @Test("a system security dialog in front still asks")
    func securityDialog() async throws {
        #expect(await verdict(.openURL(try #require(URL(string: Self.search))), front: "com.apple.SecurityAgent", []) != "allow")
    }

    @Test("acting on a terminal, the settings or a password manager is judged as before", arguments: fronts.prefix(3).map(\.0))
    func actingOnIt(_ front: String) async throws {
        for action in [Action.typeText(text: "ls\n", into: nil), .press(try KeyCombo(key: "return", modifiers: [])),
                       .drag(from: Point(x: 1, y: 1), to: Point(x: 300, y: 300))] {
            #expect(await verdict(action, front: front, []) != "allow")
        }
    }
}
