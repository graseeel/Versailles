import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Counts the steps a test loop runs and answers each with what the test scripted.
private actor StepScript {
    private var outcomes: [ContinuousStepOutcome]
    private let fallback: ContinuousStepOutcome
    private(set) var count = 0

    init(_ outcomes: [ContinuousStepOutcome] = [], then fallback: ContinuousStepOutcome = .done(screenChanged: true)) {
        self.outcomes = outcomes
        self.fallback = fallback
    }

    func next() -> ContinuousStepOutcome {
        count += 1
        return outcomes.isEmpty ? fallback : outcomes.removeFirst()
    }
}

@Suite("ContinuousActionRunner: when the loop ends", .timeLimit(.minutes(5)))
struct ContinuousActionRunnerTests {
    static let request = ContinuousActionRequest(action: .scroll(target: .focused, dx: 0, dy: 300))

    /// Runs the loop on manual time, moving time only while the loop sleeps between steps.
    static func run(
        _ request: ContinuousActionRequest = request,
        script: StepScriptHandle,
        stopHeard: AsyncStream<Void> = AsyncStream { $0.finish() },
        time: ManualTimeSource = ManualTimeSource(),
        until condition: (@Sendable () async -> Bool)? = nil,
        then action: (@Sendable () -> Void)? = nil
    ) async -> (ContinuousStopReason, Duration) {
        let runner = ContinuousActionRunner(clock: time.source)
        let loop = Task { await runner.run(request, step: { await script.script.next() }, stopHeard: stopHeard) }
        let done = DoneFlag()
        let watcher = Task {
            let reason = await loop.value
            done.set()
            return reason
        }
        var fired = false
        // No real deadline: giving up here would leave the loop asleep on manual time for ever. Only the suite's
        // time limit cancels this wait, and the loop is then cancelled too, so the test fails instead of hanging.
        while !done.isSet, !Task.isCancelled {
            if !fired, let condition, await condition() {
                fired = true
                action?()
                continue
            }
            // What was done ends the loop by itself: moving time on would let steps run before it is heard.
            if !fired, time.sleeperCount >= 1 { time.advanceToNextWake() } else { await Task.yield() }
        }
        if !done.isSet { loop.cancel() }
        return (await watcher.value, time.elapsed)
    }

    @Test("a stop phrase ends the loop and no step runs after it")
    func stopPhraseEndsTheLoop() async {
        let script = StepScriptHandle(StepScript())
        let (stream, heard) = AsyncStream.makeStream(of: Void.self)
        let (reason, _) = await Self.run(script: script, stopHeard: stream,
                                         until: { await script.script.count >= 3 }, then: { heard.yield(()) })
        #expect(reason == .stopPhrase)
        let steps = await script.script.count
        #expect(steps >= 3 && steps <= 4)
    }

    @Test("two steps that leave the screen as it was end the loop (end of the page)")
    func unchangedScreenEndsTheLoop() async {
        let script = StepScriptHandle(StepScript([
            .done(screenChanged: true), .done(screenChanged: false), .done(screenChanged: true),
            .done(screenChanged: false), .done(screenChanged: false),
        ]))
        let (reason, _) = await Self.run(script: script)
        #expect(reason == .endOfContent)
        #expect(await script.script.count == 5)
    }

    @Test("commands that end while somebody listened end the loop; with no microphone from the start they do not",
          arguments: [(true, ContinuousStopReason.listeningLost), (false, .timeLimit)])
    func endOfCommands(_ listening: Bool, _ expected: ContinuousStopReason) async {
        let time = ManualTimeSource()
        let runner = ContinuousActionRunner(clock: time.source)
        let done = DoneFlag()
        let loop = Task {
            let reason = await runner.run(Self.request, step: { _ in .done(screenChanged: true) },
                                          commands: AsyncStream { $0.finish() }, listening: listening)
            done.set()
            return reason
        }
        while !done.isSet, !Task.isCancelled {
            if !time.advanceToNextWake() { await Task.yield() }
        }
        if !done.isSet { loop.cancel() }
        #expect(await loop.value == expected)
    }

    @Test("the loop never runs past 60 s, whatever it is asked")
    func timeLimitEndsTheLoop() async {
        let long = ContinuousActionRequest(action: Self.request.action, timeLimit: .seconds(600))
        #expect(long.timeLimit == .seconds(60))
        let script = StepScriptHandle(StepScript())
        let (reason, elapsed) = await Self.run(long, script: script)
        #expect(reason == .timeLimit)
        #expect(elapsed == .seconds(60))
        // One step every 0.5 s for 60 s.
        #expect(await script.script.count == 120)
    }

    @Test("a step that did not run ends the loop and is never retried")
    func failedStepEndsTheLoop() async {
        let script = StepScriptHandle(StepScript([.done(screenChanged: true), .stopped]))
        let (reason, _) = await Self.run(script: script)
        #expect(reason == .stepFailed)
        #expect(await script.script.count == 2)
    }

    @Test("cancelling the task (Esc, mouse, keyboard) ends the loop as interrupted")
    func cancellationInterrupts() async {
        let time = ManualTimeSource()
        let script = StepScriptHandle(StepScript())
        let runner = ContinuousActionRunner(clock: time.source)
        let (stream, heard) = AsyncStream.makeStream(of: Void.self)
        let loop = Task {
            await runner.run(Self.request, step: { await script.script.next() }, stopHeard: stream)
        }
        while await script.script.count < 2, !Task.isCancelled {
            if time.sleeperCount >= 1 { time.advanceToNextWake() } else { await Task.yield() }
        }
        loop.cancel()
        #expect(await loop.value == .interrupted)
        heard.finish()
    }

    @Test("only the continuous scroll intent asks for a loop, 300 pt a step in its direction")
    func requestFromIntent() {
        let down = ContinuousActionRequest(intent: .scrollContinuously(up: false))
        let up = ContinuousActionRequest(intent: .scrollContinuously(up: true))
        #expect(down?.action == .scroll(target: .focused, dx: 0, dy: -300))
        #expect(up?.action == .scroll(target: .focused, dx: 0, dy: 300))
        #expect(down?.stepInterval == .milliseconds(500))
        #expect(down?.timeLimit == .seconds(60))
        #expect(down?.unchangedStepsToStop == 2)
        #expect(ContinuousActionRequest(intent: .fullScreen(enter: true)) == nil)
        #expect(ContinuousActionRequest(intent: .media(.pause)) == nil)
        #expect(ContinuousActionRequest(intent: .leaveMedia) == nil)
    }

    @Test("the pill says what is going on, in the system's language")
    func pillWords() {
        #expect(SpokenMessages.continuousScrolling(preferredLanguages: ["pt-BR"]) == "Rolando… diga pare")
        #expect(SpokenMessages.continuousScrolling(preferredLanguages: ["en-US"]) == "Scrolling… say stop")
        #expect(SpokenMessages.continuousScrollingUnheard(preferredLanguages: ["pt-BR"])
            == "Rolando… aperte Esc para parar")
        #expect(SpokenMessages.continuousScrollingUnheard(preferredLanguages: ["en-US"])
            == "Scrolling… press Esc to stop")
    }
}

/// Holds the script so a `@Sendable` closure can reach it.
struct StepScriptHandle: Sendable {
    fileprivate let script: StepScript
    fileprivate init(_ script: StepScript) { self.script = script }
}

private final class DoneFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

@Suite("ContinuousScreenChange and ScrollFollowUp")
struct ContinuousScreenChangeTests {
    static func update(_ label: String, y: Double = 0, ratio: Double? = nil) -> ObservationUpdate {
        var element = ContinuousTestPages.row(at: 0)
        element.label = label
        element.frame = Rect(origin: Point(x: 0, y: y), size: Size(width: 400, height: 20))
        return ObservationUpdate(snapshot: LoopTestFixtures.snapshot(elements: [element]), changeRatio: ratio)
    }

    @Test("the same page read twice is no change, even with new element ids and capture times")
    func samePageIsNoChange() {
        var again = Self.update("Linha")
        again.snapshot.elements[0].id = ElementID(rawValue: "other")
        again.snapshot.capturedAt = Date().addingTimeInterval(5)
        #expect(!ContinuousScreenChange.changed(before: Self.update("Linha"), after: again))
    }

    @Test("moved or new content is a change; the image's own ratio wins when there is one; unknown is a change")
    func changes() {
        #expect(ContinuousScreenChange.changed(before: Self.update("Linha"), after: Self.update("Linha", y: -300)))
        #expect(ContinuousScreenChange.changed(before: Self.update("Linha"), after: Self.update("Outra")))
        #expect(!ContinuousScreenChange.changed(before: Self.update("Linha"), after: Self.update("Outra", ratio: 0)))
        #expect(ContinuousScreenChange.changed(before: Self.update("Linha"), after: Self.update("Linha", ratio: 0.2)))
        #expect(ContinuousScreenChange.changed(before: nil, after: Self.update("Linha")))
        #expect(ContinuousScreenChange.changed(before: Self.update("Linha"), after: nil))
    }

    @Test("a scroll line is kept for 10 s, and nothing else is")
    func followUpWindow() {
        let start = ContinuousClock.now
        let line = "scroll focused 0,-300"
        #expect(ScrollFollowUp.line(line, scrolledAt: start, now: start.advanced(by: .seconds(10))) == line)
        #expect(ScrollFollowUp.line(line, scrolledAt: start, now: start.advanced(by: .milliseconds(10_001))) == nil)
        #expect(ScrollFollowUp.line("click e1", scrolledAt: start, now: start) == nil)
        #expect(ScrollFollowUp.line(nil, scrolledAt: start, now: start) == nil)
        #expect(ScrollFollowUp.line(line, scrolledAt: nil, now: start) == nil)
    }
}
