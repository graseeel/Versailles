import Foundation
import Testing
@testable import VersaillesCore

/// "Avança" pressed the browser's way forward on a page whose "Continuar" button was what the person meant.
@Suite("Going forward, or the button that goes on")
struct StepForwardTests {
    private static func element(_ id: Int, _ role: ElementRole, _ rawRole: String, _ title: String?, parent: Int? = nil,
                                enabled: Bool = true) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: "e\(id)"), role: role, rawRole: rawRole, title: title,
                      frame: Rect(x: 10, y: 10, width: 80, height: 20), isEnabled: enabled, parent: parent.map { ElementID(rawValue: "e\($0)") })
    }

    /// The window has the arrows of a browser in its toolbar; `page` goes inside the web area.
    private static func screen(bundleID: String, page: [ScreenElement]) -> AccessibilitySnapshot {
        let window = element(1, .window, "AXWindow", "Janela")
        let toolbar = element(2, .toolbar, "AXToolbar", nil, parent: 1)
        let back = element(3, .button, "AXButton", "Voltar", parent: 2)
        let forward = element(4, .button, "AXButton", "Avançar", parent: 2)
        let web = element(5, .group, "AXWebArea", nil, parent: 1)
        return AccessibilitySnapshot(app: AppRef(bundleID: bundleID, name: "App", pid: 1), windowTitle: "Janela",
                                     elements: [window, toolbar, back, forward, web] + page, capturedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    private func decide(_ text: String, on snapshot: AccessibilitySnapshot?) -> FastPathDecision {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let transcript = Transcript(id: UUID(), text: text, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
                                    providerID: FastPathEngine.typedProviderID)
        return FastPathEngine().evaluate(transcript: transcript, sessionOpen: true, snapshot: snapshot, lastActionLine: nil)
    }

    private var forward: Action { .press((try? KeyCombo(key: "right-bracket", modifiers: [.command]))!) }

    @Test(arguments: [("avança", "Continuar"), ("Avança", "Próximo passo"), ("avança", "Avançar"), ("go forward", "Next"), ("go forward", "Continue")])
    func theButtonOfThePageIsTheModels(text: String, button: String) {
        let page = [Self.element(6, .button, "AXButton", button, parent: 5)]
        let inBrowser = decide(text, on: Self.screen(bundleID: "com.apple.Safari", page: page))
        #expect(inBrowser.route == .decision && inBrowser.actions.isEmpty, "\(text) \(button)")
        let installer = AccessibilitySnapshot(app: AppRef(bundleID: "dev.test.setup", name: "Setup", pid: 2), windowTitle: "Setup",
                                              elements: [Self.element(1, .button, "AXButton", button)], capturedAt: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(decide(text, on: installer).route == .decision, "\(text) \(button)")
    }

    @Test func withoutSuchAButtonItGoesForwardAsBefore() {
        let screens: [AccessibilitySnapshot?] = [
            // Only the arrow of the toolbar.
            Self.screen(bundleID: "com.apple.Safari", page: []),
            Self.screen(bundleID: "com.apple.finder", page: []),
            // A button that is not one that goes on, one that cannot be pressed, and a sentence that opens with the word.
            Self.screen(bundleID: "com.apple.Safari", page: [Self.element(6, .button, "AXButton", "Enviar", parent: 5)]),
            Self.screen(bundleID: "com.apple.Safari", page: [Self.element(6, .button, "AXButton", "Continuar", parent: 5, enabled: false)]),
            Self.screen(bundleID: "com.apple.Safari", page: [Self.element(6, .link, "AXLink", "Próximo capítulo da história completa", parent: 5)]),
            nil,
        ]
        for screen in screens {
            for text in ["avança", "go forward"] {
                #expect(decide(text, on: screen).actions == [forward], "\(text)")
            }
        }
    }
}
