import Foundation
import VersaillesPlatform
import VersaillesRuntime

/// Closes what the person opened and did not use: a microphone nobody talks to, one with a television that never stops, and an empty field
/// nobody types in. The rule and its times are the ones of the Mac's panel (`InvocationSession`); here it is told what the bar and the
/// microphone do.
///
/// Nothing is counted while neither is open, with the shortcut held, or with something written.
final class UnusedInvocation: @unchecked Sendable {
    /// Why it closed.
    enum Ending: Equatable, Sendable {
        /// Nobody typed in the empty field.
        case untyped
        /// Nobody spoke.
        case unheard
        /// The shortcut came up, and what was said with it was no words.
        case notUnderstood
        /// Somebody speaks without end, or the words of it never came.
        case neverEnded
    }

    private let lock = NSLock()
    private var session: InvocationSession?
    private var count: Task<Void, Never>?
    private var hasKeyboard = false
    /// What was being said became words for the assistant.
    private var gaveWords = false
    /// The shortcut is what ends this speech, and not a pause.
    private var isHeld = false
    /// The keys are down, or it listens until it is told otherwise: a speech takes as long as the person wants.
    private var hasNoLimit = false
    private var speechBegan: ContinuousClock.Instant?
    private let clock: any InvocationClock
    private let sleep: @Sendable (Duration) async throws -> Void
    private let close: @Sendable (Ending) -> Void

    /// `close`: nobody used it. Told once for each one opened, on no thread in particular.
    init(clock: any InvocationClock = ContinuousInvocationClock(),
         sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
         close: @escaping @Sendable (Ending) -> Void) {
        (self.clock, self.sleep, self.close) = (clock, sleep, close)
    }

    deinit { count?.cancel() }

    /// How long until it closes by itself; nil while nothing is counted.
    var left: Duration? { lock.withLock { session?.remainingTimeout } }

    /// The microphone opened. `limit`: how long it waits for somebody to speak. `isDown`: the shortcut still is. `goesOn`: "Ativar escuta".
    func listens(held: Bool, isDown: Bool? = nil, goesOn: Bool = false, limit: Duration = InvocationConfiguration.defaultIdleTimeout) {
        change {
            (isHeld, gaveWords, hasNoLimit, speechBegan) = (held, false, (isDown ?? held) || goesOn, nil)
            session = opened(InvocationConfiguration(idleTimeout: limit))
            // The keys down mean talking.
            if held { _ = session?.handle(.userSpeechStarted) }
        }
    }

    /// The shortcut came up: the end of what was said with it is due.
    func released() { change { if isHeld { hasNoLimit = false } } }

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
        if isOver { close(.notUnderstood) }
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

    /// What is left for a speech to end.
    private var leftToSpeak: Duration? { speechBegan.map { InvocationConfiguration.speechLimit - $0.duration(to: clock.now) } }

    /// One wait, up to the time there is; none when there is no time to count.
    private func countAgain() {
        count?.cancel()
        speechBegan = session?.state == .voice && !hasNoLimit ? speechBegan ?? clock.now : nil
        count = (session?.remainingTimeout ?? leftToSpeak).map { left in
            Task { [weak self, sleep] in
                guard (try? await sleep(left)) != nil, !Task.isCancelled else { return }
                self?.timeIsUp()
            }
        }
    }

    private func timeIsUp() {
        let ending = lock.withLock { () -> Ending? in
            let neverEnded = leftToSpeak.map { $0 <= .zero } == true, wasListening = session?.state == .ready
            guard neverEnded || session?.checkTimeout().isEmpty == false else {
                countAgain()
                return nil
            }
            (session, count, speechBegan) = (nil, nil, nil)
            return neverEnded ? .neverEnded : wasListening ? .unheard : .untyped
        }
        if let ending { close(ending) }
    }
}
