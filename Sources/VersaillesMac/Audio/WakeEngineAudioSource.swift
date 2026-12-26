import Accelerate
import AVFoundation
import Foundation
import VersaillesCore
import VersaillesRuntime

/// The microphone while the app waits for its name: an engine of its own, in the cheapest mode there is.
///
/// Separate from ``EngineAudioInput`` on purpose. That one turns on the system voice processing (which costs CPU
/// and lowers every other sound of the Mac) and belongs to the requests. This one has no voice processing, asks
/// for large buffers (fewer wake-ups of the audio thread) and computes the level and the 16 kHz mono conversion on
/// the audio thread.
///
/// It never asks for the microphone permission: without it, ``startWakeListening()`` throws before any engine is
/// created. When the audio configuration changes (another device, a headset) the engine is reopened and the same
/// stream goes on; if it does not reopen, the stream ends, which is how the listener learns the microphone went away.
public final class WakeEngineAudioSource: WakeAudioSource, @unchecked Sendable {
    /// One open microphone. `close` stops it for good.
    struct Capture: Sendable {
        var close: @Sendable () -> Void
    }

    /// What touches the hardware, injectable so the lifecycle is tested without a microphone.
    struct Driver: Sendable {
        var mayOpenMicrophone: @Sendable () -> Bool
        /// Opens the microphone. `onBuffer` runs on the audio thread and gets when the buffer was heard, `onChange` on
        /// the engine's own queue.
        var open: @Sendable (
            _ onBuffer: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime?) -> Void,
            _ onChange: @escaping @Sendable () -> Void
        ) throws -> Capture

        static let live = Driver(
            mayOpenMicrophone: { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized },
            open: { try LiveCapture.open(onBuffer: $0, onChange: $1) }
        )
    }

    /// 16 kHz mono PCM16: what the on-device recognizer takes, and the filter.
    static let format = MicrophoneLane.format
    /// About 85 ms at 48 kHz.
    static let tapFrames: AVAudioFrameCount = 4096

    private struct State {
        var capture: Capture?
        var continuation: AsyncStream<WakeAudioFrame>.Continuation?
        /// Changes with every start and stop, so a late buffer or configuration change does nothing.
        var generation: UInt64 = 0
        var yielding = false
        /// Its device changed while it gave way: it hears nothing more.
        var isStale = false
    }

    private let lock = NSLock()
    private var state = State()
    private let driver: Driver
    private let reopenDelays: [Duration]
    /// Takes the music out of what is heard (``MusicFilter`` says when); nil leaves the microphone as it is.
    private let musicFilter: MusicFilter?
    /// Joins this microphone to the one of the requests, both ways; nil leaves each on its own.
    private let tail: MicrophoneTail?
    /// When a buffer was handed over, on the clock of `AudioChunk.hostTimeNanos`.
    private let hostTime: @Sendable () -> UInt64
    /// The only queue that opens or closes the engine.
    private let queue = DispatchQueue(label: "dev.versailles.audio.wake", qos: .userInitiated)

    public convenience init(tail: MicrophoneTail? = nil) {
        self.init(driver: .live, musicFilter: .shared, tail: tail)
    }

    /// `reopenDelays`: the waits before each try to reopen after a configuration change. The system posts several
    /// changes while a headset connects, and the new device takes a moment.
    init(driver: Driver, reopenDelays: [Duration] = [.milliseconds(300), .seconds(1), .seconds(2)],
         musicFilter: MusicFilter? = nil, tail: MicrophoneTail? = nil,
         hostTime: @escaping @Sendable () -> UInt64 = { EngineAudioInput.hostTimeNanos() }) {
        self.driver = driver
        self.tail = tail
        self.hostTime = hostTime
        self.musicFilter = musicFilter
        self.reopenDelays = reopenDelays
    }

    private func withState<T>(_ body: (inout State) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }

    /// The open window after a request started or ended: with it open, the music is taken out even if ``MusicFilter`` is
    /// told to leave the wait for the name alone.
    public static func openWindowChanged(isOpen: Bool) { MusicFilter.shared.setWindowOpen(isOpen) }

    public func startWakeListening() async throws -> AsyncStream<WakeAudioFrame> {
        guard driver.mayOpenMicrophone() else { throw VersaillesError.permissionDenied(.microphone) }
        // A consumer that falls behind loses the oldest audio; the memory never grows.
        let (stream, continuation) = AsyncStream<WakeAudioFrame>.makeStream(
            bufferingPolicy: .bufferingNewest(MicrophoneTail.piecesWaiting))
        let began = ContinuousClock.now
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                if goOn(with: continuation) { return done.resume() }
                closeCurrent()
                tail?.opening(.wake)
                let generation = withState { state in
                    state.generation &+= 1
                    state.yielding = false
                    state.isStale = false
                    state.continuation = continuation
                    return state.generation
                }
                do {
                    try open(generation: generation)
                    done.resume()
                } catch {
                    closeCurrent()
                    tail?.closed(.wake)
                    ShortcutTrace.log("microphone did not open: \(ShortcutTrace.describe(error))", level: .warning,
                                      category: "wake")
                    done.resume(throwing: error)
                }
            }
        }
        ShortcutTrace.log("microphone open in \(ContinuousClock.now - began)", category: "wake")
        return stream
    }

    public func stopWakeListening() async {
        let began = ContinuousClock.now
        let wasOpen = await withCheckedContinuation { (done: CheckedContinuation<Bool, Never>) in
            queue.async { [self] in done.resume(returning: closeCurrent()) }
        }
        if wasOpen { ShortcutTrace.log("microphone closed in \(ContinuousClock.now - began)", category: "wake") }
    }

    public func yieldWakeMicrophone() {
        withState { $0.yielding = true }
    }

    // MARK: - Engine queue only

    /// The request is over before its microphone took this one's place: the same one goes on, for `continuation`.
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

    private func open(generation: UInt64) throws {
        let encoder = WakeFrameEncoder(hostTime: hostTime)
        let deliver: @Sendable (AudioChunk, Float) -> Void = { [weak self] chunk, level in
            self?.deliver(chunk, level: level, generation: generation)
        }
        let lane = musicFilter?.lane(for: .wake, emit: deliver)
        let capture = try driver.open(
            { [weak self] buffer, time in
                guard self?.isHeard(generation) == true, let frame = encoder.frame(from: buffer) else { return }
                let time = encoder.timeOfLastFrame(heardAt: MicrophoneLane.seconds(of: time), from: buffer)
                guard let lane else { return deliver(frame.chunk, frame.level) }
                lane.take(frame.chunk, level: frame.level, at: time)
            },
            // The engine must not be released on its own notification queue (AVAudioEngine.h: it can deadlock).
            { [weak self] in
                guard let self else { return }
                self.queue.async { self.reopen(generation: generation) }
            }
        )
        withState { state in
            state.capture = Capture(close: {
                capture.close()
                lane?.close()
            })
        }
    }

    /// Whether anybody takes the audio of the microphone opened as `generation`: once it gave way, only the tail.
    private func isHeard(_ generation: UInt64) -> Bool {
        withState { $0.generation == generation && $0.continuation != nil && (!$0.yielding || tail?.isKept == true) }
    }

    private func deliver(_ chunk: AudioChunk, level: Float, generation: UInt64) {
        guard isHeard(generation) else { return }
        // In one go with who listens: they change between two buffers.
        withState { state in
            guard state.generation == generation else { return }
            guard let tail else {
                state.continuation?.yield(WakeAudioFrame(chunk: chunk, level: level))
                return
            }
            let heard = tail.take(chunk, level: level, from: .wake, keeps: tail.isKept, isRead: !state.yielding)
            guard !state.yielding, let last = heard.last?.chunk.hostTimeNanos else { return }
            for piece in heard {
                // Not zero: said before this microphone opened, or while it gave way.
                let age = last - min(last, piece.chunk.hostTimeNanos)
                state.continuation?.yield(WakeAudioFrame(chunk: piece.chunk, level: piece.level,
                                                         age: .nanoseconds(Int64(clamping: age))))
            }
        }
    }

    /// Closes whatever is open and ends its stream; returns whether something was open.
    @discardableResult
    private func closeCurrent() -> Bool {
        let (capture, continuation) = withState { state in
            state.generation &+= 1
            defer {
                state.capture = nil
                state.continuation = nil
            }
            return (state.capture, state.continuation)
        }
        capture?.close()
        if capture != nil { tail?.closed(.wake) }
        continuation?.finish()
        return capture != nil
    }

    private func reopen(generation: UInt64) {
        // Only the first change of an engine reopens it; the ones after find another generation.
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
        withState { state in
            defer { state.capture = nil }
            return state.capture
        }?.close()
        tryToReopen(generation: next, attempt: 0)
    }

    private func tryToReopen(generation: UInt64, attempt: Int) {
        guard attempt < reopenDelays.count else {
            ShortcutTrace.log("microphone went away", level: .warning, category: "wake")
            if withState({ $0.generation == generation }) { closeCurrent() }
            return
        }
        let delay = reopenDelays[attempt].components
        let seconds = Double(delay.seconds) + Double(delay.attoseconds) / 1e18
        queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.withState({ $0.generation == generation && !$0.yielding }) else { return }
            do {
                try self.open(generation: generation)
                ShortcutTrace.log("microphone reopened", category: "wake")
            } catch {
                self.tryToReopen(generation: generation, attempt: attempt + 1)
            }
        }
    }
}

/// Turns one microphone buffer into the listener's frame, on the audio thread. The converter is made once per input
/// format and kept: it carries the resampler's state from one buffer to the next.
final class WakeFrameEncoder: @unchecked Sendable {
    // Used only from the tap of one engine, which calls it serially.
    private var source: AVAudioFormat?
    private var converter: AVAudioConverter?
    private let converted = ConverterOutput()
    private var clock = ResamplerClock()
    private var lastFrames: AVAudioFrameCount = 0
    private let hostTime: @Sendable () -> UInt64

    init(hostTime: @escaping @Sendable () -> UInt64 = { EngineAudioInput.hostTimeNanos() }) { self.hostTime = hostTime }

    /// The same value as ``RMSLevel``, by the vector unit: this runs all day, on every buffer.
    static func level(of buffer: AVAudioPCMBuffer) -> Float {
        let format = buffer.format
        guard buffer.frameLength > 0, let samples = buffer.floatChannelData,
              !format.isInterleaved || format.channelCount == 1 else { return RMSLevel.level(of: buffer) }
        var sum: Float = 0
        for channel in 0..<Int(format.channelCount) {
            var meanSquare: Float = 0
            vDSP_measqv(samples[channel], 1, &meanSquare, vDSP_Length(buffer.frameLength))
            sum += meanSquare
        }
        return min(1, (sum / Float(format.channelCount)).squareRoot())
    }

    func frame(from buffer: AVAudioPCMBuffer) -> WakeAudioFrame? {
        guard let target = PCMDataEncoder.avFormat(for: WakeEngineAudioSource.format) else { return nil }
        let level = Self.level(of: buffer)
        let converted: AVAudioPCMBuffer
        if buffer.format == target {
            converted = buffer
        } else {
            if source != buffer.format {
                source = buffer.format
                clock = ResamplerClock()
                converter = EngineAudioInput.makeConverter(from: buffer.format, to: target)
            }
            var error: NSError?
            guard let converter, let output = EngineAudioInput.convert(buffer, with: converter, into: self.converted, error: &error),
                  error == nil else { return nil }
            converted = output
        }
        lastFrames = converted.frameLength
        guard converted.frameLength > 0, let samples = converted.int16ChannelData else { return nil }
        // Mono, and every Mac is little-endian: the samples are already the contract's bytes.
        let data = Data(bytes: samples[0], count: Int(converted.frameLength) * MemoryLayout<Int16>.size)
        let chunk = AudioChunk(format: WakeEngineAudioSource.format, data: data,
                               hostTimeNanos: hostTime())
        return WakeAudioFrame(chunk: chunk, level: level)
    }

    /// The moment of the frame just made from `buffer`. Asked once per frame.
    func timeOfLastFrame(heardAt time: Double?, from buffer: AVAudioPCMBuffer) -> Double? {
        clock.time(of: buffer, at: time, output: lastFrames, rate: WakeEngineAudioSource.format.sampleRate)
    }
}

/// The real engine behind ``WakeEngineAudioSource``.
private final class LiveCapture: @unchecked Sendable {
    // Touched only on the source's queue.
    private let engine: AVAudioEngine
    private var observer: (any NSObjectProtocol)?

    private init(engine: AVAudioEngine) { self.engine = engine }

    static func open(
        onBuffer: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime?) -> Void, onChange: @escaping @Sendable () -> Void
    ) throws -> WakeEngineAudioSource.Capture {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw VersaillesError.providerUnavailable("No audio input device available")
        }
        let live = LiveCapture(engine: engine)
        input.installTap(onBus: 0, bufferSize: WakeEngineAudioSource.tapFrames, format: format) { buffer, time in
            onBuffer(buffer, time)
        }
        live.observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { _ in onChange() }
        do {
            try engine.start()
        } catch {
            live.close()
            throw error
        }
        return WakeEngineAudioSource.Capture(close: { live.close() })
    }

    private func close() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}
