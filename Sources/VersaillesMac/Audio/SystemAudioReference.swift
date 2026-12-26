#if canImport(ScreenCaptureKit)
import AVFoundation
import CoreMedia
import ScreenCaptureKit
#endif
import Foundation
import VersaillesCore

/// The last two seconds of what this Mac played, 16 kHz stereo, each sample with its moment on the host clock, in seconds: on a
/// Mac `mach_absolute_time`, the clock of the microphone's `AVAudioTime` and of ScreenCaptureKit's samples.
///
/// Samples are counted from the start and read by that count, so a reader that goes on from where it stopped gets
/// contiguous audio whatever the jitter of the timestamps. An echo canceller needs that more than an exact offset.
final class ReferenceRing: @unchecked Sendable {
    /// Samples kept: a power of two, 2.05 s.
    static let capacity = 32_768
    static let sampleRate = EchoCanceller.sampleRate
    /// A timestamp this far from the count (20 ms) is a hole or a jump, not jitter.
    private static let jump = 0.02

    /// Where a moment falls. `epoch` changes when the count no longer follows the clock and a reader must look again.
    struct Position: Equatable, Sendable {
        var index: Int
        var epoch: Int
    }

    enum Coverage: Equatable, Sendable {
        case ready
        /// Not captured yet.
        case late
        /// Older than what is kept, or from before a jump: it will never come.
        case gone
    }

    private let lock = NSLock()
    private var left = [Float](repeating: 0, count: capacity)
    private var right = [Float](repeating: 0, count: capacity)
    private var count = 0
    private var firstValid = 0
    private var epoch = 0
    /// The moment of sample 0, following the clock slowly.
    private var origin: Double?

    /// How many samples were written so far.
    var written: Int { lock.withLock { count } }

    /// Forgets everything; the count goes on, so positions of before are gone.
    func clear() {
        lock.withLock {
            origin = nil
            firstValid = count
        }
    }

    /// Appends `frames` samples whose first one is of `time`. A short hole is filled with silence.
    func write(left newLeft: UnsafePointer<Float>, right newRight: UnsafePointer<Float>, frames: Int, at time: Double) {
        lock.withLock {
            if let origin {
                let error = time - (origin + Double(count) / Self.sampleRate)
                if abs(error) <= Self.jump {
                    self.origin = origin + error * 0.02
                } else if error > 0, error < 1 {
                    for _ in 0..<Int((error * Self.sampleRate).rounded()) { append(0, 0) }
                } else {
                    begin(at: time)
                }
            } else {
                begin(at: time)
            }
            for index in 0..<frames { append(newLeft[index], newRight[index]) }
        }
    }

    private func begin(at time: Double) {
        origin = time - Double(count) / Self.sampleRate
        firstValid = count
        epoch += 1
    }

    private func append(_ newLeft: Float, _ newRight: Float) {
        let slot = count & (Self.capacity - 1)
        left[slot] = newLeft
        right[slot] = newRight
        count += 1
    }

    /// The sample of a moment, captured already or not; nil while nothing was captured.
    func position(at time: Double) -> Position? {
        lock.withLock {
            origin.map { Position(index: Int(((time - $0) * Self.sampleRate).rounded()), epoch: epoch) }
        }
    }

    func coverage(of position: Position, frames: Int) -> Coverage {
        lock.withLock { unlockedCoverage(of: position, frames: frames) }
    }

    private func unlockedCoverage(of position: Position, frames: Int) -> Coverage {
        guard position.epoch == epoch, origin != nil,
              position.index >= max(firstValid, count - Self.capacity) else { return .gone }
        return position.index + frames <= count ? .ready : .late
    }

    /// Copies the samples when all of them are there.
    func read(_ position: Position, frames: Int, left outLeft: UnsafeMutablePointer<Float>,
              right outRight: UnsafeMutablePointer<Float>) -> Bool {
        lock.withLock {
            guard unlockedCoverage(of: position, frames: frames) == .ready else { return false }
            for offset in 0..<frames {
                let slot = (position.index + offset) & (Self.capacity - 1)
                outLeft[offset] = left[slot]
                outRight[offset] = right[slot]
            }
            return true
        }
    }
}

/// A piece of what was played: the two channels, at ``ReferenceRing/sampleRate``.
struct PlayedAudio: Sendable {
    var left: [Float]
    var right: [Float]

    var frames: Int { min(left.count, right.count) }
    var hasSound: Bool { left.contains { $0 != 0 } || right.contains { $0 != 0 } }
}

/// What this Mac is playing, captured and kept in a ``ReferenceRing``.
///
/// By ScreenCaptureKit with Screen Recording already allowed; if not, by a tap (``SystemAudioTap``) once the person
/// asked for it (``SystemAudioTapPermission``). It never asks for a permission. The sound of this app is included: a
/// spoken reply is echo in the microphone too. Every failure is reported and leaves the microphone as it is.
final class SystemAudioReference: @unchecked Sendable {
    struct Capture: Sendable {
        /// Without its permission this capture opens all the same and gives only zeros: they are no proof of silence.
        var givesZerosWhenRefused = false
        /// Others gave sound since the permission was asked: a refusal is no longer what zeros say.
        var gaveSoundBefore = false
        var close: @Sendable () -> Void
    }

    /// What touches the system, injectable for tests.
    struct Driver: Sendable {
        /// Reads the permission; never asks.
        var mayCapture: @Sendable () -> Bool
        /// For the log, when it may not.
        var whyNot: @Sendable () -> String = { "screen recording not allowed" }
        /// Gets ready what a start needs, capturing nothing.
        var prepare: @Sendable () async -> Void
        /// Starts capturing. `onAudio` gets each piece with the host time of its first sample, `onStop` why the
        /// system ended the capture.
        var open: @Sendable (
            _ onAudio: @escaping @Sendable (PlayedAudio, Double) -> Void,
            _ onStop: @escaping @Sendable (String) -> Void
        ) async throws -> Capture
        /// The capture gave only zeros while something played: the person did not allow it.
        var refused: @Sendable () -> Void = {}
    }

    enum Event: Equatable, Sendable {
        /// More audio in the ring.
        case audio
        case failed(String)
    }

    let ring = ReferenceRing()
    /// When what it gave was silence, for the words said meanwhile.
    let silence = PlayedSilence()
    private let driver: Driver
    private let wordsAhead: @Sendable () -> Double
    private let lock = NSLock()
    private var generation = 0
    private var capture: Capture?
    /// Whether this capture gave anything but zeros.
    private var heard = false

    /// `wordsAhead`: what to add to the moments of the audio for the clock of `Transcript.wordTimes`.
    init(driver: Driver, wordsAhead: @escaping @Sendable () -> Double = { 0 }) {
        self.driver = driver
        self.wordsAhead = wordsAhead
    }

    var mayCapture: Bool { driver.mayCapture() }
    var whyNot: String { driver.whyNot() }

    /// Zeros so far, from a capture that gives them when it was not allowed. With nothing playing they mean nothing.
    var maybeRefused: Bool {
        lock.withLock { capture?.givesZerosWhenRefused == true && capture?.gaveSoundBefore == false && !heard }
    }

    /// This capture gave some sound already.
    var hasHeard: Bool { lock.withLock { heard } }

    func refused() { driver.refused() }

    func prepare() {
        guard mayCapture else { return }
        Task { [driver] in await driver.prepare() }
    }

    /// Returns at once; `onEvent` runs on the capture's own queue.
    func start(onEvent: @escaping @Sendable (Event) -> Void) {
        let current = lock.withLock { () -> Int in
            generation += 1
            heard = false
            silence.captureBegan()
            return generation
        }
        ring.clear()
        guard mayCapture else { return onEvent(.failed("no permission")) }
        Task { [self] in
            do {
                let opened = try await driver.open({ [weak self] audio, time in
                    let frames = audio.frames
                    guard let self, isCurrent(current), frames > 0 else { return }
                    let start = time + wordsAhead(), loudest = PlayedSilence.loudest(audio)
                    listen(to: audio, of: current)
                    lock.withLock {
                        guard generation == current else { return }
                        silence.captured(loudest, from: start, to: start + Double(frames) / ReferenceRing.sampleRate)
                    }
                    ring.write(left: audio.left, right: audio.right, frames: frames, at: time)
                    onEvent(.audio)
                }, { [weak self] reason in
                    guard let self, isCurrent(current) else { return }
                    onEvent(.failed(reason))
                })
                let kept = lock.withLock { () -> Bool in
                    guard generation == current else { return false }
                    capture = opened
                    if !opened.givesZerosWhenRefused { silence.zerosAreSilence() }
                    return true
                }
                // Given up while it was opening.
                if !kept { opened.close() }
            } catch {
                guard isCurrent(current) else { return }
                onEvent(.failed("did not start: \(Self.describe(error))"))
            }
        }
    }

    func stop() {
        let open = lock.withLock { () -> Capture? in
            generation += 1
            defer { capture = nil }
            return capture
        }
        open?.close()
    }

    private func listen(to audio: PlayedAudio, of value: Int) {
        guard !lock.withLock({ heard }), audio.hasSound else { return }
        lock.withLock { if generation == value { heard = true } }
    }

    private func isCurrent(_ value: Int) -> Bool { lock.withLock { generation == value } }

    /// For the log: never the text of the error.
    private static func describe(_ error: any Error) -> String {
        #if canImport(ScreenCaptureKit)
        "\((error as? SystemAudioTap.Failure)?.step ?? ShortcutTrace.describe(error)) \((error as NSError).code)"
        #else
        String(describing: type(of: error))
        #endif
    }
}

#if canImport(ScreenCaptureKit)
extension AVAudioPCMBuffer {
    /// Whether any sample is not zero. Of float audio only.
    var hasSound: Bool {
        guard let channels = floatChannelData else { return false }
        let length = Int(frameLength) * (format.isInterleaved ? Int(format.channelCount) : 1)
        return (0..<(format.isInterleaved ? 1 : Int(format.channelCount))).contains { channel in
            (0..<length).contains { channels[channel][$0] != 0 }
        }
    }
}

/// 48 kHz stereo to the 16 kHz of the ring. Used serially, from the queue of one capture.
private final class ReferenceConverter: @unchecked Sendable {
    private static let target = AVAudioFormat(standardFormatWithSampleRate: ReferenceRing.sampleRate, channels: 2)
    private var source: AVAudioFormat?
    private var converter: AVAudioConverter?
    private let converted = ConverterOutput()
    private var clock = ResamplerClock()

    func convert(_ buffer: AVAudioPCMBuffer, at time: Double) -> (PlayedAudio, Double)? {
        guard let target = Self.target, buffer.frameLength > 0 else { return nil }
        if source != buffer.format {
            source = buffer.format
            converter = EngineAudioInput.makeConverter(from: buffer.format, to: target)
            clock = ResamplerClock()
        }
        var output = buffer
        if buffer.format != target {
            var error: NSError?
            guard let converter, let converted = EngineAudioInput.convert(buffer, with: converter, into: self.converted, error: &error),
                  error == nil else { return nil }
            output = converted
        }
        let begin = clock.time(of: buffer, at: time, output: output.frameLength, rate: target.sampleRate) ?? time
        guard output.frameLength > 0, let samples = output.floatChannelData else { return nil }
        func channel(_ index: Int) -> [Float] { Array(UnsafeBufferPointer(start: samples[index], count: Int(output.frameLength))) }
        return (PlayedAudio(left: channel(0), right: channel(1)), begin)
    }
}

// MARK: - Which capture

extension SystemAudioReference {
    /// For a capture that gives the buffers of the system, at a rate of its own.
    static func resampling(_ onAudio: @escaping @Sendable (PlayedAudio, Double) -> Void) -> SystemAudioTap.OnAudio {
        let converter = ReferenceConverter()
        return { buffer, time in
            if let (audio, time) = converter.convert(buffer, at: time) { onAudio(audio, time) }
        }
    }
}

extension SystemAudioReference.Driver {
    static let live = choosing(screen: .screen, tap: .tap(permission: .shared))

    /// Screen Recording when it is allowed; if not, the tap when it may be used.
    static func choosing(screen: Self, tap: Self) -> Self {
        // Looked at again at every use: the person can change it at any moment.
        let chosen: @Sendable () -> Self = { screen.mayCapture() ? screen : tap }
        return Self(
            mayCapture: { chosen().mayCapture() },
            whyNot: { chosen().whyNot() },
            prepare: { await chosen().prepare() },
            open: { onAudio, onStop in try await chosen().open(onAudio, onStop) },
            refused: { tap.refused() })
    }

    static func tap(permission: SystemAudioTapPermission) -> Self {
        Self(
            mayCapture: { permission.mayCapture },
            whyNot: { permission.whyNot },
            prepare: {},
            open: { onAudio, onStop in
                try await permission.capture(onAudio: SystemAudioReference.resampling(onAudio), onStop: onStop)
            },
            refused: { permission.refused() })
    }
}

extension SystemAudioTap {
    /// The first time in the life of the app, this makes macOS ask the person.
    static func capture(
        onAudio: @escaping OnAudio, onStop: @escaping @Sendable (String) -> Void
    ) async throws -> SystemAudioReference.Capture {
        guard #available(macOS 14.2, *) else { throw VersaillesError.unsupported("no audio tap before macOS 14.2") }
        let tap = try await open(system: .live, onAudio: onAudio, onStop: onStop)
        return .init(givesZerosWhenRefused: true, close: { tap.close() })
    }
}

// MARK: - ScreenCaptureKit

extension SystemAudioReference.Driver {
    static let screen: Self = {
        let filters = SystemAudioFilter()
        return Self(
            mayCapture: { CGPreflightScreenCaptureAccess() },
            prepare: { _ = try? await filters.filter() },
            open: { onAudio, onStop in
                // A resampler for each try: what the first one may still give comes on another queue.
                @Sendable func open() async throws -> SystemAudioReference.Capture {
                    try await LiveSystemAudio.open(
                        try await filters.filter(), onAudio: SystemAudioReference.resampling(onAudio), onStop: onStop)
                }
                do {
                    return try await open()
                } catch {
                    // The kept filter may name a display that is gone.
                    guard await filters.forget() else { throw error }
                    return try await open()
                }
            })
    }()
}

/// The filter of a capture, kept: asking the system what can be captured is a good part of a start.
private actor SystemAudioFilter {
    struct Filter: @unchecked Sendable {
        // Never changed after it is made.
        let value: SCContentFilter
    }
    private var kept: Filter?

    func filter() async throws -> Filter {
        if let kept { return kept }
        guard CGPreflightScreenCaptureAccess() else { throw VersaillesError.permissionDenied(.screenRecording) }
        let content = try await SCShareableContent.current
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() })
            ?? content.displays.first else { throw VersaillesError.unsupported("no display to capture") }
        // No application left out: the sound of every one of them counts, with windows or without.
        let made = Filter(value: SCContentFilter(display: display, excludingApplications: [], exceptingWindows: []))
        kept = made
        return made
    }

    /// Whether there was one to forget.
    func forget() -> Bool {
        defer { kept = nil }
        return kept != nil
    }
}

private final class LiveSystemAudio: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let onAudio: @Sendable (AVAudioPCMBuffer, Double) -> Void
    private let onStop: @Sendable (String) -> Void
    private let queue = DispatchQueue(label: "dev.versailles.audio.system", qos: .userInteractive)
    // Set once, before the stream starts.
    private var stream: SCStream?

    private init(onAudio: @escaping @Sendable (AVAudioPCMBuffer, Double) -> Void,
                 onStop: @escaping @Sendable (String) -> Void) {
        self.onAudio = onAudio
        self.onStop = onStop
    }

    static func open(
        _ filter: SystemAudioFilter.Filter, onAudio: @escaping @Sendable (AVAudioPCMBuffer, Double) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) async throws -> SystemAudioReference.Capture {
        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.excludesCurrentProcessAudio = false
        // No screen output is added; the picture the stream still makes is as small and as rare as it can be.
        configuration.width = 2
        configuration.height = 2
        configuration.minimumFrameInterval = CMTime(value: 60, timescale: 1)
        configuration.showsCursor = false
        let live = LiveSystemAudio(onAudio: onAudio, onStop: onStop)
        let stream = SCStream(filter: filter.value, configuration: configuration, delegate: live)
        live.stream = stream
        try stream.addStreamOutput(live, type: .audio, sampleHandlerQueue: live.queue)
        try await stream.startCapture()
        return SystemAudioReference.Capture(close: { live.close() })
    }

    private func close() {
        // Kept alive until the system is done with it.
        stream?.stopCapture { [self] _ in _ = self }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid,
              let description = sampleBuffer.formatDescription?.audioStreamBasicDescription else { return }
        let time = sampleBuffer.presentationTimeStamp.seconds
        guard time.isFinite else { return }
        try? sampleBuffer.withAudioBufferList { list, _ in
            var description = description
            guard let format = AVAudioFormat(streamDescription: &description),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: list.unsafePointer) else { return }
            onAudio(buffer, time)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onStop("stopped by the system \((error as NSError).code)")
    }
}
#endif
