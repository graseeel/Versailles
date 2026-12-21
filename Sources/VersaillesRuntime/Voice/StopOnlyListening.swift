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
/// side. "pari" is how the on-device recognizer writes a short "pare" (field test of 21/12/2026, 15h27), so
/// it counts here, where nothing but a stop can come of it.
public enum StopPhraseSpotter {
    static let longestTail = 3
    /// Spellings of a stop word that only a recognizer produces, read as the word itself.
    static let recognizerSpellings: [String: String] = ["pari": "pare", "parem": "pare", "paro": "pare"]

    public static func heardStop(in text: String, config: FastPathConfig = .default) -> Bool {
        let words = TextNormalizer.words(TextNormalizer.normalize(text)).map { recognizerSpellings[$0] ?? $0 }
        return heardStop(words: words, config: config)
    }

    static func heardStop(words: [String], config: FastPathConfig = .default) -> Bool {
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

/// What the stop-only microphone can make of speech while a continuous scroll runs: stop it, or turn it round.
public enum ContinuousVoiceCommand: Hashable, Sendable {
    /// "pare", "para", "chega", "stop".
    case stop
    /// "agora role para cima", "sobe", "desce", "scroll down": the same loop, the other way.
    case direction(up: Bool)
}

/// Reads the end of what the stop-only microphone heard as a `ContinuousVoiceCommand`.
///
/// Only the last words count, as for `StopPhraseSpotter`. A direction word among the last three wins over the
/// "para" before it ("role para cima" turns the scroll; it is not "para"), unless a stop is said after it ("para
/// cima… pare"). A "para" right after a scroll verb ("agora role para", the recognizer still writing) waits for
/// the next word.
public enum ContinuousCommandSpotter {
    static let upWords: Set<String> = ["cima", "sobe", "subindo", "subir", "suba", "up", "upward", "upwards"]
    static let downWords: Set<String> = ["baixo", "desce", "descendo", "descer", "desca", "down", "downward", "downwards"]
    /// Verbs after which "para"/"pra" is the preposition of a direction still being said.
    static let motionVerbs: Set<String> = [
        "rola", "role", "rolar", "rolando", "enrola", "enrolando", "volta", "volte", "voltar", "vai", "va", "ir",
        "continua", "continue", "segue", "siga", "scroll", "scrolling", "go",
    ]
    static let directionWindow = 3

    public static func command(in text: String, config: FastPathConfig = .default) -> ContinuousVoiceCommand? {
        let words = TextNormalizer.words(TextNormalizer.normalize(text))
            .map { StopPhraseSpotter.recognizerSpellings[$0] ?? $0 }
        guard !words.isEmpty else { return nil }
        if let index = words.lastIndex(where: { upWords.contains($0) || downWords.contains($0) }),
           words.count - index <= directionWindow {
            let after = Array(words[(index + 1)...])
            if !after.isEmpty, StopPhraseSpotter.heardStop(words: after, config: config) { return .stop }
            return .direction(up: upWords.contains(words[index]))
        }
        if let last = words.last, ["para", "pra", "pro"].contains(last), words.count >= 2,
           motionVerbs.contains(words[words.count - 2]) {
            return nil
        }
        return StopPhraseSpotter.heardStop(words: words, config: config) ? .stop : nil
    }
}

/// The microphone opened only to hear "pare" / "stop" (or a change of direction) while a continuous action runs
/// (`StopOnlyListening`).
///
/// - Recognition is the on-device recognizer's (`OnDeviceSpeechRecognizing`); no model is asked.
/// - Nothing heard leaves this actor: no transcript is published, logged, journaled or routed. Only the command
///   read from it (`ContinuousVoiceCommand`) comes out, and the same command is not repeated while the
///   recognizer rewrites the same words.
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
    private var continuation: AsyncStream<ContinuousVoiceCommand>.Continuation?
    private var lastCommand: ContinuousVoiceCommand?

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

    public func open(locale: String) async -> AsyncStream<ContinuousVoiceCommand> {
        await close()
        generation &+= 1
        let opening = generation
        // Every command is kept: a direction said right after "pare" must never replace the stop.
        let (stream, continuation) = AsyncStream.makeStream(of: ContinuousVoiceCommand.self)
        lastCommand = nil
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
                    // Read here and dropped here: only the command leaves.
                    if let command = ContinuousCommandSpotter.command(in: transcript.text) {
                        await self?.heard(command, in: opening)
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

    private func heard(_ command: ContinuousVoiceCommand, in opening: UInt64) {
        guard generation == opening else { return }
        // The recognizer rewrites the same words many times: a direction already given is not given again.
        if case .direction = command, command == lastCommand { return }
        lastCommand = command
        switch command {
        case .stop: diagnostics?("stop listening heard stop")
        case let .direction(up): diagnostics?("stop listening heard direction=\(up ? "up" : "down")")
        }
        continuation?.yield(command)
    }

    private func finish() {
        continuation?.finish()
        continuation = nil
    }
}
