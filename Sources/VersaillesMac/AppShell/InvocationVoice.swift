import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

public protocol InvocationVoiceControlling: Sendable {
    var events: AsyncStream<VoiceEvent> { get }
    var errors: AsyncStream<VersaillesError> { get }
    var level: AsyncStream<Float> { get }
    func startListening(locale: String, format: AudioFormat) async throws
    func stopListening() async
    /// The same after a request made by voice: the microphone goes on for whoever hears "pare" while it runs.
    func stopListeningAfterTheRequest() async
    /// The microphone and the recognizer are really running. `VoicePipeline.start` can return without
    /// error and without listening (a stop crossed it), so the panel checks.
    var isListeningNow: Bool { get async }
    /// Hold to talk: a pause does not end the utterance; `finishUtterance()` does. Set before `startListening`.
    func setManualEndpointing(_ manual: Bool) async
    /// Ends the utterance now (the shortcut was released): the final transcript and `endpointReached` follow.
    func finishUtterance() async
}

public extension InvocationVoiceControlling {
    var isListeningNow: Bool { get async { true } }
    func stopListeningAfterTheRequest() async { await stopListening() }
    func setManualEndpointing(_ manual: Bool) async {}
    func finishUtterance() async {}
}

public struct InvocationVoiceAdapter: InvocationVoiceControlling {
    let pipeline: VoicePipeline
    public let events: AsyncStream<VoiceEvent>
    public let errors: AsyncStream<VersaillesError>
    public let level: AsyncStream<Float>

    @MainActor
    public init(pipeline: VoicePipeline) async {
        self.pipeline = pipeline
        events = await pipeline.events
        errors = await pipeline.errors
        level = await pipeline.level
    }

    public func startListening(locale: String, format: AudioFormat) async throws {
        try await pipeline.start(locale: locale, format: format)
    }

    public func stopListening() async {
        await pipeline.stop()
    }

    public func stopListeningAfterTheRequest() async {
        await pipeline.stop(leavingItFor: .nextRequest)
    }

    public var isListeningNow: Bool {
        get async { await pipeline.isListeningNow }
    }

    public func setManualEndpointing(_ manual: Bool) async {
        await pipeline.setManualEndpointing(manual)
    }

    public func finishUtterance() async {
        await pipeline.finishUtterance()
    }
}
