import AppKit
import VersaillesCore
import VersaillesRuntime

/// Waits for an application to be in front by listening to `NSWorkspace.didActivateApplicationNotification`,
/// never by polling on a fixed sleep.
///
/// The observer is registered before the first check, so an activation that lands between the two is not
/// missed. The timeout is only a deadline: the answer comes as soon as the activation does.
public struct WorkspaceFrontApplicationWaiter: FrontApplicationWaiting {
    public init() {}

    public func waitUntilFront(_ app: AppRef, timeout: Duration) async -> Bool {
        let (activations, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let center = NSWorkspace.shared.notificationCenter
        let token = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil
        ) { _ in continuation.yield() }
        defer {
            center.removeObserver(token)
            continuation.finish()
        }
        if await Self.isFront(app) { return true }
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in activations where await Self.isFront(app) { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    @MainActor
    private static func isFront(_ app: AppRef) -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        if let bundleID = app.bundleID, let frontBundleID = front.bundleIdentifier {
            return bundleID.caseInsensitiveCompare(frontBundleID) == .orderedSame
        }
        return front.processIdentifier == app.pid
    }
}
