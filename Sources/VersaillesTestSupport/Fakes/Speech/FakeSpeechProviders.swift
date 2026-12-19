import Foundation
import VersaillesCore
import VersaillesProviders

/// One TTS streaming request recorded by `FakeOpenAISpeechProviders`.
public struct FakeSpeechRequest: Hashable, Sendable {
    public var text: String
    public var voice: String?
    public var locale: String

    public init(text: String, voice: String?, locale: String) {
        self.text = text
        self.voice = voice
        self.locale = locale
    }
}

/// Scriptable fakes for the OpenAI-compatible speech providers.
///
/// These complement (not replace) the generic `FakeSpeechToText` /
/// `FakeTextToSpeech` in `Fakes/Providers/`: they record the appended
/// chunks and synthesis requests so tests can assert the exact contract
/// surface without any network or platform audio.
public final class FakeOpenAISpeechToTextProvider: SpeechToTextProvider, @unchecked Sendable {
    public let id: ProviderID
    public let kind = ProviderKind.speechToText
    public let displayName: String
    public let capabilities: Set<Capability>

    private final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var requests: [(locale: String, format: AudioFormat)] = []
        private var sessions: [FakeBufferingSpeechSession] = []

        func withLocked<T>(_ body: (inout [(locale: String, format: AudioFormat)], inout [FakeBufferingSpeechSession]) throws -> T) rethrows -> T {
            lock.lock()
            defer { lock.unlock() }
            return try body(&requests, &sessions)
        }
    }

    private let recorder = Recorder()
    private let finalText: String
    private let locales: [String]
    private let failure: VersaillesError?

    public init(
        id: ProviderID = ProviderID(rawValue: "fake-openai-stt"),
        displayName: String = "Fake OpenAI-compatible Speech-to-Text",
        capabilities: Set<Capability> = [.speechToText, .audioInput],
        finalText: String = "olá, Versailles",
        locales: [String] = ["pt-BR", "en-US"],
        failure: VersaillesError? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.capabilities = capabilities
        self.finalText = finalText
        self.locales = locales
        self.failure = failure
    }

    /// Session creation requests recorded so far.
    public func recordedRequests() -> [(locale: String, format: AudioFormat)] {
        recorder.withLocked { requests, _ in requests }
    }

    /// Sessions created by this provider.
    public func createdSessions() -> [FakeBufferingSpeechSession] {
        recorder.withLocked { _, sessions in sessions }
    }

    public func supportedLocales() async -> [String] { locales }

    public func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        if let failure { throw failure }
        let session = FakeBufferingSpeechSession(finalText: finalText, locale: locale, providerID: id.rawValue)
        recorder.withLocked { requests, sessions in
            requests.append((locale: locale, format: format))
            sessions.append(session)
        }
        return session
    }
}

/// A buffering STT session fake: emits one final transcript on `finishInput()`.
public final class FakeBufferingSpeechSession: SpeechToTextSession, @unchecked Sendable {
    private struct State {
        var chunks: [AudioChunk] = []
        var cancelled = false
        var finishedCount = 0
    }

    private let lock = NSLock()
    private var state = State()

    private func withState<T>(_ body: (inout State) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }

    private let finalText: String
    private let locale: String
    private let providerID: String
    private let (stream, continuation) = AsyncThrowingStream<Transcript, Error>.makeStream(bufferingPolicy: .bufferingOldest(16))

    /// Transcript updates for this session.
    public var transcripts: AsyncThrowingStream<Transcript, Error> { stream }

    public init(finalText: String, locale: String, providerID: String) {
        self.finalText = finalText
        self.locale = locale
        self.providerID = providerID
    }

    /// Audio chunks appended so far.
    public func appendedChunks() -> [AudioChunk] {
        withState { $0.chunks }
    }

    /// How many times `finishInput()` was called.
    public func finishCount() -> Int {
        withState { $0.finishedCount }
    }

    /// Whether the session was cancelled.
    public func wasCancelled() -> Bool {
        withState { $0.cancelled }
    }

    public func append(_ chunk: AudioChunk) async throws {
        try withState { state in
            guard !state.cancelled else { throw VersaillesError.invalidInput("Speech session is cancelled") }
            state.chunks.append(chunk)
        }
    }

    /// Yields the final transcript synchronously before returning
    /// (contract #2 guarantee: final delivered before return).
    public func finishInput() async throws {
        let cancelled: Bool = try withState { state in
            guard !state.cancelled else { throw VersaillesError.invalidInput("Speech session is cancelled") }
            state.finishedCount += 1
            return state.cancelled
        }
        guard !cancelled else { return }
        continuation.yield(Transcript(
            id: UUID(),
            text: finalText,
            isFinal: true,
            locale: locale,
            confidence: nil,
            startedAt: Date(),
            updatedAt: Date(),
            providerID: providerID
        ))
    }

    public func cancel() async {
        withState { $0.cancelled = true }
        continuation.finish()
    }
}

/// Scriptable fake for the streaming OpenAI-compatible TTS provider.
public final class FakeOpenAISpeechTextToSpeechProvider: TextToSpeechProvider, @unchecked Sendable {
    public let id: ProviderID
    public let kind = ProviderKind.textToSpeech
    public let displayName: String
    public let capabilities: Set<Capability>

    private let lock = NSLock()
    private var requests: [FakeSpeechRequest] = []
    private let chunks: [AudioChunk]
    private let failure: VersaillesError?

    public init(
        id: ProviderID = ProviderID(rawValue: "fake-openai-tts"),
        displayName: String = "Fake OpenAI-compatible Text-to-Speech",
        capabilities: Set<Capability> = [.textToSpeech, .streamingOutput],
        chunks: [AudioChunk] = [],
        failure: VersaillesError? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.capabilities = capabilities
        self.chunks = chunks
        self.failure = failure
    }

    private func withRequests<T>(_ body: (inout [FakeSpeechRequest]) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&requests)
    }

    /// Synthesis requests recorded so far.
    public func recordedRequests() -> [FakeSpeechRequest] {
        withRequests { $0 }
    }

    public func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> {
        withRequests { $0.append(FakeSpeechRequest(text: text, voice: voice, locale: locale)) }
        let chunks = self.chunks
        let failure = self.failure
        return AsyncThrowingStream<AudioChunk, Error> { continuation in
            if let failure {
                continuation.finish(throwing: failure)
                return
            }
            for chunk in chunks {
                continuation.yield(chunk)
            }
            continuation.finish()
        }
    }
}
