import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesTestSupport
@testable import VersaillesRuntime

@Suite("The last request, kept to go on with")
struct RecentRequestTests {
    private let start = ContinuousClock.now
    private func after(_ seconds: Double) -> ContinuousClock.Instant { start.advanced(by: .milliseconds(Int(seconds * 1000))) }

    @Test func aLineIsKeptForTenSecondsAndNothingElseIs() {
        let recent = RecentRequest()
        #expect(recent.line(now: start) == nil)
        for line in ["scroll focused 0,-300", "skip 10", "volume 2", "track next media", "press cmd+z", TabCommands.switchedLine] {
            recent.note(line, at: start)
            #expect(recent.line(now: after(10)) == line)
            #expect(recent.line(now: after(10.001)) == nil)
            #expect(!recent.accepts(now: after(9)) { _ in false })
            #expect(recent.line(now: after(10.5)) == nil)
            // Taken in time, the words still find it when their request runs a moment later.
            #expect(recent.accepts(now: after(9.9)) { $0 == line })
            #expect(recent.line(now: after(11)) == line)
            #expect(recent.line(now: after(11.901)) == nil)
        }
        for line in ["click element:e1", "press enter", "press cmd+t"] {
            recent.note(line, at: start)
            #expect(recent.line(now: start) == nil, "\(line)")
        }
        recent.note("skip 10", at: start)
        recent.forget()
        #expect(recent.line(now: start) == nil)
    }

    @Test func aLateBarIsNotBelieved() {
        let recent = RecentRequest()
        func position(_ reading: Int, _ playing: Bool?, _ seconds: Double) -> Int {
            recent.mediaPosition(reading: reading, playing: playing, now: after(seconds))
        }
        #expect(position(60, false, 0) == 60)
        recent.note("skip 10", seek: .init(to: 70, before: [60]), at: start)
        #expect(position(60, false, 1) == 70)
        #expect(position(61, false, 1) == 70)
        #expect(position(60, true, 4) == 74, "it played meanwhile")
        #expect(position(60, nil, 4) == 70)
        #expect(position(73, true, 4) == 73, "the bar moved: it is right")
        #expect(position(200, false, 1) == 200, "the person moved it")
        #expect(position(60, false, 13) == 60, "too long ago")
        recent.note("skip 10", seek: .init(to: 80, before: [60]), at: after(2))
        #expect(position(60, false, 3) == 80)
        #expect(position(70, false, 3) == 80, "late by one seek of two")
        // Back 10 s, and 10 s of playing: the bar is right to be where it was.
        recent.forget()
        recent.note("skip -10", seek: .init(to: 50, before: [60]), at: start)
        #expect(position(60, true, 10) == 60)
        #expect(position(60, false, 10) == 50)
    }
}

/// From the words to the click on the bar, through the real grammar and router. Each request has a session of its own, as
/// in the open window after a call by name.
@Suite("One request after another on a player")
struct FollowUpSequenceTests {
    private struct Playback: MediaPlaybackProbing {
        var playing: Bool?
        func isAudioPlaying() async -> Bool? { playing }
        func isAnySoundPlaying() async -> Bool? { playing }
    }

    private static let app = AppRef(bundleID: "dev.test.browser", name: "Browser", pid: 3)

    /// A 5-minute video on a bar 1500 points wide that starts at x = 20: 5 points a second.
    private static func page(at second: Int) -> AccessibilitySnapshot {
        let bar = ScreenElement(id: ElementID(rawValue: "bar"), role: .slider, rawRole: "AXSlider", label: "Botão deslizante de busca",
                                value: String(second), frame: Rect(x: 20, y: 816, width: 1500, height: 5))
        let clock = ScreenElement(id: ElementID(rawValue: "clock"), role: .button, rawRole: "AXButton",
                                  label: "\(second / 60) Minutos \(second % 60) Segundos de 5 Minutos 0 Segundos",
                                  frame: Rect(x: 225, y: 828, width: 61, height: 37), actions: ["AXPress"])
        let window = ScreenElement(id: ElementID(rawValue: "window"), role: .window, rawRole: "AXWindow",
                                   frame: Rect(x: 0, y: 0, width: 1540, height: 900), app: app)
        return AccessibilitySnapshot(app: app, elements: [window, bar, clock], capturedAt: Date())
    }

    private final class Screen {
        let recent = RecentRequest(), time = ManualTimeSource()
        var bar = 60
        /// Whether the bar shows a seek by the time the next request reads it.
        var isLate = false
        var playing: Bool? = false

        /// Says `text` to a new session; where in the video it clicked, or the lines of what it did.
        func say(_ text: String, locale: String = "pt-BR", origin: RequestOrigin = .openMicrophone) async -> (seconds: [Int], lines: [String]) {
            let executor = FakeStepExecutor()
            let engine = TurnRouterEngine(fastPath: FastPathEngine())
            // The screen read again after the click shows the seek already, or still the position from before it.
            let (before, late) = (bar, isLate)
            let harness = LoopTestHarness(
                time: time, observer: FakeObserver(snapshot: FollowUpSequenceTests.page(at: bar), reobserveHandler: { action, _ in
                    var now = before
                    if !late, case let .click(.point(point), _, _) = action { now = Int(((point.x - 20) / 5).rounded()) }
                    return ObservationUpdate(snapshot: FollowUpSequenceTests.page(at: now))
                }),
                router: FakeTurnRouter(routeHandler: { try await engine.route(transcript: $0, context: $1) }),
                executor: executor, mediaPlayback: Playback(playing: playing), recentRequest: recent)
            let now = Date()
            await harness.coordinator.runTurn(transcript: Transcript(
                id: UUID(), text: text, isFinal: true, locale: locale, startedAt: now, updatedAt: now, providerID: "apple-speech", origin: origin))
            let actions = await executor.executedSteps.map(\.action)
            let seconds = actions.compactMap { action -> Int? in
                guard case let .click(.point(point), _, _) = action else { return nil }
                return Int(((point.x - 20) / 5).rounded())
            }
            if !isLate, let last = seconds.last { bar = last }
            return (seconds, actions.compactMap { try? $0.line })
        }
    }

    @Test(arguments: [false, true])
    func theWholeSequenceAddsUp(isLate: Bool) async {
        let screen = Screen()
        screen.isLate = isLate
        for (said, second) in [("avança 10 segundos", 70), ("mais 10 segundos", 80), ("mais 10", 90), ("volta 5", 85), ("de novo", 80)] {
            #expect(await screen.say(said).seconds == [second], "\(said)")
            screen.time.advance(by: .seconds(2))
        }
    }

    @Test(arguments: [false, true])
    func theSameInEnglish(isLate: Bool) async {
        let screen = Screen()
        screen.isLate = isLate
        for (said, second) in [("skip 10 seconds", 70), ("another 10 seconds", 80), ("10 more", 90), ("go back 5", 85), ("one more time", 80)] {
            #expect(await screen.say(said, locale: "en-US").seconds == [second], "\(said)")
            screen.time.advance(by: .seconds(2))
        }
    }

    @Test func whatItPlayedMeanwhileCounts() async {
        let screen = Screen()
        screen.isLate = true
        screen.playing = true
        #expect(await screen.say("avança 10 segundos").seconds == [70])
        screen.time.advance(by: .seconds(4))
        #expect(await screen.say("mais 10").seconds == [84])
    }

    @Test func aTimeGoneToIsWhereTheNextStarts() async {
        let screen = Screen()
        screen.isLate = true
        #expect(await screen.say("vai para 2:00").seconds == [120])
        #expect(await screen.say("mais 10 segundos").seconds == [130])
    }

    @Test func itEndsWithTimeAndWithTheWindow() async {
        let screen = Screen()
        #expect(await screen.say("avança 10 segundos").seconds == [70])
        screen.time.advance(by: .seconds(11))
        #expect(await screen.say("mais 10").lines.isEmpty)
        #expect(await screen.say("avança 10 segundos").seconds == [80])
        screen.recent.forget()
        #expect(await screen.say("de novo").lines.isEmpty)
    }

    @Test(arguments: [("aumenta o volume", "mais um pouco"), ("abaixa um pouco o volume", "de novo"), ("aumenta o zoom", "mais"), ("desfaz", "mais uma vez"),
                      ("próxima música", "mais uma"), ("rola pra baixo", "outra vez"), ("próxima aba", "de novo")])
    func theRestIsDoneOnceMore(_ request: String, _ again: String) async {
        let screen = Screen()
        let first = await screen.say(request).lines
        #expect(!first.isEmpty)
        #expect(await screen.say(again).lines == first)
        #expect(await screen.say(again).lines == first, "and once more")
    }

    @Test func somethingElseInBetweenEndsIt() async {
        let screen = Screen()
        _ = await screen.say("avança 10 segundos")
        #expect(await screen.say("nova aba", origin: .shortcut).lines == ["press cmd+t"])
        #expect(screen.recent.line(now: screen.time.source.now()) == nil)
        #expect(await screen.say("de novo").lines.isEmpty)
    }
}
