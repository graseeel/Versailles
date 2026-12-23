import Foundation
import VersaillesCore
import VersaillesPlatform

/// Who a microphone still open is left for when whoever listened to it stops.
public enum MicrophoneHandover: Hashable, Sendable {
    /// The open window after the request, whose own microphone is on the way.
    case nextRequest
    /// The answer said with the shortcut held.
    case heldAnswer
}

/// A microphone that can go on for the next one who listens, instead of closing and opening again.
public protocol HandsOverAudioInput: AudioInput {
    /// ``AudioInput/stop()`` for whoever listens now. The microphone itself goes on for `next`, for a moment at most.
    func stop(leavingItFor next: MicrophoneHandover) async
    /// Opens the microphone while the one who will listen gets ready. ``AudioInput/start(_:)`` with the same configuration
    /// follows, and starts from the first sound; ``AudioInput/stop()`` closes it if it never does.
    func openAhead(_ configuration: AudioInputConfiguration) async
    /// ``AudioInput/start(_:)`` with what our other microphone heard since the request, only to look for "pare" in it.
    func startToStop(_ configuration: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error>
}

public extension HandsOverAudioInput {
    func startToStop(_ configuration: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        try await start(configuration)
    }
}

/// The microphone of the requests, shared by everybody who listens to it in turn: the request, "pare" and the answers
/// while it runs, and the answer held on the shortcut.
///
/// It is one microphone: who listens changes, and the audio goes on. Nobody listening, it stays open only while the next
/// one is announced (``MicrophoneHandover``, ``openAhead(_:)``), for ``HandoverLimits`` at most.
///
/// What it hears goes through the ``MicrophoneTail``, which joins it to the microphone that waits for the name.
public actor SharedMicrophone {
    /// How long the microphone waits for the next one who listens.
    public struct HandoverLimits: Sendable {
        /// The window's own takes 0.2 s; an answer, its recognizer.
        public var handover: Duration = .milliseconds(700)
        /// Opened at the press, while the pill and the recognizer get ready.
        public var ahead: Duration = .seconds(3)
        public init() {}
    }

    private enum Listener { case requests, commands }

    /// The microphone while it is open. Its audio is passed on by one task, off the actor.
    private final class Capture: @unchecked Sendable {
        typealias Output = AsyncThrowingStream<AudioChunk, Error>.Continuation
        let configuration: AudioInputConfiguration
        private let tail: MicrophoneTail
        /// Held while a piece of audio is handed on, so that a change of who listens falls between two pieces.
        private let lock = NSLock()
        private var output: Output?
        private var listener: Listener?
        /// Whether the one who listens gets what the microphone of the name heard too.
        private var hearsBefore: Bool
        /// For an answer, a microphone just opened gives all it hears, at once: nothing is cut or held to follow the one before.
        private var givesItsOwn: Bool

        init(_ configuration: AudioInputConfiguration, tail: MicrophoneTail, for listener: Listener?, hearsBefore: Bool, _ output: Output?) {
            self.configuration = configuration
            self.tail = tail
            self.listener = listener
            self.output = output
            self.hearsBefore = hearsBefore
            givesItsOwn = !hearsBefore
        }

        var hasListener: Bool { lock.withLock { listener != nil } }
        func isFor(_ listener: Listener) -> Bool { lock.withLock { self.listener == listener } }

        /// Somebody listens from now on, first to what waited for them.
        func listen(_ listener: Listener, hearsBefore: Bool, _ output: Output) {
            lock.withLock {
                tail.opening(.request, toStop: listener == .commands && hearsBefore)
                (self.listener, self.output, self.hearsBefore, givesItsOwn) = (listener, output, hearsBefore, false)
            }
        }

        func stopListening() {
            let before = lock.withLock { () -> Output? in
                defer { (listener, output) = (nil, nil) }
                return output
            }
            before?.finish()
        }

        func pass(_ chunk: AudioChunk) {
            let level = ChunkRMSLevel.level(of: chunk)
            lock.withLock {
                // A request's words are taken by whoever reads them; the others' may be the start of the next request.
                let keeps = switch listener {
                case .requests: false
                case .commands: tail.isKept
                case nil: true
                }
                let heard = tail.take(chunk, level: level, from: .request, keeps: keeps, isRead: listener != nil)
                if givesItsOwn { output?.yield(chunk) } else { give(heard) }
            }
        }

        func end(_ failure: (any Error)?) {
            let before = lock.withLock { () -> Output? in
                let left = tail.closed(.request)
                if !givesItsOwn { give(left) }
                return output
            }
            before?.finish(throwing: failure)
        }

        /// With the lock held.
        private func give(_ heard: [MicrophoneTail.Heard]) {
            for piece in heard where hearsBefore || piece.microphone == .request { output?.yield(piece.chunk) }
        }
    }

    private let base: any AudioInput
    private let tail: MicrophoneTail
    private let mayOpen: @Sendable () -> Bool
    private let limits: HandoverLimits
    private let sleep: @Sendable (Duration) async throws -> Void

    private var capture: Capture?
    /// Closes a microphone nobody came to listen to.
    private var waiting: Task<Void, Never>?
    private var closing: Task<Void, Never>?
    private var ahead: Task<Void, Never>?
    private var isOpening = false

    /// `mayOpen`: whether the person already allowed the microphone. ``openAhead(_:)`` never asks for it.
    public init(
        _ base: any AudioInput, tail: MicrophoneTail, mayOpen: @escaping @Sendable () -> Bool = { true },
        limits: HandoverLimits = HandoverLimits(),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.base = base
        self.tail = tail
        self.mayOpen = mayOpen
        self.limits = limits
        self.sleep = sleep
    }

    /// For the words of a request or of an answer: with what another microphone heard just before.
    public nonisolated var requests: any HandsOverAudioInput { Input(microphone: self, listener: .requests, base: base) }
    /// For "pare" and the answers while a request runs. It hears only what this microphone heard, from its opening on: a word
    /// said before a question is no answer to it (but see ``HandsOverAudioInput/startToStop(_:)``). What it hears stays in the ``MicrophoneTail`` for the next request.
    public nonisolated var commands: any HandsOverAudioInput { Input(microphone: self, listener: .commands, base: base) }

    private struct Input: HandsOverAudioInput {
        let microphone: SharedMicrophone
        let listener: Listener
        let base: any AudioInput

        var level: AsyncStream<Float> { base.level }
        var latency: Duration { base.latency }
        func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
            try await microphone.start(config, for: listener, hearsBefore: listener == .requests)
        }
        func startToStop(_ configuration: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
            try await microphone.start(configuration, for: listener, hearsBefore: true)
        }
        func stop() async { await microphone.stop(listener) }
        func stop(leavingItFor next: MicrophoneHandover) async { await microphone.stop(listener, leavingItFor: next) }
        func openAhead(_ configuration: AudioInputConfiguration) async { await microphone.openAhead(configuration) }
    }

    // MARK: - Who listens

    private func start(_ configuration: AudioInputConfiguration, for listener: Listener, hearsBefore: Bool) async throws
        -> AsyncThrowingStream<AudioChunk, Error> {
        if let ahead { await ahead.value }
        let (stream, output) = AsyncThrowingStream<AudioChunk, Error>.makeStream(
            bufferingPolicy: .bufferingNewest(MicrophoneTail.piecesWaiting))
        if let capture, !capture.hasListener {
            if capture.configuration == configuration {
                stopWaiting()
                capture.listen(listener, hearsBefore: hearsBefore, output)
                return stream
            }
            await close(capture)
        }
        await closing?.value
        try await open(configuration, for: listener, hearsBefore: hearsBefore, output)
        return stream
    }

    private func open(_ configuration: AudioInputConfiguration, for listener: Listener?, hearsBefore: Bool = true, _ output: Capture.Output?) async throws {
        isOpening = true
        defer { isOpening = false }
        // One that is open already goes on, and this start fails.
        if capture == nil { tail.opening(.request, toStop: listener == .commands && hearsBefore) }
        let chunks: AsyncThrowingStream<AudioChunk, Error>
        do {
            chunks = try await base.start(configuration)
        } catch {
            if capture == nil { tail.closed(.request) }
            throw error
        }
        let capture = Capture(configuration, tail: tail, for: listener, hearsBefore: hearsBefore, output)
        self.capture = capture
        Task { [weak self, tail] in
            var failure: (any Error)?
            do {
                for try await chunk in chunks {
                    capture.pass(chunk)
                    if !capture.hasListener, tail.goesOn(with: .wake) { await self?.gaveUp(on: capture) }
                }
            } catch {
                failure = error
            }
            capture.end(failure)
            await self?.ended(capture)
        }
    }

    private func stop(_ listener: Listener) async {
        guard let capture else {
            // Nothing opened here: one that is still opening, for whoever asks.
            if ahead == nil { await base.stop() }
            return
        }
        // Somebody else listens by now.
        guard !capture.hasListener || capture.isFor(listener) else { return }
        await close(capture)
    }

    private func stop(_ listener: Listener, leavingItFor next: MicrophoneHandover) async {
        guard let capture, capture.isFor(listener) else { return await stop(listener) }
        // For the open window only with one to come, and never through a reply: what is heard then is the reply.
        if next == .nextRequest, !tail.isKept || tail.isHearingTheAssistant { return await close(capture) }
        capture.stopListening()
        wait(limits.handover, for: capture)
    }

    // MARK: - Open, with nobody listening yet

    public func openAhead(_ configuration: AudioInputConfiguration) async {
        guard mayOpen(), ahead == nil, !isOpening else { return }
        if let capture {
            // Left open a moment ago: the same one goes on.
            if !capture.hasListener, capture.configuration == configuration { wait(limits.ahead, for: capture) }
            return
        }
        let task = Task { [closing] in
            await closing?.value
            // The one who will listen opens it again, and says why it does not open.
            try? await open(configuration, for: nil, nil)
            if let capture { wait(limits.ahead, for: capture) }
            ahead = nil
        }
        ahead = task
        await task.value
    }

    /// Closes a microphone that nobody listens to: the request will not come after all.
    public func closeIfUnused() async {
        if let ahead { await ahead.value }
        guard let capture, !capture.hasListener else { return }
        await close(capture)
    }

    /// Closes it whoever listens: a capture that outlived its session would keep the next one from opening.
    public func closeOrphan() async {
        if let ahead { await ahead.value }
        guard let capture else {
            let task = Task { [base] in await base.stop() }
            closing = task
            return await task.value
        }
        // Left open for the next one, which is coming.
        if capture.hasListener { await close(capture) }
    }

    private func wait(_ limit: Duration, for capture: Capture) {
        waiting?.cancel()
        waiting = Task { [weak self, sleep] in
            guard (try? await sleep(limit)) != nil, !Task.isCancelled else { return }
            await self?.gaveUp(on: capture)
        }
    }

    private func gaveUp(on capture: Capture) async {
        guard self.capture === capture, !capture.hasListener else { return }
        await close(capture)
    }

    private func stopWaiting() {
        waiting?.cancel()
        waiting = nil
    }

    private func close(_ capture: Capture) async {
        guard self.capture === capture else { return }
        self.capture = nil
        stopWaiting()
        let task = Task { [base] in await base.stop() }
        closing = task
        await task.value
    }

    /// It ended by itself: the device went away.
    private func ended(_ capture: Capture) {
        guard self.capture === capture else { return }
        self.capture = nil
        stopWaiting()
    }
}
