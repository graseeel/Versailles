import Foundation
import VersaillesCore
import VersaillesRuntime

/// After a request said with Falar, the microphone goes on for a while, so the next one needs no button: the Mac's
/// open conversation. It is on the pill the whole time, and closed at the end: between requests the microphone is
/// either shown listening or off.
actor OpenConversation {
    struct Session: Sendable {
        /// Shows the pill and opens the microphone, unless a request started meanwhile. False: it did not.
        var listen: @Sendable () async -> Bool
        /// Closes both, unless a request started meanwhile.
        var close: @Sendable () async -> Void
        /// There is a recognizer on this computer: nothing said without the shortcut goes to another one.
        var hearsHere: @Sendable () -> Bool = { true }
        /// Says that the shortcut is how to speak again.
        var tellHow: @Sendable () async -> Void = {}
    }

    /// Nil also with the name on: the listening for it has a window of its own after a request, and one microphone is enough.
    static func window(of settings: WakeSettings) -> Duration? {
        settings.isActive ? nil : settings.followUpDuration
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

    /// The person changed what `window` says. Turned off, it is off now: what waits closes, what was about to open does not, and what was
    /// being said goes nowhere. A request they started stays, and ends the conversation when it is done.
    func windowChanged() async {
        guard window() == nil, goesOn || waiting != nil else { return }
        let before = waiting
        waiting = nil
        before?.cancel()
        // It may be just opening the microphone.
        await before?.value
        voice.endConversation()
        if voice.isWaiting { await session.close() }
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
            let isRead = toRead
            (stopped, toRead) = (false, false)
            waiting = Task { await goOn(after: isRead ? reading : pause, inItsPlace: isRead) }
        default:
            // Interrupted by a new request: that one goes on.
            (stopped, toRead) = (false, false)
        }
    }

    /// `inItsPlace`: something is on the pill to be read.
    private func goOn(after wait: Duration, inItsPlace isRead: Bool) async {
        guard voice.isConversing, let window = window() else {
            voice.endConversation()
            if voice.isOpen { await voice.stopListening() }
            return
        }
        guard (try? await Task.sleep(for: wait)) != nil, !Task.isCancelled else { return }
        guard session.hearsHere() else {
            voice.endConversation()
            // A question or an error says by itself what to do now.
            if !isRead { await session.tellHow() }
            return
        }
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
