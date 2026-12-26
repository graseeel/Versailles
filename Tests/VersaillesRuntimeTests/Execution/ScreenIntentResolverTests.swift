import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore

/// Screen commands resolved on the screen without a model (plan P2): the player's own button first, then the
/// menu, then a fallback key; for a seek, the progress slider. When two controls fit equally, the Jev chooses.
@Suite("ScreenIntentResolver")
struct ScreenIntentResolverTests {
    private static let app = AppRef(bundleID: "com.example.browser", name: "Browser", pid: 42)

    private static func button(_ id: String, _ label: String, help: String? = nil, subrole: String? = nil,
                               enabled: Bool = true, frame: Rect? = Rect(x: 100, y: 600, width: 40, height: 40)) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: .button, rawRole: "AXButton", subrole: subrole, title: nil,
                      label: label, help: help, frame: frame, isEnabled: enabled, actions: ["AXPress"])
    }

    private static func slider(_ id: String, _ label: String?, frame: Rect, value: String? = nil) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: .slider, rawRole: "AXSlider", title: nil, label: label,
                      value: value, frame: frame, actions: ["AXIncrement", "AXDecrement"])
    }

    private static func snapshot(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: app, windowTitle: "Some page", elements: elements, capturedAt: Date(timeIntervalSince1970: 0))
    }

    /// The `press` action for a canonical combo; a value no resolver returns when the key is unknown, so an
    /// unknown key fails the test instead of crashing it.
    private static func press(_ combo: String) -> Action {
        Action(line: "press \(combo)") ?? .wait(milliseconds: -1)
    }

    private let resolver = ScreenIntentResolver()

    private static func fullScreenKey(on system: HostSystem) -> Action {
        ScreenIntentResolver.fullScreenKey(on: system)
    }

    // MARK: - Player buttons, pt-BR and en

    @Test func fullScreenPressesThePlayersButtonInPortuguese() {
        let snap = Self.snapshot([Self.button("b1", "Pausar (k)"), Self.button("b2", "Tela cheia (f)")])
        #expect(resolver.resolve(.fullScreen(enter: true), on: snap)
            == .actions([.performElementAction(ElementID(rawValue: "b2"), name: "AXPress")]))
    }

    @Test func fullScreenPressesThePlayersButtonInEnglish() {
        let snap = Self.snapshot([Self.button("b1", "Pause (k)"), Self.button("b2", "Full screen (f)")])
        #expect(resolver.resolve(.fullScreen(enter: true), on: snap)
            == .actions([.performElementAction(ElementID(rawValue: "b2"), name: "AXPress")]))
    }

    @Test func exitFullScreenPressesTheExitButton() {
        let snap = Self.snapshot([Self.button("b1", "Sair da tela cheia (f)")])
        #expect(resolver.resolve(.fullScreen(enter: false), on: snap)
            == .actions([.performElementAction(ElementID(rawValue: "b1"), name: "AXPress")]))
    }

    @Test func enteringWhenOnlyTheExitButtonShowsIsAlreadyDone() {
        let snap = Self.snapshot([Self.button("b1", "Exit full screen")])
        #expect(resolver.resolve(.fullScreen(enter: true), on: snap) == .alreadyDone)
    }

    @Test func theWindowsOwnFullScreenButtonIsNotThePlayers() {
        // The green button of the window: window full screen, not the video's. Falls through to the menu.
        let snap = Self.snapshot([Self.button("w1", "Full screen", subrole: "AXFullScreenButton")])
        guard case .menu = resolver.resolve(.fullScreen(enter: true), on: snap) else {
            Issue.record("expected the menu step")
            return
        }
    }

    @Test func pausePressesThePauseButton() {
        let snap = Self.snapshot([Self.button("b1", "Pausar"), Self.button("b2", "Silenciar")])
        #expect(resolver.resolve(.media(.pause), on: snap)
            == .actions([.performElementAction(ElementID(rawValue: "b1"), name: "AXPress")]))
    }

    @Test func pauseWhenOnlyPlayShowsIsAlreadyDone() {
        let snap = Self.snapshot([Self.button("b1", "Reproduzir (k)")])
        #expect(resolver.resolve(.media(.pause), on: snap) == .alreadyDone)
    }

    @Test func playPressesThePlayButtonInEnglish() {
        let snap = Self.snapshot([Self.button("b1", "Play (k)")])
        #expect(resolver.resolve(.media(.play), on: snap)
            == .actions([.performElementAction(ElementID(rawValue: "b1"), name: "AXPress")]))
    }

    @Test func playPauseTogglesWhicheverButtonShows() {
        let snap = Self.snapshot([Self.button("b1", "Pause")])
        #expect(resolver.resolve(.media(.playPause), on: snap)
            == .actions([.performElementAction(ElementID(rawValue: "b1"), name: "AXPress")]))
    }

    @Test func aDisabledOrUnlabelledButtonDoesNotCount() {
        let snap = Self.snapshot([Self.button("b1", "Pause", enabled: false), Self.button("b2", "Pause all downloads")])
        #expect(resolver.resolve(.media(.pause), on: snap) == .actions([Self.press("media-play-pause")]))
    }

    @Test func twoMatchingButtonsGoToTheJev() {
        let snap = Self.snapshot([
            Self.button("b1", "Pause", frame: Rect(x: 0, y: 0, width: 40, height: 40)),
            Self.button("b2", "Pause", frame: Rect(x: 500, y: 500, width: 40, height: 40))
        ])
        #expect(resolver.resolve(.media(.pause), on: snap)
            == .needsDecision(candidates: [ElementID(rawValue: "b1"), ElementID(rawValue: "b2")]))
    }

    @Test func theHelpTextNamesTheButtonWhenTheLabelIsEmpty() {
        let snap = Self.snapshot([Self.button("b1", "", help: "Tela cheia")])
        #expect(resolver.resolve(.fullScreen(enter: true), on: snap)
            == .actions([.performElementAction(ElementID(rawValue: "b1"), name: "AXPress")]))
    }

    // MARK: - Menu, then fallback key

    @Test func withoutAButtonFullScreenGoesToTheMenuWithTheKeyAsFallback() {
        let snap = Self.snapshot([])
        guard case let .menu(titles, fallback) = resolver.resolve(.fullScreen(enter: true), on: snap) else {
            Issue.record("expected the menu step")
            return
        }
        #expect(titles.contains("Enter Full Screen"))
        #expect(titles.contains("Entrar em Tela Cheia"))
        #expect(fallback == [Self.fullScreenKey(on: .current)])
    }

    @Test func fullScreenFallbackIsTheKeyOfEachSystem() {
        #expect(Self.fullScreenKey(on: .mac) == Self.press("ctrl+cmd+f"))
        #expect(Self.fullScreenKey(on: .windows) == Self.press("f11"))
        for system in HostSystem.allCases {
            guard case let .menu(_, fallback) = ScreenIntentResolver(on: system).resolve(.fullScreen(enter: true), on: Self.snapshot([]))
            else {
                Issue.record("expected the menu step")
                continue
            }
            #expect(fallback == [Self.fullScreenKey(on: system)])
        }
    }

    @Test func withoutAButtonExitFullScreenGoesToTheMenuWithEscapeAsFallback() {
        guard case let .menu(titles, fallback) = resolver.resolve(.fullScreen(enter: false), on: Self.snapshot([])) else {
            Issue.record("expected the menu step")
            return
        }
        #expect(titles.contains("Exit Full Screen"))
        #expect(titles.contains("Sair da Tela Cheia"))
        #expect(fallback == [Self.press("escape")])
    }

    @Test func withoutAnySnapshotFullScreenStillHasTheMenuAndTheKey() {
        guard case .menu = resolver.resolve(.fullScreen(enter: true), on: nil) else {
            Issue.record("expected the menu step")
            return
        }
    }

    @Test func withoutAButtonMediaUsesTheMediaKey() {
        let key = Self.press("media-play-pause")
        #expect(resolver.resolve(.media(.pause), on: Self.snapshot([])) == .actions([key]))
        #expect(resolver.resolve(.media(.play), on: nil) == .actions([key]))
        #expect(resolver.resolve(.media(.playPause), on: nil) == .actions([key]))
    }

    @Test func leavingTheMediaPressesEscapeThenTheBackButton() {
        let snap = Self.snapshot([Self.button("n1", "Voltar"), Self.button("b1", "Pause")])
        #expect(resolver.resolve(.leaveMedia, on: snap) == .actions([
            Self.press("escape"),
            .performElementAction(ElementID(rawValue: "n1"), name: "AXPress")
        ]))
    }

    @Test func leavingTheMediaWithoutABackButtonOnlyPressesEscape() {
        #expect(resolver.resolve(.leaveMedia, on: Self.snapshot([])) == .actions([Self.press("escape")]))
    }

    @Test func continuousScrollingIsNotResolvedHere() {
        #expect(resolver.resolve(.scrollContinuously(up: false), on: Self.snapshot([])) == .notScreenResolvable)
    }

    // MARK: - Seek

    @Test func seekClicksTheFractionOfTheOnlyProgressSlider() {
        let snap = Self.snapshot([
            Self.slider("s1", "Barra de progresso", frame: Rect(x: 100, y: 700, width: 800, height: 10)),
            Self.slider("s2", "Volume", frame: Rect(x: 950, y: 700, width: 60, height: 10))
        ])
        #expect(resolver.resolve(.seek(fraction: 0.5), on: snap)
            == .actions([.click(target: .point(Point(x: 500, y: 705)), button: .left, count: 1)]))
    }

    @Test func seekTakesTheWidestHorizontalSliderWhenNoneIsLabelled() {
        let snap = Self.snapshot([
            Self.slider("s1", nil, frame: Rect(x: 0, y: 700, width: 1000, height: 6)),
            Self.slider("s2", nil, frame: Rect(x: 1050, y: 700, width: 80, height: 6))
        ])
        #expect(resolver.resolve(.seek(fraction: 0.3), on: snap)
            == .actions([.click(target: .point(Point(x: 300, y: 703)), button: .left, count: 1)]))
    }

    @Test func seekWithTwoSimilarSlidersGoesToTheJev() {
        let snap = Self.snapshot([
            Self.slider("s1", nil, frame: Rect(x: 0, y: 700, width: 600, height: 6)),
            Self.slider("s2", nil, frame: Rect(x: 0, y: 760, width: 560, height: 6))
        ])
        #expect(resolver.resolve(.seek(fraction: 0.5), on: snap)
            == .needsDecision(candidates: [ElementID(rawValue: "s1"), ElementID(rawValue: "s2")]))
    }

    @Test func seekWithTwoLabelledProgressSlidersGoesToTheJev() {
        let snap = Self.snapshot([
            Self.slider("s1", "Seek", frame: Rect(x: 0, y: 700, width: 600, height: 6)),
            Self.slider("s2", "Progress", frame: Rect(x: 0, y: 100, width: 200, height: 6))
        ])
        #expect(resolver.resolve(.seek(fraction: 0.5), on: snap)
            == .needsDecision(candidates: [ElementID(rawValue: "s1"), ElementID(rawValue: "s2")]))
    }

    @Test func seekNeverTakesAVolumeSliderOrAVerticalOne() {
        let snap = Self.snapshot([
            Self.slider("s1", "Volume", frame: Rect(x: 0, y: 700, width: 900, height: 6)),
            Self.slider("s2", nil, frame: Rect(x: 0, y: 0, width: 8, height: 400))
        ])
        #expect(resolver.resolve(.seek(fraction: 0.5), on: snap) == .needsDecision(candidates: []))
    }

    @Test func seekWithoutAnySliderGoesToTheJev() {
        #expect(resolver.resolve(.seek(fraction: 0.5), on: Self.snapshot([])) == .needsDecision(candidates: []))
        #expect(resolver.resolve(.seek(fraction: 0.5), on: nil) == .needsDecision(candidates: []))
    }

    @Test func seekClampsTheFractionInsideTheSlider() {
        let snap = Self.snapshot([Self.slider("s1", "Progress", frame: Rect(x: 100, y: 700, width: 800, height: 10))])
        #expect(resolver.resolve(.seek(fraction: 1.4), on: snap)
            == .actions([.click(target: .point(Point(x: 899, y: 705)), button: .left, count: 1)]))
        #expect(resolver.resolve(.seek(fraction: -1), on: snap)
            == .actions([.click(target: .point(Point(x: 101, y: 705)), button: .left, count: 1)]))
        #expect(resolver.resolve(.seek(fraction: .nan), on: snap) == .needsDecision(candidates: []))
    }

    @Test func seekPointForAChosenSliderIsTheSameRule() {
        let element = Self.slider("s1", nil, frame: Rect(x: 0, y: 0, width: 200, height: 20))
        #expect(ScreenIntentResolver.seekClick(on: element, fraction: 0.25)
            == .click(target: .point(Point(x: 50, y: 10)), button: .left, count: 1))
    }

    // MARK: - Key

    @Test func theMediaKeyIsACanonicalKey() {
        #expect(KeyCombo.isValidKeyName("media-play-pause"))
        #expect(Action(line: "press media-play-pause")?.isCanonicallySerializable == true)
        #expect(Action(line: "press cmd+media-play-pause") == nil, "a media key takes no modifiers")
    }

    @Test func theMediaKeyNeedsNoFocusedField() throws {
        // A video page often has no focused field: the key goes to the app in front, like a shortcut.
        #expect(try KeyCombo(key: "media-play-pause").targetsFrontApplication)
        #expect(try !KeyCombo(key: "escape").targetsFrontApplication)
    }

    @Test func menuTitlesCompareWithoutCaseAccentsOrEllipsis() {
        #expect(ScreenIntentResolver.normalizedName("Entrar em Tela Cheia") == ScreenIntentResolver.normalizedName("entrar em tela cheia"))
        #expect(ScreenIntentResolver.normalizedName("Exibição…") == "exibicao")
        #expect(ScreenIntentResolver.normalizedName("Pausar (k)") == "pausar")
    }
}
