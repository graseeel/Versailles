import AVFoundation
import CoreMedia
import Foundation
import ScreenCaptureKit
import VersaillesCore

/// The last two seconds of what this Mac played, 16 kHz stereo, each sample with its moment on the host clock
/// (`mach_absolute_time`, in seconds): the clock of the microphone's `AVAudioTime` and of ScreenCaptureKit's samples.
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

/// What this Mac is playing, captured with ScreenCaptureKit and kept in a ``ReferenceRing``.
///
/// It runs only with Screen Recording already allowed and never asks for it. The sound of this app is included: a
/// spoken reply is echo in the microphone too. Every failure is reported and leaves the microphone as it is.
final class SystemAudioReference: @unchecked Sendable {
    struct Capture: Sendable {
        var close: @Sendable () -> Void
    }

    /// What touches the system, injectable for tests.
    struct Driver: Sendable {
        /// Reads the permission; never asks.
        var mayCapture: @Sendable () -> Bool
        /// Gets ready what a start needs, capturing nothing.
        var prepare: @Sendable () async -> Void
        /// Starts capturing. `onAudio` gets each buffer with the host time of its first sample, `onStop` why the
        /// system ended the capture.
        var open: @Sendable (
            _ onAudio: @escaping @Sendable (AVAudioPCMBuffer, Double) -> Void,
            _ onStop: @escaping @Sendable (String) -> Void
        ) async throws -> Capture
    }

    enum Event: Equatable, Sendable {
        /// More audio in the ring.
        case audio
        case failed(String)
    }

    let ring = ReferenceRing()
    private let driver: Driver
    private let lock = NSLock()
    private var generation = 0
    private var capture: Capture?

    init(driver: Driver) { self.driver = driver }

    var mayCapture: Bool { driver.mayCapture() }

    func prepare() {
        guard mayCapture else { return }
        Task { [driver] in await driver.prepare() }
    }

    /// Returns at once; `onEvent` runs on the capture's own queue.
    func start(onEvent: @escaping @Sendable (Event) -> Void) {
        let current = lock.withLock { () -> Int in
            generation += 1
            return generation
        }
        ring.clear()
        guard mayCapture else { return onEvent(.failed("no permission")) }
        let converter = ReferenceConverter()
        Task { [self] in
            do {
                let opened = try await driver.open({ [weak self] buffer, time in
                    guard let self, isCurrent(current), let (audio, time) = converter.convert(buffer, at: time)
                    else { return }
                    guard let samples = audio.floatChannelData else { return }
                    ring.write(left: samples[0], right: samples[1], frames: Int(audio.frameLength), at: time)
                    onEvent(.audio)
                }, { [weak self] reason in
                    guard let self, isCurrent(current) else { return }
                    onEvent(.failed(reason))
                })
                let kept = lock.withLock { () -> Bool in
                    guard generation == current else { return false }
                    capture = opened
                    return true
                }
                // Given up while it was opening.
                if !kept { opened.close() }
            } catch {
                guard isCurrent(current) else { return }
                onEvent(.failed("did not start: \(ShortcutTrace.describe(error)) \((error as NSError).code)"))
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

    private func isCurrent(_ value: Int) -> Bool { lock.withLock { generation == value } }
}

/// 48 kHz stereo to the 16 kHz of the ring. Used serially, from the queue of one capture.
private final class ReferenceConverter: @unchecked Sendable {
    private static let target = AVAudioFormat(standardFormatWithSampleRate: ReferenceRing.sampleRate, channels: 2)
    private var source: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var clock = ResamplerClock()

    func convert(_ buffer: AVAudioPCMBuffer, at time: Double) -> (AVAudioPCMBuffer, Double)? {
        guard let target = Self.target, buffer.frameLength > 0 else { return nil }
        if source != buffer.format {
            source = buffer.format
            converter = EngineAudioInput.makeConverter(from: buffer.format, to: target)
            clock = ResamplerClock()
        }
        var output = buffer
        if buffer.format != target {
            var error: NSError?
            guard let converter, let converted = EngineAudioInput.convert(buffer, with: converter, error: &error),
                  error == nil else { return nil }
            output = converted
        }
        let begin = clock.time(of: buffer, at: time, output: output.frameLength, rate: target.sampleRate) ?? time
        return output.frameLength > 0 ? (output, begin) : nil
    }
}

// MARK: - ScreenCaptureKit

extension SystemAudioReference.Driver {
    static let live: Self = {
        let filters = SystemAudioFilter()
        return Self(
            mayCapture: { CGPreflightScreenCaptureAccess() },
            prepare: { _ = try? await filters.filter() },
            open: { onAudio, onStop in
                do {
                    return try await LiveSystemAudio.open(try await filters.filter(), onAudio: onAudio, onStop: onStop)
                } catch {
                    // The kept filter may name a display that is gone.
                    guard await filters.forget() else { throw error }
                    return try await LiveSystemAudio.open(try await filters.filter(), onAudio: onAudio, onStop: onStop)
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
