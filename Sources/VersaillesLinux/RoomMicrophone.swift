import CWinNative
import Foundation

/// The microphone, open once for all who listen: the name, a request, "pare". What the computer plays is taken out of it by what
/// was learned of the room, and that is lost when it opens again: a film would be heard for a second after each name.
final class RoomMicrophone: @unchecked Sendable {
    static let shared = RoomMicrophone()

    /// The calls that open the real one. A test puts its own in their place.
    struct Device: Sendable {
        var start: @Sendable (versailles_linux_audio_compared_callback, versailles_win_audio_error_callback, UnsafeMutableRawPointer) -> NativeMicrophone.Handle?
            = { versailles_linux_audio_input_start($0, $1, $2) }
        var isCurrent: @Sendable (NativeMicrophone.Handle) -> Bool = { versailles_linux_audio_input_is_current($0) != 0 }
        var stop: @Sendable (NativeMicrophone.Handle) -> Void = { versailles_win_audio_input_stop($0) }
    }

    private final class Listener {
        let onChunk: versailles_win_audio_chunk_callback, onError: versailles_win_audio_error_callback, context: UnsafeMutableRawPointer
        let opening: Opening

        init(_ onChunk: versailles_win_audio_chunk_callback, _ onError: versailles_win_audio_error_callback, _ context: UnsafeMutableRawPointer, of opening: Opening) {
            (self.onChunk, self.onError, self.context, self.opening) = (onChunk, onError, context, opening)
        }
    }

    /// From when the real one opens to when it closes.
    private final class Opening {
        let played = PlayedSound()
        /// Held while they are told: who stopped is never told again.
        let lock = NSLock()
        var listeners: [Listener] = []
        var handle: NativeMicrophone.Handle?
        var isOver = false

        func hear(_ samples: [Float]) {
            guard !samples.isEmpty else { return }
            let words = samples.map { Int16(max(-32_768, min(32_767, $0 * 32_768))) }, level = CleanSpeech.rms(samples)
            lock.withLock { for listener in listeners { listener.onChunk(words, words.count, level, 16_000, 1, listener.context) } }
        }

        func end(_ code: Int32, _ what: UnsafePointer<CChar>?) {
            lock.withLock {
                isOver = true
                for listener in listeners { listener.onError(code, what, listener.context) }
            }
        }
    }

    private let device: Device
    private let lock = NSLock()
    private var opening: Opening?

    init(_ device: Device = Device()) { self.device = device }

    /// Of the last one that opened, still there after it closed: words are asked for a moment after they were said.
    var played: PlayedSound? { lock.withLock { opening }?.played }

    func start(rate: Int32, channels: Int32, onChunk: versailles_win_audio_chunk_callback, onError: versailles_win_audio_error_callback,
               context: UnsafeMutableRawPointer) -> NativeMicrophone.Handle? {
        // The only sound the canceller knows, and the only one asked for here.
        guard rate == 16_000, channels == 1 else { return nil }
        return lock.withLock {
            if let opening, let handle = opening.handle, device.isCurrent(handle), let joined = opening.lock.withLock({ () -> Listener? in
                guard !opening.isOver else { return nil }
                opening.listeners.append(Listener(onChunk, onError, context, of: opening))
                return opening.listeners.last
            }) { return Unmanaged.passRetained(joined).toOpaque() }
            let opening = Opening(), first = Listener(onChunk, onError, context, of: opening)
            opening.listeners = [first]
            guard let handle = device.start(Self.onBlock, Self.onEnd, Unmanaged.passUnretained(opening).toOpaque()) else { return nil }
            opening.handle = handle
            self.opening = opening
            return Unmanaged.passRetained(first).toOpaque()
        }
    }

    /// Nothing reaches who listened once this returns. The last one to go closes the microphone, and waits for its thread.
    func stop(_ handle: NativeMicrophone.Handle) {
        let listener = Unmanaged<Listener>.fromOpaque(handle).takeRetainedValue(), opening = listener.opening
        let last = lock.withLock { () -> NativeMicrophone.Handle? in
            let isEmpty = opening.lock.withLock {
                opening.listeners.removeAll { $0 === listener }
                return opening.listeners.isEmpty
            }
            guard isEmpty else { return nil }
            defer { opening.handle = nil }
            return opening.handle
        }
        if let last { device.stop(last) }
    }

    private static let onBlock: versailles_linux_audio_compared_callback = { heard, left, right, volume, loudspeaker, context in
        guard let heard, let context else { return }
        let opening = Unmanaged<Opening>.fromOpaque(context).takeUnretainedValue()
        func block(_ samples: UnsafePointer<Float>) -> [Float] { Array(UnsafeBufferPointer(start: samples, count: PlayedSound.block)) }
        opening.hear(opening.played.take(UnsafeBufferPointer(start: heard, count: PlayedSound.block),
                                         reference: left.flatMap { left in right.map { (block(left), block($0)) } },
                                         volume: volume, loudspeaker: Int(loudspeaker), now: WindowsAudioInput.nowNanos()))
    }

    private static let onEnd: versailles_win_audio_error_callback = { code, what, context in
        guard let context else { return }
        Unmanaged<Opening>.fromOpaque(context).takeUnretainedValue().end(code, what)
    }
}
