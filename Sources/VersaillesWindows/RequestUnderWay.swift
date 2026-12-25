import VersaillesCore

/// Tells who waits for the next sentence (`WakeController`) where each request of the person starts and ends, so that its microphone is
/// closed meanwhile and there is never a second one. It goes by what the session does, whoever started it: a tap, or a microphone nobody
/// spoke to, ends too, with no request made.
actor RequestUnderWay {
    struct Waiting: Sendable {
        /// `opensMicrophone`: it is spoken, and not typed or already said.
        var started: @Sendable (_ opensMicrophone: Bool) async -> Void
        /// `goesOn`: there was a request, and the person may want to say another one. `wasStopped`: they stopped it.
        var ended: @Sendable (_ goesOn: Bool, _ wasStopped: Bool) async -> Void
        /// "Ativar escuta" listens until it is told otherwise: one request of it is not the end.
        var isConversing: @Sendable () -> Bool = { false }
        /// The session has nothing going on now, whatever is still to be told of it.
        var isAtRest: @Sendable () async -> Bool = { true }
    }

    private let waiting: Waiting
    /// What went wrong stays on the pill this long first.
    private let reading: Duration
    private(set) var isRunning = false
    /// The session began to do something about it.
    private var isActive = false
    /// It did more than listen since the microphone last opened.
    private var wasMade = false
    private var stop: InterruptSource?
    /// It was made in "Ativar escuta".
    private var wasConversing = false
    private var toRead = false
    private var count = 0
    private var ending: Task<Void, Never>?

    init(_ waiting: Waiting, reading: Duration = .seconds(3)) {
        (self.waiting, self.reading) = (waiting, reading)
    }

    /// At the press, before the session does anything: the other microphone goes away in time, and what was heard before this is no
    /// part of the request.
    func begins(opensMicrophone: Bool) async {
        ending?.cancel()
        ending = nil
        count += 1
        (isRunning, isActive, wasMade, stop, toRead, wasConversing) = (true, false, false, nil, false, false)
        await waiting.started(opensMicrophone)
    }

    func handle(_ event: AgentEvent) async {
        switch event {
        case let .interrupted(source): stop = source
        case let .stateChanged(state): await changed(to: state)
        default: break
        }
    }

    /// The session was asked and came back. When it did nothing at all, no event will tell that it is over.
    func cameBack(goesOn: Bool) async {
        guard isRunning, !isActive else { return }
        if await !waiting.isAtRest() {
            guard !isActive else { return }
            // Something runs, if only the request before this one: the end of it is the end of this one too.
            (isActive, wasMade) = (true, true)
            // Its end may have been told already, before it counted.
            guard await waiting.isAtRest() else { return }
        }
        guard isRunning, ending == nil, !waiting.isConversing() else { return }
        ends(goesOn: goesOn, after: .zero)
    }

    /// The conversation asked for by hand closed with nothing running.
    func conversationEnded() {
        guard isRunning else { return }
        ends(goesOn: false, after: .zero)
    }

    /// No session any more.
    func leave() async {
        ending?.cancel()
        ending = nil
        count += 1
        guard isRunning else { return }
        isRunning = false
        await waiting.ended(false, false)
    }

    private func changed(to state: AgentState) async {
        switch state {
        case .idle:
            guard isRunning, isActive, !waiting.isConversing() else { return }
            // A listening the person ended stays ended, and nobody listens for who left the computer.
            ends(goesOn: wasMade && !wasConversing && stop != .safety, after: toRead ? reading : .zero)
        case .interrupted:
            // Whoever told it to stop has nothing to read about it.
            (isActive, toRead) = (true, stop.map { [.userMouse, .userKeyboard].contains($0) } ?? true)
        case .error:
            (isActive, toRead) = (true, true)
        default:
            // Started by something that did not say so, or by the session itself: the other microphone goes away all the same. Not for
            // news of one that is over already.
            if !isRunning {
                guard await !waiting.isAtRest() else { return }
                await begins(opensMicrophone: state == .listening)
            }
            ending?.cancel()
            ending = nil
            // A microphone that opens asks for something new, and may get nothing.
            (isActive, wasMade, stop, toRead) = (true, state != .listening, nil, false)
            // News of it may come after the conversation it was made in ended.
            wasConversing = wasMade && (wasConversing || waiting.isConversing())
        }
    }

    private func ends(goesOn: Bool, after wait: Duration) {
        let number = count
        ending?.cancel()
        ending = Task { [reading = wait] in
            if reading > .zero { guard (try? await Task.sleep(for: reading)) != nil else { return } }
            await self.finish(number, goesOn: goesOn)
        }
    }

    private func finish(_ number: Int, goesOn: Bool) async {
        guard !Task.isCancelled, number == count, isRunning, await waiting.isAtRest() else { return }
        // Another one may have started while it was asked.
        guard !Task.isCancelled, number == count, isRunning else { return }
        (isRunning, ending) = (false, nil)
        await waiting.ended(goesOn, stop != nil)
    }
}
