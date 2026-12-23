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
@Suite("Continuous scroll: stop and change of direction by voice", .timeLimit(.minutes(5)))
struct ContinuousDirectionTests {
    static let down = ContinuousActionRequest(intent: .scrollContinuously(up: false))!

    // MARK: - What the stop-only microphone reads

    @Test("stop words, as said and as the recognizer writes them, stop")
    func stopWords() {
        for text in ["pare", "para", "chega", "pari", "parem", "paro", "pari pari", "Pare!", "ok pode parar",
                     "rolando rolando pare", "stop", "please stop", "agora role para cima pari"] {
            #expect(ContinuousCommandSpotter.command(in: text) == .stop, "\(text)")
        }
    }

    @Test("a stop that names the scroll, its direction or the page stops", arguments: [
        "Para de descer.", "Pare de descer", "Chega de descer", "chega de rolar", "para de rolar pra baixo",
        "para de subir", "para a página", "para a rolagem", "para essa tela", "para o vídeo", "pode parar de rolar",
        "Stop scrolling down", "stop going up", "please stop scrolling", "don't stop", "não desce mais",
        "don't scroll down anymore", "hold on",
    ])
    func stopWithMoreWords(_ text: String) {
        #expect(ContinuousCommandSpotter.command(in: text) == .stop)
        #expect(ContinuousCommandSpotter.command(in: text, isFinal: true) == .stop)
    }

    @Test("'para' after a full stop, with no verb of motion, or after a direction already said is a stop", arguments: [
        "Continua. Para.", "Volta. Para.", "continua para a rolagem", "vai para de descer", "agora para",
        "role para cima para", "Role para cima. Para", "vai para o fim para", "para. Baixo", "para cima… pare",
    ])
    func paraInDoubt(_ text: String) {
        #expect(ContinuousCommandSpotter.command(in: text) == .stop)
    }

    @Test("a 'para' at the end of what was said is a stop once no more words are coming", arguments: [
        "continua para", "role para", "vai para", "desce para",
    ])
    func paraAtTheEnd(_ text: String) {
        #expect(ContinuousCommandSpotter.reading(of: text) == .unfinished)
        #expect(ContinuousCommandSpotter.command(in: text, isFinal: true) == .stop)
    }

    @Test("'para cima' and 'para baixo' with no verb are a direction, also after a full stop", arguments: [
        ("para cima", true), ("pra cima", true), ("agora para cima", true), ("Role para baixo. Para cima.", true),
        ("para baixo", false), ("pra baixo", false), ("agora pra baixo", false), ("Role para cima. Para baixo.", false),
    ])
    func directionWithNoVerb(_ text: String, _ up: Bool) {
        #expect(ContinuousCommandSpotter.command(in: text) == .direction(up: up))
        #expect(ContinuousCommandSpotter.command(in: text, isFinal: true) == .direction(up: up))
    }

    @Test("the top and the end of the page, after a verb of motion, are up and down", arguments: [
        ("volta para o topo", true), ("vai para o início", true), ("volta pro começo", true), ("go to the top", true),
        ("vai para o fim", false), ("vai para o fim da página", false), ("vai pro final", false),
        ("scroll to the bottom", false),
    ])
    func places(_ text: String, _ up: Bool) {
        // Word by word, as the recognizer writes: nothing on the way there stops or goes the other way.
        let words = text.split(separator: " ")
        for count in 1...words.count {
            let soFar = words.prefix(count).joined(separator: " ")
            let command = ContinuousCommandSpotter.command(in: soFar)
            #expect(command == nil || command == .direction(up: up), "\(soFar)")
        }
        #expect(ContinuousCommandSpotter.command(in: text, isFinal: true) == .direction(up: up))
    }

    @Test("a place does not turn a direction already said, and with no verb of motion it is nothing")
    func placesThatSayNothing() {
        #expect(ContinuousCommandSpotter.command(in: "sobe até o fim") == .direction(up: true))
        #expect(ContinuousCommandSpotter.command(in: "rola para baixo desde o início") == .direction(up: false))
        for text in ["o fim do texto", "no início", "vai para a esquerda"] {
            #expect(ContinuousCommandSpotter.command(in: text) == nil, "\(text)")
        }
    }

    @Test("a direction turns the scroll; 'para cima' is a direction, not 'para'")
    func directions() {
        for text in ["agora role para cima", "role pra cima", "sobe", "sobe a página", "scroll up", "agora sobe",
                     "volta para cima", "role a página para cima", "continua para cima"] {
            #expect(ContinuousCommandSpotter.command(in: text) == .direction(up: true), "\(text)")
        }
        for text in ["role para baixo", "desce", "desce para baixo", "vai pra baixo", "agora desce de novo",
                     "scroll down", "keep scrolling down", "Role para cima. Agora desce."] {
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
            let deadline = ContinuousClock.now.advanced(by: SignalWait.limit)
            while !(await condition()), ContinuousClock.now < deadline {
                if time.sleeperCount >= 1 { time.advanceToNextWake() } else { await Task.yield() }
            }
        }
        await pump { await log.actions.count >= 2 }
        heard.yield(.direction(up: true))
        // With time standing still: moving it while the direction is on its way could run the loop out of its 60 s.
        #expect(await SignalWait.poll { turnedUp.value == true })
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
