import Foundation
import VersaillesCore

/// "Ativar escuta" asks to be listened to until told otherwise: after each request the microphone goes on for a while, so the next one
/// needs no button. The Mac's open conversation, whatever the open window after a request is set to; that one is of the listening for the
/// name (`WakeController`). It is on the pill the whole time, and closed at the end: between requests the microphone is either shown
/// listening or off.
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
        /// The conversation is over, with nothing listening that would tell it.
        var over: @Sendable () async -> Void = {}
    }

    private let voice: CalledVoiceIO
    private let session: Session
    private let volume: @Sendable (_ lowered: Bool) -> Void
    /// How long it waits for the next request.
    private let window: @Sendable () -> Duration
    /// A request just ended still tidies up.
    private let pause: Duration
    /// What went wrong stays on the pill this long first.
    private let reading: Duration
    private var waiting: Task<Void, Never>?
    /// The microphone is open for the next request, or about to be, with nothing running.
    private(set) var goesOn = false
    private var stop: InterruptSource?
    private var toRead = false

    init(voice: CalledVoiceIO, session: Session, window: @escaping @Sendable () -> Duration,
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
        case let .interrupted(source): stop = source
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
            // As on the Mac, "para" and a hand on the mouse or the keyboard are only about the request. A step refused on the way only
            // explains itself.
            if let stop, ![.voice, .userMouse, .userKeyboard].contains(stop) { voice.endConversation() }
            toRead = stop != .voice
        case .error:
            toRead = true
        case .idle:
            let isRead = toRead
            (stop, toRead) = (nil, false)
            let (isConversing, ended) = (voice.isConversing, voice.conversationsEnded)
            waiting = Task {
                guard isConversing else {
                    voice.endConversation()
                    if voice.isOpen { await voice.stopListening() }
                    return
                }
                await goOn(after: isRead ? reading : pause, inItsPlace: isRead, unlessEndedSince: ended)
            }
        default:
            // Interrupted by a new request: that one goes on.
            (stop, toRead) = (nil, false)
        }
    }

    /// `inItsPlace`: something is on the pill to be read.
    private func goOn(after wait: Duration, inItsPlace isRead: Bool, unlessEndedSince ended: Int) async {
        guard (try? await Task.sleep(for: wait)) != nil, !Task.isCancelled else { return }
        guard voice.conversationsEnded == ended else {
            // Closed meanwhile by the person, with the session at rest: nothing else tells.
            if voice.isOpen { await voice.stopListening() }
            return await session.over()
        }
        guard session.hearsHere() else {
            voice.endConversation()
            if voice.isOpen { await voice.stopListening() }
            await session.over()
            // A question or an error says by itself what to do now.
            if !isRead { await session.tellHow() }
            return
        }
        goesOn = true
        voice.goOn()
        guard await session.listen() else {
            // Nobody at the computer. A request of the person that came first is what cancels this.
            guard !Task.isCancelled else { return }
            voice.endConversation()
            return await session.over()
        }
        guard (try? await Task.sleep(for: window())) != nil else { return }
        while voice.isHearing { guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return } }
        guard !Task.isCancelled else { return }
        voice.endConversation()
        await session.close()
    }
}
