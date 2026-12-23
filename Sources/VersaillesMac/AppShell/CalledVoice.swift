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
    private let sound: SoundWatch?
    private let measure: @Sendable (Transcript) -> MeasuredVoice?

    /// `soundPlaying`: read the whole time the microphone is open, for words nobody held a key for; every transcript says
    /// whether it was true at any moment. `soundBefore`: the same for the call that opened it. `measure`: what the microphone
    /// says of a final heard over sound (`Transcript.measured`).
    public init(
        _ base: any InvocationVoiceControlling, origin: RequestOrigin,
        soundPlaying: (@Sendable () async -> Bool?)? = nil, soundBefore: Bool? = nil,
        measure: @escaping @Sendable (Transcript) -> MeasuredVoice? = { _ in nil }
    ) {
        self.measure = measure
        self.base = base
        self.origin = origin
        sound = soundPlaying.map { SoundWatch(reading: $0, heard: soundBefore == true) }
    }

    /// Single consumer, like the stream it wraps: when the reader stops, the source is released too.
    public var events: AsyncStream<VoiceEvent> {
        let (events, marked) = AsyncStream<VoiceEvent>.makeStream()
        let forwarding = Task { [source = base.events, origin, sound, measure] in
            for await event in source {
                var event = Self.mark(event, origin: origin)
                if let sound, case var .transcript(transcript) = event {
                    transcript.soundWhileSaid = await sound.heardSoFar()
                    if transcript.isFinal, transcript.soundWhileSaid == true { transcript.measured = measure(transcript) }
                    event = .transcript(transcript)
                }
                marked.yield(event)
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
