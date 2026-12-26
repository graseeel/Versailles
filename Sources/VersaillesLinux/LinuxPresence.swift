import VersaillesRuntime

/// Whether the person is at this computer: unlocked, awake, and theirs the session on the screen.
final class LinuxPresence: Sendable {}

extension WindowsSessionAssembly {
    /// `confirmPresent` stays nil until there is somebody to ask: the lock is known only from what the extension says, and closes the
    /// microphone and the question (`WindowsUIAction.personLeft`).
    func connectPresence(to dependencies: inout SessionCoordinator.Dependencies) {}
}
