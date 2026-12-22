import AppKit

/// The app that was in front when the agent test mode started, given the front back whenever Versailles holds it.
///
/// Launching the test makes Versailles the active app, and its typing pill takes the keyboard: the session then
/// read Versailles' own window and the gate refused every click and key there ("Não posso clicar na janela do
/// próprio Versailles"; field test, 21/12/2026, 6 of 7 requests). The mode records the app in front before
/// Versailles takes it and brings it back with `NSRunningApplication.activate`, never with a script sent to it.
@MainActor
public final class AgentTestFrontApplication {
    public struct Running: Hashable, Sendable {
        public var pid: pid_t
        public var bundleID: String?

        public init(pid: pid_t, bundleID: String?) {
            self.pid = pid
            self.bundleID = bundleID
        }
    }

    public enum Restore: String, Hashable, Sendable {
        /// Nothing was recorded (Versailles itself was in front, or nothing was).
        case nothingRecorded
        case alreadyInFront
        /// Another app is in front, which the request itself may have opened while it was being said: it stays.
        case anotherAppInFront
        case broughtToFront
        /// The app quit since the test opened: nothing is brought forward in its place.
        case gone
        /// Asked to come forward but not in front after every check: the request goes on, and the gate still
        /// refuses Versailles' own window.
        case notInFront
    }

    /// How many times `restore` looks at the front after asking, one `pause` apart (about 1.2 s in the app).
    static let checks = 80
    static let pauseBetweenChecks: Duration = .milliseconds(15)

    private let ownPID: pid_t
    private let frontmost: @MainActor () -> Running?
    private let activate: @MainActor (Running) -> Bool
    private let pause: @MainActor (Duration) async -> Void
    public private(set) var recorded: Running?

    /// `activate` returns false when the app is no longer running. `pause` waits between two looks at the front;
    /// a test passes one that does not wait, so the outcome never depends on time.
    init(
        ownPID: pid_t,
        frontmost: @escaping @MainActor () -> Running?,
        activate: @escaping @MainActor (Running) -> Bool,
        pause: @escaping @MainActor (Duration) async -> Void
    ) {
        self.ownPID = ownPID
        self.frontmost = frontmost
        self.activate = activate
        self.pause = pause
    }

    /// The system's front, real activation and real pauses.
    public static func live() -> AgentTestFrontApplication {
        AgentTestFrontApplication(
            ownPID: ProcessInfo.processInfo.processIdentifier,
            frontmost: {
                NSWorkspace.shared.frontmostApplication.map {
                    Running(pid: $0.processIdentifier, bundleID: $0.bundleIdentifier)
                }
            },
            activate: { app in
                guard let running = NSRunningApplication(processIdentifier: app.pid), !running.isTerminated else {
                    return false
                }
                // Cooperative activation (macOS 14): Versailles yields the front, then asks the app to take it.
                NSApp.yieldActivation(to: running)
                _ = running.activate(from: NSRunningApplication.current, options: [])
                return true
            },
            pause: { try? await Task.sleep(for: $0) }
        )
    }

    /// Records the app in front now, unless it is Versailles. Call before Versailles takes the front.
    public func recordNow() {
        guard let front = frontmost(), front.pid != ownPID else { return }
        recorded = front
    }

    /// Brings the recorded app back when Versailles is in front, and returns once it is there, or after `checks` looks.
    /// Any other app keeps the front: a request in two parts opens the first one's app before it ends, and the second
    /// part happens there.
    @discardableResult
    public func restore() async -> Restore {
        guard let recorded else { return .nothingRecorded }
        let front = frontmost()
        if front?.pid == recorded.pid { return .alreadyInFront }
        guard front?.pid == ownPID else { return .anotherAppInFront }
        guard activate(recorded) else { return .gone }
        for _ in 0..<Self.checks {
            if frontmost()?.pid == recorded.pid { return .broughtToFront }
            await pause(Self.pauseBetweenChecks)
        }
        return frontmost()?.pid == recorded.pid ? .broughtToFront : .notInFront
    }
}
