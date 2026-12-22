import Foundation

/// Whether the tap of the Mac's sound (``SystemAudioTap``) may be used.
///
/// macOS has no public way to ask if it was allowed, and opening a tap for the first time is what makes the system ask
/// the person. So it is opened only after the person asked for it, and that is all that is kept: "allowed" is not, for
/// it can be taken back in System Settings. Refused, a tap gives zeros; then it rests, and is not tried at every phrase.
final class SystemAudioTapPermission: @unchecked Sendable {
    static let askedKey = "Versailles.systemAudio.asked"
    /// How long it rests after giving only zeros. An app that plays silence looks the same, so it is not forever.
    static let rest = 600.0

    static let shared = SystemAudioTapPermission()

    /// macOS 14.2 or newer.
    let isSupported: Bool
    private let defaults: UserDefaults
    private let now: @Sendable () -> Double
    private let lock = NSLock()
    private var restsUntil = -Double.infinity

    init(defaults: UserDefaults = .standard, isSupported: Bool = SystemAudioTapPermission.systemHasTaps,
         now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.defaults = defaults
        self.isSupported = isSupported
        self.now = now
    }

    static var systemHasTaps: Bool {
        if #available(macOS 14.2, *) { true } else { false }
    }

    /// The person was already through the system's question, whatever the answer.
    var wasAsked: Bool { defaults.bool(forKey: Self.askedKey) }

    var mayCapture: Bool { whyNotNow == nil }

    /// For the log.
    var whyNot: String { whyNotNow ?? "unknown" }

    private var whyNotNow: String? {
        guard isSupported, wasAsked else { return "screen recording not allowed" }
        return now() < lock.withLock({ restsUntil }) ? "system audio not allowed" : nil
    }

    /// The tap gave only zeros while something played.
    func refused() {
        let until = now() + Self.rest
        lock.withLock { restsUntil = until }
    }
}
