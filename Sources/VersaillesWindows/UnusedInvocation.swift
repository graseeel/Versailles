import Foundation
import VersaillesPlatform
import VersaillesRuntime

/// Closes what the person opened and did not use: a microphone nobody talks to, and an empty field nobody types in. The rule and its
/// times are the ones of the Mac's panel (`InvocationSession`); here it is told what the bar and the microphone do.
///
/// Nothing is counted while neither is open, with the shortcut held, or with something written.
final class UnusedInvocation: @unchecked Sendable {
    private let lock = NSLock()
    private var session: InvocationSession?
    private var count: Task<Void, Never>?
    private var hasKeyboard = false
    /// What was being said became words for the assistant.
    private var gaveWords = false
    /// The shortcut is what ends this speech, and not a pause.
    private var isHeld = false
    private let clock: any InvocationClock
    private let sleep: @Sendable (Duration) async throws -> Void
    private let close: @Sendable () -> Void

    /// `close`: nobody used it. Told once for each one opened, on no thread in particular.
    init(clock: any InvocationClock = ContinuousInvocationClock(),
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         close: @escaping @Sendable () -> Void) {
        (self.clock, self.sleep, self.close) = (clock, sleep, close)
    }

    deinit { count?.cancel() }

    /// How long until it closes by itself; nil while nothing is counted.
    var left: Duration? { lock.withLock { session?.remainingTimeout } }

    /// The microphone opened. `limit`: how long it waits for somebody to speak.
    func listens(held: Bool, limit: Duration = InvocationConfiguration.defaultIdleTimeout) {
        change {
            (isHeld, gaveWords) = (held, false)
            session = opened(InvocationConfiguration(idleTimeout: limit))
            // The keys down mean talking.
            if held { _ = session?.handle(.userSpeechStarted) }
        }
    }

    /// Only the field is there. One that was typed into already goes on as it is.
    func types() {
        change {
            if case .text? = session?.state { return }
            session = opened(InvocationConfiguration(mode: .textOnly))
        }
    }

    /// Neither is there, or a request is under way.
    func ends() { change { session = nil } }

    func field(_ field: InvocationField) {
        change {
            guard field != .gone else { return hasKeyboard = false }
            hasKeyboard = field != .left
            _ = session?.handle(.keyboardFocusChanged(hasKeyboard))
            // Whether there is something in it is all that counts, and all that is told. A space typed is somebody there.
            _ = session?.handle(.textChanged(field == .written ? "." : ""))
            if field == .touched { _ = session?.handle(.keyPressed) }
        }
    }

    /// What the session heard. The shortcut that came up with nothing said is one that nobody used: no more speech is coming.
    func hears(_ event: VoiceEvent) {
        let isOver = change { () -> Bool in
            switch event {
            case .userSpeechStarted:
                _ = session?.handle(.userSpeechStarted)
            case let .transcript(heard):
                if heard.isFinal, heard.text.contains(where: { $0.isLetter || $0.isNumber }) { gaveWords = true }
            case .endpointReached:
                defer { gaveWords = false }
                if gaveWords { _ = session?.handle(.endpointReached); return false }
                guard session?.state == .voice else { return false }
                if isHeld { session = nil; return true }
                // A noise, or talk with somebody else: the time goes on from where it was.
                _ = session?.handle(.speechSetAside)
            default: break
            }
            return false
        }
        if isOver { close() }
    }

    private func opened(_ configuration: InvocationConfiguration) -> InvocationSession {
        var session = InvocationSession(configuration: configuration, clock: clock)
        _ = session.start()
        _ = session.handle(.keyboardFocusChanged(hasKeyboard))
        return session
    }

    @discardableResult
    private func change<Result>(_ body: () -> Result) -> Result {
        lock.withLock {
            defer { countAgain() }
            return body()
        }
    }

    /// One wait, up to the time there is; none when there is no time to count.
    private func countAgain() {
        count?.cancel()
        count = session?.remainingTimeout.map { left in
            Task { [weak self, sleep] in
                guard (try? await sleep(left)) != nil, !Task.isCancelled else { return }
                self?.timeIsUp()
            }
        }
    }

    private func timeIsUp() {
        let isUnused = lock.withLock { () -> Bool in
            guard session?.checkTimeout().isEmpty == false else {
                countAgain()
                return false
            }
            (session, count) = (nil, nil)
            return true
        }
        if isUnused { close() }
    }
}
