import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// How the person calls the assistant with their hands: the shortcut held to talk and tapped to type, the bar, and the answer to a
/// question said with the shortcut held. What the Mac's `AppComposition` does between its shortcut, its panel and its session.
///
/// The keys and the bar tell it things on threads of their own, where nothing may wait: what they ask for is in `now`.
public final class WindowsInvocation: @unchecked Sendable {
    private struct Now {
        var state = AgentState.idle
        var field = InvocationField.gone
        /// What was said with the shortcut held is still becoming an answer.
        var answerWaits = false
        /// The shortcut is down for an answer, which waits for the one before it.
        var answerStandsBy = false
        /// An answer came after the question's time: said once nothing is going on.
        var tellsItExpired = false
    }

    private let host: WindowsUIHost
    private let assembly: WindowsSessionAssembly
    private let now = OSAllocatedUnfairLock(initialState: Now())
    private let hold = OSAllocatedUnfairLock<WindowsHoldToTalk?>(initialState: nil)
    private let unused = OSAllocatedUnfairLock<UnusedInvocation?>(initialState: nil)
    /// What the keys ask of the answers, one after the other: a release must not run ahead of its press.
    private let turns: AsyncStream<@MainActor @Sendable (WindowsInvocation) -> Void>.Continuation
    private var watching: [Task<Void, Never>] = []
    @MainActor private var answering: HeldAnswer?
    @MainActor private var answersBegun = 0

    /// `isTaken`: the voice test of the setup has the shortcut. `hints`: where it is kept that the person learned to hold it.
    /// `clock`, `sleep`: what tells that nobody used the bar.
    public convenience init(_ host: WindowsUIHost, _ assembly: WindowsSessionAssembly, isTaken: @escaping @Sendable () -> Bool = { false }) {
        self.init(host, assembly, isTaken: isTaken, hints: .standard)
    }

    init(_ host: WindowsUIHost, _ assembly: WindowsSessionAssembly, isTaken: @escaping @Sendable () -> Bool = { false }, hints: UserDefaults,
         clock: any InvocationClock = ContinuousInvocationClock(),
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        let (waiting, turns) = AsyncStream<@MainActor @Sendable (WindowsInvocation) -> Void>.makeStream()
        (self.host, self.assembly, self.turns) = (host, assembly, turns)
        let unused = UnusedInvocation(clock: clock, sleep: sleep) { [weak self] in self?.nobodyUsedIt($0) }
        self.unused.withLock { $0 = unused }
        assembly.hearsForTheBar { [unused] in unused.hears($0) }
        assembly.whenClickedElsewhere { [weak self] in self?.clickedElsewhere() }
        assembly.settlesTheAnswer { [weak self] in await self?.settleAnswer() }
        host.onInvocationField = { [weak self] in self?.fieldChanged($0) }
        let followed = host.followShortcut(for: assembly, situation: { [weak self] in
            guard let there = self?.situation(isTaken: isTaken()) else { return .init(canHold: false) }
            if there.isTaken, assembly.testsTheName { assembly.shortcutInTheNameTest() }
            return there
        }, act: { [weak self] in self?.act($0) }, defaults: hints)
        hold.withLock { $0 = followed }
        watching = [Task { [weak self, bus = assembly.eventBus] in
            for await event in await bus.subscribe() {
                if case let .stateChanged(state) = event { self?.changed(to: state) }
            }
        }, Task { @MainActor [weak self] in
            for await turn in waiting { if let self { turn(self) } }
        }]
    }

    deinit { for task in watching { task.cancel() } }

    private var keys: WindowsHoldToTalk? { hold.withLock { $0 } }
    private var limits: UnusedInvocation? { unused.withLock { $0 } }

    // MARK: - The shortcut

    /// On the thread of the keys.
    func situation(isTaken: Bool = false) -> WindowsHoldToTalk.Situation {
        let now = now.withLock { $0 }, hears = assembly.hearsSpeech, isAsked = isAsked(now)
        let overTyping = now.field.isBlank && now.state != .listening
        // The voice test has what is pressed at rest, and so has the test of the name. A question, or a request that goes on, keeps its
        // shortcut.
        return .init(canHold: hears && isFree(now) && (now.field == .gone || overTyping), tapCloses: overTyping,
                     canAnswer: isAsked && assembly.hearsAnswers, answerWaits: now.answerWaits,
                     isTaken: (isTaken || now.field == .gone && assembly.testsTheName) && now.state.isResting)
    }

    /// Nothing goes on, or only the reading of a reply, which gives way to who speaks: the session still thinks until it was read.
    private func isFree(_ now: Now) -> Bool {
        now.state.isResting || assembly.hearsSpeech && now.state != .awaitingConfirmation && now.state != .listening && assembly.isSpeaking
    }

    private func isAsked(_ now: Now) -> Bool { now.state == .awaitingConfirmation && assembly.uiOverlay?.isAsking != false }

    /// On the thread of the keys.
    private func act(_ action: ShortcutHold.Action) {
        switch action {
        case .open:
            host.showInvocation(focusVoice: true)
            Task {
                if await assembly.listenForTheBar(held: true) { keys?.opened() } else { keys?.closed() }
            }
        case .end(.talk):
            // Before the next press, which may come at once.
            assembly.waitForWords()
            assembly.soundMayComeBack()
            limits?.released()
            Task { await assembly.finishHeldUtterance() }
        case .end(.tap):
            // The field stays, to type in.
            type()
        case .cancel:
            close()
        case .answer:
            let waits = now.withLock { now in
                now.answerStandsBy = now.answerWaits
                now.tellsItExpired = false
                return now.answerWaits
            }
            // Otherwise the answer before still listens to its own words.
            if !waits { assembly.tail.beginAtThePress(at: keys?.moment) }
            assembly.lowerTheSound(after: ShortcutHold.tapLimit)
            turns.yield { $0.beginAnswer() }
        case .endAnswer:
            let standsBy = now.withLock { now in
                defer { if !now.answerStandsBy { now.answerWaits = true } }
                return now.answerStandsBy
            }
            answerCameUp(standsBy: standsBy)
            turns.yield { $0.answering?.release() }
        case .dropAnswer:
            answerCameUp(standsBy: now.withLock { $0.answerStandsBy })
            turns.yield { $0.answering?.drop() }
        case .passThrough:
            assembly.soundMayComeBack()
            turns.yield { $0.answering?.drop() }
            toggle()
        case .none:
            break
        }
    }

    /// What the Mac's menu does, and a tap: closes what is open, stops what is going on, or opens.
    private func toggle() {
        let now = now.withLock { $0 }
        if now.field != .gone || now.state == .listening { return close() }
        if isFree(now) { open() } else { Task { await assembly.interrupt() } }
    }

    /// Listening when there is who hears; to type otherwise.
    public func open() {
        let listens = assembly.hearsSpeech
        host.showInvocation(focusVoice: listens)
        if listens { Task { await assembly.listenForTheBar() } }
    }

    private func type() {
        Task { @MainActor in assembly.wakeRequestIsTyped() }
        Task { await assembly.endListening() }
        host.showInvocation(focusVoice: false)
    }

    private func close() {
        keys?.closed()
        limits?.ends()
        host.hideInvocation()
        Task { await assembly.closeTheRequest() }
    }

    /// As on the Mac: what waits for a request goes at once, with what was typed. "Ativar escuta" stays, and so does a request under way.
    private func clickedElsewhere() {
        let now = now.withLock { $0 }
        let hearsARequest = if case .request = assembly.listensFor { now.state == .listening } else { false }
        guard now.field != .gone || hearsARequest, !assembly.isConversing else { return }
        close()
    }

    private func nobodyUsedIt(_ ending: UnusedInvocation.Ending) {
        WindowsTrace.log("bar: closed by itself, \(ending)")
        // A question on the pill is not written over, and "Ativar escuta" ends quietly.
        let wasForARequest = if case .request = assembly.listensFor { !assembly.isConversing } else { false }
        let why: String? = switch ending {
        case .untyped: nil
        case .unheard: wasForARequest ? SpokenMessages.heardNoRequest() : nil
        case .notUnderstood: SpokenMessages.requestNotUnderstood()
        case .neverEnded: SpokenMessages.transcriptionSilent()
        }
        keys?.closed()
        limits?.ends()
        host.hideInvocation()
        Task { await assembly.closeUnused(why) }
    }

    // MARK: - What goes on

    /// What the bar tells of, before the app does its part.
    public func heard(_ action: WindowsUIAction) {
        switch action {
        case .invocationListeningStopped, .invocationTextSubmitted, .stopRequested, .invocationCancelled: keys?.closed()
        default: break
        }
    }

    private func fieldChanged(_ field: InvocationField) {
        let state = now.withLock { now in
            now.field = field
            return now.state
        }
        limits?.field(field)
        guard state != .listening else { return }
        if field == .gone { limits?.ends() } else { limits?.types() }
    }

    private func changed(to state: AgentState) {
        let (before, field, expired) = now.withLock { now in
            defer {
                now.state = state
                if state == .idle { now.tellsItExpired = false }
            }
            return (now.state, now.field, state == .idle && now.tellsItExpired)
        }
        if state == .listening {
            guard before != .listening else { return }
            switch assembly.listensFor {
            // "Ativar escuta" was asked for by hand, and waits as long for the first request as for the others.
            case let .request(held):
                let goesOn = assembly.isConversing
                // The shortcut may be up already: it opens in a moment, and this is told after it.
                limits?.listens(held: held, isDown: held && keys?.isHolding == true, goesOn: goesOn,
                                limit: goesOn ? WakeSettings.load().listeningDuration : InvocationConfiguration.defaultIdleTimeout)
            case .answer: limits?.listens(held: false, limit: Self.timeToAnswer)
            // The open conversation closes by itself.
            case .conversation: limits?.ends()
            }
            // It listens on to a sentence that ran in part: the person is talking already.
            if assembly.isMidRequest { limits?.hears(.userSpeechStarted) }
        } else if field != .gone {
            limits?.types()
        } else {
            limits?.ends()
        }
        if expired { sayItExpired() }
    }

    /// As long as the microphone that goes on after a request, or what an unused one has.
    private static var timeToAnswer: Duration {
        let settings = WakeSettings.load()
        return settings.followUpEnabled ? settings.listeningDuration : InvocationConfiguration.defaultIdleTimeout
    }

    // MARK: - An answer with the shortcut held

    /// Nothing is cancelled: the question stays until what is said answers it.
    @MainActor private func beginAnswer() {
        guard let session = assembly.currentSession() else { return }
        let previous = answering
        answersBegun += 1
        let number = answersBegun
        let answer = HeldAnswer(session: session, voice: { [assembly] in try await assembly.makeAnswerVoice() }, opensLate: { [now, assembly] in
            now.withLock { $0.answerStandsBy = false }
            assembly.tail.beginAtThePress()
        }, show: { [assembly] in assembly.uiOverlay?.showAnswerWords($0) }, ended: { [weak self] in self?.answerEnded($0, number: number) })
        answering = answer
        answer.begin(after: previous)
    }

    @MainActor private func settleAnswer() async { await answering?.settle() }
    @MainActor var isAnswering: Bool { answering != nil }

    /// `standsBy`: it never got to listen, and the one before it is left as it was.
    private func answerCameUp(standsBy: Bool) {
        assembly.soundMayComeBack()
        if !standsBy { assembly.tail.endAtTheRelease(at: keys?.moment) }
    }

    @MainActor private func answerEnded(_ ending: HeldAnswer.Ending, number: Int) {
        // Another press took its place already: the microphone is that one's.
        if number == answersBegun {
            assembly.soundMayComeBack()
            answering = nil
            now.withLock { ($0.answerWaits, $0.answerStandsBy) = (false, false) }
        }
        switch ending {
        case .taken, .dropped: break
        case let .request(said): Task { await assembly.run(said) }
        case .expired:
            let isResting = now.withLock { now in
                now.tellsItExpired = !now.state.isResting
                return now.state.isResting
            }
            if isResting { sayItExpired() }
        }
    }

    private func sayItExpired() {
        Task { await assembly.overlay.show(state: .interrupted, detail: SpokenMessages.questionExpired()) }
    }
}

extension AgentState {
    /// Nothing is going on.
    var isResting: Bool { [.idle, .interrupted, .error].contains(self) }
}
