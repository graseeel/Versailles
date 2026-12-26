/// Hold the shortcut to talk, tap it to type: the keys as they move, given to the Mac's own rule (`ShortcutHold`).
final class LinuxHoldToTalk: Sendable {
    /// `at`: when the keys moved, on the clock of `MicrophoneTail`: what was said from the press on is in the request.
    /// Nothing is sent here yet: the extension says only that they were let go (`WindowsUIAction.hotkeyPressed`).
    func keys(_ phase: ShortcutPhase, at time: UInt64) {}
}
