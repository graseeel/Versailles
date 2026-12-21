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

    public init(_ base: any InvocationVoiceControlling, origin: RequestOrigin) {
        self.base = base
        self.origin = origin
    }

    /// Single consumer, like the stream it wraps: when the reader stops, the source is released too.
    public var events: AsyncStream<VoiceEvent> {
        let (events, marked) = AsyncStream<VoiceEvent>.makeStream()
        let forwarding = Task { [source = base.events, origin] in
            for await event in source { marked.yield(Self.mark(event, origin: origin)) }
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
        try await base.startListening(locale: locale, format: format)
    }

    public func stopListening() async { await base.stopListening() }
    public func setManualEndpointing(_ manual: Bool) async { await base.setManualEndpointing(manual) }
    public func finishUtterance() async { await base.finishUtterance() }
}
