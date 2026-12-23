import AVFoundation
import Foundation
import Speech
import VersaillesCore

/// Apple's recognizer for what this Mac was playing (``PlayedSpeech``), next to a microphone that Apple's recognizer hears.
/// Never downloads a language: without it there is no reading.
@available(macOS 26, *)
final class ApplePlayedSpeech: Sendable {
    /// One reading each: a finished analyzer does not start again.
    private struct Recognizer: Sendable {
        let locale: String
        let transcriber: SpeechTranscriber
        let analyzer: SpeechAnalyzer
        let format: AVAudioFormat

        init?(locale: String, words: [String]) async {
            // The same way as the microphone's: the same sound has to become the same words, even the wrong ones.
            transcriber = SpeechTranscriber(locale: Locale(identifier: AppleSpeechLocales.speechIdentifier(forBCP47: locale)),
                                            preset: AppleSpeechSession.preset)
            analyzer = SpeechAnalyzer(modules: [transcriber])
            self.locale = locale
            guard let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else { return nil }
            format = PCMBufferDecoder.safeAnalyzerFormat(for: best)
            guard (try? await analyzer.prepareToAnalyze(in: format)) != nil else { return nil }
            await AppleSpeechSession.lean(analyzer, toward: words)
        }
    }

    private struct State {
        var isKeptReady = false
        var next: Task<Recognizer?, Never>?
        var lettingGo: Task<Void, Never>?
    }

    /// The window closes a moment before its last words are judged.
    private static let lingers = Duration.seconds(2)

    private let state = MacLockedState(State())
    private let locale: @Sendable () -> String
    private let words: @Sendable () -> [String]

    /// `words`: what the recognizer of the microphone leans toward.
    init(locale: @escaping @Sendable () -> String, words: @escaping @Sendable () -> [String]) {
        self.locale = locale
        self.words = words
    }

    /// A recognizer waits, prepared, while true. Any thread.
    func keepReady(_ isReady: Bool) {
        state.withValue { state in
            state.lettingGo?.cancel()
            state.lettingGo = nil
            state.isKeptReady = isReady
            if isReady {
                if state.next == nil { state.next = prepare() }
            } else if state.next != nil {
                state.lettingGo = Task { [weak self] in
                    guard (try? await Task.sleep(for: Self.lingers)) != nil else { return }
                    await self?.letGo()
                }
            }
        }
    }

    private func letGo() async {
        let left = state.withValue { state -> Task<Recognizer?, Never>? in
            guard !state.isKeptReady else { return nil }
            defer { state.next = nil }
            return state.next
        }
        await left?.value?.analyzer.cancelAndFinishNow()
    }

    private func prepare() -> Task<Recognizer?, Never> {
        Task(priority: .userInitiated) { [locale, words] in await Recognizer(locale: locale(), words: words()) }
    }

    /// Reads 16 kHz audio; nil when it cannot.
    func read(_ samples: [Float]) async -> PlayedSpeech.Reading? {
        let waiting = state.withValue { state in
            defer { state.next = nil }
            return state.next
        }
        // Only after this reading: the next one would take its time.
        defer { state.withValue { if $0.isKeptReady, $0.next == nil { $0.next = prepare() } } }
        guard let recognizer = await (waiting ?? prepare()).value else { return nil }
        guard recognizer.locale == locale() else {
            await recognizer.analyzer.cancelAndFinishNow()
            return nil
        }
        return await withTaskCancellationHandler {
            try? await Self.read(samples, with: recognizer)
        } onCancel: {
            Task { await recognizer.analyzer.cancelAndFinishNow() }
        }
    }

    private static func read(_ samples: [Float], with recognizer: Recognizer) async throws -> PlayedSpeech.Reading? {
        let pcm = samples.map { PCMBufferAccess.pcm16(fromFloat: $0) }.withUnsafeBytes { Data($0) }
        let chunk = AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16), data: pcm, hostTimeNanos: 0)
        guard let input = AnalyzerInputBuilder.input(from: chunk, format: recognizer.format) else { return nil }
        let reading = Task { () throws -> PlayedSpeech.Reading in
            var heard = AppleTranscriptAccumulator()
            for try await result in recognizer.transcriber.results {
                _ = heard.ingest(String(result.text.characters), isFinal: result.isFinal, words: AppleSpeechSession.words(of: result))
            }
            return .init(text: heard.current, times: heard.wordMarks)
        }
        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        continuation.yield(input)
        continuation.finish()
        do {
            try await recognizer.analyzer.start(inputSequence: stream)
            try await recognizer.analyzer.finalizeAndFinishThroughEndOfInput()
        } catch {
            reading.cancel()
            throw error
        }
        return try await reading.value
    }
}
