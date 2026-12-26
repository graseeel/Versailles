import Foundation
import CWinNative
import VersaillesCore

/// The calls that open the loopback of the output. A test puts its own in their place.
struct NativeLoopback: Sendable {
    typealias Handle = UnsafeMutableRawPointer
    var hasOutput: @Sendable () -> Bool = { versailles_win_has_output() != 0 }
    var start: @Sendable (
        _ onAudio: versailles_win_loopback_callback,
        _ onError: versailles_win_loopback_error_callback,
        _ context: UnsafeMutableRawPointer
    ) -> Handle? = { versailles_win_loopback_start($0, $1, $2) }
    var stop: @Sendable (Handle) -> Void = { versailles_win_loopback_stop($0) }
}

/// What this computer plays, captured by WASAPI loopback and handed on as the pieces the filter reads.
///
/// Opened only while a microphone is open, by ``MusicFilter``. Windows asks for no permission. The mix is the whole
/// output, the voice of the assistant included: that voice is echo in the microphone too.
final class WindowsLoopbackCapture: @unchecked Sendable {
    private let device: NativeLoopback
    private let lock = NSLock()
    private var handle: NativeLoopback.Handle?
    private var onAudio: (@Sendable (PlayedAudio, Double) -> Void)?
    private var onStop: (@Sendable (String) -> Void)?
    /// The moment after the last sample given on, in seconds.
    private var next: Double?

    init(device: NativeLoopback = NativeLoopback()) { self.device = device }

    var mayCapture: Bool { device.hasOutput() }

    func open(
        onAudio: @escaping @Sendable (PlayedAudio, Double) -> Void,
        onStop: @escaping @Sendable (String) -> Void
    ) throws -> SystemAudioReference.Capture {
        close()
        guard device.hasOutput() else { throw VersaillesError.unsupported("no output to listen to") }
        lock.withLock {
            self.onAudio = onAudio
            self.onStop = onStop
            next = nil
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        guard let handle = device.start(Self.heard, Self.failed, context) else {
            throw VersaillesError.unsupported("the output did not open")
        }
        lock.withLock { self.handle = handle }
        return .init(close: { [weak self] in self?.close() })
    }

    private func close() {
        let handle = lock.withLock { () -> NativeLoopback.Handle? in
            defer { self.handle = nil; onAudio = nil; onStop = nil }
            return self.handle
        }
        if let handle { device.stop(handle) }
    }

    private static let heard: versailles_win_loopback_callback = { left, right, frames, firstAt, context in
        guard let context, let left, let right, frames > 0 else { return }
        let capture = Unmanaged<WindowsLoopbackCapture>.fromOpaque(context).takeUnretainedValue()
        capture.take(left: left, right: right, frames: Int(frames), firstAt: Double(firstAt) / 1e9)
    }

    /// Hands the piece on, with silence in a hole longer than 20 ms: WASAPI gives nothing while nothing plays.
    func take(left: UnsafePointer<Float>, right: UnsafePointer<Float>, frames: Int, firstAt: Double) {
        let audio = PlayedAudio(left: Array(UnsafeBufferPointer(start: left, count: frames)),
                                right: Array(UnsafeBufferPointer(start: right, count: frames)))
        var pieces: [(PlayedAudio, Double)] = []
        let callback = lock.withLock { () -> (@Sendable (PlayedAudio, Double) -> Void)? in
            if let next, firstAt > next + 0.02 {
                let gap = Int(((firstAt - next) * ReferenceRing.sampleRate).rounded())
                if gap > 0 {
                    pieces.append((PlayedAudio(left: [Float](repeating: 0, count: gap),
                                               right: [Float](repeating: 0, count: gap)), next))
                }
            }
            pieces.append((audio, firstAt))
            next = firstAt + Double(frames) / ReferenceRing.sampleRate
            return onAudio
        }
        for piece in pieces { callback?(piece.0, piece.1) }
    }

    private static let failed: versailles_win_loopback_error_callback = { _, message, context in
        guard let context else { return }
        let capture = Unmanaged<WindowsLoopbackCapture>.fromOpaque(context).takeUnretainedValue()
        let reason = message.map { String(cString: $0) } ?? "loopback stopped"
        capture.lock.withLock { capture.onStop }?(reason)
    }
}

/// What the loopback heard, for a person to read on a computer that has sound.
public enum WindowsLoopbackHear {
    public struct Report: Equatable, Sendable {
        public var heardSound: Bool
        public var seconds: Double
        public var loudest: Float
        public var why: String?
        public init(heardSound: Bool, seconds: Double, loudest: Float, why: String?) {
            self.heardSound = heardSound
            self.seconds = seconds
            self.loudest = loudest
            self.why = why
        }
    }

    public static func listen(seconds: Double = 3) async -> Report {
        await listen(seconds: seconds, device: NativeLoopback())
    }

    static func listen(seconds: Double = 3, device: NativeLoopback) async -> Report {
        guard device.hasOutput() else {
            return Report(heardSound: false, seconds: 0, loudest: 0, why: "no output to listen to")
        }
        let capture = WindowsLoopbackCapture(device: device)
        let began = ContinuousClock.now
        let loudest = OSAllocatedUnfairLock(initialState: Float(0))
        let sound = OSAllocatedUnfairLock(initialState: false)
        do {
            let opened = try capture.open(onAudio: { audio, _ in
                let level = PlayedSilence.loudest(audio)
                loudest.withLock { $0 = max($0, level) }
                if audio.hasSound { sound.withLock { $0 = true } }
            }, onStop: { _ in })
            try await Task.sleep(for: .seconds(seconds))
            opened.close()
        } catch {
            return Report(heardSound: false, seconds: 0, loudest: 0, why: String(describing: type(of: error)))
        }
        let lasted = Double(began.duration(to: .now).components.seconds)
            + Double(began.duration(to: .now).components.attoseconds) / 1e18
        return Report(heardSound: sound.withLock { $0 }, seconds: lasted, loudest: loudest.withLock { $0 }, why: nil)
    }

    public static func line(_ report: Report) -> String {
        if let why = report.why { return "não ouvi o que toca: \(why)" }
        let volume = String(format: "%.3f", report.loudest)
        let time = String(format: "%.1f", report.seconds)
        if report.heardSound { return "ouvi som, por \(time) s, com volume \(volume)" }
        return "ouvi só silêncio, por \(time) s, com volume \(volume)"
    }
}

extension SystemAudioReference.Driver {
    static let live = windows(.init())

    static func windows(_ capture: WindowsLoopbackCapture) -> Self {
        Self(
            mayCapture: { capture.mayCapture },
            whyNot: { "no output to listen to" },
            prepare: {},
            open: { onAudio, onStop in try capture.open(onAudio: onAudio, onStop: onStop) })
    }
}
