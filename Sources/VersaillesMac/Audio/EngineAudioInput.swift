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
///
/// Every engine operation (create, voice processing, start, stop) runs on one serial queue, so an engine is
/// never touched from two threads at once. A stopped engine is kept for the next start: turning the system
/// voice processing on took 1.08 s of the 1.40 s to open the microphone on 20/12/2026, and a press of the
/// shortcut should listen at once. A kept engine is stopped, so the microphone is closed; it is dropped when the
/// audio configuration changes (another input device, a Bluetooth headset) or "Reduzir ruído" changes.
///
/// ## The assistant's voice as the echo reference (#29)
///
/// The system voice processing removes from the microphone what is played through the output node of the same
/// voice-processing unit; every other sound is "other audio", ducked but not cancelled (AVAudioIONode.h,
/// `setVoiceProcessingEnabled`: "Voice processing requires both input and output nodes to be in the voice
/// processing mode"; WWDC23 "What's new in voice processing"). While a capture with voice processing runs,
/// ``EngineAudioOutput`` therefore plays the reply through this engine (``beginSharedPlayback()``), so the reply
/// is the echo reference. With the microphone closed the reply keeps its own output-only engine: a running engine
/// whose input was ever enabled lights the microphone indicator (AVAudioEngine.h, `inputNode`).
///
/// If the capture stops while such a reply still plays, the tap is removed at once (no more chunks), and the engine
/// keeps running only until the reply ends, then stops and is kept as usual.
public final class EngineAudioInput: AudioInput, @unchecked Sendable {
    /// One `AVAudioEngine` with its input already configured, and the observer that retires it when the audio
    /// configuration changes.
    final class PreparedEngine: @unchecked Sendable {
        let engine: AVAudioEngine
        let voiceProcessing: Bool
        /// Guarded by `EngineAudioInput.lock`.
        var invalidated = false
        var observer: (any NSObjectProtocol)?
        /// A capture was set up on it (its tap put in) and the engine has not started since. Engine queue only.
        var setUpWithoutStarting = false
        /// Engine queue only.
        var retired = false
        /// The main mixer is connected to the output node (`connectReplyMixer`), so a reply can attach upstream of
        /// it while the engine runs. Engine queue only.
        var replyMixerConnected = false

        init(engine: AVAudioEngine, voiceProcessing: Bool) {
            self.engine = engine
            self.voiceProcessing = voiceProcessing
        }
    }

    private struct State {
        var engine: AVAudioEngine?
        var prepared: PreparedEngine?
        var converter: AVAudioConverter?
        var targetFormat: AVAudioFormat?
        var desiredFormat = AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16)
        var continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?
        /// The capture's way through the music filter, closed before its stream ends.
        var lane: MicrophoneLane?
        var generation: UInt64 = 0
        /// What the microphone of the capture says of its delay.
        var latency = Duration.zero
        /// Generation that owns the in-flight `start` slot, while a `start`
        /// is between claiming the slot and publishing the engine. Guards
        /// double-start and stop-during-start: `stop()`
        /// bumps `generation` and clears this owner, and the starter aborts
        /// when the generation it claimed no longer matches. The starter's
        /// `defer` clears the slot only while it still owns it, so a
        /// `stop()` during `start()` can never leave the slot claimed
        /// forever.
        var startingGeneration: UInt64?
        /// A stopped engine ready for the next start.
        var idle: PreparedEngine?
        /// Replies playing through the capture's engine (``beginSharedPlayback()``). Added and removed on the
        /// engine queue; read by a configuration change.
        var playbacks: [ObjectIdentifier: SharedPlayback] = [:]
        /// A capture's engine whose capture stopped while a reply still plays through it: running, no tap.
        /// It stops, and is kept, when the last reply ends. Set on the engine queue; cleared there or by a
        /// configuration change.
        var draining: PreparedEngine?
        /// The voice processing the latest `start` or `prepare` asked for. An engine of the other kind built ahead
        /// would only be dropped by the next start.
        var wantedVoiceProcessing: Bool?
        /// The latest `prepare` asked for no voice processing ("Reduzir ruído" off): an engine that has it is never
        /// kept, because its mere existence lowers the microphone of the other apps.
        var dropsVoiceProcessing = false
        /// Diagnostics of the capture in progress: the first buffer, and the first one with sound.
        var loggedFirstBuffer = false
        var loggedFirstSound = false
        /// When voice processing last failed to start and the plain engine was used instead (`startEngine`).
        var voiceProcessingFailedAt: ContinuousClock.Instant?
        /// The generation of the capture whose engine was already restarted once after an audio configuration
        /// change (`configurationChanged`): a second change ends that capture with an error.
        var restartedGeneration: UInt64?
    }

    /// Thrown inside `startEngine` when the engine with voice processing failed and the plain one should be tried:
    /// the caller lets the failed engines go first (`startOnBackground`).
    struct VoiceProcessingFallback: Error {
        let status: Int?
    }

    /// Engines a start gave up on, held until they can be let go. Engine queue only.
    final class FailedEngines: @unchecked Sendable {
        private var engines: [PreparedEngine] = []
        func hold(_ prepared: PreparedEngine) { engines.append(prepared) }
        func take() -> [PreparedEngine] {
            defer { engines = [] }
            return engines
        }
    }

    /// The few engine calls that touch the hardware, injectable so the voice-processing fallback can be tested with
    /// a fake engine (no microphone, no permission, no voice processing unit).
    struct EngineDriver: Sendable {
        var enableVoiceProcessing: @Sendable (AVAudioInputNode) throws -> Void
        var inputFormat: @Sendable (AVAudioInputNode) -> AVAudioFormat
        var installTap: @Sendable (AVAudioInputNode, AVAudioFormat, @escaping AVAudioNodeTapBlock) -> Void
        var removeTap: @Sendable (AVAudioInputNode) -> Void
        /// Starts the engine; `voiceProcessing` says which kind it is.
        var start: @Sendable (AVAudioEngine, _ voiceProcessing: Bool) throws -> Void

        static let live = EngineDriver(
            enableVoiceProcessing: { try $0.setVoiceProcessingEnabled(true) },
            inputFormat: { $0.outputFormat(forBus: 0) },
            installTap: { $0.installTap(onBus: 0, bufferSize: 1024, format: $1, block: $2) },
            removeTap: { $0.removeTap(onBus: 0) },
            start: { engine, _ in try engine.start() }
        )
    }

    /// How long starts skip voice processing after it failed and the plain engine was used instead: each try costs
    /// about a second (turning voice processing on), and while the system refuses it every press would pay it. An
    /// audio configuration change ends the wait early.
    static let voiceProcessingRetryDelay: Duration = .seconds(120)

    /// Microphone-permission probe, injectable so lifecycle tests can
    /// simulate a slow permission prompt without hardware or TCC.
    struct PermissionProbe: Sendable {
        var authorizationStatus: @Sendable () -> AVAuthorizationStatus
        var requestAccess: @Sendable (@escaping @Sendable (Bool) -> Void) -> Void
        /// How long a start waits for the answer. Tests, which may share a slow machine, wait longer.
        var answerTime: TimeInterval = 30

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
    private let driver: EngineDriver
    /// Takes the music out of what is heard; nil leaves the microphone as it is.
    private let musicFilter: MusicFilter?

    /// `UserDefaults` key that, set to `true`, plays replies through a running capture with voice processing (#29).
    /// Read once, when the input is created. Off by default (`repliesThroughCaptureEngineByDefault`).
    public static let replyThroughCaptureEngineKey = "Versailles.audio.replyThroughCaptureEngine"
    /// Off since 21/12/2026: with the main mixer connected to the output node, the voice-processing engine failed to
    /// start with -10875 on the developer's Mac on every press; with the key set to `false` it started in 0.049 s
    /// `connectReplyMixer` now connects the mixer in the voice input's format; turn this back on only
    /// after that is proven on a real Mac (`defaults write dev.versailles.app <key> -bool true`).
    static let repliesThroughCaptureEngineByDefault = false
    /// Whether replies may play through a running capture with voice processing.
    let sharesReplies: Bool
    /// The only queue that creates, configures, starts or stops an engine.
    private let engineQueue = DispatchQueue(label: "dev.versailles.audio.engine", qos: .userInitiated)

    /// `filtersMusic`: takes what this Mac is playing out of what the microphone hears (``MusicFilter``).
    public init(filtersMusic: Bool = false) {
        permissionProbe = .live
        driver = .live
        musicFilter = filtersMusic ? .shared : nil
        sharesReplies = UserDefaults.standard.object(forKey: Self.replyThroughCaptureEngineKey) as? Bool
            ?? Self.repliesThroughCaptureEngineByDefault
        VoiceProcessingRoute.shared.register(self)
    }

    init(permissionProbe: PermissionProbe, sharesReplies: Bool = true, driver: EngineDriver = .live,
         musicFilter: MusicFilter? = nil) {
        self.permissionProbe = permissionProbe
        self.musicFilter = musicFilter
        self.driver = driver
        self.sharesReplies = sharesReplies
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
        // The caller giving up (a tap on the shortcut while the microphone was opening) must stop the engine from
        // starting at all: started and stopped a moment later, it still lights the microphone indicator.
        let cancellation = StartCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<AsyncThrowingStream<AudioChunk, Error>, Error>) in
                DispatchQueue.global(qos: .userInitiated).async { [self] in
                    do {
                        continuation.resume(returning: try startOnBackground(
                            config: config, desired: desired, cancellation: cancellation))
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    /// Set when the task that asked for a start is cancelled. Checked before the engine starts, and right after
    /// it started, so a start cancelled meanwhile stops it before handing anything back.
    final class StartCancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }
    }

    /// Builds the engine and turns voice processing on ahead of the first `start`, so that start only has to
    /// run it. Never asks for the permission (does nothing unless it was already given) and never opens the
    /// microphone: the engine is not started. With voice processing, the engine kept here is enough to lower the
    /// microphone of the other apps (`VoiceInputSettings.defaultReduceNoise`).
    ///
    /// Also called when the person changes "Reduzir ruído". Without voice processing, a kept engine that has it is let
    /// go before this returns, and one in use as soon as its capture (or the reply playing through it) ends.
    public func prepare(voiceProcessing: Bool) async {
        withState { $0.dropsVoiceProcessing = !voiceProcessing }
        guard permissionProbe.authorizationStatus() == .authorized else {
            ShortcutTrace.log("prepare skipped: no microphone permission yet", category: "audio")
            return
        }
        withState { $0.wantedVoiceProcessing = voiceProcessing }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            engineQueue.async { [self] in
                defer { continuation.resume() }
                // The pool makes the engine go now, not when the queue's thread next drains its own.
                if !voiceProcessing { autoreleasepool { dropIdleVoiceProcessing() } }
                keepFreshEngine(voiceProcessing: voiceProcessing, purpose: "prepare", waitsForStarts: true)
            }
        }
    }

    /// Builds an engine and keeps it for the next start, unless `reasonNotToBuild` finds one is not needed. The
    /// engine is not started: the microphone stays closed. Engine queue only.
    ///
    /// A replacement does not wait for starts: the start that dropped the engine may still hold its slot for a
    /// moment, and a new start waits on this queue and then reuses what was built.
    private func keepFreshEngine(voiceProcessing: Bool, purpose: String, waitsForStarts: Bool) {
        // Building an engine without the permission could make the system ask for it: `prepare` never asks.
        let authorized = permissionProbe.authorizationStatus() == .authorized
        let reason = withState { state in
            Self.reasonNotToBuild(
                voiceProcessing: voiceProcessing, waitsForStarts: waitsForStarts, authorized: authorized,
                capturing: state.engine != nil, starting: state.startingGeneration != nil,
                kept: state.idle?.voiceProcessing, draining: state.draining?.voiceProcessing,
                wanted: state.wantedVoiceProcessing)
        }
        if let reason {
            if purpose != "prepare" {
                ShortcutTrace.log("\(purpose) skipped: \(reason)", category: "audio")
            }
            return
        }
        let began = ContinuousClock.now
        do {
            park(try makeEngine(voiceProcessing: voiceProcessing, began: began, purpose: purpose))
            ShortcutTrace.log("prepared voiceProcessing=\(voiceProcessing) in \(ContinuousClock.now - began)"
                + (purpose == "prepare" ? "" : " purpose=\(purpose)"), category: "audio")
        } catch {
            ShortcutTrace.log("prepare failed: \(ShortcutTrace.describe(error))", level: .warning,
                              category: "audio")
        }
    }

    /// Why no engine is built ahead now, or nil to build one. `kept` and `draining` are the voice processing of the
    /// kept engine and of the one still playing a reply (it is kept when the reply ends); `wanted` is what the latest
    /// `start` or `prepare` asked for.
    static func reasonNotToBuild(
        voiceProcessing: Bool, waitsForStarts: Bool, authorized: Bool, capturing: Bool, starting: Bool,
        kept: Bool?, draining: Bool?, wanted: Bool?
    ) -> String? {
        if !authorized { return "no microphone permission" }
        if capturing { return "a capture is running" }
        if waitsForStarts, starting { return "a start is in flight" }
        if kept == voiceProcessing { return "a matching engine is kept" }
        if draining == voiceProcessing { return "the engine playing a reply will be kept" }
        if let wanted, wanted != voiceProcessing { return "the latest start asked for voiceProcessing=\(wanted)" }
        return nil
    }

    /// The error of a start whose engine did not start. `earlier`: the OSStatus of the kept engine that failed
    /// first, when this was the one more try with a new engine.
    static func startFailureMessage(_ description: String, status: Int, earlier: Int?) -> String {
        "Audio engine failed to start: \(description) (OSStatus \(earlier.map { "\($0), then " } ?? "")\(status))"
    }

    /// The error of a start that found no input format. `earlier` as in `startFailureMessage`.
    static func noInputFormatMessage(earlier: Int?) -> String {
        "No audio input device available" + (earlier.map { " (after OSStatus \($0))" } ?? "")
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
        ShortcutTrace.log("stop", category: "audio")
        let snapshot: (engine: AVAudioEngine?, prepared: PreparedEngine?, lane: MicrophoneLane?,
                       continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation?) = withState { state in
            state.generation += 1
            let snapshot = (engine: state.engine, prepared: state.prepared, lane: state.lane,
                            continuation: state.continuation)
            state.lane = nil
            state.engine = nil
            state.prepared = nil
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

        if let engine = snapshot.engine {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                engineQueue.async { [self] in
                    driver.removeTap(engine.inputNode)
                    if let prepared = snapshot.prepared {
                        settle(prepared)
                    } else {
                        engine.stop()
                    }
                    continuation.resume()
                }
            }
        }
        // What still waited for the reference goes out first: the end of the last word.
        snapshot.lane?.close()
        snapshot.continuation?.finish()
    }

    // MARK: - Engines (engine queue only)

    /// A new engine with its input configured. Engine queue only.
    ///
    /// `purpose` only labels the log: `prepare` builds the engine ahead of the first press, without starting it
    /// (the microphone stays closed); `start` builds it for a capture that starts now.
    private func makeEngine(voiceProcessing: Bool, began: ContinuousClock.Instant,
                            purpose: String) throws -> PreparedEngine {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        ShortcutTrace.log("\(purpose): input node ready after \(ContinuousClock.now - began) (engine not started)",
                          category: "audio")

        if voiceProcessing {
            do {
                try driver.enableVoiceProcessing(input)
            } catch {
                // `startEngine` falls back to a plain engine once; the barge-in gate's echo
                // reference then keeps the assistant from interrupting itself.
                throw VersaillesError.providerUnavailable("Voice processing could not be enabled: \(error.localizedDescription)")
            }
            // Voice processing ducks other (non-voice) audio by default: the person's music and the
            // assistant's own voice when `EngineAudioOutput` plays it from its separate engine (a
            // reply through this engine is the voice stream itself, see `beginSharedPlayback`). Ask
            // for the lowest ducking level. Advanced ducking is left off (the system
            // default): with it on, the header says other audio is ducked only while someone is
            // speaking, which may lower it less. Which one is gentler on a real machine is part of
            // the real-microphone test.
            input.voiceProcessingOtherAudioDuckingConfiguration = Self.leastDucking
            ShortcutTrace.log("\(purpose): voice processing on after \(ContinuousClock.now - began)", category: "audio")
        }
        let prepared = PreparedEngine(engine: engine, voiceProcessing: voiceProcessing)
        if voiceProcessing, sharesReplies { connectReplyMixer(prepared) }
        // Another input device, a headset connecting, a sample rate change: the engine stops itself and its
        // input format may no longer hold. Retire it; a capture running on it ends with an error instead of
        // going silent.
        prepared.observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self, weak prepared] _ in
            guard let self, let prepared else { return }
            self.configurationChanged(prepared)
        }
        return prepared
    }

    /// The main mixer, connected to the output node while the engine is stopped and after voice processing is on: a
    /// reply played during the capture attaches its player upstream of it, which the engine allows while running
    /// (AVAudioEngine.h: "all dynamic reconnections must occur upstream of a mixer").
    ///
    /// The connection uses the voice input's format (`replyMixerFormat`). The implicit one (`_ = mainMixerNode`)
    /// takes the hardware output format, and with it the engine failed with -10875 on every start
    /// (21/12/2026); AVAudioIONode.h, `setVoiceProcessingEnabled`: "The output format of the input node and the input
    /// format of the output node have to be the same". Not yet proven on a real Mac, hence off by default.
    /// Engine queue only.
    private func connectReplyMixer(_ prepared: PreparedEngine) {
        let engine = prepared.engine
        guard let format = Self.replyMixerFormat(voiceInput: driver.inputFormat(engine.inputNode)) else {
            ShortcutTrace.log("reply mixer not connected: no voice input format", level: .warning, category: "audio")
            return
        }
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: format)
        prepared.replyMixerConnected = true
    }

    /// The format of the mixer-to-output connection of a voice-processing engine: the input node's output format,
    /// which the output node's input format has to match. Nil when the input has no usable format.
    static func replyMixerFormat(voiceInput: AVAudioFormat) -> AVAudioFormat? {
        guard voiceInput.sampleRate > 0, voiceInput.channelCount > 0 else { return nil }
        return voiceInput
    }

    /// Runs on the engine's internal notification queue. The engine must not be deallocated here (AVAudioEngine.h:
    /// "can deadlock while trying to synchronously teardown the engine"), so the last reference this may drop
    /// is handed to the engine queue.
    ///
    /// A capture running on it is restarted once on a new engine of the same kind, on the same stream
    /// (`restartCapture`): releasing an engine with voice processing that failed changes the device configuration a
    /// quarter of a second later, which ended every capture of the fallback (field log, 21/12/2026).
    /// A second change in the same capture ends it with an error, as before.
    private func configurationChanged(_ prepared: PreparedEngine) {
        let (continuation, playbacks, restart):
            (AsyncThrowingStream<AudioChunk, Error>.Continuation?, [SharedPlayback], UInt64?) =
            withState { state in
                prepared.invalidated = true
                if state.idle === prepared { state.idle = nil }
                if state.draining === prepared { state.draining = nil }
                let playbacks = state.playbacks.values.filter { $0.prepared === prepared }
                guard state.prepared === prepared else { return (nil, playbacks, nil) }
                if state.continuation != nil, state.restartedGeneration != state.generation {
                    state.restartedGeneration = state.generation
                    return (nil, playbacks, state.generation)
                }
                let continuation = state.continuation
                state.continuation = nil
                return (continuation, playbacks, nil)
            }
        // The engine stopped itself: a reply playing through it would wait forever for its last buffer.
        for playback in playbacks { playback.invalidate() }
        if let restart {
            ShortcutTrace.log("audio configuration changed while listening: restarting the engine", level: .warning,
                              category: "audio")
            engineQueue.async { [self] in restartCapture(after: prepared, generation: restart) }
            return
        }
        engineQueue.async { [self] in retire(prepared) }
        ShortcutTrace.log("audio configuration changed\(continuation == nil ? "" : " while listening")",
                          level: continuation == nil ? .info : .error, category: "audio")
        continuation?.finish(throwing: VersaillesError.providerUnavailable("The audio input changed while listening"))
    }

    /// Takes the kept engine when it matches. Engine queue only.
    private func takeIdle(voiceProcessing: Bool) -> PreparedEngine? {
        let (taken, dropped): (PreparedEngine?, PreparedEngine?) = withState { state in
            guard let idle = state.idle else { return (nil, nil) }
            state.idle = nil
            guard !idle.invalidated, idle.voiceProcessing == voiceProcessing else { return (nil, idle) }
            return (idle, nil)
        }
        if let dropped { retire(dropped) }
        return taken
    }

    /// Lets go of the kept engine if it has voice processing. Engine queue only.
    private func dropIdleVoiceProcessing() {
        let dropped: PreparedEngine? = withState { state in
            guard let idle = state.idle, idle.voiceProcessing else { return nil }
            state.idle = nil
            return idle
        }
        guard let dropped else { return }
        retire(dropped)
        ShortcutTrace.log("engine with voice processing let go", category: "audio")
    }

    /// Keeps a stopped engine for the next start, unless it was retired, one is already kept, or it has voice
    /// processing and the person turned that off. Engine queue only.
    ///
    /// Never one a capture was set up on that then did not start (a start given up after its tap was put in): reused,
    /// such an engine failed to start every time, in the same millisecond (app-0146.log, 21/12/2026: 8 of 8, each
    /// right after a tap on the shortcut). It is dropped, and a fresh one is built for the next start unless none is
    /// needed (`reasonNotToBuild`). An engine nobody set up yet, as `prepare` leaves it, is kept: it starts when
    /// reused (app-0005.log: in 0.1 s).
    private func park(_ prepared: PreparedEngine) {
        if prepared.setUpWithoutStarting {
            let first = !prepared.retired
            retire(prepared)
            guard first else { return }
            ShortcutTrace.log("start: engine dropped, set up but never started", category: "audio")
            let voiceProcessing = prepared.voiceProcessing
            engineQueue.async { [self] in
                keepFreshEngine(voiceProcessing: voiceProcessing, purpose: "replace", waitsForStarts: false)
            }
            return
        }
        let kept: Bool = withState { state in
            guard !prepared.invalidated else { return false }
            if prepared.voiceProcessing, state.dropsVoiceProcessing { return false }
            if let idle = state.idle, idle !== prepared {
                guard idle.voiceProcessing != prepared.voiceProcessing else { return false }
            }
            state.idle = prepared
            return true
        }
        if !kept { retire(prepared) }
    }

    private func retire(_ prepared: PreparedEngine) {
        if let observer = prepared.observer { NotificationCenter.default.removeObserver(observer) }
        prepared.observer = nil
        prepared.retired = true
    }

    /// An engine a start gives up on for good. It may be the one still playing a reply (`takeDraining` let go of it):
    /// its replies end and it stops now, or nothing would ever stop it. Engine queue only.
    private func discard(_ prepared: PreparedEngine) {
        dropPlaybacks(of: prepared)
        if prepared.engine.isRunning { prepared.engine.stop() }
        retire(prepared)
        releaseAfterReturning(prepared)
    }

    /// Holds an engine a start gave up on until the start has returned, then lets it go on this queue: the error
    /// reaches the pill without waiting for the engine to be torn down. With the lid closed (21/12/2026) the error
    /// came 0.21 s after one failed engine and 0.53 s after two, with nothing else in the log in between: about
    /// a quarter of a second per engine with voice processing. It still goes away on the engine queue, never on its
    /// notification queue (see `configurationChanged`); the log line says how long letting it go took. Engine queue
    /// only.
    private func releaseAfterReturning(_ prepared: PreparedEngine) {
        let held = HeldEngine(prepared)
        engineQueue.async {
            let began = ContinuousClock.now
            held.prepared = nil
            ShortcutTrace.log("start: failed engine let go in \(ContinuousClock.now - began)", category: "audio")
        }
    }

    /// The last reference to a failed engine, for `releaseAfterReturning`. Engine queue only.
    private final class HeldEngine: @unchecked Sendable {
        var prepared: PreparedEngine?
        init(_ prepared: PreparedEngine) { self.prepared = prepared }
    }

    /// A capture's engine whose capture is over (stopped, or a start that gave up): it keeps running while a reply
    /// plays through it, otherwise it stops and is kept. Engine queue only.
    private func settle(_ prepared: PreparedEngine) {
        let replyPlaying: Bool = withState { state in
            guard !prepared.invalidated,
                  state.playbacks.values.contains(where: { $0.prepared === prepared }) else { return false }
            state.draining = prepared
            return true
        }
        if replyPlaying {
            ShortcutTrace.log("stop: microphone tap removed; the engine runs until the reply ends", category: "audio")
            return
        }
        if prepared.engine.isRunning { prepared.engine.stop() }
        park(prepared)
    }

    /// The engine still playing a reply after its capture stopped, when it matches. Engine queue only.
    private func takeDraining(voiceProcessing: Bool) -> PreparedEngine? {
        withState { state in
            guard let draining = state.draining, !draining.invalidated,
                  draining.voiceProcessing == voiceProcessing else { return nil }
            state.draining = nil
            return draining
        }
    }

    /// Ends the replies of an engine that is going away. Engine queue only.
    private func dropPlaybacks(of prepared: PreparedEngine) {
        let dropped: [SharedPlayback] = withState { state in
            let dropped = state.playbacks.values.filter { $0.prepared === prepared }
            if state.draining === prepared { state.draining = nil }
            return dropped
        }
        for playback in dropped { playback.invalidate() }
    }

    // MARK: - Replies through the capture's engine (#29)

    /// A reply's player, attached to the running engine of a capture with voice processing, so the system takes
    /// the reply out of what the microphone hears. End it with ``endSharedPlayback(_:)``.
    final class SharedPlayback: @unchecked Sendable {
        let engine: AVAudioEngine
        let player: AVAudioPlayerNode
        /// The format the player was connected with; the reply's buffers must be in it.
        let format: AVAudioFormat
        let prepared: PreparedEngine
        private let lock = NSLock()
        private var invalidated = false
        private var onInvalidate: (@Sendable () -> Void)?

        init(engine: AVAudioEngine, player: AVAudioPlayerNode, format: AVAudioFormat, prepared: PreparedEngine) {
            self.engine = engine
            self.player = player
            self.format = format
            self.prepared = prepared
        }

        /// Whether the engine went away under the reply (an audio configuration change).
        var isInvalidated: Bool {
            lock.lock()
            defer { lock.unlock() }
            return invalidated
        }

        /// Runs `handler` once when the engine goes away, at once if it already has.
        func whenInvalidated(_ handler: @escaping @Sendable () -> Void) {
            lock.lock()
            let runNow = invalidated
            if !runNow { onInvalidate = handler }
            lock.unlock()
            if runNow { handler() }
        }

        func invalidate() {
            lock.lock()
            let handler = invalidated ? nil : onInvalidate
            invalidated = true
            onInvalidate = nil
            lock.unlock()
            handler?()
        }
    }

    /// A player on the running capture engine, when a capture with voice processing is running; otherwise `nil`,
    /// and the reply plays on its own engine. Never starts an engine and never opens the microphone.
    func beginSharedPlayback() async -> SharedPlayback? {
        await withCheckedContinuation { (continuation: CheckedContinuation<SharedPlayback?, Never>) in
            engineQueue.async { [self] in
                continuation.resume(returning: attachSharedPlayback())
            }
        }
    }

    /// Engine queue only.
    private func attachSharedPlayback() -> SharedPlayback? {
        guard sharesReplies else { return nil }
        let current: (engine: AVAudioEngine, prepared: PreparedEngine)? = withState { state in
            guard let engine = state.engine, let prepared = state.prepared, prepared.voiceProcessing,
                  prepared.replyMixerConnected, !prepared.invalidated, state.continuation != nil else { return nil }
            return (engine, prepared)
        }
        guard let current, current.engine.isRunning else { return nil }
        let engine = current.engine
        let rate = engine.mainMixerNode.outputFormat(forBus: 0).sampleRate
        guard rate > 0, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else { return nil }
        let player = AVAudioPlayerNode()
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        let playback = SharedPlayback(engine: engine, player: player, format: format, prepared: current.prepared)
        withState { $0.playbacks[ObjectIdentifier(playback)] = playback }
        ShortcutTrace.log("reply through the capture engine (echo reference) rate=\(Int(rate))", category: "audio")
        return playback
    }

    /// Detaches the reply's player. When it was the last reply on an engine whose capture already stopped, the
    /// engine stops now and is kept for the next start.
    func endSharedPlayback(_ playback: SharedPlayback) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            engineQueue.async { [self] in
                detachSharedPlayback(playback)
                continuation.resume()
            }
        }
    }

    /// Engine queue only.
    private func detachSharedPlayback(_ playback: SharedPlayback) {
        playback.player.stop()
        playback.engine.disconnectNodeOutput(playback.player)
        playback.engine.detach(playback.player)
        let finished: PreparedEngine? = withState { state in
            state.playbacks.removeValue(forKey: ObjectIdentifier(playback))
            guard let draining = state.draining, draining === playback.prepared,
                  !state.playbacks.values.contains(where: { $0.prepared === draining }) else { return nil }
            state.draining = nil
            return draining
        }
        guard let finished else { return }
        if finished.engine.isRunning { finished.engine.stop() }
        ShortcutTrace.log("reply ended: the capture engine stopped", category: "audio")
        park(finished)
    }

    /// Converts one tap buffer with the converter kept for the whole stream. When the buffer is used up the input
    /// block says `.noDataNow`, never `.endOfStream`: after an end of stream the converter delivers no more frames,
    /// so every later buffer came out empty (20/12/2026: "first sound … converted level=0.0000 frames=0").
    /// What it gives is in `kept`, until the next one.
    static func convert(_ buffer: AVAudioPCMBuffer, with converter: AVAudioConverter, into kept: ConverterOutput = ConverterOutput(),
                        error: inout NSError?) -> AVAudioPCMBuffer? {
        let target = converter.outputFormat
        let ratio = target.sampleRate / converter.inputFormat.sampleRate
        let capacity = max(1, AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64)
        guard let converted = kept.buffer(of: target, for: capacity) else { return nil }
        // ConverterInputBox: see PCMBufferAccess.swift. The input block must capture a Sendable box, not the
        // non-Sendable buffer or a captured var flag (SDK 26 @Sendable rule).
        let inputBox = ConverterInputBox(buffer)
        converter.convert(to: converted, error: &error) { _, outStatus in
            if let input = inputBox.take() {
                outStatus.pointee = .haveData
                return input
            }
            outStatus.pointee = .noDataNow
            return nil
        }
        return converted
    }

    /// A converter to the contract format. With more than two channels (voice processing reports several, nine
    /// on 20/12/2026) and a mono target, it takes channel 0, the processed voice: the default map of a discrete
    /// layout is `[-1]`, which yields silence (`EngineAudioInputConversionTests`).
    static func makeConverter(from source: AVAudioFormat, to target: AVAudioFormat) -> AVAudioConverter? {
        guard source != target, let converter = AVAudioConverter(from: source, to: target) else { return nil }
        if target.channelCount == 1, source.channelCount > 2 {
            converter.channelMap = [0]
        }
        return converter
    }

    private func startOnBackground(
        config: AudioInputConfiguration, desired: AudioFormat, cancellation: StartCancellation
    ) throws -> AsyncThrowingStream<AudioChunk, Error> {
        // Claim the start slot. A second start while one is in flight (or
        // already running) is an error instead of silently orphaning the
        // previous capture — its engine, tap and stream would never stop.
        let claimedGeneration: UInt64 = try withState { state in
            guard state.startingGeneration == nil, state.engine == nil else {
                ShortcutTrace.log("start refused: a capture is \(state.engine == nil ? "starting" : "still open")",
                                  level: .error, category: "audio")
                throw VersaillesError.invalidInput("Audio input is already started")
            }
            state.generation += 1
            state.startingGeneration = state.generation
            state.wantedVoiceProcessing = config.voiceProcessing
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
            if cancellation.isCancelled {
                ShortcutTrace.log("start abandoned before the engine started", category: "audio")
                throw CancellationError()
            }
            guard generationIsCurrent() else {
                ShortcutTrace.log("start aborted: stopped meanwhile", category: "audio")
                throw VersaillesError.cancelled
            }
        }
        let began = ContinuousClock.now
        let authorization = permissionProbe.authorizationStatus()
        ShortcutTrace.log("start: permission=\(authorization.rawValue) voiceProcessing=\(config.voiceProcessing)",
                          category: "audio")

        switch authorization {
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
            ShortcutTrace.log("start: waiting for the microphone prompt", level: .warning, category: "audio")
            _ = semaphore.wait(timeout: .now() + permissionProbe.answerTime)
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

        // The permission wait above stays off the engine queue, so a stop() during a slow prompt never waits
        // behind it. From here on, the engine is only touched on its queue.
        return try engineQueue.sync {
            let failed = FailedEngines()
            defer { for prepared in failed.take() { releaseAfterReturning(prepared) } }
            do {
                return try startEngine(config: config, desired: desired, targetFormat: targetFormat,
                                       claimedGeneration: claimedGeneration, began: began, cancellation: cancellation,
                                       failed: failed)
            } catch let fallback as VoiceProcessingFallback {
                // Let the engines with voice processing go now, before the plain one starts: released while it
                // runs, they changed the device configuration under it (field log).
                let letGoBegan = ContinuousClock.now
                var engines = failed.take()
                let count = engines.count
                engines.removeAll()
                ShortcutTrace.log("start: \(count) failed engine(s) let go in \(ContinuousClock.now - letGoBegan) "
                    + "before the fallback", category: "audio")
                return try startEngine(config: config, desired: desired, targetFormat: targetFormat,
                                       claimedGeneration: claimedGeneration, began: began, cancellation: cancellation,
                                       reuse: false, earlierStatus: fallback.status, fallback: true, failed: failed)
            }
        }
    }

    /// Engine queue only.
    ///
    /// `reuse` false: a new engine, after a kept one failed to start (one more try only), whose OSStatus is
    /// `earlierStatus`.
    ///
    /// `fallback` true: the plain engine (no voice processing) tried once after the engine with voice processing
    /// did not start or could not turn it on (-10875 with the lid open, 21/12/2026). The capture still runs; the
    /// barge-in gate's echo reference keeps the assistant from interrupting itself, as with "Reduzir ruído" off.
    /// Only if the plain engine fails too does the start throw. After such a fallback, starts skip voice
    /// processing for `voiceProcessingRetryDelay`.
    private func startEngine(
        config: AudioInputConfiguration, desired: AudioFormat, targetFormat: AVAudioFormat,
        claimedGeneration: UInt64, began: ContinuousClock.Instant, cancellation: StartCancellation,
        reuse: Bool = true, earlierStatus: Int? = nil, fallback: Bool = false, failed: FailedEngines
    ) throws -> AsyncThrowingStream<AudioChunk, Error> {
        func generationIsCurrent() -> Bool {
            withState { $0.generation == claimedGeneration }
        }
        let voiceProcessing: Bool
        if fallback || !config.voiceProcessing {
            voiceProcessing = false
        } else if let failedAt = withState({ $0.voiceProcessingFailedAt }),
                  failedAt.duration(to: .now) < Self.voiceProcessingRetryDelay {
            voiceProcessing = false
            if reuse {
                ShortcutTrace.log("start: voice processing skipped, it failed \(failedAt.duration(to: .now)) ago",
                                  category: "audio")
            }
        } else {
            voiceProcessing = true
        }
        /// Whether a failure of this engine may still fall back to the plain one.
        func mayFallBack() -> Bool {
            voiceProcessing && !fallback && generationIsCurrent() && !cancellation.isCancelled
        }
        func fallBack(after status: Int?) throws -> Never {
            ShortcutTrace.log("start: voice processing off fallback after \(status.map(String.init) ?? "an error")",
                              level: .warning, category: "audio")
            withState { $0.voiceProcessingFailedAt = .now }
            throw VoiceProcessingFallback(status: status ?? earlierStatus)
        }
        guard generationIsCurrent() else {
            ShortcutTrace.log("start aborted: stopped meanwhile", category: "audio")
            throw VersaillesError.cancelled
        }
        // A tap released before an engine is taken leaves the kept one as it is, ready for the next press.
        if cancellation.isCancelled {
            ShortcutTrace.log("start abandoned before the engine started", category: "audio")
            throw CancellationError()
        }
        let prepared: PreparedEngine
        var reused = true
        if reuse, let running = takeDraining(voiceProcessing: voiceProcessing) {
            // A reply still plays through the last capture's engine: listen on it again, it is already running.
            prepared = running
            ShortcutTrace.log("start: reusing the engine still playing the reply", category: "audio")
        } else if reuse, let kept = takeIdle(voiceProcessing: voiceProcessing) {
            prepared = kept
            ShortcutTrace.log("start: reusing the prepared engine voiceProcessing=\(voiceProcessing)",
                              category: "audio")
        } else {
            reused = false
            do {
                prepared = try makeEngine(voiceProcessing: voiceProcessing, began: began,
                                          purpose: fallback ? "fallback" : reuse ? "start" : "retry")
            } catch {
                ShortcutTrace.log("start failed: \(ShortcutTrace.describe(error))", level: .error, category: "audio")
                guard mayFallBack() else { throw error }
                try fallBack(after: nil)
            }
        }
        let engine = prepared.engine
        let input = engine.inputNode

        // Read the format only now. Enabling voice processing reconfigures the I/O nodes, and
        // the tap must be installed with the format the node actually delivers (AVAudioIONode.h:
        // "The output format of the input node and the input format of the output node have to
        // be the same and they can only be changed when the engine is in a stopped state").
        let hardwareFormat = driver.inputFormat(input)

        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else {
            ShortcutTrace.log("start failed: no input device format", level: .error, category: "audio")
            if mayFallBack() {
                dropPlaybacks(of: prepared)
                if prepared.engine.isRunning { prepared.engine.stop() }
                retire(prepared)
                failed.hold(prepared)
                try fallBack(after: nil)
            }
            discard(prepared)
            throw VersaillesError.providerUnavailable(Self.noInputFormatMessage(earlier: earlierStatus))
        }

        let converter = Self.makeConverter(from: hardwareFormat, to: targetFormat)
        if converter == nil, hardwareFormat != targetFormat {
            ShortcutTrace.log("start: no converter for the input format", level: .error, category: "audio")
        }

        // Given up while the engine was being taken or built: nothing was set up on it yet, so it is kept.
        if cancellation.isCancelled {
            settle(prepared)
            ShortcutTrace.log("start abandoned before the engine started", category: "audio")
            throw CancellationError()
        }

        let (stream, streamContinuation) = AsyncThrowingStream<AudioChunk, Error>.makeStream(
            bufferingPolicy: .bufferingNewest(64)
        )

        // Publish under the claimed generation; if stop() raced us, the
        // generation no longer matches and the engine is never started.
        // An engine retired by an audio configuration change since it was taken is not set up either: once
        // published, such a change ends the stream itself (`configurationChanged`), so this closes the gap.
        var superseded = false
        var inputChanged = false
        lock.lock()
        if state.generation == claimedGeneration, prepared.invalidated {
            inputChanged = true
        } else if state.generation == claimedGeneration {
            state.engine = engine
            state.prepared = prepared
            state.converter = converter
            state.targetFormat = targetFormat
            state.desiredFormat = desired
            state.continuation = streamContinuation
            state.loggedFirstBuffer = false
            state.loggedFirstSound = false
        } else {
            superseded = true
        }
        lock.unlock()
        guard !superseded else {
            streamContinuation.finish()
            settle(prepared)
            throw VersaillesError.cancelled
        }
        guard !inputChanged else {
            streamContinuation.finish()
            discard(prepared)
            ShortcutTrace.log("start failed: the audio input changed before the tap reused=\(reused)",
                              level: .error, category: "audio")
            throw VersaillesError.providerUnavailable("The audio input changed while the microphone was opening")
        }
        let generation = claimedGeneration

        // An engine still running a reply is not one that never started.
        prepared.setUpWithoutStarting = !engine.isRunning
        installCaptureTap(on: input, of: engine, format: hardwareFormat, generation: generation,
                          voiceProcessing: voiceProcessing, continuation: streamContinuation)

        // Last checkpoint before the hardware starts: a stop() that landed
        // after the tap was installed must remove the tap and abort.
        let abandoned = cancellation.isCancelled
        guard generationIsCurrent(), !abandoned else {
            driver.removeTap(input)
            streamContinuation.finish()
            lock.lock()
            if state.engine === engine {
                state.engine = nil
                state.prepared = nil
                state.converter = nil
                state.targetFormat = nil
                state.continuation = nil
            }
            lock.unlock()
            settle(prepared)
            if abandoned {
                ShortcutTrace.log("start abandoned before the engine started", category: "audio")
                throw CancellationError()
            }
            throw VersaillesError.cancelled
        }

        do {
            if !engine.isRunning { try driver.start(engine, voiceProcessing) }
            prepared.setUpWithoutStarting = false
        } catch {
            // The error's code is the Core Audio OSStatus.
            let status = (error as NSError).code
            ShortcutTrace.log("start failed: engine did not start status=\(status) domain=\((error as NSError).domain) "
                + "reused=\(reused)", level: .error, category: "audio")
            driver.removeTap(input)
            streamContinuation.finish()
            lock.lock()
            if state.engine === engine {
                state.engine = nil
                state.prepared = nil
                state.converter = nil
                state.targetFormat = nil
                state.continuation = nil
            }
            // A kept engine that does not start is dropped, and one new engine gets one more try, unless the start
            // was given up meanwhile. The start slot stays claimed for it.
            let retry = reused && state.generation == claimedGeneration && !cancellation.isCancelled
            let fallsBack = !retry && voiceProcessing && !fallback && state.generation == claimedGeneration
                && !cancellation.isCancelled
            if !retry, !fallsBack, state.startingGeneration == claimedGeneration {
                state.startingGeneration = nil
            }
            lock.unlock()
            // An engine that failed to start is not kept for the next try.
            retire(prepared)
            dropPlaybacks(of: prepared)
            failed.hold(prepared)
            if retry {
                ShortcutTrace.log("start: trying once more with a new engine", level: .warning, category: "audio")
                return try startEngine(config: config, desired: desired, targetFormat: targetFormat,
                                       claimedGeneration: claimedGeneration, began: began, cancellation: cancellation,
                                       reuse: false, earlierStatus: status, fallback: fallback, failed: failed)
            }
            if fallsBack { try fallBack(after: status) }
            throw VersaillesError.providerUnavailable(
                Self.startFailureMessage(error.localizedDescription, status: status, earlier: earlierStatus))
        }

        // A cancel that landed while the engine was starting: a tap on the shortcut comes during the ~50 ms of
        // `engine.start()`, past the checkpoint above. The engine is stopped here, on this queue, before the
        // stream goes back; left to the caller's stop, the microphone stayed on about 10 ms more (21/12/2026).
        let cancelledWhileStarting = cancellation.isCancelled
        guard generationIsCurrent(), !cancelledWhileStarting else {
            driver.removeTap(input)
            streamContinuation.finish()
            withState { state in
                if state.engine === engine {
                    state.engine = nil
                    state.prepared = nil
                    state.converter = nil
                    state.targetFormat = nil
                    state.continuation = nil
                }
            }
            settle(prepared)
            ShortcutTrace.log("start \(cancelledWhileStarting ? "abandoned" : "aborted") while the engine was starting: "
                + "stopped after \(ContinuousClock.now - began)", category: "audio")
            if cancelledWhileStarting { throw CancellationError() }
            throw VersaillesError.cancelled
        }
        let layout = hardwareFormat.channelLayout.map { String($0.layoutTag) } ?? "none"
        ShortcutTrace.log("start: engine running after \(ContinuousClock.now - began) "
            + "rate=\(Int(hardwareFormat.sampleRate)) channels=\(hardwareFormat.channelCount) layoutTag=\(layout) "
            + "channelMap=\(converter.map { $0.channelMap.map(\.intValue).description } ?? "none")", category: "audio")

        withState { state in
            if state.startingGeneration == generation {
                state.startingGeneration = nil
            }
        }
        noteLatency(generation)

        return stream
    }

    /// Puts the capture tap on `input`: every buffer is converted and sent to `continuation` while `generation` is
    /// current and `engine` is the capture's engine. Engine queue only.
    private func installCaptureTap(
        on input: AVAudioInputNode, of engine: AVAudioEngine, format: AVAudioFormat, generation: UInt64,
        voiceProcessing: Bool, continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation
    ) {
        let levelBroadcast = self.levelBroadcast
        let deliver: @Sendable (AudioChunk, Float) -> Void = { chunk, level in
            levelBroadcast.yield(level)
            continuation.yield(chunk)
        }
        let lane = musicFilter?.lane(for: .request, voiceProcessing: voiceProcessing, emit: deliver)
        // The one of the engine before, after a restart: its last audio goes out before the new engine's.
        let previous: MicrophoneLane? = withState { state in
            guard state.generation == generation else { return nil }
            defer { state.lane = lane }
            return state.lane
        }
        previous?.close()
        let clock = MacLockedState(ResamplerClock()), kept = ConverterOutput()
        driver.installTap(input, format) { [weak self] buffer, time in
            guard let self else { return }
            self.lock.lock()
            let isCurrent = self.state.generation == generation && self.state.engine === engine
            let converter = self.state.converter
            let desiredFormat = self.state.desiredFormat
            let logFirstBuffer = isCurrent && !self.state.loggedFirstBuffer
            if logFirstBuffer { self.state.loggedFirstBuffer = true }
            let watchingForSound = isCurrent && !self.state.loggedFirstSound
            self.lock.unlock()
            guard isCurrent else { return }

            let rawLevel = RMSLevel.level(of: buffer)

            var outputBuffer = buffer
            if let converter {
                var conversionError: NSError?
                guard let converted = Self.convert(buffer, with: converter, into: kept, error: &conversionError) else {
                    return levelBroadcast.yield(rawLevel)
                }
                if conversionError != nil, logFirstBuffer {
                    ShortcutTrace.log("conversion failed on the first buffer", level: .error, category: "audio")
                }
                outputBuffer = converted
            }
            let begin = clock.withValue {
                $0.time(of: buffer, at: MicrophoneLane.seconds(of: time), output: outputBuffer.frameLength,
                        rate: desiredFormat.sampleRate)
            }

            // Numbers only: the first buffer, and the first with sound (raw level above 0.01), with the level of
            // what the recognizer gets. A converted level of 0 with sound in the raw one is silence sent onward.
            if logFirstBuffer || (watchingForSound && rawLevel > 0.01) {
                let convertedLevel = RMSLevel.level(of: outputBuffer)
                let sound = rawLevel > 0.01
                if sound { self.withState { $0.loggedFirstSound = true } }
                ShortcutTrace.log("\(sound ? "first sound" : "first buffer"): raw level="
                    + String(format: "%.4f", rawLevel) + " converted level=" + String(format: "%.4f", convertedLevel)
                    + " frames=\(outputBuffer.frameLength)",
                    level: sound && convertedLevel == 0 ? .error : .info, category: "audio")
            }

            guard outputBuffer.frameLength > 0 else { return levelBroadcast.yield(rawLevel) }
            let chunk = AudioChunk(
                format: desiredFormat,
                data: PCMDataEncoder.data(from: outputBuffer, format: desiredFormat),
                hostTimeNanos: Self.hostTimeNanos()
            )
            guard let lane else { return deliver(chunk, rawLevel) }
            lane.take(chunk, level: rawLevel, at: begin)
        }
    }

    /// Moves a running capture to a new engine of the same kind after its engine reported an audio configuration
    /// change, keeping the stream: the person keeps talking and the recognizer keeps hearing. Once per capture
    /// (`State.restartedGeneration`). If the new engine cannot start, the stream ends with an error. Engine queue
    /// only.
    private func restartCapture(after old: PreparedEngine, generation: UInt64) {
        let began = ContinuousClock.now
        driver.removeTap(old.engine.inputNode)
        if old.engine.isRunning { old.engine.stop() }
        retire(old)
        dropPlaybacks(of: old)
        let targetFormat: AVAudioFormat? = withState { state in
            guard state.generation == generation, state.prepared === old, state.continuation != nil else { return nil }
            return state.targetFormat
        }
        guard let targetFormat else { return }

        func fail(_ reason: String) {
            let continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation? = withState { state in
                guard state.generation == generation else { return nil }
                let continuation = state.continuation
                state.engine = nil
                state.prepared = nil
                state.converter = nil
                state.targetFormat = nil
                state.continuation = nil
                return continuation
            }
            ShortcutTrace.log("restart failed: \(reason)", level: .error, category: "audio")
            continuation?.finish(throwing: VersaillesError.providerUnavailable("The audio input changed while listening"))
        }

        let fresh: PreparedEngine
        do {
            fresh = try makeEngine(voiceProcessing: old.voiceProcessing, began: began, purpose: "restart")
        } catch {
            fail(ShortcutTrace.describe(error))
            return
        }
        let input = fresh.engine.inputNode
        let format = driver.inputFormat(input)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            retire(fresh)
            fail("no input device format")
            return
        }
        let converter = Self.makeConverter(from: format, to: targetFormat)
        let continuation: AsyncThrowingStream<AudioChunk, Error>.Continuation? = withState { state in
            guard state.generation == generation, state.prepared === old, let continuation = state.continuation else {
                return nil
            }
            state.engine = fresh.engine
            state.prepared = fresh
            state.converter = converter
            return continuation
        }
        guard let continuation else {
            // Stopped meanwhile: the new engine was never set up, keep it for the next start.
            park(fresh)
            return
        }
        installCaptureTap(on: input, of: fresh.engine, format: format, generation: generation,
                          voiceProcessing: fresh.voiceProcessing, continuation: continuation)
        do {
            try driver.start(fresh.engine, fresh.voiceProcessing)
        } catch {
            driver.removeTap(input)
            retire(fresh)
            fail("engine did not start status=\((error as NSError).code)")
            return
        }
        ShortcutTrace.log("restart: engine running after \(ContinuousClock.now - began) "
            + "voiceProcessing=\(fresh.voiceProcessing) rate=\(Int(format.sampleRate)) channels=\(format.channelCount)",
            category: "audio")
        noteLatency(generation)
    }

    public var latency: Duration { withState { $0.latency } }

    /// After the start, which waits for nothing: the device is asked beside it.
    private func noteLatency(_ generation: UInt64) {
        Task.detached(priority: .userInitiated) { [weak self] in
            let latency = SystemOutput.inputLatency()
            self?.withState { if $0.generation == generation { $0.latency = latency } }
            ShortcutTrace.log("microphone latency=\(latency)", category: "audio")
        }
    }

    static func hostTimeNanos() -> UInt64 {
        var ts = timespec()
        clock_gettime(CLOCK_MONOTONIC, &ts)
        return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
    }
}
