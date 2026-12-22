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
    typealias Open = @Sendable (
        @escaping SystemAudioTap.OnAudio, @escaping @Sendable (String) -> Void
    ) async throws -> SystemAudioReference.Capture

    static let shared = SystemAudioTapPermission()

    /// macOS 14.2 or newer.
    let isSupported: Bool
    private let defaults: UserDefaults
    private let now: @Sendable () -> Double
    private let lock = NSLock()
    private var restsUntil = -Double.infinity
    private var isAsking = false
    private let open: Open

    init(defaults: UserDefaults = .standard, isSupported: Bool = SystemAudioTapPermission.systemHasTaps,
         now: @escaping @Sendable () -> Double = { ProcessInfo.processInfo.systemUptime },
         open: @escaping Open = { try await SystemAudioTap.capture(onAudio: $0, onStop: $1) }) {
        self.open = open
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
        let (isAsking, restsUntil) = lock.withLock { (self.isAsking, self.restsUntil) }
        // The zeros of a question still on the screen are not a refusal.
        if isAsking { return "system audio being asked" }
        return now() < restsUntil ? "system audio not allowed" : nil
    }

    /// Opens the tap once, which makes macOS ask. Only for a click of the person. It stays open until some sound comes,
    /// or for as long as an answer may take: nothing says when the person answered.
    /// False when it could not be opened, and then nothing was asked.
    func ask(checks: Int = 150, every interval: Duration = .milliseconds(200)) async -> Bool {
        guard isSupported else { return false }
        let isFirst = lock.withLock { () -> Bool in
            defer { isAsking = true }
            return !isAsking
        }
        guard isFirst else { return true }
        defer { lock.withLock { isAsking = false } }
        let isOver = MacLockedState(false)
        guard let capture = try? await open({ audio, _ in
            if audio.hasSound { isOver.withValue { $0 = true } }
        }, { _ in isOver.withValue { $0 = true } }) else { return false }
        defaults.set(true, forKey: Self.askedKey)
        lock.withLock { restsUntil = -.infinity }
        for _ in 0..<checks where !isOver.read({ $0 }) && !Task.isCancelled { try? await Task.sleep(for: interval) }
        capture.close()
        return true
    }

    /// The tap gave only zeros while something played.
    func refused() {
        let until = now() + Self.rest
        lock.withLock { restsUntil = until }
    }
}
