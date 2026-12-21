import Foundation
import Testing
import VersaillesCore
@testable import VersaillesRuntime

/// Records the action of every step the loop runs.
private actor StepLog {
    private(set) var actions: [Action] = []
    func run(_ action: Action) -> ContinuousStepOutcome {
        actions.append(action)
        return .done(screenChanged: true)
    }
}

/// While a continuous scroll runs, "pare/para/chega" stops it and "role para cima/sobe" turns it round
/// (voice test of 21/12/2026, 15h27: "agora role para cima" and "pari" did nothing).
@Suite("Continuous scroll: stop and change of direction by voice")
struct ContinuousDirectionTests {
    static let down = ContinuousActionRequest(intent: .scrollContinuously(up: false))!

    // MARK: - What the stop-only microphone reads

    @Test("stop words, as said and as the recognizer writes them, stop")
    func stopWords() {
        for text in ["pare", "para", "chega", "pari", "pari pari", "Pare!", "ok pode parar", "stop",
                     "agora role para cima pari"] {
            #expect(ContinuousCommandSpotter.command(in: text) == .stop, "\(text)")
        }
    }

    @Test("a direction turns the scroll; 'para cima' is a direction, not 'para'")
    func directions() {
        for text in ["agora role para cima", "role pra cima", "sobe", "sobe a página", "scroll up", "agora sobe"] {
            #expect(ContinuousCommandSpotter.command(in: text) == .direction(up: true), "\(text)")
        }
        for text in ["role para baixo", "desce", "agora desce de novo", "scroll down"] {
            #expect(ContinuousCommandSpotter.command(in: text) == .direction(up: false), "\(text)")
        }
    }

    @Test("a 'para' still being said after a scroll verb waits for the next word; other speech is nothing")
    func waitsAndIgnores() {
        for text in ["agora role para", "rola pra", "", "continua rolando", "mais", "abre o terminal"] {
            #expect(ContinuousCommandSpotter.command(in: text) == nil, "\(text)")
        }
    }

    // MARK: - The loop

    @Test("a direction heard turns the next steps; a stop then ends the loop")
    func turnThenStop() async {
        let time = ManualTimeSource()
        let runner = ContinuousActionRunner(clock: time.source)
        let log = StepLog()
        let (commands, heard) = AsyncStream.makeStream(of: ContinuousVoiceCommand.self)
        let turnedUp = TurnedFlag()
        let loop = Task {
            await runner.run(Self.down, step: { await log.run($0) }, commands: commands,
                             turned: { turnedUp.set($0) })
        }
        func pump(until condition: @Sendable () async -> Bool) async {
            let deadline = ContinuousClock.now.advanced(by: .seconds(20))
            while !(await condition()), ContinuousClock.now < deadline {
                if time.sleeperCount >= 1 { time.advanceToNextWake() } else { await Task.yield() }
            }
        }
        await pump { await log.actions.count >= 2 }
        heard.yield(.direction(up: true))
        await pump { turnedUp.value == true }
        let turnedAt = await log.actions.count
        await pump { await log.actions.count >= turnedAt + 2 }
        heard.yield(.stop)
        let reason = await loop.value
        #expect(reason == .stopPhrase)
        let actions = await log.actions
        #expect(actions.first == .scroll(target: .focused, dx: 0, dy: -300))
        #expect(actions.last == .scroll(target: .focused, dx: 0, dy: 300))
        // Down, then only up: never back down without being told.
        let firstUp = actions.firstIndex(of: .scroll(target: .focused, dx: 0, dy: 300)) ?? actions.endIndex
        #expect(actions[firstUp...].allSatisfy { $0 == .scroll(target: .focused, dx: 0, dy: 300) })
        heard.finish()
    }

    @Test("turning a scroll keeps its size and target; a step that is not a scroll has no direction")
    func turned() {
        #expect(Self.down.turned(up: true) == .scroll(target: .focused, dx: 0, dy: 300))
        #expect(Self.down.turned(up: false) == .scroll(target: .focused, dx: 0, dy: -300))
        let wait = ContinuousActionRequest(action: .wait(milliseconds: 10))
        #expect(wait.turned(up: true) == nil)
    }
}

private final class TurnedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var up: Bool?
    var value: Bool? { lock.withLock { up } }
    func set(_ value: Bool) { lock.withLock { up = value } }
}
