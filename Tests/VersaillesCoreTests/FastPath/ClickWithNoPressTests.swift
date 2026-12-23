import Foundation
import Testing
import VersaillesCore

/// A browser that just woke shows buttons and links with no action: they are clicked by name all the same, with the mouse.
@Suite("Clicking by name what offers no press")
struct ClickWithNoPressTests {
    private func decide(_ words: String, _ locale: String, _ elements: [ScreenElement]) -> FastPathDecision {
        FastPathEngine(config: .default).evaluate(
            transcript: Transcript(id: UUID(), text: words, isFinal: true, locale: locale, startedAt: Date(), updatedAt: Date(),
                                   providerID: "test"),
            sessionOpen: true,
            snapshot: AccessibilitySnapshot(app: AppRef(bundleID: "org.example.browser", name: "Browser", pid: 1),
                                            elements: elements, capturedAt: Date(), focusedElement: nil),
            lastActionLine: nil)
    }

    private func element(_ id: String, _ role: ElementRole, _ title: String, frame: Rect? = Rect(x: 10, y: 10, width: 80, height: 30),
                         isEnabled: Bool = true) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: "AX", title: title, frame: frame, isEnabled: isEnabled)
    }

    @Test(arguments: [("clica em Continuar", "pt-BR", "Continuar"), ("click Continue", "en-US", "Continue")],
          [ElementRole.button, .link])
    func aButtonOrALinkIsClicked(_ said: (words: String, locale: String, title: String), role: ElementRole) {
        // Its own words, inside it, are not a second answer.
        let decision = decide(said.words, said.locale, [element("e1", role, said.title), element("e2", .staticText, said.title)])
        #expect(decision.route == .local)
        #expect(decision.actions == [.click(target: .element(ElementID(rawValue: "e1")), button: .left, count: 1)])
    }

    @Test(arguments: [("clica em Continuar", "pt-BR", "Continuar"), ("click Continue", "en-US", "Continue")])
    func aTextAGreyedButtonOrOneWithNoPlaceIsNot(_ said: (words: String, locale: String, title: String)) {
        for other in [element("e1", .staticText, said.title), element("e1", .button, said.title, isEnabled: false),
                      element("e1", .button, said.title, frame: nil)] {
            #expect(decide(said.words, said.locale, [other]).actions.isEmpty)
        }
    }
}
