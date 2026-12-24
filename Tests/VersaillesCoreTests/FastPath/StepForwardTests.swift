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

    /// "Próximo" of a player leaves the video, and nobody asked for another one.
    @Test func theNextVideoOfAPlayerIsNoStepOfThePage() {
        let page = [Self.element(6, .button, "AXButton", "Pausar (k)", parent: 5), Self.element(7, .link, "AXLink", "Próximo (SHIFT+n)", parent: 5)]
        for text in ["avança", "go forward"] {
            #expect(decide(text, on: Self.screen(bundleID: "com.apple.Safari", page: page)).actions == [forward], "\(text)")
        }
    }

    /// Something of a page, at `y` of a window that shows 80 to 800 of it.
    private struct Thing {
        var name: String
        var role = ElementRole.button
        var y = 300.0
        var size = Size(width: 120, height: 30)
        var subrole: String?
    }

    /// A page longer than its window: what is scrolled out of sight is read with its place too.
    private static func longPage(_ things: [Thing]) -> AccessibilitySnapshot {
        func holder(_ id: String, _ rawRole: String, _ role: ElementRole, _ frame: Rect, parent: String? = nil) -> ScreenElement {
            ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: rawRole, frame: frame, parent: parent.map(ElementID.init(rawValue:)))
        }
        let holders = [
            holder("w", "AXWindow", .window, Rect(x: 0, y: 0, width: 1_000, height: 800)),
            holder("s", "AXScrollArea", .scrollArea, Rect(x: 0, y: 80, width: 1_000, height: 720), parent: "w"),
            holder("p", "AXWebArea", .group, Rect(x: 0, y: 80, width: 1_000, height: 3_000), parent: "s"),
        ]
        let elements = things.enumerated().map { index, thing in
            ScreenElement(id: ElementID(rawValue: "t\(index)"), role: thing.role, rawRole: "AX", subrole: thing.subrole, title: thing.name,
                          frame: Rect(origin: Point(x: 100, y: thing.y), size: thing.size), parent: ElementID(rawValue: "p"))
        }
        return AccessibilitySnapshot(app: AppRef(bundleID: "com.apple.Safari", name: "Safari", pid: 1), windowTitle: "Página",
                                     elements: holders + elements, capturedAt: Date(timeIntervalSince1970: 1_700_000_000))
    }

    private func isForThePage(_ things: [Thing]) -> Bool {
        let decisions = ["avança", "go forward"].map { decide($0, on: Self.longPage(things)) }
        if decisions.allSatisfy({ $0.route == .decision && $0.actions.isEmpty }) { return true }
        #expect(decisions.allSatisfy { $0.actions == [forward] }, "\(things.map(\.name))")
        return false
    }

    @Test func onlyWhatThePersonSeesCounts() {
        #expect(isForThePage([Thing(name: "Continuar", y: 300)]))
        #expect(isForThePage([Thing(name: "Continuar", y: 785)]), "a part of it shows")
        #expect(!isForThePage([Thing(name: "Continuar", y: 1_500)]))
        #expect(!isForThePage([Thing(name: "Next", y: 20)]), "under the bar of the browser")
    }

    /// Another post, the next page of a list and the rest of the same text are no step of what the person is doing.
    @Test func aLinkToSomethingElseIsNoStep() {
        for name in ["Próximo post", "Próxima notícia", "Next article", "Continue lendo", "Continuar comprando", "Continue reading"] {
            for role in [ElementRole.link, .button] { #expect(!isForThePage([Thing(name: name, role: role)]), "\(name)") }
        }
        for name in ["Próximo", "Next"] { #expect(!isForThePage([Thing(name: name, role: .link)]), "\(name)") }
        for name in ["Continuar", "Próximo passo", "Next step", "Continue to checkout", "Próxima pergunta"] {
            for role in [ElementRole.link, .button] { #expect(isForThePage([Thing(name: name, role: role)]), "\(name)") }
        }
    }

    @Test func aNameWithItsKeyIsACommandOfAPlayerOrOfAReader() {
        for name in ["Próximo (SHIFT+n)", "Next (N)", "Avançar ⌘→"] { #expect(!isForThePage([Thing(name: name)]), "\(name)") }
    }

    /// With the pointer still a player hides its buttons, and only its surface tells that it is there.
    @Test func withAPlayerInViewNothingIsAStep() {
        let surface = Thing(name: "Player de vídeo", role: .group, y: 100, size: Size(width: 640, height: 360))
        let floating = Thing(name: "Pausar", subrole: ScreenElement.floatingPlayerSubrole)
        for step in ["Próximo", "Continuar"] {
            #expect(!isForThePage([Thing(name: "Pausar"), Thing(name: step)]), "\(step)")
            #expect(!isForThePage([surface, Thing(name: step, y: 600)]), "\(step)")
            // Scrolled away, or in a window of its own over another page, it is no part of what the person looks at.
            var away = surface
            away.y = 1_600
            #expect(isForThePage([away, Thing(name: step)]), "\(step)")
            #expect(isForThePage([floating, Thing(name: step)]), "\(step)")
        }
    }

    /// A popover is drawn past the edges of its window.
    @Test func theButtonOfAPopoverIsSeenOutsideTheWindow() {
        func screen(_ rawRole: String) -> AccessibilitySnapshot {
            let window = ScreenElement(id: ElementID(rawValue: "w"), role: .window, rawRole: "AXWindow", frame: Rect(x: 0, y: 0, width: 600, height: 400))
            let holder = ScreenElement(id: ElementID(rawValue: "h"), role: .other, rawRole: rawRole, frame: Rect(x: 550, y: 100, width: 300, height: 200),
                                       parent: ElementID(rawValue: "w"))
            let button = ScreenElement(id: ElementID(rawValue: "b"), role: .button, rawRole: "AXButton", title: "Continuar",
                                       frame: Rect(x: 700, y: 250, width: 80, height: 30), parent: ElementID(rawValue: "h"))
            return AccessibilitySnapshot(app: AppRef(bundleID: "dev.test.setup", name: "Setup", pid: 2), windowTitle: "Setup", elements: [window, holder, button],
                                         capturedAt: Date(timeIntervalSince1970: 1_700_000_000))
        }
        #expect(decide("avança", on: screen("AXPopover")).route == .decision)
        #expect(decide("avança", on: screen("AXScrollArea")).actions == [forward])
    }
}
