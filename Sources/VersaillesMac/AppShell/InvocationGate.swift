import Foundation

/// One shortcut invocation is prepared at a time, and a preparation can never block the shortcut for good.
///
/// Preparing (permissions, recognizer, session) holds the gate, so a second press does not build a second
/// session. Each preparation gets a ticket and releases the gate when it finishes, whatever path it took.
/// One that never finishes (an await that hangs) stops blocking after `deadline`; its late result is then
/// stale (`isCurrent` is false) and must be discarded.
@MainActor
public final class InvocationGate {
    public struct Ticket: Hashable, Sendable {
        fileprivate let id: UInt64
    }

    private var nextID: UInt64 = 0
    private var active: (ticket: Ticket, since: ContinuousClock.Instant)?
    private let deadline: Duration
    private let now: () -> ContinuousClock.Instant

    public init(deadline: Duration = .seconds(10), now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.deadline = deadline
        self.now = now
    }

    /// A preparation holds the gate and is still within its deadline.
    public var isPreparing: Bool {
        guard let active else { return false }
        return now() - active.since < deadline
    }

    /// Nil while another preparation holds the gate.
    public func begin() -> Ticket? {
        if let active {
            guard now() - active.since >= deadline else { return nil }
            ShortcutTrace.log("invocation preparation abandoned after \(deadline)", level: .warning)
        }
        nextID &+= 1
        let ticket = Ticket(id: nextID)
        active = (ticket, now())
        return ticket
    }

    /// False once the preparation finished or was abandoned: its result must not be shown.
    public func isCurrent(_ ticket: Ticket) -> Bool {
        active?.ticket == ticket
    }

    /// Releases the gate. A stale ticket changes nothing.
    public func finish(_ ticket: Ticket) {
        if active?.ticket == ticket { active = nil }
    }
}
