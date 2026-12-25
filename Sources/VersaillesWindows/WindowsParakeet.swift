import CWinNative
import Foundation
import VersaillesCore
import VersaillesProviders

/// A Parakeet model on this computer (`WindowsVoiceModel`): what is said never leaves it. It takes 800 MB to 1.2 GB of
/// memory and 1–3 s to load, so one engine serves every session.
final class WindowsParakeet: @unchecked Sendable {
    let folder: URL
    private let queue = DispatchQueue(label: "versailles.parakeet", qos: .userInitiated)
    private let lock = NSLock()
    private var handle: UnsafeMutableRawPointer?

    /// Starts loading at once, out of the way.
    init(folder: URL) {
        self.folder = folder
        queue.async { [weak self] in
            let started = Date()
            let path = folder.path.replacingOccurrences(of: "/", with: "\\")
            // Half of an eight-core machine: with more, short sentences took no less time.
            guard let loaded = versailles_win_parakeet_load(path, 4) else {
                WindowsTrace.log("parakeet: could not load the model")
                return
            }
            guard let self else { return versailles_win_parakeet_unload(loaded) }
            lock.withLock { self.handle = loaded }
            WindowsTrace.log("parakeet: ready in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        }
    }

    deinit { versailles_win_parakeet_unload(handle) }

    /// The words in `chunks`; empty when there are none. While the model loads, it waits: the queue is the same.
    func words(in chunks: [AudioChunk]) async throws -> String {
        guard let format = chunks.first?.format else { return "" }
        guard chunks.allSatisfy({ $0.format == format }), format.encoding == .pcmInt16, format.channelCount > 0 else {
            throw VersaillesError.invalidInput("Parakeet cannot read this audio format")
        }
        let samples = Self.mono(chunks, channels: format.channelCount)
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard let text = versailles_win_parakeet_transcribe(lock.withLock { handle }, samples, Int32(samples.count), Int32(format.sampleRate)) else {
                    return continuation.resume(throwing: VersaillesError.providerUnavailable("Parakeet gave no answer"))
                }
                defer { versailles_win_free(text) }
                continuation.resume(returning: String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
    }

    static func mono(_ chunks: [AudioChunk], channels: Int) -> [Float] {
        chunks.flatMap { chunk in
            chunk.data.withUnsafeBytes { bytes in
                let values = bytes.bindMemory(to: Int16.self)
                return stride(from: 0, to: values.count - channels + 1, by: channels).map { frame in
                    (0..<channels).reduce(Float(0)) { $0 + Float(values[frame + $1]) } / Float(channels) / 32_768
                }
            }
        }
    }
}

/// Parakeet first; the recognizer set up in Settings, when there is one, takes the same audio when Parakeet fails or does
/// not know the language.
struct WindowsParakeetProvider: SpeechToTextProvider {
    let id = ProviderID(rawValue: "windows-parakeet")
    let kind = ProviderKind.speechToText
    let displayName = "Parakeet (local)"
    let capabilities: Set<Capability> = [.speechToText, .audioInput]
    /// The languages the model was trained on; it tells them apart by itself.
    static let languages: Set<String> = [
        "bg", "hr", "cs", "da", "nl", "en", "et", "fi", "fr", "de", "el", "hu", "it", "lv", "lt", "mt", "pl", "pt", "ro",
        "sk", "sl", "es", "sv", "ru", "uk",
    ]

    let hear: @Sendable ([AudioChunk]) async throws -> String
    let reserve: (any SpeechToTextProvider)?

    func supportedLocales() async -> [String] { await reserve?.supportedLocales() ?? Self.languages.sorted() }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        guard Self.languages.contains(String(locale.prefix(2)).lowercased()) else {
            guard let reserve else { throw VersaillesError.unsupported(localizedText("Este modelo de voz não conhece o idioma \(locale)", "This voice model does not know the language \(locale)")) }
            return try await reserve.makeSession(locale: locale, format: format)
        }
        return WindowsParakeetSession(locale: locale, format: format, providerID: id.rawValue, hear: hear, reserve: reserve)
    }
}

actor WindowsParakeetSession: SpeechToTextSession {
    private let locale: String
    private let format: AudioFormat
    private let providerID: String
    private let hear: @Sendable ([AudioChunk]) async throws -> String
    private let reserve: (any SpeechToTextProvider)?
    private var chunks: [AudioChunk] = []
    private var startedAt = Date()
    private var cancelled = false
    private let pair = AsyncThrowingStream<Transcript, Error>.makeStream(bufferingPolicy: .bufferingOldest(64))
    nonisolated var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }

    init(locale: String, format: AudioFormat, providerID: String,
         hear: @escaping @Sendable ([AudioChunk]) async throws -> String, reserve: (any SpeechToTextProvider)?) {
        (self.locale, self.format, self.providerID, self.hear, self.reserve) = (locale, format, providerID, hear, reserve)
    }

    func append(_ chunk: AudioChunk) async throws {
        guard !cancelled else { throw VersaillesError.invalidInput("Speech session is cancelled") }
        guard chunk.format == format else { throw VersaillesError.invalidInput("Audio chunk format changed") }
        chunks.append(chunk)
    }

    func finishInput() async throws {
        guard !cancelled else { throw VersaillesError.invalidInput("Speech session is cancelled") }
        let (audio, started) = (OpenAISpeechToTextSession.withoutLeadingSilence(chunks), startedAt)
        (chunks, startedAt) = ([], Date())
        guard !audio.isEmpty else { return }
        let began = Date()
        do {
            let text = try await hear(audio)
            WindowsTrace.log("parakeet: read in \(Int(Date().timeIntervalSince(began) * 1000)) ms")
            guard !cancelled, !text.isEmpty else { return }
            pair.continuation.yield(Transcript(
                id: UUID(), text: text, isFinal: true, locale: locale, confidence: nil,
                startedAt: started, updatedAt: Date(), providerID: providerID
            ))
        } catch {
            WindowsTrace.log("parakeet: \(error); other recognizer: \(reserve != nil)")
            guard !cancelled else { return }
            guard let reserve else { throw error }
            let session = try await reserve.makeSession(locale: locale, format: format)
            for chunk in audio { try await session.append(chunk) }
            try await session.finishInput()
            await session.cancel()
            for try await transcript in session.transcripts where !cancelled { pair.continuation.yield(transcript) }
        }
    }

    func cancel() async {
        (cancelled, chunks) = (true, [])
        pair.continuation.finish()
    }
}
