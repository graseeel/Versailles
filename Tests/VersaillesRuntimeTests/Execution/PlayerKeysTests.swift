import Foundation
import Testing
@testable import VersaillesRuntime
import VersaillesCore
import VersaillesProviders
import VersaillesTestSupport

private enum Player {
    static let app = AppRef(bundleID: "dev.test.browser", name: "Navegador", pid: 7)

    static func element(
        _ id: String, _ role: ElementRole, _ label: String?, _ x: Double, _ y: Double, _ width: Double = 40,
        _ height: Double = 40, value: String? = nil
    ) -> ScreenElement {
        ScreenElement(id: ElementID(rawValue: id), role: role, rawRole: "AX", label: label, value: value,
                      frame: Rect(x: x, y: y, width: width, height: height))
    }

    static func screen(_ elements: [ScreenElement]) -> AccessibilitySnapshot {
        AccessibilitySnapshot(app: app, windowTitle: "Vídeo", elements: elements, capturedAt: Date())
    }

    /// The bar of a video player: progress slider, play and next buttons, and the two times.
    static func bar(times: [String] = ["1:00", "10:00"], extra: [ScreenElement] = []) -> AccessibilitySnapshot {
        screen([
            element("s", .slider, "Controle deslizante de busca", 0, 400, 600, 10, value: "60"),
            element("p", .button, "Pausar (k)", 0, 420),
            element("n", .link, "Próximo (SHIFT+n)", 50, 420),
        ] + times.enumerated().map {
            element("t\($0.offset)", .staticText, nil, 100 + Double($0.offset) * 50, 425, 40, 20, value: $0.element)
        } + extra)
    }

    static func key(_ name: String) -> Action { Action(line: "press \(name)")! }
    static func press(_ id: String) -> Action { .performElementAction(ElementID(rawValue: id), name: "AXPress") }
}

@Suite("Player keys: resolved on the screen")
struct PlayerKeysTests {
    private let resolver = ScreenIntentResolver()

    private func next(_ screen: AccessibilitySnapshot?, playing: Bool? = nil, named: Bool = true) -> ScreenIntentResolution {
        resolver.resolve(.media(.next), on: screen, audioPlaying: playing, namesTheMedia: named)
    }

    @Test func thePlayersOwnNextButtonIsPressedOnce() {
        #expect(next(Player.bar()) == .actions([Player.press("n")]))
        #expect(next(Player.bar(), named: false) == .actions([Player.press("n")]))
    }

    @Test func withNoButtonTheSystemKeyGoes() {
        #expect(next(Player.screen([])) == .actions([Player.key("media-next")]))
        #expect(resolver.resolve(.media(.previous), on: nil, namesTheMedia: true)
            == .actions([Player.key("media-previous")]))
        #expect(next(nil, playing: true, named: false) == .actions([Player.key("media-next")]))
    }

    /// "Próximo" alone in a form is the form's button; with no button and nothing playing it is not the player's.
    @Test func nextAloneIsNotAPlayerCommandWithoutAPlayer() {
        let form = Player.screen([Player.element("b", .button, "Próximo", 500, 600)])
        #expect(next(form, playing: true, named: false) == .actions([Player.press("b")]))
        #expect(next(Player.screen([]), playing: false, named: false) == .notScreenResolvable)
    }

    @Test func aSoundingSongBehindTakesTheKeyNotThePagesButton() {
        #expect(resolver.resolve(.media(.next), on: Player.bar(), audioPlaying: true, namesWhatIsHeard: true,
                                 namesTheMedia: true) == .actions([Player.key("media-next")]))
    }

    @Test func volumeAndMuteAreTheSystemKeys() {
        #expect(resolver.resolve(.volume(steps: 2), on: nil)
            == .actions([Player.key("volume-up"), Player.key("volume-up")]))
        #expect(resolver.resolve(.volume(steps: -1), on: nil) == .actions([Player.key("volume-down")]))
        #expect(resolver.resolve(.mute, on: nil) == .actions([Player.key("volume-mute")]))
    }

    @Test func playWithSomethingAlreadyHeardDoesNotPauseIt() {
        #expect(resolver.resolve(.media(.play), on: Player.screen([]), audioPlaying: true) == .alreadyDone)
    }

    @Test(arguments: [(10, 70.0), (-30, 30.0), (600, 599.0), (-600, 1.0)])
    func aSkipIsAClickOnTheBarAtTheTimeShown(_ seconds: Int, _ x: Double) {
        #expect(resolver.resolve(.skip(seconds: seconds), on: Player.bar())
            == .actions([.click(target: .point(Point(x: x, y: 405)), button: .left, count: 1)]))
    }

    @Test func theTimeLeftCountsAsWell() {
        #expect(resolver.resolve(.skip(seconds: 10), on: Player.bar(times: ["1:00", "-9:00"]))
            == .actions([.click(target: .point(Point(x: 70, y: 405)), button: .left, count: 1)]))
        #expect(resolver.resolve(.skip(seconds: 10), on: Player.bar(times: ["1:00 / 10:00"]))
            == .actions([.click(target: .point(Point(x: 70, y: 405)), button: .left, count: 1)]))
    }

    @Test func thePlayersSkipButtonServesWhenNoTimeIsRead() {
        let screen = Player.bar(times: [], extra: [
            Player.element("f", .button, "Avançar 10 segundos", 300, 420),
            Player.element("b", .button, "Voltar 10 segundos", 350, 420),
        ])
        #expect(resolver.resolve(.skip(seconds: 10), on: screen) == .actions([Player.press("f")]))
        #expect(resolver.resolve(.skip(seconds: -30), on: screen)
            == .actions([Player.press("b"), Player.press("b"), Player.press("b")]))
    }

    @Test func withoutTimesOrButtonsASkipIsNotGuessed() {
        #expect(resolver.resolve(.skip(seconds: 10), on: Player.bar(times: [])) == .notScreenResolvable)
        #expect(resolver.resolve(.skip(seconds: 10), on: Player.screen([])) == .notScreenResolvable)
    }

    @Test(arguments: ["media-next", "media-previous", "volume-up", "volume-down", "volume-mute"])
    func aSystemKeyTakesNoModifiersAndNeedsNoFocus(_ name: String) throws {
        #expect(try KeyCombo(key: name).targetsFrontApplication)
        #expect(Action(line: "press cmd+\(name)") == nil)
    }
}

private struct Catalog: FastPathApplicationResolving {
    func resolveApplication(named name: String) -> FastPathApplication? {
        TextNormalizer.normalize(name) == "notas" ? FastPathApplication(displayName: "Notas", bundleID: "com.apple.Notes") : nil
    }
    func resolveExactApplication(named name: String) -> FastPathApplication? { resolveApplication(named: name) }
    func isApplicationRunning(bundleID: String) -> Bool? { true }
}

@Suite("Player keys: routed with no model")
struct PlayerKeysRoutingTests {
    private func route(
        _ said: String, on snapshot: AccessibilitySnapshot?, playing: Bool? = nil
    ) async throws -> (actions: [Action]?, asked: Int, planned: Int) {
        let decider = FakeDecisionProvider(answers: [:])
        let writer = FakeGeneratorProvider(
            capabilities: [.textInput, .textGeneration, .streamingOutput],
            fallbackEvents: [.textDelta("done\n"), .finished(GenerationUsage(model: "fake", total: .zero))],
            canTurnThinkingOff: true)
        let engine = TurnRouterEngine(fastPath: FastPathEngine(appResolver: Catalog()), decisionProvider: decider,
                                      generator: writer, plannerSpeculationEnabled: false)
        let now = Date()
        var context = RouterSessionContext(sessionOpen: true, snapshotGeneration: 1)
        context.audioPlaying = playing
        let decision = try await engine.route(
            transcript: Transcript(id: UUID(), text: said, isFinal: true, locale: "pt-BR", startedAt: now,
                                   updatedAt: now, providerID: FastPathEngine.typedProviderID),
            snapshot: snapshot, screenImage: nil, screenImageFrameInPoints: nil, context: context, speculated: nil)
        if case let .planned(stream, _) = decision { for try await _ in stream {} }
        var actions: [Action]?
        if case let .steps(steps, _, .local) = decision { actions = steps.map(\.action) }
        return (actions, await decider.recordedRequests().count, writer.recordedRequests().count)
    }

    @Test(arguments: [
        ("próximo vídeo", "n"), ("dá pause no vídeo", "p"),
    ])
    func oneStepOnThePlayer(_ said: String, _ id: String) async throws {
        let outcome = try await route(said, on: Player.bar())
        #expect(outcome.actions == [Player.press(id)])
        #expect(outcome.asked == 0)
        #expect(outcome.planned == 0)
    }

    @Test func theAppOpensAndTheMusicPauses() async throws {
        let outcome = try await route("volta para o Notas e pausa a música", on: Player.screen([]), playing: true)
        #expect(outcome.actions?.count == 2)
        #expect(outcome.actions?.last == Player.key("media-play-pause"))
        #expect(outcome.planned == 0)
    }

    /// A call is not media: with nothing else playing the key, which would start something, is not pressed.
    @Test func theAppOpensAndNothingIsStartedWhenNothingPlays() async throws {
        let outcome = try await route("volta para o Notas e pausa a música", on: Player.screen([]), playing: false)
        #expect(outcome.actions?.count == 1)
    }

    @Test func aSkipThatTheScreenCannotCloseGoesToThePlanner() async throws {
        let outcome = try await route("pula 10 segundos", on: Player.screen([]))
        #expect(outcome.actions == nil)
        #expect(outcome.planned == 1)
    }

    /// The system is asked what is playing for these, or the pause key would be pressed blind, and start something.
    @Test(arguments: ["pausa a música", "volta para o Notas e pausa a música", "pausa o vídeo e volta para o Notas",
                      "dá play na música"])
    func whatIsPlayingIsAskedFor(_ said: String) {
        let now = Date()
        #expect(PlayerControls.playsOrPauses(Transcript(
            id: UUID(), text: said, isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now,
            providerID: FastPathEngine.typedProviderID)))
    }

    @Test(arguments: ["media-next", "volume-up", "volume-mute"])
    func theGateLetsASystemKeyThroughInATerminalToo(_ name: String) {
        let step = ActionStep(id: UUID(), action: Player.key(name), origin: .fastPath,
                              provenance: StepProvenance(referencedElementIDs: [], textFromScreen: false,
                                                         snapshotGeneration: 1))
        let terminal = AppRef(bundleID: "com.apple.Terminal", name: "Terminal", pid: 3)
        let context = SafetyContext(
            target: TargetContext(app: terminal, windowTitle: "zsh", isShellSurface: true), now: Date())
        let (level, reasons) = RiskClassifier.classify(step: step, context: context)
        #expect(level == .low)
        #expect(reasons.isEmpty)
    }
}
