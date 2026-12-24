import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime
@testable import VersaillesMac

/// The real `NextOpening`, panel, model and gate, with the app's few lines around them, under random events and waits.
@Suite("What opens after this pill", .timeLimit(.minutes(3))) @MainActor
struct NextOpeningTests {
    actor Voice: InvocationVoiceControlling {
        nonisolated let events: AsyncStream<VoiceEvent>
        private let continuation: AsyncStream<VoiceEvent>.Continuation
        nonisolated let errors = AsyncStream<VersaillesError> { _ in }
        nonisolated let level = AsyncStream<Float> { _ in }
        private var starts = 0, stops = 0
        let fails: Bool
        init(fails: Bool) { self.fails = fails; (events, continuation) = AsyncStream.makeStream(of: VoiceEvent.self) }
        func startListening(locale: String, format: AudioFormat) async throws { if fails { throw CocoaError(.featureUnsupported) }; starts += 1 }
        func stopListening() async { stops += 1 }
        func finishUtterance() async {
            let now = Date()
            continuation.yield(.transcript(Transcript(id: UUID(), text: "abre o Safari", isFinal: true, locale: "pt-BR", startedAt: now, updatedAt: now, providerID: "t")))
            continuation.yield(.endpointReached)
        }
        var isListeningNow: Bool { starts > stops }
    }
    actor Turns: InvocationTurnCoordinating {
        func runTurn(transcript: Transcript) async { try? await Task.sleep(for: .milliseconds(3)) }
        func interrupt() async {}
    }
    final class Session {}

    @MainActor final class App {
        var random: SystemlessRandom
        let model = InvocationPanelModel(), gate = InvocationGate()
        var invocation: InvocationPanelController?, session: Session?, stopping: Session?
        var escaping = false, writtenAtTheEnd = false
        private(set) lazy var opening = NextOpening(invocation: { [weak self] in self?.invocation }, session: { [weak self] in self?.session })
        var clock = ContinuousClock.now, isDown = false
        var opened = 0, asked = 0, ghosts = 0, lostTexts = 0, log: [String] = [], failing = false, pending = 0, slow: Bool
        /// The listening for the name gave the app a call, and hears nothing until a pill opens or the call is given up.
        var isBusyWithACall = false, calls = 0
        init(seed: UInt64, slow: Bool) { random = SystemlessRandom(state: seed &* 0x9E37_79B9_7F4A_7C15 | 1); self.slow = slow }
        func nap(_ most: Int) async { try? await Task.sleep(for: .microseconds(Int.random(in: 0...max(1, most * 1_000), using: &random))) }
        var invoking: Bool { invocation?.isActive == true || gate.isPreparing }

        func press() {
            guard !isDown else { return }
            isDown = true
            let over = invocation?.isActive == true && model.listensInstead && !opening.replacesTyping
            let action = opening.hold.press(at: clock, canHold: !invoking || over, tapCloses: over, canAnswer: false, requestWaits: invocation?.isWaitingForWords == true)
            log.append("press over=\(over) -> \(action)")
            if action == .open { asked += 1; if over { listenInstead(hold: true) } else { toggle(hold: true) } } else { invocation?.pressedWhileWaiting() }
        }
        func release(after ms: Int) {
            guard isDown else { return }
            isDown = false; clock += .milliseconds(ms)
            let action = opening.hold.release(at: clock)
            log.append("release \(ms) -> \(action)")
            switch action {
            case .passThrough: asked += 1; toggle()
            case let .end(release): invocation?.endHold(release)
            case .cancel: invocation?.cancel()
            default: break
            }
        }
        /// "Versailles, abre o Safari", with the typing field open.
        func call() {
            guard !isBusyWithACall, invocation?.isActive == true, !opening.replacesTyping,
                  model.givesWay(to: WakeActivation(source: .wakePhrase, phrase: "Versailles", request: "abre o Safari"), isAnswer: { _ in false })
            else { return }
            asked += 1; calls += 1; isBusyWithACall = true
            log.append("called")
            listenInstead(called: true)
        }
        func toggle(hold holds: Bool = false) {
            if let invocation, invocation.isActive { log.append("closes the open one"); invocation.shortcutPressed(); return }
            guard let ticket = gate.begin() else { if holds { opening.hold.closed() }; return }
            opening.begins(held: holds)
            isBusyWithACall = false
            model.offerTalk(hint: "x", talk: { [weak self] in self?.asked += 1; self?.log.append("microphone clicked"); self?.listenInstead() })
            if asked == 0 { ghosts += 1; log.append("OPENED ON ITS OWN") }
            asked = 0
            pending += 1
            Task { [self] in
                defer { pending -= 1; gate.finish(ticket) }
                await nap(4)
                let current = Session(), fails = failing
                let controller = InvocationPanelController(
                    model: model, voice: Voice(fails: fails), coordinator: Turns(), idleTimeout: UnexercisedClocks.idleTimeout, failureHold: .milliseconds(6),
                    watchdogSleep: UnexercisedClocks.watchdogSleep, present: {},
                    dismiss: { [weak self] in
                        guard let self else { return }
                        // Escape loses the text because the person asked; closing for the microphone must not.
                        if opening.replacesTyping, !escaping, writtenAtTheEnd { lostTexts += 1; log.append("LOST THE TEXT") }
                        opening.pillClosed()
                        Task { await self.finish(current) }
                    }, announce: { _ in }, presentForVoice: {})
                guard gate.isCurrent(ticket), invocation?.isActive != true else { if holds { opening.hold.closed() }; return }
                invocation = controller; session = current; opened += 1
                controller.open(mode: .unified, hold: holds)
                log.append("opened hold=\(holds)")
                if holds {
                    switch opening.hold.opened() {
                    case let .end(release): controller.endHold(release)
                    case .cancel: controller.cancel()
                    default: break
                    }
                }
            }
        }
        func listenInstead(hold holds: Bool = false, called: Bool = false) {
            let listen: @MainActor () -> Void = { [self] in
                if called, invoking { isBusyWithACall = false; log.append("call given up") } else { toggle(hold: holds) }
            }
            opening.replaceTyping(
                held: holds, hasText: { [model] in !model.draft.isEmpty },
                releaseFocus: { [self] in
                    pending += 1
                    await nap(4)
                    pending -= 1
                    // Read here: a pill that closes has emptied its field.
                    writtenAtTheEnd = !model.draft.isEmpty
                },
                typeAgain: { [self] in log.append("types again") },
                gaveUp: { [self] in if called { opening.onceIdle(listen) } },
                listen: listen)
        }
        func finish(_ current: Session) async {
            guard session === current, stopping !== current else { return }
            stopping = current
            defer { if stopping === current { stopping = nil } }
            await nap(slow ? 12 : 3)
            guard session === current else { return }
            if invocation?.isShowingFailure == true {
                opening.endedShowingFailure()
                invocation?.sessionStopped()
                return
            }
            session = nil; invocation = nil
            opening.ended(current)
        }
        /// Everything let go and closed: the next hold must listen.
        func isAlive() async -> String? {
            release(after: 100)
            for _ in 0..<400 {
                if invocation?.isActive == true { invocation?.cancel() }
                if pending == 0, session == nil, !invoking { break }
                try? await Task.sleep(for: .milliseconds(1))
            }
            if session != nil || invoking { return "stuck: session=\(session != nil) invoking=\(invoking) replaces=\(opening.replacesTyping)" }
            if opening.replacesTyping { return "still replacing" }
            if isBusyWithACall { return "a call neither opened nor was given up" }
            failing = false
            asked = 0
            press()
            for _ in 0..<100 where invocation?.isHolding != true { try? await Task.sleep(for: .milliseconds(1)) }
            let works = invocation?.isHolding == true
            release(after: 50); invocation?.cancel()
            return works ? nil : "dead shortcut"
        }
    }
    struct SystemlessRandom: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 { state ^= state << 13; state ^= state >> 7; state ^= state << 17; return state }
    }

    /// Random sequences of each run, all on the main actor beside the rest of the suite.
    private static let sequences = 150

    @Test(arguments: [false, true]) func nothingOpensOnItsOwnAndNoTextIsLost(slow: Bool) async {
        var broken: [String: (Int, UInt64, [String])] = [:], openings = 0, calls = 0
        func note(_ kind: String, _ seed: UInt64, _ log: [String]) { broken[kind] = ((broken[kind]?.0 ?? 0) + 1, broken[kind]?.1 ?? seed, broken[kind]?.2 ?? log) }
        do {
            var all: [Task<Void, Never>] = []
            for seed in UInt64(1)...UInt64(Self.sequences) {
                all.append(Task { @MainActor in
                    let app = App(seed: seed, slow: slow)
                    for _ in 0..<40 {
                        switch Int.random(in: 0..<14, using: &app.random) {
                        case 0...2: app.press()
                        case 3, 4: app.release(after: 100)
                        case 5, 6: app.release(after: 900)
                        case 7: if app.model.phase == .typing { app.model.draft = "oi" ; app.log.append("types") }
                        case 8: app.log.append("esc"); app.escaping = true; app.invocation?.cancel(); app.escaping = false
                        case 9: app.model.talk()
                        case 10: if app.model.phase == .typing { app.model.draft = "" }
                        case 11, 12: app.call()
                        default: app.failing.toggle()
                        }
                        await app.nap(5)
                    }
                    let log = app.log
                    if app.ghosts > 0 { note("opened on its own", seed, log) }
                    if app.lostTexts > 0 { note("text lost", seed, log) }
                    if let problem = await app.isAlive() { note(problem, seed, log) }
                    openings += app.opened
                    calls += app.calls
                })
            }
            for one in all { await one.value }
        }
        #expect(openings > Self.sequences * 5 / 3, "the sequences do open pills")
        #expect(calls > Self.sequences / 10, "and call over the typing field")
        for (kind, value) in broken {
            let at = value.2.lastIndex { $0 == "OPENED ON ITS OWN" || $0 == "LOST THE TEXT" } ?? value.2.count - 1
            Issue.record("\(kind): \(value.0) of \(Self.sequences), seed \(value.1): \(value.2[max(0, at - 9)...max(0, at)].joined(separator: " | "))")
        }
    }

    // MARK: One rule at a time

    private final class Ending {}

    @Test func aNewPillEmptiesWhatWaited() {
        let session = Ending()
        let opening = NextOpening(invocation: { nil }, session: { session })
        var opened = 0
        opening.onceIdle { opened += 1 }
        opening.begins(held: true)
        opening.ended(session)
        #expect(opened == 0)
    }

    @Test func whatWaitsForOneSessionDoesNotOpenAfterAnother() {
        let first = Ending(), second = Ending()
        let opening = NextOpening(invocation: { nil }, session: { first })
        var opened = 0
        opening.onceIdle { opened += 1 }
        opening.ended(second)
        opening.ended(first)
        #expect(opened == 0)
        opening.onceIdle { opened += 1 }
        opening.ended(first)
        opening.ended(first)
        #expect(opened == 1, "once, when its own session ends")
    }

    @Test(arguments: [false, true]) func withTextInTheFieldItStays(writtenWhileTheFocusLeaves: Bool) async {
        let app = App(seed: 7, slow: false)
        app.toggle()
        await waitWhile(every: .milliseconds(1)) { app.invocation?.isActive != true }
        app.invocation?.endHold(.tap)
        app.invocation?.keyPressed()
        var text = !writtenWhileTheFocusLeaves, leaves = 0, back = 0, listens = 0, gaveUp = 0
        app.opening.replaceTyping(held: false, hasText: { text }, releaseFocus: { leaves += 1; text = true },
                                  typeAgain: { back += 1 }, gaveUp: { gaveUp += 1 }, listen: { listens += 1 })
        #expect(app.opening.replacesTyping)
        await waitWhile(every: .milliseconds(1)) { app.opening.replacesTyping }
        #expect(app.invocation?.isActive == true && listens == 0 && gaveUp == 1)
        #expect(leaves == (writtenWhileTheFocusLeaves ? 1 : 0) && back == leaves, "a field that was hidden comes back")
        app.invocation?.cancel()
    }

    /// Whoever was told that something opens hears that it does not, but for the new pill that empties the place by itself.
    @Test(arguments: [false, true]) func aFailureInThePlaceOfTheFieldSaysThatNothingOpens(another: Bool) async {
        let app = App(seed: 9, slow: false)
        app.toggle()
        await waitWhile(every: .milliseconds(1)) { app.invocation?.isActive != true }
        app.invocation?.endHold(.tap)
        app.invocation?.keyPressed()
        var gaveUp = 0, listens = 0
        app.opening.replaceTyping(held: false, hasText: { false }, releaseFocus: {
            if another { app.opening.begins(held: false) } else { app.opening.endedShowingFailure() }
        }, typeAgain: {}, gaveUp: { gaveUp += 1 }, listen: { listens += 1 })
        await waitWhile(every: .milliseconds(1)) { app.opening.replacesTyping }
        await app.nap(5)
        #expect(gaveUp == (another ? 0 : 1) && listens == 0)
        app.invocation?.cancel()
    }

    /// The button of the setup's test left "Pode falar" over the last page.
    @Test func theFinalTestIsNotARequest() {
        #expect(!OpenWindowAfter.follows(madeRequest: true, isTest: true))
        #expect(OpenWindowAfter.follows(madeRequest: true, isTest: false))
        #expect(!OpenWindowAfter.follows(madeRequest: false, isTest: false))
        #expect(!OpenWindowAfter.follows(madeRequest: true, isTest: false, endedByThePerson: true))
    }
}
