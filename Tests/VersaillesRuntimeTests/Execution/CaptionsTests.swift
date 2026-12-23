import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore

/// "Coloca legenda", on the player's own button.
@Suite("Captions of the player on screen")
struct CaptionsTests {
    private static func control(_ id: String, _ label: String, role: ElementRole = .button, value: String? = nil, selected: Bool = false,
                                enabled: Bool = true) -> ScreenElement {
        var element = ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: role == .checkbox ? "AXCheckBox" : "AXButton", label: label,
                                    value: value, frame: Rect(x: 10, y: 600, width: 40, height: 40), isEnabled: enabled, actions: ["AXPress"])
        element.isSelected = selected
        return element
    }

    private static func resolve(_ on: Bool, _ elements: [ScreenElement], playing: Bool = true) -> ScreenIntentResolution {
        let player = playing ? [control("k", "Pausar (k)")] : []
        return ScreenIntentResolver().resolve(.captions(on: on), on: AccessibilitySnapshot(
            app: AppRef(bundleID: "com.example.browser", name: "Browser", pid: 42), elements: player + elements,
            capturedAt: Date(timeIntervalSince1970: 0)))
    }

    private static let pressed = ScreenIntentResolution.actions([.performElementAction(ElementID(rawValue: "c"), name: "AXPress")])

    @Test("the names players give it", arguments: [
        "Legendas/legendas ocultas (c)", "Legendas/CC", "Subtitles/closed captions (c)", "CC", "Legendas", "Closed captions",
        "Subtitles/closed captions keyboard shortcut c",
    ])
    func theButtonIsPressed(name: String) {
        #expect(Self.resolve(true, [Self.control("c", name)]) == Self.pressed)
        #expect(Self.resolve(false, [Self.control("c", name)]) == Self.pressed)
    }

    @Test(arguments: ["1", "0"])
    func aButtonThatTellsItsStateIsPressedOnlyToChangeIt(value: String) {
        let button = Self.control("c", "Legendas/legendas ocultas (c)", role: .checkbox, value: value), shows = value == "1"
        #expect(Self.resolve(shows, [button]) == .alreadyDone)
        #expect(Self.resolve(!shows, [button]) == Self.pressed)
    }

    @Test func aSelectedButtonShowsThem() {
        #expect(Self.resolve(true, [Self.control("c", "CC", selected: true)]) == .alreadyDone)
        #expect(Self.resolve(false, [Self.control("c", "CC", selected: true)]) == Self.pressed)
    }

    @Test(arguments: [("Desativar legendas", true), ("Turn off captions", true), ("Hide subtitles", true), ("Legendas ativadas", true),
                      ("Ativar legendas", false), ("Turn on captions", false), ("Show subtitles", false), ("Legendas desativadas", false)])
    func whatItOffersTellsTheState(name: String, shows: Bool) {
        #expect(Self.resolve(shows, [Self.control("c", name)]) == .alreadyDone)
        #expect(Self.resolve(!shows, [Self.control("c", name)]) == Self.pressed)
    }

    @Test("another name is no button of captions", arguments: [
        "Legendas (comprar)", "Áudio e legendas", "Ativar som das legendas", "Baixar legendas", "Enviar legenda", "Mais legendas",
    ])
    func otherNamesAreTheModels(name: String) {
        #expect(Self.resolve(true, [Self.control("c", name)]) == .notScreenResolvable)
    }

    @Test("a player that says it has none is believed, on or off, enabled or not", arguments: [
        "Legendas/legendas ocultas indisponíveis", "Legendas indisponíveis", "Subtitles/closed captions unavailable", "Captions not available",
        "No subtitles available", "Legendas não disponíveis para este vídeo",
    ], [true, false])
    func noneAreSaidToBeNone(name: String, enabled: Bool) {
        #expect(Self.resolve(true, [Self.control("c", name, enabled: enabled)]) == .noCaptions)
        #expect(Self.resolve(true, [Self.control("c", name, enabled: enabled)], playing: false) == .notScreenResolvable)
        #expect(Self.resolve(true, [Self.control("c", name, enabled: enabled), Self.control("d", "CC")]) != .noCaptions, "there is a button")
    }

    @Test("other names do not say so", arguments: ["Legendas", "Tradução indisponível", "Baixar legendas indisponível", "Vídeo indisponível"])
    func otherNamesDoNotSayNone(name: String) {
        #expect(Self.resolve(true, [Self.control("c", name, enabled: false)]) == .notScreenResolvable)
    }

    @Test func withNoButtonInSightTheModelDecides() {
        #expect(Self.resolve(true, []) == .notScreenResolvable)
        #expect(Self.resolve(true, [Self.control("c", "Legendas", enabled: false)]) == .notScreenResolvable)
        #expect(Self.resolve(true, [Self.control("c", "CC")], playing: false) == .notScreenResolvable, "CC is also a field of a message")
    }

    @Test func twoButtonsAreChosenFrom() {
        #expect(Self.resolve(true, [Self.control("c", "CC"), Self.control("d", "Legendas")])
            == .needsDecision(candidates: [ElementID(rawValue: "c"), ElementID(rawValue: "d")]))
    }

    @Test func hiddenControlsAreBroughtBackFirst() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let need = try #require(PlayerControls.need(of: Transcript(
            id: UUID(), text: "coloca legenda", isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "apple-speech", origin: .shortcut)))
        #expect(need == .captions(on: true))
        func screen(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
            AccessibilitySnapshot(app: AppRef(bundleID: "com.example.browser", name: "Browser", pid: 42), elements: elements, capturedAt: now)
        }
        #expect(PlayerControls.isMissing(need, in: screen([])))
        #expect(!PlayerControls.isMissing(need, in: screen([Self.control("k", "Pausar (k)"), Self.control("c", "CC")])))
    }

    @Test func withNoButtonNoLocalStepIsMade() async throws {
        let screen = AccessibilitySnapshot(app: AppRef(bundleID: "com.example.browser", name: "Browser", pid: 42),
                                           elements: [Self.control("k", "Pausar (k)")], capturedAt: Date(timeIntervalSince1970: 0))
        let decision = try await TurnRouterEngine().screenIntentDecision(
            .captions(on: true), transcript: RoutingFixtures.transcript("coloca legenda"), snapshot: screen, screenImage: nil,
            screenImageFrameInPoints: nil, context: RouterSessionContext(sessionOpen: true, snapshotGeneration: 1))
        if decision != nil { Issue.record("a step was made with no button to press") }
    }
}
