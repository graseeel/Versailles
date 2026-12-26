import Foundation

/// What the screen reader hears when the floating UI changes. The text is the same safe text drawn on the pill;
/// no focus changes and no word is announced twice in a row.
public final class WindowsNarration: @unchecked Sendable {
    public enum Surface: String, Sendable { case pill, invocationBar }

    private let lock = NSLock()
    private var last: [Surface: String] = [:]
    private let announce: @Sendable (Surface, String) -> Void

    public init(announce: @escaping @Sendable (Surface, String) -> Void) {
        self.announce = announce
    }

    /// Announces a new, non-empty message once. Redaction is identical to the visible overlay.
    public func show(_ text: String?, on surface: Surface) {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let safe = WindowsOverlay.drawn(text)
        guard !safe.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let shouldAnnounce = lock.withLock { () -> Bool in
            guard last[surface] != safe else { return false }
            last[surface] = safe
            return true
        }
        if shouldAnnounce { announce(surface, safe) }
    }

    /// A surface that went away starts clean: a later appearance may be announced again.
    public func hide(_ surface: Surface) {
        lock.withLock { last[surface] = nil }
    }
}
