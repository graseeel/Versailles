import AVFoundation
import Foundation
import VersaillesCore
import VersaillesPlatform

/// Encodes an `AVAudioPCMBuffer` into contract bytes for a given ``AudioFormat``.
enum PCMDataEncoder {
    /// Serializes buffer samples into little-endian PCM bytes.
    static func data(from buffer: AVAudioPCMBuffer, format: AudioFormat) -> Data {
        let frameCount = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frameCount > 0, channels > 0 else { return Data() }
        let bytesPerSample = format.encoding == .pcmInt16 ? 2 : 4
        var bytes = [UInt8]()
        bytes.reserveCapacity(frameCount * channels * bytesPerSample)

        switch format.encoding {
        case .pcmInt16:
            if let channelData = buffer.int16ChannelData {
                let interleaved = buffer.format.isInterleaved
                for i in 0..<frameCount {
                    for ch in 0..<channels {
                        let sample = PCMBufferAccess.int16Sample(channelData, interleaved: interleaved, frame: i, channel: ch, channelCount: channels)
                        let bits = UInt16(bitPattern: sample)
                        bytes.append(UInt8(bits & 0xFF))
                        bytes.append(UInt8((bits >> 8) & 0xFF))
                    }
                }
            } else if let channelData = buffer.floatChannelData {
                let interleaved = buffer.format.isInterleaved
                for i in 0..<frameCount {
                    for ch in 0..<channels {
                        // Round (not truncate) with clamp: see PCMBufferAccess.pcm16.
                        let sample = PCMBufferAccess.pcm16(fromFloat: PCMBufferAccess.floatSample(channelData, interleaved: interleaved, frame: i, channel: ch, channelCount: channels))
                        let bits = UInt16(bitPattern: sample)
                        bytes.append(UInt8(bits & 0xFF))
                        bytes.append(UInt8((bits >> 8) & 0xFF))
                    }
                }
            }
        case .pcmFloat32:
            if let channelData = buffer.floatChannelData {
                let interleaved = buffer.format.isInterleaved
                for i in 0..<frameCount {
                    for ch in 0..<channels {
                        let bits = PCMBufferAccess.floatSample(channelData, interleaved: interleaved, frame: i, channel: ch, channelCount: channels).bitPattern
                        bytes.append(UInt8(bits & 0xFF))
                        bytes.append(UInt8((bits >> 8) & 0xFF))
                        bytes.append(UInt8((bits >> 16) & 0xFF))
                        bytes.append(UInt8((bits >> 24) & 0xFF))
                    }
                }
            } else if let channelData = buffer.int16ChannelData {
                let interleaved = buffer.format.isInterleaved
                for i in 0..<frameCount {
                    for ch in 0..<channels {
                        let sample = Float(Double(PCMBufferAccess.int16Sample(channelData, interleaved: interleaved, frame: i, channel: ch, channelCount: channels)) / 32768.0)
                        let bits = sample.bitPattern
                        bytes.append(UInt8(bits & 0xFF))
                        bytes.append(UInt8((bits >> 8) & 0xFF))
                        bytes.append(UInt8((bits >> 16) & 0xFF))
                        bytes.append(UInt8((bits >> 24) & 0xFF))
                    }
                }
            }
        }
        return Data(bytes)
    }

    /// Builds the `AVAudioFormat` matching a contract format.
    static func avFormat(for format: AudioFormat) -> AVAudioFormat? {
        let common: AVAudioCommonFormat
        switch format.encoding {
        case .pcmInt16: common = .pcmFormatInt16
        case .pcmFloat32: common = .pcmFormatFloat32
        }
        guard format.sampleRate > 0, format.channelCount > 0 else { return nil }
        return AVAudioFormat(
            commonFormat: common,
            sampleRate: format.sampleRate,
            channels: AVAudioChannelCount(format.channelCount),
            interleaved: format.encoding == .pcmInt16
        )
    }
}

/// Fan-out storage backing `EngineAudioInput.level`.
final class LevelBroadcast: @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<Float>.Continuation] = [:]

    func makeStream() -> AsyncStream<Float> {
        let id = UUID()
        return AsyncStream<Float> { continuation in
            lock.lock()
            continuations[id] = continuation
            lock.unlock()
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                lock.lock()
                continuations.removeValue(forKey: id)
                lock.unlock()
            }
        }
    }

    func yield(_ element: Float) {
        lock.lock()
        let values = Array(continuations.values)
        lock.unlock()
        for continuation in values {
            continuation.yield(element)
        }
    }
}

/// Default microphone input: AVAudioEngine capture converted to the requested format.
///
/// The default contract format is 16 kHz mono PCM16. The engine input node is
/// converted with `AVAudioConverter`; `level` broadcasts the RMS of every
/// captured frame. Capture requires the Microphone permission; without it
/// `start` throws `VersaillesError.permissionDenied(.microphone)`.
public final class EngineAudioInput: AudioInput, @unchecked Sendable {
    private struct State {
        var engine: AVAudioEngine?
        var converter: AVAudioConverter?
        var targetFormat: AVAudioFormat?
        var desiredFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
        var generation: UInt64 = 0
        /// Generation that owns the in-flight `start` slot, while a `start`
        /// is between claiming the slot and publishing the engine. Guards
        /// double-start and stop-during-start (Dangeau achado 5): `stop()`
        /// bumps `generation` and clears this owner, and the starter aborts
        /// when the generation it claimed no longer matches. The starter's
        /// `defer` clears the slot only while it still owns it, so a
        /// `stop()` during `start()` can never leave the slot claimed
        /// forever (Dangeau residual A1).
        var startingGeneration: UInt64?
    }

    /// Microphone-permission probe, injectable so lifecycle tests can
    /// simulate a slow permission prompt without hardware or TCC.
    struct PermissionProbe: Sendable {
        var authorizationStatus: @Sendable () -> AVAuthorizationStatus
        var requestAccess: @Sendable (@escaping @Sendable (Bool) -> Void) -> Void

        static let live = PermissionProbe(
            authorizationStatus: { AVCaptureDevice.authorizationStatus(for: .audio) },
            requestAccess: { handler in AVCaptureDevice.requestAccess(for: .audio, completionHandler: handler) }
        )
    }

    /// The lowest ducking level, with the system's default of advanced ducking off.
    static let leastDucking = AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
        enableAdvancedDucking: false,
        duckingLevel: .min
    )

    private let lock = NSLock()
    private var state = State()
    private let levelBroadcast = LevelBroadcast()
    private let permissionProbe: PermissionProbe

    public init() {
        permissionProbe = .live
    }

    init(permissionProbe: PermissionProbe) {
        self.permissionProbe = permissionProbe
    }

    /// RMS input level in the range 0...1 for the listening animation.
    ///
    /// Every access returns a new independent broadcast stream.
    public var level: AsyncStream<Float> {
        levelBroadcast.makeStream()
    }

    /// Starts capture and returns audio chunks in the requested format.
    public func start(_ config: AudioInputConfiguration) async throws -> AsyncThrowingStream<AudioChunk, Error> {
        let desired = config.format ?? AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<AsyncThrowingStream<AudioChunk, Error>, Error>) in
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                do {
                    continuation.resume(returning: try startOnBackground(config: config, desired: desired))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func withState<T>(_ body: (inout State) throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body(&state)
    }

    /// Stops capture and releases the engine without leaking the tap or stream.
    ///
    /// Idempotent: stopping an already-stopped (or never-started) input is a
    /// no-op. Safe to call while a `start` is still in flight — the starter
    /// observes the bumped generation and aborts before the engine starts.
    public func stop() async {
        let snapshot: (engine: AVAudioEngine?, continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?) = withState { state in
            state.generation += 1
            let snapshot = (engine: state.engine, continuation: state.continuation)
            state.engine = nil
            state.converter = nil
            state.targetFormat = nil
            state.continuation = nil
            // Release the start slot immediately: the in-flight starter
            // observes the bumped generation and aborts, and its defer
            // only clears the slot while it still owns it, so a successor
            // start may claim the slot as soon as it is ready (A1).
            state.startingGeneration = nil
            return snapshot
        }

        snapshot.engine?.inputNode.removeTap(onBus: 0)
        snapshot.engine?.stop()
        snapshot.continuation?.finish()
    }

    private func startOnBackground(config: AudioInputConfiguration, desired: AudioFormat) throws -> AsyncThrowingStream<AudioChunk, Error> {
        // Claim the start slot. A second start while one is in flight (or
        // already running) is an error instead of silently orphaning the
        // previous capture — its engine, tap and stream would never stop.
        let claimedGeneration: UInt64 = try withState { state in
            guard state.startingGeneration == nil, state.engine == nil else {
                throw VersaillesError.invalidInput("Audio input is already started")
            }
            state.generation += 1
            state.startingGeneration = state.generation
            return state.generation
        }
        defer {
            // Release the slot this starter claimed, whoever owns it now:
            // only clear while still the owner, so an aborted starter
            // never clears a successor's claim (A1).
            withState { state in
                if state.startingGeneration == claimedGeneration {
                    state.startingGeneration = nil
                }
            }
        }
        func generationIsCurrent() -> Bool {
            withState { $0.generation == claimedGeneration }
        }
        func abortIfStopped() throws {
            guard generationIsCurrent() else { throw VersaillesError.cancelled }
        }

        switch permissionProbe.authorizationStatus() {
        case .authorized:
            break
        case .notDetermined:
            final class Box: @unchecked Sendable {
                private let lock = NSLock()
                private var _requested = false
                private var _resolved = false
                var requested: Bool {
                    lock.lock(); defer { lock.unlock() }
                    return _requested
                }
                func resolve(_ granted: Bool) {
                    lock.lock(); _requested = granted; _resolved = true; lock.unlock()
                }
                var resolved: Bool {
                    lock.lock(); defer { lock.unlock() }
                    return _resolved
                }
            }
            let box = Box()
            let semaphore = DispatchSemaphore(value: 0)
            permissionProbe.requestAccess { granted in
                box.resolve(granted)
                semaphore.signal()
            }
            _ = semaphore.wait(timeout: .now() + 30)
            // A stop() that landed while waiting wins over the permission
            // prompt: abort instead of starting capture nobody holds.
            try abortIfStopped()
            guard box.resolved, box.requested else { throw VersaillesError.permissionDenied(.microphone) }
        case .denied, .restricted:
            throw VersaillesError.permissionDenied(.microphone)
        @unknown default:
            throw VersaillesError.permissionDenied(.microphone)
        }

        try abortIfStopped()

        guard let targetFormat = PCMDataEncoder.avFormat(for: desired) else {
            throw VersaillesError.invalidInput("Unsupported audio format: \(desired.sampleRate) Hz, \(desired.channelCount) channel(s), \(desired.encoding.rawValue)")
        }

        let engine = AVAudioEngine()
        let input = engine.inputNode

        if config.voiceProcessing {
            do {
                try input.setVoiceProcessingEnabled(true)
            } catch {
                // Not swallowed: listening without the echo cancellation the person asked for could
                // make the assistant interrupt itself, so it fails loudly instead. "Reduzir ruído"
                // off is the way out for a device that cannot run voice processing; a quiet
                // fallback to a plain engine is possible, but it would trade an error for an echo
                // nobody can explain.
                throw VersaillesError.providerUnavailable("Voice processing could not be enabled: \(error.localizedDescription)")
            }
            // Voice processing ducks other (non-voice) audio by default: the person's music and,
            // possibly, the assistant's own voice, which `EngineAudioOutput` plays from a separate
            // engine. Ask for the lowest ducking level. Advanced ducking is left off (the system
            // default): with it on, the header says other audio is ducked only while someone is
            // speaking, which may lower it less. Which one is gentler on a real machine is part of
            // the real-microphone test (docs/arquitetura/notas-2/lalande.md).
            input.voiceProcessingOtherAudioDuckingConfiguration = Self.leastDucking
        }

        // Read the format only now. Enabling voice processing reconfigures the I/O nodes, and
        // the tap must be installed with the format the node actually delivers (AVAudioIONode.h:
        // "The output format of the input node and the input format of the output node have to
        // be the same and they can only be changed when the engine is in a stopped state").
        let hardwareFormat = input.outputFormat(forBus: 0)

        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else {
            throw VersaillesError.providerUnavailable("No audio input device available")
        }

        let converter: AVAudioConverter? = hardwareFormat == targetFormat
            ? nil
            : AVAudioConverter(from: hardwareFormat, to: targetFormat)

        let (stream, streamContinuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream(
            bufferingPolicy: .bufferingNewest(64)
        )

        // Publish under the claimed generation; if stop() raced us, the
        // generation no longer matches and the engine is never started.
        var superseded = false
        lock.lock()
        if state.generation == claimedGeneration {
            state.engine = engine
            state.converter = converter
            state.targetFormat = targetFormat
            state.desiredFormat = desired
            state.continuation = streamContinuation
        } else {
            superseded = true
        }
        lock.unlock()
        guard !superseded else {
            streamContinuation.finish()
            throw VersaillesError.cancelled
        }
        let generation = claimedGeneration

        let levelBroadcast = self.levelBroadcast
        input.installTap(onBus: 0, bufferSize: 1024, format: hardwareFormat) { [weak self] buffer, _ in
            guard let self else { return }
            self.lock.lock()
            let isCurrent = self.state.generation == generation && self.state.engine === engine
            let converter = self.state.converter
            let target = self.state.targetFormat ?? targetFormat
            let desiredFormat = self.state.desiredFormat
            self.lock.unlock()
            guard isCurrent else { return }

            levelBroadcast.yield(RMSLevel.level(of: buffer))

            var outputBuffer = buffer
            if let converter {
                let capacity = max(1, AVAudioFrameCount(Double(buffer.frameLength) * target.sampleRate / hardwareFormat.sampleRate) + 64)
                guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
                var conversionError: NSError?
                // ConverterInputBox: see PCMBufferAccess.swift. The input
                // block must capture a Sendable box, not the non-Sendable
                // buffer or a captured var flag (SDK 26 @Sendable rule).
                let inputBox = ConverterInputBox(buffer)
                converter.convert(to: converted, error: &conversionError) { _, outStatus in
                    if let input = inputBox.take() {
                        outStatus.pointee = .haveData
                        return input
                    }
                    outStatus.pointee = .endOfStream
                    return nil
                }
                outputBuffer = converted
            }

            guard outputBuffer.frameLength > 0 else { return }
            let chunk = AudioChunk(
                format: desiredFormat,
                data: PCMDataEncoder.data(from: outputBuffer, format: desiredFormat),
                hostTimeNanos: Self.hostTimeNanos()
            )
            streamContinuation.yield(chunk)
        }

        // Last checkpoint before the hardware starts: a stop() that landed
        // after the tap was installed must remove the tap and abort.
        guard generationIsCurrent() else {
            input.removeTap(onBus: 0)
            streamContinuation.finish()
            lock.lock()
            if state.engine === engine {
                state.engine = nil
                state.converter = nil
                state.targetFormat = nil
                state.continuation = nil
            }
            lock.unlock()
            throw VersaillesError.cancelled
        }

        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            lock.lock()
            if state.engine === engine {
                state.engine = nil
                state.converter = nil
                state.targetFormat = nil
                state.continuation = nil
            }
            if state.startingGeneration == claimedGeneration {
                state.startingGeneration = nil
            }
            lock.unlock()
            throw VersaillesError.providerUnavailable("Audio engine failed to start: \(error.localizedDescription)")
        }

        withState { state in
            if state.startingGeneration == generation {
                state.startingGeneration = nil
            }
        }

        return stream
    }

    static func hostTimeNanos() -> UInt64 {
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
    }
}
