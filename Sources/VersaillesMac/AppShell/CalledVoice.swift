import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// The panel's voice, with every transcript marked with how the person called the assistant (`RequestOrigin`).
///
/// Transcription providers cannot know why the microphone is open; whoever opens the panel does. The router then
/// treats the words as a request, and never drops them as side conversation. A microphone read without this mark
/// (the session's own, left open after a request) stays `openMicrophone`.
public struct CalledVoice: InvocationVoiceControlling {
    private let base: any InvocationVoiceControlling
    private let origin: RequestOrigin
    /// Nil with the shortcut, which says who speaks.
    let sound: SoundWatch?
    private let measure: @Sendable (Transcript) async -> MeasuredVoice?
    private let call: UnwrittenCall?
    private let isJudged: Bool
    private let isItsTargetHere: @Sendable (String, MeasuredVoice) async -> Bool

    /// `isJudged`: without the name (`origin` is `openMicrophone`), the words are still for the assistant, unless this Mac may
    /// have said them (`Transcript.isJudgedRequest`). `soundPlaying`: read the whole time the microphone is open, for words nobody held a key for; every transcript says
    /// whether it was true at any moment. `soundBefore`: the same for the call that opened it. `measure`: what the microphone
    /// says of a final heard over sound (`Transcript.measured`). A final the loudspeaker said has no words here, unless they
    /// stop the assistant. `call`: the microphone starts with a call whose request nobody wrote yet. `isItsTargetHere`: asked of the
    /// ones `isJudged` counts for when the microphone could prove neither way.
    public init(
        _ base: any InvocationVoiceControlling, origin: RequestOrigin,
        soundPlaying: (@Sendable () async -> Bool?)? = nil, soundBefore: Bool? = nil,
        measure: @escaping @Sendable (Transcript) async -> MeasuredVoice? = { _ in nil }, call: UnwrittenCall? = nil,
        isJudged: Bool = false, isItsTargetHere: @escaping @Sendable (String, MeasuredVoice) async -> Bool = { _, _ in false }
    ) {
        self.isItsTargetHere = isItsTargetHere
        self.call = call
        self.isJudged = isJudged
        self.measure = measure
        self.base = base
        self.origin = origin
        sound = soundPlaying.map { SoundWatch(reading: $0, heard: soundBefore == true) }
    }

    /// Single consumer, like the stream it wraps: when the reader stops, the source is released too.
    public var events: AsyncStream<VoiceEvent> {
        let (events, marked) = AsyncStream<VoiceEvent>.makeStream()
        let forwarding = Task { [source = base.events, origin, sound, measure, call, isJudged, isItsTargetHere] in
            var call = call
            for await event in source {
                var event = Self.mark(event, origin: origin)
                if let sound, case var .transcript(transcript) = event {
                    transcript.soundWhileSaid = await sound.heardSoFar()
                    // Of all the words, the name too, as when the call brings its request.
                    if transcript.isFinal, transcript.soundWhileSaid == true, !StopPhrases.stopsTheAssistant(transcript.text) {
                        transcript.measured = await measure(transcript)
                        if transcript.measured == .loudspeaker { transcript.text = "" }
                    }
                    transcript.isJudgedRequest = isJudged && (transcript.soundWhileSaid == false || transcript.measured?.isSomebodyNear == true)
                    if isJudged, let measured = transcript.measured, measured.isInDoubt {
                        transcript.isJudgedRequest = await isItsTargetHere(call?.words(of: transcript) ?? transcript.text, measured)
                    }
                    event = .transcript(transcript)
                }
                for event in call?.take(event) ?? [event] { marked.yield(event) }
            }
            marked.finish()
        }
        marked.onTermination = { _ in forwarding.cancel() }
        return events
    }

    static func mark(_ event: VoiceEvent, origin: RequestOrigin) -> VoiceEvent {
        guard case var .transcript(transcript) = event else { return event }
        transcript.origin = origin
        return .transcript(transcript)
    }

    public var errors: AsyncStream<VersaillesError> { base.errors }
    public var level: AsyncStream<Float> { base.level }
    public var isListeningNow: Bool { get async { await base.isListeningNow } }

    public func startListening(locale: String, format: AudioFormat) async throws {
        await sound?.start()
        try await base.startListening(locale: locale, format: format)
    }

    public func stopListening() async {
        await sound?.stop()
        await base.stopListening()
    }

    public func stopListeningAfterTheRequest() async {
        await sound?.stop()
        await base.stopListeningAfterTheRequest()
    }

    public func setManualEndpointing(_ manual: Bool) async { await base.setManualEndpointing(manual) }
    public func finishUtterance() async { await base.finishUtterance() }
}

/// Remembers whether this Mac played sound at any moment since it began to watch.
actor SoundWatch {
    static let interval: Duration = .milliseconds(150)
    private let reading: @Sendable () async -> Bool?
    private var heard: Bool
    private var watching: Task<Void, Never>?

    init(reading: @escaping @Sendable () async -> Bool?, heard: Bool) {
        self.reading = reading
        self.heard = heard
    }

    deinit { watching?.cancel() }

    func start() {
        guard watching == nil else { return }
        watching = Task { [weak self] in
            // Once is enough: nothing takes it back.
            while !Task.isCancelled, await self?.heardSoFar() == false {
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    func stop() {
        watching?.cancel()
        watching = nil
    }

    /// Reads once more, so words that arrive between two readings are not missed.
    func heardSoFar() async -> Bool {
        if !heard, await reading() != false { heard = true }
        return heard
    }
}
