// PORT: an older form of `VersaillesWindows/OpenConversation.swift`, until Linux has what that one asks of the system.
import Foundation
import VersaillesCore

/// After a request said with Falar, the microphone goes on for a while, so the next one needs no button: the Mac's
/// open conversation. It is on the pill the whole time, and closed at the end: between requests the microphone is
/// either shown listening or off.
actor OpenConversation {
    struct Session: Sendable {
        /// Shows the pill and opens the microphone, unless a request started meanwhile. False: it did not.
        var listen: @Sendable () async -> Bool
        /// Closes both, unless a request started meanwhile.
        var close: @Sendable () async -> Void
    }

    private let voice: CalledVoiceIO
    private let session: Session
    private let volume: @Sendable (_ lowered: Bool) -> Void
    /// Nil: the person turned the open window off.
    private let window: @Sendable () -> Duration?
    /// A request just ended still tidies up.
    private let pause: Duration
    /// What went wrong stays on the pill this long first.
    private let reading: Duration
    private var waiting: Task<Void, Never>?
    private var goesOn = false
    private var stopped = false
    private var toRead = false

    init(voice: CalledVoiceIO, session: Session, window: @escaping @Sendable () -> Duration?,
         volume: @escaping @Sendable (_ lowered: Bool) -> Void, pause: Duration = .milliseconds(300), reading: Duration = .seconds(3)) {
        self.voice = voice
        self.session = session
        self.window = window
        self.volume = volume
        self.pause = pause
        self.reading = reading
    }

    func handle(_ event: AgentEvent) {
        switch event {
        case .interrupted: stopped = true
        case let .stateChanged(state): changed(to: state)
        default: break
        }
    }

    func end() {
        waiting?.cancel()
        voice.endConversation()
    }

    private func changed(to state: AgentState) {
        voice.setAsking(state == .awaitingConfirmation)
        // The sound is not kept low through a whole open window, only while a request is said.
        volume(state == .listening && !goesOn)
        if state == .listening, goesOn { return }
        waiting?.cancel()
        goesOn = false
        switch state {
        case .interrupted:
            // The person stopped it, and with it the conversation. A step refused on the way only explains itself.
            if stopped { voice.endConversation() }
            toRead = true
        case .error:
            toRead = true
        case .idle:
            let wait = toRead ? reading : pause
            (stopped, toRead) = (false, false)
            waiting = Task { await goOn(after: wait) }
        default:
            // Interrupted by a new request: that one goes on.
            (stopped, toRead) = (false, false)
        }
    }

    private func goOn(after wait: Duration) async {
        guard voice.isConversing, let window = window() else {
            if voice.isOpen { await voice.stopListening() }
            return
        }
        guard (try? await Task.sleep(for: wait)) != nil, !Task.isCancelled else { return }
        goesOn = true
        voice.goOn()
        guard await session.listen() else { return }
        guard (try? await Task.sleep(for: window)) != nil else { return }
        while voice.isHearing { guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return } }
        guard !Task.isCancelled else { return }
        voice.endConversation()
        await session.close()
    }
}
