import Foundation

/// A few words without the name, said right after an exchange, while the model tells whether they are for the assistant
/// (`RecentConversation.mayGoOn`).
///
/// - **Nobody asked for anything yet.** Nothing shows, no microphone opens for them, and whoever calls or presses the shortcut
///   finds the app as free as with nothing going on. These words are then left, and no end of theirs touches what opened.
/// - **One at a time.** Others said meanwhile are for nobody, as before there was a model to ask.
/// - **Never stuck.** Past the deadline of the ``InvocationGate`` nothing comes of them, and others may take their place.
@MainActor
public final class WordsInDoubt {
    public typealias Ticket = InvocationGate.Ticket

    private let gate: InvocationGate
    private let ended: () -> Void
    private var ticket: Ticket?
    private var judging: (taken: () -> Void, stop: () async -> Void)?
    private var stopping: Task<Void, Never>?

    /// `ended`: they are over, and no request came of them.
    public init(gate: InvocationGate = InvocationGate(), ended: @escaping () -> Void = {}) {
        self.gate = gate
        self.ended = ended
    }

    public var areJudged: Bool { gate.isPreparing }

    /// Nil while others are being judged.
    public func begin() -> Ticket? {
        guard let next = gate.begin() else { return nil }
        stopJudging()
        ticket = next
        return next
    }

    /// The model is asked now. `taken`: makes a request of them; until then nobody else keeps the panel that asks, so it has to be
    /// held here. `stop`: ends the session that judges them, and leaves no trace. False: they were left already, and that session
    /// with them.
    public func judge(_ ticket: Ticket, taken: @escaping () -> Void, stop: @escaping () async -> Void) -> Bool {
        let isWanted = gate.isCurrent(ticket)
        if isWanted { judging = (taken, stop) } else { runAfterTheOthers(stop) }
        return isWanted
    }

    /// The model says that they are for the assistant. True: they are a request as any other from here on. False: they were left,
    /// they are too old for anything to come of them now, or somebody calls, who goes first.
    public func take(_ ticket: Ticket, ifNobodyCalls: () async -> Bool) async -> Bool {
        guard areJudged, gate.isCurrent(ticket), await ifNobodyCalls(), gate.isCurrent(ticket), let judging else { return false }
        self.judging = nil
        gate.finish(ticket)
        judging.taken()
        return true
    }

    /// Something opens in their place, or nobody is there any more.
    public func leave() {
        if let ticket { end(ticket) }
    }

    /// Whoever said them takes them back. False with none being judged: there is nothing to take back, and those words are as any other.
    public func takeBack() -> Bool {
        guard areJudged else { return false }
        leave()
        return true
    }

    /// They were for nobody here.
    public func end(_ ticket: Ticket) {
        guard gate.isCurrent(ticket) else { return }
        gate.finish(ticket)
        stopJudging()
        ended()
    }

    /// Returns once nothing of the ones that ended runs: the next session observes the same screen.
    public func gone() async { await stopping?.value }

    private func stopJudging() {
        guard let judging else { return }
        self.judging = nil
        runAfterTheOthers(judging.stop)
    }

    private func runAfterTheOthers(_ stop: @escaping () async -> Void) {
        let before = stopping
        stopping = Task {
            await before?.value
            await stop()
        }
    }
}
