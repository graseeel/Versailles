import Foundation
import VersaillesCore
import VersaillesProviders
import VersaillesRuntime

/// Who hears, by who opened the microphone. The sentence said after the person used the shortcut may go to the recognizer over the internet,
/// alone or as the reserve of the one on this computer. What the microphone hears while it waits for another one may be talk in the room:
/// it stays on this computer, also when the recognizer here fails, and with none here nobody hears it.
///
/// Decided before any word is known. `CalledVoiceIO`, which tells a request from talk, only reads what was already understood.
struct OnlyTheRequestLeaves: SpeechToTextProvider {
    /// The person just asked to be heard. Whoever opens the microphone says so; unsaid, nothing leaves.
    @TaskLocal static var isAsked = false

    let asked: any SpeechToTextProvider
    /// By its type, never one over the internet.
    let waiting: (any OnDeviceSpeechRecognizing)?

    var id: ProviderID { asked.id }
    var kind: ProviderKind { asked.kind }
    var displayName: String { asked.displayName }
    var capabilities: Set<Capability> { asked.capabilities }

    func supportedLocales() async -> [String] { await asked.supportedLocales() }

    func makeSession(locale: String, format: AudioFormat) async throws -> any SpeechToTextSession {
        guard Self.isAsked else {
            guard let waiting else { throw Self.nobodyHears }
            return try await waiting.makeSession(locale: locale, format: format)
        }
        let session = OneRequestSession(try await asked.makeSession(locale: locale, format: format)) { [waiting] in
            try await waiting?.makeSession(locale: locale, format: format)
        }
        await session.begin()
        return session
    }

    /// The pill says it in its own words (`WindowsSessionAssembly.howToSpeakAgain`).
    static let nobodyHears = VersaillesError.unsupported("no recognizer on this computer")
}

/// The first sentence with words is the request. The same microphone may stay open after it, and what it hears then is for `afterwards`.
actor OneRequestSession: SpeechToTextSession {
    private let request: any SpeechToTextSession
    private let afterwards: @Sendable () async throws -> (any SpeechToTextSession)?
    private var waiting: (any SpeechToTextSession)?
    private var isOver = false
    private var forwarding: [Task<Void, Never>] = []
    /// Set before anybody gets the words, so that no sound after them goes the way of the request.
    private let wasSaid = OSAllocatedUnfairLock(initialState: false)
    private let pair = AsyncThrowingStream<Transcript, Error>.makeStream(bufferingPolicy: .bufferingOldest(64))
    nonisolated let marksPauses: Bool
    nonisolated var transcripts: AsyncThrowingStream<Transcript, Error> { pair.stream }

    init(_ request: any SpeechToTextSession, afterwards: @escaping @Sendable () async throws -> (any SpeechToTextSession)?) {
        (self.request, self.afterwards, marksPauses) = (request, afterwards, request.marksPauses)
    }

    func begin() { forward(request) }

    private func forward(_ session: any SpeechToTextSession) {
        forwarding.append(Task { [wasSaid, words = pair.continuation, transcripts = session.transcripts] in
            do {
                for try await heard in transcripts {
                    if heard.isFinal, heard.text.contains(where: { $0.isLetter || $0.isNumber }) { wasSaid.withLock { $0 = true } }
                    words.yield(heard)
                }
            } catch {
                words.finish(throwing: error)
            }
        })
    }

    /// Who hears now. Nil: nobody.
    private func listener() async -> (any SpeechToTextSession)? {
        guard wasSaid.withLock({ $0 }) else { return request }
        if !isOver {
            isOver = true
            // Nothing it still holds is sent.
            await request.cancel()
            waiting = try? await afterwards()
            if let waiting { forward(waiting) }
        }
        return waiting
    }

    func append(_ chunk: AudioChunk) async throws {
        // With nobody to hear it, it is let go: the request itself may still be on its way to the session, and must not end in an error.
        try await listener()?.append(chunk)
    }

    func finishInput() async throws {
        guard let listener = await listener() else { throw OnlyTheRequestLeaves.nobodyHears }
        try await listener.finishInput()
    }

    func cancel() async {
        await request.cancel()
        await waiting?.cancel()
        for task in forwarding { await task.value }
        pair.continuation.finish()
    }
}
