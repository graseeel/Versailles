import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// Who hears the person and shows what is done, for `InvocationLiveSpeech`: the panel of the Mac, the session's own voice on
/// Windows. Nothing here has an answer of its own, so nothing is left out in silence.
@MainActor
protocol InvocationLiveSpeechHost: AnyObject {
    /// What is being said may run before its end: the shortcut is held, or a conversation is open.
    var actsOnPartials: Bool { get }
    /// No key is held: only this computer's own commands run before the final (`InvocationLiveSpeech.localClausesOnly`).
    var isConversing: Bool { get }
    /// How long the final was, for the log.
    var finalCharacters: Int { get }

    /// By what the microphone said of words heard over sound.
    func isRequestOverSound(_ transcript: Transcript) -> Bool
    /// What is about to run, or waits for the end of the speech.
    func show(_ detail: String)
    /// A request is about to run, `early` before the person stopped talking: the screen is given back to it when it has to be.
    func makeWay(early: Bool) async
    /// It is over, and what it did not say itself is told next.
    func turnEnded()
    /// The session took an early clause for nobody's request.
    func clauseIgnored()
    func clauseEnded(_ request: LiveSpeechRequest)
    /// "Para" in the middle of the speech, on its way to the session.
    func stopSaid()
    /// The final asks for nothing that did not run already.
    func nothingLeftToRun()
    /// The final changed what already ran.
    func corrected(_ detail: String)
    func queueEnded() async
}

/// Speech that runs before its end: takes the partials, waits for words that stopped changing, puts each order in a queue of one at a
/// time, and reconciles it all with the final. One copy for both systems. What shows, the microphone and the focus are the host's.
@MainActor
final class InvocationLiveSpeech {
    typealias Grammar = (fastPath: FastPathEngine, names: (@Sendable () -> [String])?, recentLine: (@Sendable () -> String?)?)

    weak var host: (any InvocationLiveSpeechHost)?
    private let coordinator: any InvocationTurnCoordinating
    /// The time the stability of a partial is measured by.
    private let speechTime: SpeechTime
    /// The app in front right now (bundle identifier). A new note/window/tab said while holding runs only
    /// once the app this request opened is the one in front.
    private let frontmostApplication: @MainActor () async -> String?
    /// How long a new note/window/tab waits for that app to come to the front before going to the final turn.
    private let frontmostLimit: Duration

    /// The words of this utterance; nil when nothing may run before the final.
    var speech: LiveSpeechCoordinator?
    /// The grammar each utterance starts over with.
    var grammar: Grammar?
    /// Its final came, or it was given up: the next words open another one.
    var utteranceEnded = false
    private var stabilityTask: Task<Void, Never>?
    private var speculationFeed: AsyncStream<Transcript>.Continuation?
    private(set) var queueTask: Task<Void, Never>?
    private(set) var queue: [LiveSpeechRequest] = []
    var hadEarlyAction = false
    var needsFinalTurn = false
    var endpointPending = false
    var finalHandled = false
    /// The app where this utterance created a note, a window or a tab: the final may write straight into it.
    var createdItem: AppRef?
    /// The clause running now told the person that it could not be done.
    var actionFailed = false
    /// The request of the queue (an early clause or the final) that is running in the session now.
    private(set) var running: Transcript?
    /// A turn thrown away goes on until it ends or is stopped, but touches nothing of a later opening.
    private var opening = 0
    /// A request said over the question of the one running took its place: the session runs it, and the queue waits for it as for its own.
    var takeover: (words: Transcript, turn: Task<Task<Void, Never>?, Never>)?
    /// A stop said in the middle of the speech, on its way to the session. Nothing queued starts before it arrives.
    private(set) var stopTask: Task<Void, Never>?
    /// The session ignored a clause said while holding: the end says so instead of closing as done.
    var ignoredClause = false
    /// The clause turn that just ended, when the session ignored it: what depends on it goes with it to the final.
    private var ignoredRequest: LiveSpeechRequest?
    /// Words said over sound that passed as a player's, and that the session set aside for want of one on the screen.
    var setAsideOverSound: String?
    var transcripts = ShortcutTrace.transcripts

    init(coordinator: any InvocationTurnCoordinating, speechTime: SpeechTime, frontmostLimit: Duration,
         frontmostApplication: @escaping @MainActor () async -> String?) {
        self.coordinator = coordinator
        self.speechTime = speechTime
        self.frontmostLimit = frontmostLimit
        self.frontmostApplication = frontmostApplication
    }

    // MARK: The utterance

    func configure(_ grammar: Grammar) {
        self.grammar = grammar
        speech = LiveSpeechCoordinator(fastPath: grammar.fastPath, applicationNames: grammar.names, recentLine: grammar.recentLine,
                                       now: speechTime.now)
    }

    /// A new opening: nothing of the one before counts.
    func startOver() {
        opening += 1
        running = nil
        hadEarlyAction = false
        needsFinalTurn = false
        endpointPending = false
        finalHandled = false
        createdItem = nil
        actionFailed = false
        ignoredClause = false
        ignoredRequest = nil
        setAsideOverSound = nil
        utteranceEnded = false
    }

    /// Replaced only when the next words come: until then a request still running may hand its clauses back.
    func beginUtteranceIfNeeded() {
        guard utteranceEnded, let grammar else { return }
        utteranceEnded = false
        configure(grammar)
    }

    func endUtterance() {
        utteranceEnded = true
        stopSpeculation()
        stopWaitingForStability()
        hadEarlyAction = false
        needsFinalTurn = false
    }

    /// The shortcut came up: what is still being said waits for the final.
    func released() {
        stopSpeculation()
        stopWaitingForStability()
        if hadEarlyAction { needsFinalTurn = true }
        endpointPending = false
    }

    /// Thrown away. A turn of it in the session goes on (`interruptRunning`).
    func reset() {
        stopSpeculation()
        speech = nil
        stopWaitingForStability()
        queueTask?.cancel()
        queueTask = nil
        queue.removeAll()
        hadEarlyAction = false
        needsFinalTurn = false
        endpointPending = false
        finalHandled = false
        createdItem = nil
        stopTask = nil
        takeover = nil
    }

    func stopWaitingForStability() {
        stabilityTask?.cancel()
        stabilityTask = nil
    }

    // MARK: The words

    func hear(_ transcript: Transcript) {
        guard let host, host.actsOnPartials || transcript.isFinal, speech != nil else { return }
        // Sizes and kinds only: never what the person said.
        if !transcript.isFinal { ShortcutTrace.log("live: partial chars=\(transcript.text.count) stable=false", level: .debug) }
        speech?.hasRequestRunning = hasRequestRunning
        let requests = speech?.ingest(transcript) ?? []
        if transcript.isFinal { logFinal(requests, finalCharacters: transcript.text.count) }
        enqueue(host.isConversing ? localClausesOnly(requests) : requests)
        guard !transcript.isFinal, host.actsOnPartials else { return }
        let paused = transcript.endsSegment
        if paused {
            // The recognizer heard the person pause: these words are stable now, before any draft is paid for them.
            ShortcutTrace.log("live: partial chars=\(transcript.text.count) stable=true pause=true")
            enqueuePolled()
        }
        // The planner can start on these words while the key is still held; nothing runs before release. What a
        // loudspeaker may have said goes to no model, nor do words in a language the person does not use.
        if transcript.conversation == .playing {
            stopSpeculation()
        } else if !HeardLanguage.isForeign(transcript.text) {
            feedSpeculation(transcript)
        }
        stabilityTask?.cancel()
        let characters = transcript.text.count
        stabilityTask = Task { [weak self, speechTime] in
            try? await speechTime.sleep(LiveSpeechSegmenter.stabilityDelay)
            guard !Task.isCancelled, let self, self.host?.actsOnPartials == true else { return }
            if !paused {
                ShortcutTrace.log("live: partial chars=\(characters) stable=true")
                enqueuePolled()
            }
            // Still nothing new: a pause. A creation said last ("crie uma nova nota") may run now.
            try? await speechTime.sleep(LiveSpeechSegmenter.pauseDelay - LiveSpeechSegmenter.stabilityDelay)
            guard !Task.isCancelled, self.host?.actsOnPartials == true else { return }
            enqueuePolled()
        }
    }

    private func enqueuePolled() {
        speech?.hasRequestRunning = hasRequestRunning
        let requests = speech?.poll() ?? []
        enqueue(host?.isConversing == true ? localClausesOnly(requests) : requests)
    }

    /// Hands a held partial to the session for speculation.
    ///
    /// - One queue, one partial at a time and in order: a later partial never lands before an earlier one, and
    ///   while one is handled only the newest waits (older ones would only start a draft to cancel it).
    /// - Nothing once a clause ran or was handed over to run: the final turn then carries only the rest of the
    ///   request, which a draft over the whole partial can never match, so the draft would be paid in vain.
    private func feedSpeculation(_ transcript: Transcript) {
        if hadEarlyAction || (speech?.actedCount ?? 0) > 0 {
            stopSpeculation()
            return
        }
        if speculationFeed == nil {
            let (partials, feed) = AsyncStream<Transcript>.makeStream(bufferingPolicy: .bufferingNewest(1))
            speculationFeed = feed
            Task { [coordinator] in
                for await partial in partials { await coordinator.speculate(partial: partial) }
            }
        }
        speculationFeed?.yield(transcript)
    }

    /// Ends the queue; the partial being handled, if any, still finishes. A draft left behind is dropped by the
    /// next routing in the session, which never takes it for another text.
    func stopSpeculation() {
        speculationFeed?.finish()
        speculationFeed = nil
    }

    // MARK: Without a key held

    /// Nothing but local commands acts before the final in a conversation: talk must not become a turn halfway. Over sound
    /// only "pare" does: who spoke is told by the whole sentence.
    func localClausesOnly(_ requests: [LiveSpeechRequest]) -> [LiveSpeechRequest] {
        var local: [LiveSpeechRequest] = []
        for request in requests {
            switch request.kind {
            case let .immediate(transcript) where transcript.conversation == .playing:
                _ = speech?.revoke(request)
                return local
            case .clauseTurn, .deferred:
                // Taken back, and with it everything after: the final turn carries these words.
                _ = speech?.revoke(request)
                return local
            default:
                guard passesOverSound(request) else {
                    _ = speech?.revoke(request)
                    return local
                }
                local.append(request)
            }
        }
        return local
    }

    /// Whether a request cut from an utterance said over sound may run by itself.
    func passesOverSound(_ request: LiveSpeechRequest) -> Bool {
        func isRequest(_ transcript: Transcript) -> Bool { host?.isRequestOverSound(transcript) == true }
        switch request.kind {
        case let .immediate(transcript), let .clauseTurn(transcript), let .finalTurn(transcript):
            return transcript.conversation != .playing || transcript.measured != .loudspeaker && isRequest(transcript)
        // A longer one waits for the final: "para" may go on with "quem não me conhece".
        case let .stop(transcript):
            return transcript.conversation != .playing || StopPhrases.stopsTheAssistant(transcript.text)
                || transcript.isFinal && isRequest(transcript)
        case .deferred, .finalHandled, .corrected: return true
        }
    }

    /// What a final asks for besides what its partials already ran.
    func requests(ofTheFinal transcript: Transcript, isRequest: Bool) -> [LiveSpeechRequest] {
        speech?.hasRequestRunning = hasRequestRunning
        let requests = speech?.ingest(transcript) ?? []
        // It changed a command that still waits behind another request: nothing of it was done, and the final is what counts.
        guard case .corrected? = requests.first?.kind, isRequest, let undone = takeBackWhatWaits().first else { return requests }
        return speech?.revoke(undone) ?? requests
    }

    /// The commands of this speech that did not start yet leave the queue. The caller hands their words over with the final.
    func takeBackWhatWaits() -> [LiveSpeechRequest] {
        let waiting = queue.filter { speech?.handedOver($0) == true }
        queue.removeAll { waiting.contains($0) }
        return waiting
    }

    // MARK: The queue

    var isTurnRunning: Bool { running != nil }
    /// A request handed over runs, or waits its turn. In a conversation it was said in a sentence before this one.
    var hasRequestRunning: Bool { isTurnRunning || !queue.isEmpty }

    func logFinal(_ requests: [LiveSpeechRequest], finalCharacters: Int) {
        for request in requests {
            switch request.kind {
            case let .finalTurn(transcript):
                ShortcutTrace.log("live: final dedup skipped=\(request.skippedClauses) remaining-chars=\(transcript.text.count)")
            case .finalHandled:
                ShortcutTrace.log("live: final dedup skipped=\(request.skippedClauses) remaining-chars=0")
            case .corrected:
                ShortcutTrace.log("live: final corrected an executed clause skipped=0 final-chars=\(finalCharacters)", level: .warning)
            case .immediate, .clauseTurn, .deferred, .stop:
                break
            }
        }
    }

    func enqueue(_ requests: [LiveSpeechRequest]) {
        guard !requests.isEmpty else { return }
        var incoming: [LiveSpeechRequest] = []
        for request in requests.flatMap(stoppingWhatItTakesBack) {
            switch request.kind {
            case .immediate, .clauseTurn, .deferred: ShortcutTrace.log("live: clause ready kind=\(request.clause.rawValue)")
            case .stop: ShortcutTrace.log("live: clause ready kind=stop")
            default: break
            }
            switch request.kind {
            case .stop:
                // Never queued: behind the turn running it would arrive when there is nothing left to stop.
                incoming.removeAll(where: Self.isEarlyClause)
                stop()
            case .corrected:
                // The final rewrote a clause already run: nothing said after it may run before the person hears so.
                let dropped = queue.count(where: Self.isPendingClause) + incoming.count(where: Self.isPendingClause)
                queue.removeAll(where: Self.isPendingClause)
                incoming.removeAll(where: Self.isPendingClause)
                if dropped > 0 { ShortcutTrace.log("live: correction dropped queued=\(dropped)") }
                incoming.append(request)
            default:
                incoming.append(request)
            }
        }
        guard !incoming.isEmpty else { return }
        queue.append(contentsOf: incoming)
        guard queueTask == nil else { return }
        queueTask = Task { [weak self] in
            guard let self, let host else { return }
            await run(for: host)
        }
    }

    private func run(for host: any InvocationLiveSpeechHost) async {
        while !queue.isEmpty, !Task.isCancelled {
            if let stop = stopTask {
                // A stop on its way reaches the session before the next clause does.
                await stop.value
                guard !Task.isCancelled else { return }
                if stopTask == stop { stopTask = nil }
                continue
            }
            let request = queue.removeFirst()
            switch request.kind {
            case .finalHandled:
                finalHandled = true
                host.nothingLeftToRun()
            case let .immediate(transcript), let .clauseTurn(transcript), let .finalTurn(transcript):
                if let ignored = ignoredRequest, request.dependsOnThePreviousClause,
                   let replacement = revokeIgnoredClause(ignored) {
                    // "Abro as notas…" was set aside and now comes "cria uma nova nota": alone it would run in
                    // the browser in front (field test of 21/12/2026, 15h25). The final turn reads both, whole.
                    ShortcutTrace.log("live: clause set aside; left for the final turn kind=\(request.clause.rawValue)")
                    ignoredRequest = nil
                    ignoredClause = false
                    queue.append(contentsOf: replacement)
                    needsFinalTurn = true
                    continue
                }
                if case .finalTurn = request.kind { finalHandled = true }
                // A clause said while held runs now, as a turn of its own: a local one at once, any other one
                // routed by the session with its safety gate. One at a time, each on the screen the previous
                // one left (the session reads it again at the start of every turn).
                let early = Self.isEarlyClause(request)
                host.show(request.detail)
                if hadEarlyAction { needsFinalTurn = true }
                await host.makeWay(early: early)
                guard !Task.isCancelled else { break }
                if case .immediate = request.kind {
                    let inFront = await applicationIsInFront(for: request)
                    guard !Task.isCancelled else { return }
                    guard inFront else {
                        // The app never came to the front: this and every early clause after it wait for
                        // the release, in order, with the normal turn.
                        ShortcutTrace.log("live: not dispatched action=\(request.clause.rawValue) reason=app-not-in-front", level: .warning)
                        let replacement = speech?.revoke(request)
                        // Every clause after it goes to the final turn now, the turns for the session too.
                        queue.removeAll(where: Self.isEarlyClause)
                        if let replacement {
                            // The release came while waiting: the final was cut as if this clause had run.
                            queue.removeAll(where: Self.isOfTheFinal)
                            logFinal(replacement, finalCharacters: host.finalCharacters)
                            queue.append(contentsOf: replacement)
                        }
                        needsFinalTurn = true
                        continue
                    }
                    ShortcutTrace.log("live: dispatched action=\(request.clause.rawValue) app=\(request.application?.displayName ?? "-")")
                } else if case .clauseTurn = request.kind {
                    ShortcutTrace.log("live: dispatched turn kind=\(request.clause.rawValue)")
                }
                if early { transcripts.record(.clause, transcript.text) }
                let began = ContinuousClock.now
                actionFailed = false
                let ignored = await runInTheSession(request, transcript, for: host)
                guard !Task.isCancelled else { return }
                ignoredRequest = ignored ? request : nil
                if ignored {
                    // "take me to X" taken for conversation: nothing ran, and the end must not say it was done.
                    ignoredClause = true
                    actionFailed = true
                    ShortcutTrace.log("live: clause ignored kind=\(request.clause.rawValue)", level: .warning)
                    host.clauseIgnored()
                }
                if early {
                    let parts = began.duration(to: .now).components
                    let milliseconds = parts.seconds * 1000 + parts.attoseconds / 1_000_000_000_000_000
                    ShortcutTrace.log("live: clause done kind=\(request.clause.rawValue) ms=\(milliseconds)")
                    host.clauseEnded(request)
                }
                if case .immediate = request.kind {
                    switch request.clause {
                    case .newNote, .newWindow, .newTab, .newItem:
                        createdItem = request.application.map { AppRef(bundleID: $0.bundleID, name: $0.displayName, pid: 0) }
                    case .open, .search, .scroll, .screen, .navigation, .other:
                        createdItem = nil
                    }
                } else if case .clauseTurn = request.kind {
                    // The session did something else in front: the final no longer writes into a new item.
                    createdItem = nil
                }
                hadEarlyAction = true
                if !queue.isEmpty { needsFinalTurn = true }
            case let .deferred(text):
                needsFinalTurn = true
                host.show(request.detail)
                ShortcutTrace.log("live: deferred until release kind=\(request.clause.rawValue) chars=\(text.count)")
            case .stop:
                // Handled when it arrives (`stop`), never queued.
                break
            case .corrected:
                finalHandled = true
                hadEarlyAction = false
                createdItem = nil
                needsFinalTurn = false
                queue.removeAll()
                host.corrected(request.detail)
                ShortcutTrace.log("live speech final corrected an executed clause", level: .warning)
            }
        }
        guard !Task.isCancelled else { return }
        queueTask = nil
        await host.queueEnded()
    }

    /// True when the session took a clause for nobody's request.
    private func runInTheSession(_ request: LiveSpeechRequest, _ transcript: Transcript, for host: any InvocationLiveSpeechHost) async -> Bool {
        var ignored = false
        let maybeTheVideos = host.isConversing && transcript.conversation == .playing && transcript.measured == nil
        let mine = opening
        running = transcript
        if case .finalTurn = request.kind, let created = createdItem {
            // The session may write straight into the note this utterance created (the direct-writing
            // direct writing), once it checks the app is still in front with an empty field.
            ShortcutTrace.log("live: final turn created-item app=\(created.name)")
            await coordinator.runTurn(transcript: transcript, createdItemApplication: created)
        } else if case .clauseTurn = request.kind {
            ignored = await coordinator.runClauseTurn(transcript: transcript) == .ignored
            if mine == opening, ignored, maybeTheVideos { (ignored, setAsideOverSound) = (false, transcript.text) }
        } else if maybeTheVideos {
            if await coordinator.runSubmittedTurn(transcript: transcript) == .ignored, mine == opening { setAsideOverSound = transcript.text }
        } else {
            await coordinator.runTurn(transcript: transcript)
        }
        while mine == opening, let (words, handed) = takeover {
            takeover = nil
            guard let turn = await handed.value, mine == opening else { continue }
            running = words
            await turn.value
        }
        if mine == opening {
            running = nil
            host.turnEnded()
        }
        return ignored
    }

    /// A new note/window/tab goes only to the app this request opened. Waits for it to come to the front.
    private func applicationIsInFront(for request: LiveSpeechRequest) async -> Bool {
        guard request.requiresFrontmostApplication else { return true }
        guard let bundleID = request.application?.bundleID else { return false }
        let deadline = ContinuousClock.now.advanced(by: frontmostLimit)
        while await frontmostApplication() != bundleID {
            guard ContinuousClock.now < deadline, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return true
    }

    // MARK: Stopping

    /// "para" said while holding: the turn running stops now, from the voice, and the clauses said before the stop
    /// that did not start yet never do. The microphone stays open: the person still talks, and what comes after the
    /// stop is a new request that runs in order.
    func stop() {
        let dropped = queue.count(where: Self.isEarlyClause)
        queue.removeAll(where: Self.isEarlyClause)
        ShortcutTrace.log("live: stop said running=\(isTurnRunning) dropped=\(dropped)")
        hadEarlyAction = true
        needsFinalTurn = true
        createdItem = nil
        ignoredRequest = nil
        host?.stopSaid()
        let previous = stopTask
        let keepsMicrophone = host?.actsOnPartials == true
        stopTask = Task { [coordinator] in
            await previous?.value
            if keepsMicrophone {
                await coordinator.interruptKeepingMicrophone(source: .voice)
            } else {
                await coordinator.interrupt(source: .voice)
            }
        }
    }

    /// The live speech is being thrown away (Escape, the close button, the shortcut, a tap to type) while one of its
    /// turns runs in the session: that turn stops too. Cancelling the queue alone would leave it running, since the
    /// session does not follow its caller's cancellation.
    func interruptRunning(source: InterruptSource, reason: String) {
        guard isTurnRunning else { return }
        ShortcutTrace.log("live: \(reason) during a turn; interrupting source=\(source.rawValue)")
        Task { [coordinator] in await coordinator.interrupt(source: source) }
    }

    /// "Para de seguir a Ana Luz" while following her is what runs: a stop, as it is for the session. Behind the queue she would be
    /// followed first, and only then unfollowed. "… a Ana Luz e a Bia" asks for more, and runs after the stop.
    private func stoppingWhatItTakesBack(_ request: LiveSpeechRequest) -> [LiveSpeechRequest] {
        guard let running, let fastPath = grammar?.fastPath else { return [request] }
        func item(in transcript: Transcript) -> ItemRequest? {
            let decision = fastPath.evaluate(transcript: transcript, sessionOpen: true, snapshot: nil, lastActionLine: nil)
            return if case let .item(item)? = decision.intent { item } else { nil }
        }
        switch request.kind {
        case let .immediate(said), let .clauseTurn(said), let .finalTurn(said):
            guard let undone = fastPath.stopsFollowing(said.text), item(in: running)?.isFollow(takenBackBy: undone) == true else { return [request] }
            let stop = LiveSpeechRequest(kind: .stop(said), detail: request.detail, clause: request.clause)
            if item(in: said) == nil { return [stop, request] }
            guard case .finalTurn = request.kind else { return [stop] }
            return [stop, LiveSpeechRequest(kind: .finalHandled, detail: request.detail)]
        case .deferred, .finalHandled, .corrected, .stop: return [request]
        }
    }

    /// A clause turn the session set aside, with the next one depending on it: revoked from what already ran, so
    /// the final turn carries its words.
    /// Returns the final's requests recomputed when the final already arrived (empty when it has not yet), or nil
    /// when the live speech could not take it back.
    private func revokeIgnoredClause(_ request: LiveSpeechRequest) -> [LiveSpeechRequest]? {
        guard speech != nil else { return nil }
        let replacement = speech?.revoke(request)
        // Every clause after it goes to the final turn now.
        queue.removeAll(where: Self.isEarlyClause)
        guard let replacement else { return [] }
        // The final already came, cut as if this clause had run: its requests are replaced.
        queue.removeAll(where: Self.isOfTheFinal)
        logFinal(replacement, finalCharacters: host?.finalCharacters ?? 0)
        return replacement
    }

    // MARK: Kinds and words

    /// A clause that runs before the final and has not started yet.
    nonisolated static func isEarlyClause(_ request: LiveSpeechRequest) -> Bool {
        switch request.kind {
        case .immediate, .clauseTurn: true
        case .deferred, .finalTurn, .finalHandled, .corrected, .stop: false
        }
    }

    /// A clause not started yet, early or held for the release.
    nonisolated static func isPendingClause(_ request: LiveSpeechRequest) -> Bool {
        if case .deferred = request.kind { return true }
        return isEarlyClause(request)
    }

    private nonisolated static func isOfTheFinal(_ request: LiveSpeechRequest) -> Bool {
        switch request.kind {
        case .finalTurn, .finalHandled, .corrected: true
        case .immediate, .clauseTurn, .deferred, .stop: false
        }
    }

    /// What the pill says when the session ignored a clause said while holding.
    nonisolated static let ignoredClauseDetail = appText("Não entendi um trecho; ele não foi feito", "I didn't understand one part, so I didn't do it")
    /// What the end of the request says when a clause was ignored: never "Pedido concluído".
    nonisolated static let ignoredClauseFinal = appText("Não entendi parte do pedido; essa parte não foi feita. Tente de novo.", "I didn't understand part of the request, so that part wasn't done. Try again.")
    nonisolated static let stoppedDetail = appText("Parei", "Stopped")

    /// What an early clause did, for the listening pill: short, and never "Pronto", since the person still talks.
    static func doneDetail(for request: LiveSpeechRequest) -> String {
        if case .clauseTurn = request.kind { return appText("Trecho feito; pode continuar", "Part done; go on") }
        return LiveSpeechRequest.doneSummary(clause: request.clause, application: request.application) ?? request.detail
    }
}
