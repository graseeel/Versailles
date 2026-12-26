import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// The panel's voice when the request was already heard: "Versailles, abre o YouTube" brings its own request, so
/// no microphone opens. The panel gets the words as if they had just been said to it, and does the rest as always.
public struct HeardVoice: InvocationVoiceControlling {
    public let events: AsyncStream<VoiceEvent>
    public let errors = AsyncStream<VersaillesError> { _ in }
    public let level: AsyncStream<Float>
    private let transcript: Transcript
    private let speak: AsyncStream<VoiceEvent>.Continuation
    private let sound: AsyncStream<Float>.Continuation

    /// `soundWhileSaid`: whether this Mac played sound while the words were said. `isJudgedRequest`: they had no name and
    /// passed `isForTheAssistant` as in silence. `measured`: what the microphone says of them. `goesOn`: as `Transcript.goesOn`.
    public init(request: String, origin: RequestOrigin, locale: String, soundWhileSaid: Bool? = nil, isJudgedRequest: Bool = false,
                measured: MeasuredVoice? = nil, goesOn: GoingOn? = nil, continuesLastAction: Bool = false) {
        let now = Date()
        var transcript = Transcript(id: UUID(), text: request, isFinal: true, locale: locale,
                                startedAt: now, updatedAt: now, providerID: "apple-speech", origin: origin,
                                soundWhileSaid: soundWhileSaid, isJudgedRequest: isJudgedRequest)
        transcript.measured = measured
        transcript.goesOn = goesOn
        transcript.continuesLastAction = continuesLastAction
        self.transcript = transcript
        (events, speak) = AsyncStream.makeStream()
        (level, sound) = AsyncStream.makeStream()
    }

    public func startListening(locale: String, format: AudioFormat) async throws {
        sound.yield(0)
        speak.yield(.userSpeechStarted)
        speak.yield(.transcript(transcript))
        speak.yield(.endpointReached)
    }

    /// Whether words heard in the open window, without the assistant's name, are for it. Decided on this Mac, before
    /// anything opens or leaves it: talk with somebody else in the room goes nowhere (`OpenMicrophoneFilter`). A few short words
    /// said right after an exchange, or more that ask for something, are the exception (`RecentConversation.mayGoOn`).
    ///
    /// `soundPlaying`: another process of this Mac is playing sound (nil: it cannot tell, read as playing). The words may
    /// then come from the loudspeaker, and only what does no harm passes: media, volume, scrolling, stopping, going
    /// back, a new tab or window. The rest needs the name or the shortcut.
    ///
    /// `lastActionLine`: what the request before left to go on with (`RecentRequest`). `conversation`: what was just said
    /// and answered, which "e menos 200?" goes on with. `question`: "Which one: …?", while it waits for "o do Caio". Never over
    /// sound: a video says such things too.
    public static func isForTheAssistant(
        _ request: String, fastPath: FastPathEngine, locale: String, soundPlaying: Bool?, lastActionLine: String? = nil,
        conversation: RecentConversation? = nil, question: ItemQuestion? = nil
    ) -> Bool {
        if soundPlaying == false, question?.isAnswered(by: request) == true { return true }
        if soundPlaying == false, let goesOn = conversation?.goesOn(request, locale: locale) { return goesOn }
        // "Você pode cancelar isso?", "chega, não quero mais": with nothing running, they are for somebody there.
        if StopPhrases.isTalkAtRest(normalized: TextNormalizer.normalize(request)) { return false }
        let now = Date()
        let heard = Transcript(id: UUID(), text: request, isFinal: true, locale: locale,
                               startedAt: now, updatedAt: now, providerID: "apple-speech", origin: .openMicrophone,
                               soundWhileSaid: soundPlaying != false)
        let decision = fastPath.evaluate(transcript: heard, sessionOpen: true, snapshot: nil, lastActionLine: lastActionLine)
        guard soundPlaying == false else {
            // "Vai pro meio", "pula 10": the session drops them when the screen has no player.
            return decision.onlyMovesTheScreen(saying: request, after: lastActionLine) || fastPath.playerRequest(heard) != nil
        }
        // "Ela é cheia": the same.
        return OpenMicrophoneFilter.isForTheAssistant(request, route: decision.route) || fastPath.playerRequest(heard)?.isHeardWrong == true
    }

    /// Whether the grammar does these words now, without a model and without a question.
    public static func actsAtOnce(_ request: String, calledByName: Bool, fastPath: FastPathEngine, locale: String,
                                  lastActionLine: String? = nil) -> Bool {
        let now = Date()
        let heard = Transcript(id: UUID(), text: request, isFinal: true, locale: locale, startedAt: now, updatedAt: now,
                               providerID: "apple-speech", origin: calledByName ? .wakePhrase : .openMicrophone, soundWhileSaid: false)
        let decision = fastPath.evaluate(transcript: heard, sessionOpen: true, snapshot: nil, lastActionLine: lastActionLine)
        return decision.isDoneAtOnce
    }

    /// What also passes over sound when nobody can tell who spoke: opening or closing, by its name, something that exists.
    /// Not for words this Mac was playing, nor for some that it was.
    public static func opensOrClosesByName(_ request: String, fastPath: FastPathEngine, locale: String, lastActionLine: String? = nil) -> Bool {
        let now = Date()
        let heard = Transcript(id: UUID(), text: request, isFinal: true, locale: locale,
                               startedAt: now, updatedAt: now, providerID: "apple-speech", origin: .openMicrophone, soundWhileSaid: true)
        let decision = fastPath.evaluate(transcript: heard, sessionOpen: true, snapshot: nil, lastActionLine: lastActionLine)
        return fastPath.opensOrClosesByName(decision, in: heard)
    }

    /// Whether what an order is about is on this Mac now (`TargetHere`), for one the microphone could prove neither way: it then
    /// needs no name. One nobody measured is only kept from coming in front of whoever is writing. One line in the log, without the words.
    public static func hasItsTarget(_ request: String, measured: MeasuredVoice?, on target: TargetHere, fastPath: FastPathEngine, locale: String) async -> Bool {
        let began = ContinuousClock.now
        let isHere = await target.isHere(for: request, measured: measured, fastPath: fastPath, locale: locale)
        ShortcutTrace.log("target of the order: \(isHere ? "here" : "not here") measured=\(measured?.rawValue ?? "none") "
            + "after=\(Int((ContinuousClock.now - began) / .milliseconds(1))) ms", category: "wake")
        return isHere
    }

    /// The same for a conversation the person opened, where the name is heard with the request: called by `names`, the
    /// words pass whatever plays, and the safety gate asks before what cannot be taken back.
    public static func isForTheConversation(
        _ request: String, fastPath: FastPathEngine, locale: String, soundPlaying: Bool?, names: WakePhraseDetector,
        lastActionLine: String? = nil, conversation: RecentConversation? = nil, question: ItemQuestion? = nil
    ) -> Bool {
        if case .match(_, _?) = names.evaluate(request, isFinal: true, overSound: soundPlaying != false) { return true }
        return isForTheAssistant(request, fastPath: fastPath, locale: locale, soundPlaying: soundPlaying, lastActionLine: lastActionLine,
                                 conversation: conversation, question: question)
    }

    /// What to say when words of an open conversation were ignored only because something plays: how to be heard. Nil
    /// when they are not a clear request, a whole local command or an order for something to be done, or when there is
    /// no name to say. It runs nothing.
    public static func hintOverSound(
        for request: String, fastPath: FastPathEngine, locale: String, phrases: [String],
        preferredLanguages: [String] = Locale.preferredLanguages, lastActionLine: String? = nil
    ) -> String? {
        guard let name = phrases.first else { return nil }
        let now = Date()
        let heard = Transcript(id: UUID(), text: request, isFinal: true, locale: locale,
                               startedAt: now, updatedAt: now, providerID: "apple-speech", origin: .openMicrophone)
        let decision = fastPath.evaluate(transcript: heard, sessionOpen: true, snapshot: nil, lastActionLine: lastActionLine)
        let isWholeCommand = decision.route == .local && !decision.stop && decision.clarification == nil && decision.remainder == nil
        guard isWholeCommand || CalledByName.opensWithAnOrder(request) || fastPath.playerRequest(heard)?.isHeardWrong == false else { return nil }
        return SpokenMessages.isPortuguese(preferredLanguages)
            ? "Com som tocando, diga \(name) antes" : "While sound is playing, say \(name) first"
    }

    public func stopListening() async {
        speak.finish()
        sound.finish()
    }
}
