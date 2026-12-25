#if canImport(AppKit)
import AppKit
import CoreGraphics
#elseif os(Windows)
import CWinNative
#endif
import Foundation

/// Whether the person is at this computer: unlocked, awake, with the display on, and theirs the session on screen.
///
/// Listening and screen actions run only then. With the screen locked, whoever walks by could otherwise give orders
/// by voice or have actions fire on a locked session. The display being off counts too: an open microphone keeps the
/// computer from going to sleep on its own.
///
/// Observes only between ``start(changed:)`` and ``stop()``.
@MainActor
public final class SessionPresence {
    public enum Absence: String, Hashable, Sendable, CaseIterable {
        case locked, asleep, displayOff, otherUser
    }

    /// System notifications translated into portable presence events.
    public enum Signal: Hashable, Sendable {
        case screenLocked, screenUnlocked
        case willSleep, didWake
        case displayOff, displayOn
        case sessionResigned, sessionActivated
    }

    /// Registers an observer delivering signals on the main actor; returns a closure that unregisters it.
    public typealias SignalSource = @MainActor (@escaping @MainActor @Sendable (Signal) -> Void) -> (@MainActor () -> Void)

    /// What the system says right now.
    public struct Facts: Hashable, Sendable {
        public var locked: Bool
        public var onScreen: Bool
        public var displayAsleep: Bool

        public init(locked: Bool, onScreen: Bool, displayAsleep: Bool = false) {
            self.locked = locked
            self.onScreen = onScreen
            self.displayAsleep = displayAsleep
        }

        #if canImport(AppKit)
        /// No session dictionary means no graphical session: treated as somebody else's.
        public static func current() -> Facts {
            guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else {
                return Facts(locked: false, onScreen: false)
            }
            return Facts(locked: (session["CGSSessionScreenIsLocked"] as? NSNumber)?.boolValue ?? false,
                         onScreen: (session[kCGSessionOnConsoleKey as String] as? NSNumber)?.boolValue ?? false,
                         displayAsleep: CGDisplayIsAsleep(CGMainDisplayID()) != 0)
        }
        #elseif os(Windows)
        public static func current() -> Facts {
            var locked: Int32 = 0, onScreen: Int32 = 1
            _ = versailles_win_session_facts(&locked, &onScreen)
            return Facts(locked: locked != 0, onScreen: onScreen != 0, displayAsleep: false)
        }
        #endif
    }

    private let startObserving: SignalSource
    private let read: @MainActor () -> Facts
    private let sleep: @Sendable (Duration) async throws -> Void
    /// After waking up, the lock may be announced a moment later than the wake: the state is read again after this.
    private let settle: Duration
    private var stopObserving: (@MainActor () -> Void)?
    private var changed: ((Bool) -> Void)?
    private var returning: [Absence: Task<Void, Never>] = [:]
    public private(set) var absences: Set<Absence> = []

    public init(observe: @escaping SignalSource, read: @escaping @MainActor () -> Facts,
                settle: Duration = .seconds(1),
                sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.startObserving = observe
        self.read = read
        self.settle = settle
        self.sleep = sleep
    }

    #if canImport(AppKit)
    static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    static let screenUnlocked = Notification.Name("com.apple.screenIsUnlocked")

    public convenience init() {
        self.init(workspace: NSWorkspace.shared.notificationCenter, distributed: DistributedNotificationCenter.default(),
                  read: Facts.current)
    }

    convenience init(workspace: NotificationCenter, distributed: NotificationCenter, read: @escaping @MainActor () -> Facts,
                     settle: Duration = .seconds(1),
                     sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.init(observe: { deliver in
            let relay = Relay { name in
                if let signal = Self.signal(for: name) { deliver(signal) }
            }
            relay.observe(workspace: workspace, distributed: distributed)
            return { relay.stop(workspace: workspace, distributed: distributed) }
        }, read: read, settle: settle, sleep: sleep)
    }
    #elseif os(Windows)
    public convenience init(host: WindowsUIHost? = nil) {
        self.init(observe: { deliver in
            guard let host else { return {} }
            let token = host.addPresenceListener { signal in
                Task { @MainActor in deliver(signal) }
            }
            return { host.removePresenceListener(token) }
        }, read: Facts.current)
    }
    #endif

    public var isObserving: Bool { stopObserving != nil }
    public var isPresent: Bool { isObserving && absences.isEmpty }

    /// Starts observing, from what the system says now. `changed` runs when ``isPresent`` changes, on the main thread
    /// and before the notification returns: closing the microphone starts before the computer goes to sleep.
    public func start(changed: @escaping (Bool) -> Void) {
        guard stopObserving == nil else { return }
        self.changed = changed
        absences = Self.absences(in: read())
        stopObserving = startObserving { [weak self] signal in self?.received(signal) }
    }

    public func stop() {
        stopObserving?()
        stopObserving = nil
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

    func received(_ signal: Signal) {
        switch signal {
        case .screenLocked: left(.locked)
        case .screenUnlocked:
            // The person typed the password: nothing to wait for.
            update { $0.remove(.locked) }
        case .willSleep: left(.asleep)
        case .didWake: back(.asleep)
        case .displayOff: left(.displayOff)
        case .displayOn: back(.displayOff)
        case .sessionResigned: left(.otherUser)
        case .sessionActivated: back(.otherUser)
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

    #if canImport(AppKit)
    private static func signal(for name: Notification.Name) -> Signal? {
        switch name {
        case Self.screenLocked: .screenLocked
        case Self.screenUnlocked: .screenUnlocked
        case NSWorkspace.willSleepNotification: .willSleep
        case NSWorkspace.didWakeNotification: .didWake
        case NSWorkspace.screensDidSleepNotification: .displayOff
        case NSWorkspace.screensDidWakeNotification: .displayOn
        case NSWorkspace.sessionDidResignActiveNotification: .sessionResigned
        case NSWorkspace.sessionDidBecomeActiveNotification: .sessionActivated
        default: nil
        }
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
    #endif
}
