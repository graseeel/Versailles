import Foundation
import VersaillesCore
import VersaillesPlatform
import VersaillesRuntime

/// The microphone while the app waits for its name, on the Windows capture that sleeps until the device has sound.
///
/// Pieces of 80 ms: fewer wake-ups than a request, cheap enough to stay open. No voice processing. When the device
/// goes away the same stream is opened again after 300 ms, 1 s and 2 s; if it does not come back, the stream ends.
/// It never asks for the microphone permission.
public final class WindowsWakeAudioSource: WakeAudioSource, @unchecked Sendable {
    /// 16 kHz mono PCM16: what the on-device recognizer takes.
    public static let format = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
    /// How much sound comes together while waiting for the name.
    public static let piece: Duration = .milliseconds(80)

    struct Capture: Sendable {
        var close: @Sendable () async -> Void
    }

    /// What touches the hardware, injectable so the lifecycle is tested without a microphone.
    struct Driver: Sendable {
        var mayOpenMicrophone: @Sendable () -> Bool
        var open: @Sendable (
            _ onChunk: @escaping @Sendable (AudioChunk, Float) -> Void,
            _ onGone: @escaping @Sendable () -> Void
        ) async throws -> Capture
    }

    private struct State {
        var capture: Capture?
        var continuation: AsyncStream<WakeAudioFrame>.Continuation?
        var generation: UInt64 = 0
        var yielding = false
        var isStale = false
    }

    private let lock = NSLock()
    private var state = State()
    private let driver: Driver
    private let reopenDelays: [Duration]
    private let musicFilter: MusicFilter?
    private let tail: MicrophoneTail?
    private let hostTime: @Sendable () -> UInt64
    private let queue = DispatchQueue(label: "versailles.audio.wake", qos: .userInitiated)

    public convenience init(tail: MicrophoneTail? = nil) {
        self.init(driver: .live, musicFilter: .shared, tail: tail)
    }

    /// The agent test mode: hears `room` instead of a device. No permission is read and no device is opened.
    public convenience init(room: AgentTestRoom, tail: MicrophoneTail?) {
        self.init(driver: Driver(mayOpenMicrophone: { true }, open: { onChunk, _ in
            let leave = room.listen { chunk in
                onChunk(chunk, ChunkRMSLevel.level(of: chunk))
                return true
            }
            return Capture(close: { leave() })
        }), musicFilter: nil, tail: tail, hostTime: WindowsAudioInput.hostTimeNanos)
    }

    init(driver: Driver, reopenDelays: [Duration] = [.milliseconds(300), .seconds(1), .seconds(2)],
         musicFilter: MusicFilter? = nil, tail: MicrophoneTail? = nil,
         hostTime: @escaping @Sendable () -> UInt64 = { WindowsAudioInput.hostTimeNanos() }) {
        self.driver = driver
        self.reopenDelays = reopenDelays
        self.musicFilter = musicFilter
        self.tail = tail
        self.hostTime = hostTime
    }

    private func withState<T>(_ body: (inout State) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }

    public func startWakeListening() async throws -> AsyncStream<WakeAudioFrame> {
        guard driver.mayOpenMicrophone() else { throw VersaillesError.permissionDenied(.microphone) }
        let (stream, continuation) = AsyncStream<WakeAudioFrame>.makeStream(
            bufferingPolicy: .bufferingNewest(MicrophoneTail.piecesWaiting))
        if goOn(with: continuation) { return stream }
        await closeCurrent()
        tail?.opening(.wake)
        let generation = withState { state in
            state.generation &+= 1
            state.yielding = false
            state.isStale = false
            state.continuation = continuation
            return state.generation
        }
        do {
            try await open(generation: generation)
        } catch {
            await closeCurrent()
            tail?.closed(.wake)
            ShortcutTrace.log("microphone did not open: \(ShortcutTrace.describe(error))", level: .warning, category: "wake")
            throw error
        }
        ShortcutTrace.log("microphone open", category: "wake")
        return stream
    }

    public func stopWakeListening() async {
        let wasOpen = await closeCurrent()
        if wasOpen { ShortcutTrace.log("microphone closed", category: "wake") }
    }

    public func yieldWakeMicrophone() {
        withState { $0.yielding = true }
    }

    /// RMS of 16-bit samples, 0...1. This runs all day, on every piece.
    static func level(of chunk: AudioChunk) -> Float {
        guard chunk.format.encoding == .pcmInt16, !chunk.data.isEmpty else { return ChunkRMSLevel.level(of: chunk) }
        return chunk.data.withUnsafeBytes { raw in
            let samples = raw.bindMemory(to: Int16.self)
            guard !samples.isEmpty else { return 0 }
            var sum = 0.0
            for sample in samples {
                let value = Double(sample) / 32_768
                sum += value * value
            }
            return min(1, Float((sum / Double(samples.count)).squareRoot()))
        }
    }

    // MARK: -

    private func goOn(with continuation: AsyncStream<WakeAudioFrame>.Continuation) -> Bool {
        guard let tail else { return false }
        let (goesOn, before) = withState { state -> (Bool, AsyncStream<WakeAudioFrame>.Continuation?) in
            guard state.capture != nil, state.yielding, !state.isStale else { return (false, nil) }
            tail.opening(.wake)
            state.yielding = false
            defer { state.continuation = continuation }
            return (true, state.continuation)
        }
        before?.finish()
        return goesOn
    }

    private func open(generation: UInt64) async throws {
        let deliver: @Sendable (AudioChunk, Float) -> Void = { [weak self] chunk, level in
            self?.deliver(chunk, level: level, generation: generation)
        }
        let lane = musicFilter?.lane(for: .wake, emit: deliver)
        let capture = try await driver.open(
            { [weak self] chunk, level in
                guard self?.isHeard(generation) == true else { return }
                let timed = chunk.hostTimeNanos == 0
                    ? AudioChunk(format: chunk.format, data: chunk.data, hostTimeNanos: self?.hostTime() ?? 0)
                    : chunk
                guard let lane else { return deliver(timed, level) }
                lane.take(timed, level: level, at: Double(timed.hostTimeNanos) / 1e9)
            },
            { [weak self] in
                guard let self else { return }
                self.queue.async { self.reopen(generation: generation) }
            }
        )
        let opened = Capture(close: {
            await capture.close()
            lane?.close()
        })
        let stored = withState { state -> Bool in
            // Stopped (or superseded) while the device was opening: nobody is listening, so close it now.
            guard state.generation == generation, state.continuation != nil else { return false }
            state.capture = opened
            return true
        }
        if !stored { await opened.close() }
    }

    private func isHeard(_ generation: UInt64) -> Bool {
        withState { $0.generation == generation && $0.continuation != nil && (!$0.yielding || tail?.isKept == true) }
    }

    private func deliver(_ chunk: AudioChunk, level: Float, generation: UInt64) {
        guard isHeard(generation) else { return }
        withState { state in
            guard state.generation == generation else { return }
            guard let tail else {
                state.continuation?.yield(WakeAudioFrame(chunk: chunk, level: level))
                return
            }
            let heard = tail.take(chunk, level: level, from: .wake, keeps: tail.isKept, isRead: !state.yielding)
            guard !state.yielding, let last = heard.last?.chunk.hostTimeNanos else { return }
            for piece in heard {
                let age = last - min(last, piece.chunk.hostTimeNanos)
                state.continuation?.yield(WakeAudioFrame(chunk: piece.chunk, level: piece.level,
                                                         age: .nanoseconds(Int64(clamping: age))))
            }
        }
    }

    @discardableResult
    private func closeCurrent() async -> Bool {
        let (capture, continuation) = withState { state -> (Capture?, AsyncStream<WakeAudioFrame>.Continuation?) in
            state.generation &+= 1
            defer {
                state.capture = nil
                state.continuation = nil
            }
            return (state.capture, state.continuation)
        }
        await capture?.close()
        if capture != nil { tail?.closed(.wake) }
        continuation?.finish()
        return capture != nil
    }

    private func reopen(generation: UInt64) {
        let next: UInt64? = withState { state in
            guard state.generation == generation else { return nil }
            guard !state.yielding else {
                state.isStale = true
                return nil
            }
            state.generation &+= 1
            return state.generation
        }
        guard let next else { return }
        ShortcutTrace.log("audio configuration changed; reopening", category: "wake")
        let capture = withState { state -> Capture? in
            defer { state.capture = nil }
            return state.capture
        }
        Task { [weak self] in
            await capture?.close()
            await self?.tryToReopen(generation: next, attempt: 0)
        }
    }

    private func tryToReopen(generation: UInt64, attempt: Int) async {
        guard attempt < reopenDelays.count else {
            ShortcutTrace.log("microphone went away", level: .warning, category: "wake")
            if withState({ $0.generation == generation }) { await closeCurrent() }
            return
        }
        try? await Task.sleep(for: reopenDelays[attempt])
        guard withState({ $0.generation == generation && !$0.yielding }) else { return }
        do {
            try await open(generation: generation)
            ShortcutTrace.log("microphone reopened", category: "wake")
        } catch {
            await tryToReopen(generation: generation, attempt: attempt + 1)
        }
    }
}

extension WindowsWakeAudioSource.Driver {
    static let live = WindowsWakeAudioSource.Driver(
        mayOpenMicrophone: { WindowsPermissionsProvider.microphoneMayOpen() },
        open: { onChunk, onGone in
            let input = WindowsAudioInput(piece: WindowsWakeAudioSource.piece)
            let stream = try await input.start(AudioInputConfiguration(format: WindowsWakeAudioSource.format, voiceProcessing: false))
            let consuming = Task {
                do {
                    for try await chunk in stream {
                        onChunk(chunk, WindowsWakeAudioSource.level(of: chunk))
                    }
                    onGone()
                } catch {
                    onGone()
                }
            }
            return WindowsWakeAudioSource.Capture(close: {
                consuming.cancel()
                await input.stop()
            })
        }
    )
}
