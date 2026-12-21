import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesProviders

/// A speech recognizer that runs on this Mac: no model behind a network, no audio leaving the machine.
///
/// Only such a recognizer may serve `StopOnlyListener`, so the type itself keeps a cloud recognizer out of the
/// stop-only microphone. Conform a provider only when that is true of every session it makes.
public protocol OnDeviceSpeechRecognizing: SpeechToTextProvider {}

/// Whether what the stop-only microphone heard ends with a stop phrase (`StopPhrases`).
///
/// The recognizer's text grows while the person speaks, so the end of it is read: the whole text, or its last
/// one to three words ("ok, pode parar", "stop stop"). A false stop only ends a scroll early, which is the safe
/// side.
public enum StopPhraseSpotter {
    static let longestTail = 3

    public static func heardStop(in text: String, config: FastPathConfig = .default) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
        guard !words.isEmpty else { return false }
        if StopPhrases.isStop(normalized: words.joined(separator: " "), config: config) { return true }
        for count in 1...min(longestTail, words.count) {
            if StopPhrases.isStop(normalized: words.suffix(count).joined(separator: " "), config: config) {
                return true
            }
        }
        return false
    }
}

/// The microphone opened only to hear "pare" / "stop" while a continuous action runs (`StopOnlyListening`).
///
/// - Recognition is the on-device recognizer's (`OnDeviceSpeechRecognizing`); no model is asked.
/// - Nothing heard leaves this actor: no transcript is published, logged, journaled or routed. Only the fact that
///   a stop phrase was heard comes out.
/// - The microphone opens only when `mayOpenMicrophone` says the person already allowed it: this never asks for a
///   permission.
/// - `close()` closes it; a newer `open` or a `close` during an `open` still under way wins, so the microphone
///   never stays open for nobody.
public actor StopOnlyListener: StopOnlyListening {
    private let audioInput: any AudioInput
    private let recognizer: any OnDeviceSpeechRecognizing
    private let mayOpenMicrophone: @Sendable () -> Bool
    private let format: AudioFormat
    private let diagnostics: (@Sendable (String) -> Void)?

    private var generation: UInt64 = 0
    private var session: (any SpeechToTextSession)?
    private var microphoneOpen = false
    private var feedTask: Task<Void, Never>?
    private var readTask: Task<Void, Never>?
    private var continuation: AsyncStream<Void>.Continuation?

    public init(
        audioInput: any AudioInput,
        recognizer: any OnDeviceSpeechRecognizing,
        format: AudioFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
        mayOpenMicrophone: @escaping @Sendable () -> Bool = { true },
        diagnostics: (@Sendable (String) -> Void)? = nil
    ) {
        self.audioInput = audioInput
        self.recognizer = recognizer
        self.format = format
        self.mayOpenMicrophone = mayOpenMicrophone
        self.diagnostics = diagnostics
    }

    /// Whether the microphone is open now.
    public var isListening: Bool { microphoneOpen }

    public func open(locale: String) async -> AsyncStream<Void> {
        await close()
        generation &+= 1
        let opening = generation
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        guard mayOpenMicrophone() else {
            diagnostics?("stop listening unavailable reason=microphoneNotAllowed")
            continuation.finish()
            return stream
        }
        self.continuation = continuation

        let session: any SpeechToTextSession
        do {
            session = try await recognizer.makeSession(locale: locale, format: format)
        } catch {
            diagnostics?("stop listening unavailable reason=recognizer")
            if generation == opening { finish() } else { continuation.finish() }
            return stream
        }
        guard generation == opening, !Task.isCancelled else {
            await session.cancel()
            continuation.finish()
            return stream
        }
        self.session = session

        let chunks: AsyncThrowingStream<AudioChunk, Error>
        do {
            chunks = try await audioInput.start(AudioInputConfiguration(format: format, voiceProcessing: false))
        } catch {
            diagnostics?("stop listening unavailable reason=microphone")
            if generation == opening {
                self.session = nil
                finish()
            }
            await session.cancel()
            return stream
        }
        guard generation == opening, !Task.isCancelled else {
            // Closed while the microphone was opening: it is closed again at once.
            await audioInput.stop()
            await session.cancel()
            continuation.finish()
            return stream
        }
        microphoneOpen = true

        feedTask = Task {
            do {
                for try await chunk in chunks {
                    try Task.checkCancellation()
                    try await session.append(chunk)
                }
            } catch {}
        }
        let transcripts = session.transcripts
        readTask = Task { [weak self] in
            do {
                for try await transcript in transcripts {
                    try Task.checkCancellation()
                    // Read here and dropped here: only the verdict leaves.
                    if StopPhraseSpotter.heardStop(in: transcript.text) {
                        await self?.heardStop(in: opening)
                    }
                }
            } catch {}
        }
        diagnostics?("stop listening open")
        return stream
    }

    public func close() async {
        generation &+= 1
        let feed = feedTask
        let read = readTask
        feedTask = nil
        readTask = nil
        feed?.cancel()
        read?.cancel()
        let wasOpen = microphoneOpen
        microphoneOpen = false
        if wasOpen { await audioInput.stop() }
        if let session {
            self.session = nil
            await session.cancel()
        }
        finish()
        if wasOpen { diagnostics?("stop listening closed") }
    }

    private func heardStop(in opening: UInt64) {
        guard generation == opening else { return }
        diagnostics?("stop listening heard stop")
        continuation?.yield(())
    }

    private func finish() {
        continuation?.finish()
        continuation = nil
    }
}
