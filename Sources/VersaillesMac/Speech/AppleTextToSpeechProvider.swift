import AVFoundation
import Foundation
import VersaillesCore
import VersaillesProviders

/// Converts an `AVAudioBuffer` emitted by `AVSpeechSynthesizer` into contract chunks.
enum SpeechBufferEncoder {
    /// Encodes one synthesizer buffer as an ``AudioChunk`` (16 kHz mono PCM16 when possible).
    static func chunk(from buffer: AVAudioBuffer, providerID: String) -> AudioChunk? {
        if let pcm = buffer as? AVAudioPCMBuffer {
            let frameCount = Int(pcm.frameLength)
            guard frameCount > 0 else { return nil }
            let format = AudioFormat(sampleRate: pcm.format.sampleRate, channelCount: Int(pcm.format.channelCount), encoding: .pcmInt16)
            // Reuse the shared encoder by treating the buffer as contract data.
            return AudioChunk(
                format: format,
                data: PCMDataEncoder.data(from: pcm, format: format),
                hostTimeNanos: hostTimeNanos()
            )
        }
        return nil
    }

    static func hostTimeNanos() -> UInt64 {
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
    }
}

/// On-device text-to-speech provider backed by `AVSpeechSynthesizer`.
///
/// `synthesize` streams buffers instead of touching the speakers, so the
/// output can be played, interrupted (barge-in) or inspected by the caller.
/// The output stream ALWAYS terminates: when speech finishes naturally
/// (`AVSpeechSynthesizerDelegate.didFinish`), when stopped via `stopAll()`,
/// or when the consumer cancels (Dangeau achado 2 — the end-of-stream
/// sentinel buffer never arrives on this OS, so termination cannot rely on
/// it). Concurrent syntheses are tracked independently: each call owns its
/// synthesizer and its continuation, so terminating one never stops another
/// (achado 10). Conforms directly to the frozen `TextToSpeechProvider`
/// protocol (the former portable adapter was absorbed here in Phase 2 and
/// removed).
public final class AppleTextToSpeechProvider: TextToSpeechProvider, @unchecked Sendable {
    public let id: ProviderID
    public let kind = ProviderKind.textToSpeech
    public let displayName: String
    public let capabilities: Set<Capability> = [.textToSpeech]
    /// Backwards-compatible alias for `id.rawValue`.
    public var rawID: String { id.rawValue }

    /// One in-flight synthesis: its own synthesizer plus the continuation
    /// that must be finished on EVERY exit path.
    private final class ActiveSynthesis: @unchecked Sendable {
        let synthesizer: AVSpeechSynthesizer
        let continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation
        let lock = NSLock()
        private var finished = false
        /// Strong reference to the delegate: `AVSpeechSynthesizer.delegate`
        /// is weak, so the synthesis box must own it for its whole lifetime.
        var delegate: SynthesizerDelegate?

        init(synthesizer: AVSpeechSynthesizer, continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation) {
            self.synthesizer = synthesizer
            self.continuation = continuation
        }

        /// Terminates the stream exactly once and stops this synthesizer.
        func finish() {
            lock.lock()
            guard !finished else { lock.unlock(); return }
            finished = true
            lock.unlock()
            continuation.finish()
            synthesizer.stopSpeaking(at: .immediate)
        }

        var isFinished: Bool {
            lock.lock(); defer { lock.unlock() }
            return finished
        }
    }

    /// Delegate that terminates the stream when speech ends naturally.
    /// `AVSpeechSynthesizer` invokes delegate callbacks on its own queue;
    /// `write(_:toBufferCallback:)` disables delegate callbacks for that
    /// synthesizer in some SDKs, so termination also fires from the write
    /// callback's sentinel when it does arrive, and from `stopAll()` /
    /// consumer cancellation.
    private final class SynthesizerDelegate: NSObject, AVSpeechSynthesizerDelegate {
        let synthesis: ActiveSynthesis
        init(_ synthesis: ActiveSynthesis) { self.synthesis = synthesis }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            synthesis.finish()
        }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            synthesis.finish()
        }
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {}
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {}
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didPause utterance: AVSpeechUtterance) {}
        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didContinue utterance: AVSpeechUtterance) {}
    }

    private let lock = NSLock()
    private var activeSyntheses: [ObjectIdentifier: ActiveSynthesis] = [:]

    public init(id: ProviderID = ProviderID(rawValue: "apple-tts"), displayName: String = "Apple Text to Speech (on-device)") {
        self.id = id
        self.displayName = displayName
    }

    public convenience init(rawID: String, displayName: String = "Apple Text to Speech (on-device)") {
        self.init(id: ProviderID(rawValue: rawID), displayName: displayName)
    }

    /// Stops every in-flight synthesis and terminates each stream (barge-in
    /// at the source). Concurrent calls are independent: stopping one does
    /// not affect a synthesis started afterwards.
    public func stopAll() {
        lock.lock()
        let syntheses = Array(activeSyntheses.values)
        lock.unlock()
        for synthesis in syntheses {
            synthesis.finish()
        }
    }

    private func register(_ synthesis: ActiveSynthesis) {
        lock.lock()
        activeSyntheses[ObjectIdentifier(synthesis)] = synthesis
        lock.unlock()
    }

    private func unregister(_ synthesis: ActiveSynthesis) {
        lock.lock()
        activeSyntheses.removeValue(forKey: ObjectIdentifier(synthesis))
        lock.unlock()
    }

    /// Streams synthesized audio chunks for `text`.
    public func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> {
        AsyncThrowingStream<AudioChunk, Error> { continuation in
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                continuation.finish()
                return
            }

            let synthesizer = AVSpeechSynthesizer()
            let synthesis = ActiveSynthesis(synthesizer: synthesizer, continuation: continuation)
            let delegate = SynthesizerDelegate(synthesis)
            synthesis.delegate = delegate
            synthesizer.delegate = delegate

            self.register(synthesis)

            continuation.onTermination = { [weak self] _ in
                synthesis.finish()
                self?.unregister(synthesis)
            }

            let utterance = AVSpeechUtterance(string: trimmed)
            utterance.voice = Self.voice(named: voice, locale: locale)
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate

            let rawID = self.rawID
            synthesizer.write(utterance) { [weak self, synthesis] buffer in
                if let chunk = SpeechBufferEncoder.chunk(from: buffer, providerID: rawID) {
                    continuation.yield(chunk)
                } else {
                    // Sentinel buffer (or a non-PCM buffer): on this OS the
                    // sentinel may never arrive, so `didFinish`/`stopAll`/
                    // cancellation also finish — all paths converge here.
                    synthesis.finish()
                    self?.unregister(synthesis)
                }
            }
        }
    }

    /// Resolves a voice by name, falling back to the locale default.
    static func voice(named name: String?, locale: String) -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices()
        if let name, !name.isEmpty,
           let match = voices.first(where: { $0.name == name || $0.identifier == name }) {
            return match
        }
        if let match = voices.first(where: { $0.language == locale }) {
            return match
        }
        let language = String(locale.prefix(2))
        return voices.first(where: { $0.language.hasPrefix(language) })
    }

    /// Lists voice names available for a locale (used by tests and onboarding).
    public static func availableVoiceNames(locale: String) -> [String] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language == locale }
            .map { $0.name }
            .sorted()
    }
}
