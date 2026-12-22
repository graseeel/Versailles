import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime
import VersaillesTestSupport

private let browser = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)

private func button(_ id: String, _ name: String, height: Double = 37) -> ScreenElement {
    ScreenElement(id: ElementID(rawValue: id), role: .button, rawRole: "AXButton", title: name,
                  frame: Rect(x: 20, y: 828, width: 36, height: height), isEnabled: true, actions: ["AXPress"],
                  app: browser)
}

/// A tab behind the page in front that is sounding.
private let soundingTab = ScreenElement(
    id: ElementID(rawValue: "tab"), role: .radio, rawRole: "AXRadioButton", title: "Rádio — Reproduzindo áudio",
    frame: Rect(x: 300, y: 40, width: 120, height: 24), isEnabled: true, app: browser)

private func page(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
    AccessibilitySnapshot(app: browser, windowTitle: "Video", elements: elements,
                          capturedAt: Date(timeIntervalSince1970: 1))
}

private let press = Action.performElementAction(ElementID(rawValue: "play"), name: "AXPress")

@Suite("A stopped player in front")
struct StoppedPlayerTests {
    @Test(arguments: [
        ("Reproduzir atalho do teclado k", "reproduzir"), ("Play keyboard shortcut k", "play"),
        ("Próximo atalho do teclado SHIFT+n", "proximo"), ("Pausar (k)", "pausar"),
        ("Atalho do teclado", "atalho do teclado"),
    ])
    func theShortcutHintIsNotPartOfTheName(_ name: String, _ expected: String) {
        #expect(ScreenControlVocabulary.normalize(name) == expected)
    }

    @Test(arguments: [true, false, nil] as [Bool?])
    func theOnlyPlayButtonIsPressedWhateverPlaysBehind(_ playing: Bool?) {
        let screen = page([soundingTab, button("play", "Reproduzir atalho do teclado k")])
        #expect(ScreenIntentResolver().resolve(.media(.play), on: screen, audioPlaying: playing) == .actions([press]))
    }

    @Test func aButtonThatIsNotShownDoesNotCount() {
        let screen = page([button("play", "Play", height: 0)])
        #expect(ScreenIntentResolver().resolve(.media(.play), on: screen, audioPlaying: true) == .alreadyDone)
    }

    @Test func withNoPlayButtonThePillSaysItIsPlaying() async throws {
        let engine = TurnRouterEngine()
        let now = Date()
        let route = try await engine.route(
            transcript: Transcript(id: UUID(), text: "dá play", isFinal: true, locale: "pt-BR", startedAt: now,
                                   updatedAt: now, providerID: FastPathEngine.typedProviderID),
            context: RoutingContext(snapshot: page([soundingTab]), sessionOpen: true))
        guard case let .planner(stream) = route else {
            Issue.record("expected an answer on the pill, got \(route)")
            return
        }
        var said: [String] = []
        for try await step in stream {
            if case let .control(.answer(answer)) = step { said.append(answer.text) }
        }
        #expect(said == [SpokenMessages.alreadyPlaying()])
    }
}
