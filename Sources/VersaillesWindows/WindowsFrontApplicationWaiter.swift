import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// Waits until the application the turn opened is the one in front.
///
/// The Calculator, a browser and a Store app often hand the window to another process: the number that opened is
/// then not the one in front, and a wait that only compares that number runs to the end of the three seconds.
public struct WindowsFrontApplicationWaiter: FrontApplicationWaiting {
    public init() {}

    public func waitUntilFront(_ app: AppRef, timeout: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while true {
            if Self.isFront(app) { return true }
            if clock.now >= deadline || Task.isCancelled { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    /// The same process, or another process of the same program.
    static func isFront(_ app: AppRef) -> Bool {
        guard let front = foregroundWindow() else { return false }
        if front.pid == app.pid { return true }
        guard let wanted = app.bundleID, let seen = front.appRef.bundleID else { return false }
        if wanted.caseInsensitiveCompare(seen) == .orderedSame { return true }
        let (asked, shown) = (executableStem(ofPath: applicationPath(ofIdentity: wanted)).lowercased(),
                              executableStem(ofPath: applicationPath(ofIdentity: seen)).lowercased())
        return !asked.isEmpty && asked == shown
    }
}
