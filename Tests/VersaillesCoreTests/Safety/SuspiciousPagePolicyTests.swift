import Foundation
import Testing
@testable import VersaillesCore

/// 21/12/2026: which steps act on a page marked for suspicious instructions.
@Suite("Suspicious page policy")
struct SuspiciousPagePolicyTests {
    private static let browser = AppRef(bundleID: "com.example.browser", name: "Navegador", pid: 901)
    private static let other = AppRef(bundleID: "com.example.calculator", name: "Calculadora", pid: 902)
    private static let page = ScreenDocument(applicationPID: 901, applicationBundleID: "com.example.browser",
                                             windowTitle: "Cadastro")
    private static let field = ElementID(rawValue: "eName")

    @Test func everyStepThatChangesThePageActsOnIt() throws {
        let acting: [Action] = [
            .click(target: .element(Self.field), button: .left, count: 1),
            .click(target: .point(Point(x: 10, y: 10)), button: .left, count: 1),
            .typeText(text: "João Teste", into: nil),
            .typeText(text: "João Teste", into: .element(Self.field)),
            .setValue(Self.field, value: "João Teste"),
            .performElementAction(Self.field, name: "AXPress"),
            .drag(from: Point(x: 1, y: 1), to: Point(x: 2, y: 2)),
            .press(try KeyCombo(key: "return")),
            .press(try KeyCombo(key: "tab")),
            .press(try KeyCombo(key: "v", modifiers: [.command])),
            .press(try KeyCombo(key: "return", modifiers: [.command])),
            .press(try KeyCombo(key: "delete", modifiers: [.command])),
            .press(try KeyCombo(key: "t", modifiers: [.command, .option])),
        ]
        for action in acting {
            #expect(SuspiciousPagePolicy.actsOnPage(action), "\(action)")
            #expect(SuspiciousPagePolicy.blocks(action, page: Self.page, targetApplication: nil), "\(action)")
        }
    }

    @Test func readingOrLeavingThePageDoesNotActOnIt() throws {
        let notActing: [Action] = [
            .scroll(target: .focused, dx: 0, dy: -300),
            .moveMouse(to: Point(x: 3, y: 3)),
            .wait(milliseconds: 200),
            .openApplication(name: "Calculadora"),
            .openURL(URL(string: "https://example.com")!),
            .activate(Self.other),
            .press(try KeyCombo(key: "t", modifiers: [.command])),
            .press(try KeyCombo(key: "t", modifiers: [.command, .shift])),
            .press(try KeyCombo(key: "w", modifiers: [.command])),
            .press(try KeyCombo(key: "left-bracket", modifiers: [.command])),
            .press(try KeyCombo(key: "left", modifiers: [.command])),
            .press(try KeyCombo(key: "volume-up")),
            .press(try KeyCombo(key: "volume-mute")),
            .press(try KeyCombo(key: "media-play-pause")),
            .press(try KeyCombo(key: "media-next")),
        ]
        for action in notActing {
            #expect(!SuspiciousPagePolicy.actsOnPage(action, on: .mac), "\(action)")
            #expect(!SuspiciousPagePolicy.blocks(action, page: Self.page, targetApplication: nil, on: .mac), "\(action)")
        }
    }

    @Test func nothingIsBlockedWithoutAMarkedPageOrInAnotherApp() {
        let click = Action.click(target: .element(Self.field), button: .left, count: 1)
        #expect(!SuspiciousPagePolicy.blocks(click, page: nil, targetApplication: nil))
        #expect(!SuspiciousPagePolicy.blocks(click, page: Self.page, targetApplication: Self.other))
        #expect(SuspiciousPagePolicy.blocks(click, page: Self.page, targetApplication: Self.browser))
        // The same application by bundle identifier (a relaunch keeps the bundle, not the pid).
        let relaunched = AppRef(bundleID: "COM.EXAMPLE.BROWSER", name: "Navegador", pid: 77)
        #expect(SuspiciousPagePolicy.blocks(click, page: Self.page, targetApplication: relaunched))
    }

    @Test func theDocumentIsTheAppAndItsWindowTitle() {
        let snapshot = AccessibilitySnapshot(app: Self.browser, windowTitle: "Cadastro", elements: [], capturedAt: Date())
        #expect(ScreenDocument(snapshot: snapshot) == Self.page)
        var navigated = snapshot
        navigated.windowTitle = "Outra página"
        #expect(ScreenDocument(snapshot: navigated) != Self.page)
    }

    @Test func theSentenceSaysItWillNotActOnThePage() {
        #expect(SuspiciousPagePolicy.refusal == localizedText("Encontrei instruções suspeitas nesta página e não vou agir nela.", "I found suspicious instructions on this page, so I won't act on it."))
        #expect(SuspiciousScreenTextPolicy.refusal == SuspiciousPagePolicy.refusal)
    }
}
