import Foundation
import VersaillesCore
import VersaillesProviders

/// One speech-to-text session creation recorded by the fake provider.
public struct FakeSpeechSessionRequest: Hashable, Sendable {
    public var locale: String
    public var format: AudioFormat

    public init(locale: String, format: AudioFormat) {
        self.locale = locale
        self.format = format
    }
}

/// A scripted speech-to-text session used by `FakeSpeechToText`.
public final class FakeSpeechToTextSession: SpeechToTextSession, @unchecked Sendable {
    private struct State {
        var remaining: [Transcript]
        var appended: [AudioChunk] = []
        var finished = false
        var cancelled = false
    }

    private let state: LockedState<State>
    private let broadcast = ThrowingBroadcast<Transcript>()

    /// Transcript updates for this session.
    public let transcripts: AsyncThrowingStream<Transcript, Error>

    public init(script: [Transcript]) {
        self.state = LockedState(State(remaining: script))
        self.transcripts = broadcast.makeStream()
    }

    /// Returns audio chunks appended to this session.
    public func appendedChunks() -> [AudioChunk] {
        state.withValue { $0.appended }
    }

    /// Returns whether input was finished.
    public func didFinishInput() -> Bool {
        state.withValue { $0.finished }
    }

    /// Returns whether the session was cancelled.
    public func wasCancelled() -> Bool {
        state.withValue { $0.cancelled }
    }

    public func append(_ chunk: AudioChunk) async throws {
        try state.withValue { value in
            guard !value.cancelled else {
                throw VersaillesError.invalidInput("Speech session is closed")
            }
            if value.finished {
                value.finished = false
            }
            value.appended.append(chunk)
        }

        let transcript = state.withValue { value -> Transcript? in
            guard let first = value.remaining.first, !first.isFinal else { return nil }
            return value.remaining.removeFirst()
        }
        if let transcript {
            broadcast.yield(transcript)
        }
    }

    /// Yields all remaining scripted transcripts synchronously before
    /// returning (contract #2 guarantee: final delivered before return).
    public func finishInput() async throws {
        let transcripts = state.withValue { value -> [Transcript] in
            guard !value.cancelled else { return [] }
            value.finished = true
            let remaining = value.remaining
            value.remaining.removeAll()
            return remaining
        }
        for transcript in transcripts {
            broadcast.yield(transcript)
        }
    }

    public func cancel() async {
        state.withValue { value in
            value.cancelled = true
            value.remaining.removeAll()
        }
        broadcast.finish()
    }
}


/// A scripted speech-to-text provider.
public actor FakeSpeechToText: SpeechToTextProvider {
    public nonisolated let id: ProviderID
    public nonisolated let kind = ProviderKind.speechToText
    public nonisolated let displayName: String
    public nonisolated let capabilities: Set<Capability>

    private let script: [Transcript]
    private let locales: [String]
    private let failure: VersaillesError?
    private var sessionRequests: [FakeSpeechSessionRequest] = []
    private var sessions: [FakeSpeechToTextSession] = []

    public init(
        id: ProviderID = ProviderID(rawValue: "fake-stt"),
        displayName: String = "Fake Speech To Text",
        capabilities: Set<Capability> = [.speechToText, .streamingSpeechToText],
        script: [Transcript] = [],
        locales: [String] = ["pt-BR", "en-US"],
        failure: VersaillesError? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.capabilities = capabilities
        self.script = script
        self.locales = locales
        self.failure = failure
    }

    /// Returns session creation requests received so far.
    public func recordedSessionRequests() -> [FakeSpeechSessionRequest] {
        sessionRequests
    }

    /// Returns sessions created by this provider for inspection.
    public func createdSessions() -> [FakeSpeechToTextSession] {
        sessions
    }

    public func supportedLocales() async -> [String] {
        locales
    }

    public func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        sessionRequests.append(FakeSpeechSessionRequest(locale: locale, format: format))
        if let failure {
            throw failure
        }
        let session = FakeSpeechToTextSession(script: script)
        sessions.append(session)
        return session
    }
}

/// One text-to-speech request recorded by the fake.
public struct FakeTextToSpeechRequest: Hashable, Sendable {
    public var text: String
    public var voice: String?
    public var locale: String

    public init(text: String, voice: String?, locale: String) {
        self.text = text
        self.voice = voice
        self.locale = locale
    }
}

/// A scripted text-to-speech provider.
public final class FakeTextToSpeech: TextToSpeechProvider, @unchecked Sendable {
    public let id: ProviderID
    public let kind = ProviderKind.textToSpeech
    public let displayName: String
    public let capabilities: Set<Capability>

    private let chunks: [AudioChunk]
    private let failure: VersaillesError?
    private let requests = LockedState<[FakeTextToSpeechRequest]>([])

    public init(
        id: ProviderID = ProviderID(rawValue: "fake-tts"),
        displayName: String = "Fake Text To Speech",
        capabilities: Set<Capability> = [.textToSpeech],
        chunks: [AudioChunk] = [],
        failure: VersaillesError? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.capabilities = capabilities
        self.chunks = chunks
        self.failure = failure
    }

    /// Returns synthesis requests received so far.
    public func recordedRequests() -> [FakeTextToSpeechRequest] {
        requests.withValue { $0 }
    }

    public func synthesize(_ text: String, voice: String?, locale: String) -> AsyncThrowingStream<AudioChunk, Error> {
        requests.withValue { $0.append(FakeTextToSpeechRequest(text: text, voice: voice, locale: locale)) }
        return AsyncThrowingStream { continuation in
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
