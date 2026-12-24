import Foundation
import VersaillesCore

/// Whether the tap of the Mac's sound (``SystemAudioTap``) may be used.
///
/// macOS has no public way to ask if it was allowed, and opening a tap for the first time is what makes the system ask
/// the person. So it is opened only after the person asked for it, and that is kept. Refused, a tap gives zeros; then it
/// rests, and is not tried at every phrase.
///
/// An app that plays silence gives the same zeros. So it is also kept that the tap gave sound since the person was last
/// asked, and from then on it does not rest. Its zeros are silence only after it gave sound in this run of the app: the
/// person can take the permission back in System Settings, and what was kept from before cannot know that.
final class SystemAudioTapPermission: @unchecked Sendable {
    static let askedKey = "Versailles.systemAudio.asked"
    static let heardKey = "Versailles.systemAudio.heard"
    /// How long it rests after giving only zeros. Before the first sound nobody knows what they are, so it is not forever.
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
    /// It gave sound since the app opened.
    private var isHeard = false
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
        // The answer may be another one now.
        defaults.removeObject(forKey: Self.heardKey)
        lock.withLock { isHeard = false }
        guard let capture = try? await open({ [weak self] audio, _ in
            guard audio.hasSound else { return }
            self?.gaveSound()
            isOver.withValue { $0 = true }
        }, { _ in isOver.withValue { $0 = true } }) else { return false }
        defaults.set(true, forKey: Self.askedKey)
        lock.withLock { restsUntil = -.infinity }
        for _ in 0..<checks where !isOver.read({ $0 }) && !Task.isCancelled { try? await Task.sleep(for: interval) }
        capture.close()
        return true
    }

    /// Opens the tap for what the Mac plays, and keeps that it gave sound.
    func capture(
        onAudio: @escaping SystemAudioTap.OnAudio, onStop: @escaping @Sendable (String) -> Void
    ) async throws -> SystemAudioReference.Capture {
        guard mayCapture else { throw VersaillesError.permissionDenied(.screenRecording) }
        var capture = try await open({ [weak self] audio, time in
            if let self, !lock.withLock({ isHeard }), audio.hasSound { gaveSound() }
            onAudio(audio, time)
        }, onStop)
        capture.givesZerosWhenRefused = !lock.withLock { isHeard }
        capture.gaveSoundBefore = defaults.bool(forKey: Self.heardKey)
        return capture
    }

    private func gaveSound() {
        lock.withLock { isHeard = true }
        defaults.set(true, forKey: Self.heardKey)
    }

    /// The tap gave only zeros while something played.
    func refused() {
        let until = now() + Self.rest
        lock.withLock { restsUntil = until }
    }
}
