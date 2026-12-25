/// Why nothing on the screen can be seen or touched now. Only the person can change it, so they are told.
public enum ScreenOutOfReach: String, Error, Hashable, Sendable, CaseIterable {
    case locked
    /// A window of the system that asks for a permission or a password. It is for the person alone, and nothing else
    /// answers while it is open.
    case systemWindow
}
