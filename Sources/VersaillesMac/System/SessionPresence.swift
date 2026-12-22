import AppKit
import CoreGraphics
import Foundation

/// Whether the person is at this Mac: unlocked, awake, with the display on, and theirs the session on screen.
///
/// The wake listening runs only then. With the screen locked, whoever walks by could otherwise give orders to the
/// Mac by voice. The display being off counts too: an open microphone keeps the Mac from going to sleep on its own.
///
/// Observes only between ``start(changed:)`` and ``stop()``.
@MainActor
public final class SessionPresence {
    public enum Absence: String, Hashable, Sendable, CaseIterable {
        case locked, asleep, displayOff, otherUser
    }

    /// What the system says right now.
    struct Facts: Hashable, Sendable {
        var locked: Bool
        var onScreen: Bool
        var displayAsleep = false

        /// No session dictionary means no graphical session: treated as somebody else's.
        static func current() -> Facts {
            guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else {
                return Facts(locked: false, onScreen: false)
            }
            return Facts(locked: (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false,
                         onScreen: (session[kCGSessionOnConsoleKey as String] as? NSNumber)?.boolValue ?? false,
                         displayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0)
        }
    }

    static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    static let screenUnlocked = Notification.Name("com.apple.screenIsUnlocked")

    private let workspace: NotificationCenter
    private let distributed: NotificationCenter
    private let read: @MainActor () -> Facts
    private let sleep: @Sendable (Duration) async throws -> Void
    /// After waking up, the lock may be announced a moment later than the wake: the state is read again after this.
    private let settle: Duration
    private var relay: Relay?
    private var changed: ((Bool) -> Void)?
    private var returning: [Absence: Task<Void, Never>] = [:]
    public private(set) var absences: Set<Absence> = []

    public convenience init() {
        self.init(workspace: NSWorkspace.shared.notificationCenter, distributed: DistributedNotificationCenter.default(),
                  read: Facts.current)
    }

    init(workspace: NotificationCenter, distributed: NotificationCenter, read: @escaping @MainActor () -> Facts,
         settle: Duration = .seconds(1),
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.workspace = workspace
        self.distributed = distributed
        self.read = read
        self.settle = settle
        self.sleep = sleep
    }

    public var isObserving: Bool { relay != nil }
    public var isPresent: Bool { isObserving && absences.isEmpty }

    /// Starts observing, from what the system says now. `changed` runs when ``isPresent`` changes, on the main thread
    /// and before the notification returns: closing the microphone starts before the Mac goes to sleep.
    public func start(changed: @escaping (Bool) -> Void) {
        guard relay == nil else { return }
        self.changed = changed
        absences = Self.absences(in: read())
        let relay = Relay { [weak self] name in self?.received(name) }
        relay.observe(workspace: workspace, distributed: distributed)
        self.relay = relay
    }

    public func stop() {
        relay?.stop(workspace: workspace, distributed: distributed)
        relay = nil
        changed = nil
        for task in returning.values { task.cancel() }
        returning = [:]
        absences = []
    }

    /// Asks the system again, right before acting on what was heard: a lock whose notification has not come yet
    /// still counts.
    public func confirmPresent() -> Bool {
        guard isObserving else { return false }
        update { $0.formUnion(Self.absences(in: read())) }
        return isPresent
    }

    private static func absences(in facts: Facts) -> Set<Absence> {
        var found: Set<Absence> = []
        if facts.locked { found.insert(.locked) }
        if !facts.onScreen { found.insert(.otherUser) }
        if facts.displayAsleep { found.insert(.displayOff) }
        return found
    }

    private func received(_ name: Notification.Name) {
        switch name {
        case Self.screenLocked: left(.locked)
        case Self.screenUnlocked:
            // The person typed the password: nothing to wait for.
            update { $0.remove(.locked) }
        case NSWorkspace.willSleepNotification: left(.asleep)
        case NSWorkspace.didWakeNotification: back(.asleep)
        case NSWorkspace.screensDidSleepNotification: left(.displayOff)
        case NSWorkspace.screensDidWakeNotification: back(.displayOff)
        case NSWorkspace.sessionDidResignActiveNotification: left(.otherUser)
        case NSWorkspace.sessionDidBecomeActiveNotification: back(.otherUser)
        default: break
        }
    }

    private func left(_ absence: Absence) {
        returning.removeValue(forKey: absence)?.cancel()
        update { $0.insert(absence) }
    }

    /// Awake, or back in front: only after a moment, and only if the screen did not come back locked.
    private func back(_ absence: Absence) {
        guard absences.contains(absence) else { return }
        returning[absence]?.cancel()
        returning[absence] = Task { [weak self, sleep, settle] in
            do { try await sleep(settle) } catch { return }
            guard let self, !Task.isCancelled else { return }
            returning[absence] = nil
            let locked = read().locked
            update { absences in
                if locked { absences.insert(.locked) }
                absences.remove(absence)
            }
        }
    }

    private func update(_ change: (inout Set<Absence>) -> Void) {
        let before = absences
        change(&absences)
        guard absences != before else { return }
        ShortcutTrace.log("session present=\(absences.isEmpty) "
            + "away=[\(absences.map(\.rawValue).sorted().joined(separator: ","))]", category: "wake")
        if before.isEmpty != absences.isEmpty { changed?(absences.isEmpty) }
    }

    /// Selector-based observer: the distributed center holds back notifications for an app that is not in front
    /// unless asked, by selector, to deliver at once, and this app is almost never in front.
    private final class Relay: NSObject, Sendable {
        private let handler: @MainActor @Sendable (Notification.Name) -> Void

        init(handler: @escaping @MainActor @Sendable (Notification.Name) -> Void) { self.handler = handler }

        @MainActor func observe(workspace: NotificationCenter, distributed: NotificationCenter) {
            for name in [NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification,
                         NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                         NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
                workspace.addObserver(self, selector: #selector(received(_:)), name: name, object: nil)
            }
            for name in [SessionPresence.screenLocked, SessionPresence.screenUnlocked] {
                if let distributed = distributed as? DistributedNotificationCenter {
                    distributed.addObserver(self, selector: #selector(received(_:)), name: name, object: nil,
                                            suspensionBehavior: .deliverImmediately)
                } else {
                    distributed.addObserver(self, selector: #selector(received(_:)), name: name, object: nil)
                }
            }
        }

        @MainActor func stop(workspace: NotificationCenter, distributed: NotificationCenter) {
            workspace.removeObserver(self)
            distributed.removeObserver(self)
        }

        @objc private nonisolated func received(_ notification: Notification) {
            let name = notification.name
            if Thread.isMainThread {
                MainActor.assumeIsolated { handler(name) }
            } else {
                DispatchQueue.main.async { [self] in handler(name) }
            }
        }
    }
}
