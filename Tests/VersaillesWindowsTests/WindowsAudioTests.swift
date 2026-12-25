import Foundation
import Testing
import VersaillesCore
import VersaillesPlatform
@testable import VersaillesWindows

/// The sound of the app with devices of the test: none of these opens a microphone or plays anything.
@Suite("the microphone and the speakers of Windows")
struct WindowsAudioTests {
    /// What the calls of a test did, in order.
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        private var opened = 0
        func note(_ call: String) { lock.withLock { all.append(call) } }
        var told: [String] { lock.withLock { all } }
        /// The first reply that opens is 1, the next one 2.
        func open() -> UnsafeMutableRawPointer? { lock.withLock { opened += 1; return UnsafeMutableRawPointer(bitPattern: opened) } }
    }

    private static func name(_ handle: UnsafeMutableRawPointer) -> String { "\(Int(bitPattern: handle))" }

    private static let sound = AudioChunk(format: AudioFormat(sampleRate: 16_000, channelCount: 1, encoding: .pcmInt16),
                                          data: Data([1, 0]), hostTimeNanos: 0)

    private func silent(_ calls: Calls, _ written: AsyncStream<Void>.Continuation? = nil) -> NativeSpeakers {
        NativeSpeakers(open: { _, _ in calls.open() },
                       write: { _, samples in
                           written?.yield()
                           return Int32(samples.count)
                       },
                       drain: { _ in },
                       stop: { calls.note("stop " + Self.name($0)) },
                       close: { calls.note("close " + Self.name($0)) })
    }

    /// Unplugged while the person speaks: the thread that tells of it is the one the stop waits for.
    @Test func aMicrophoneThatGoesAwayEndsTheListening() async throws {
        let threadIsOver = DispatchSemaphore(value: 0)
        let (stops, stopped) = AsyncStream<Bool>.makeStream()
        let input = WindowsAudioInput(device: NativeMicrophone(
            start: { _, _, _, _, _, onError, context in
                nonisolated(unsafe) let context = context
                Thread.detachNewThread {
                    onError(8, nil, context)
                    threadIsOver.signal()
                }
                return UnsafeMutableRawPointer(bitPattern: 1)
            },
            waitOpen: nil,
            latency: { _ in 0 },
            stop: { _ in stopped.yield(threadIsOver.wait(timeout: .now() + 1) == .success) }))
        let heard = try await input.start(AudioInputConfiguration(voiceProcessing: false))
        await #expect(throws: VersaillesError.self) { for try await _ in heard {} }
        #expect(await stops.first { _ in true } == true)
    }

    @Test(.timeLimit(.minutes(1))) func whatIsHeardEndsWhenTheMicrophoneIsStopped() async throws {
        let input = WindowsAudioInput(device: NativeMicrophone(start: { _, _, _, _, _, _, _ in UnsafeMutableRawPointer(bitPattern: 1) }, waitOpen: nil, latency: { _ in 0 }, stop: { _ in }))
        let heard = try await input.start(AudioInputConfiguration(voiceProcessing: false))
        await input.stop()
        for try await _ in heard {}
    }

    /// The reply that was interrupted ends after the next one began.
    @Test func aReplyThatEndsLeavesTheNextOneToStop() async throws {
        let calls = Calls()
        let (writes, written) = AsyncStream<Void>.makeStream()
        var heard = writes.makeAsyncIterator()
        let output = WindowsAudioOutput(device: silent(calls, written))
        let (one, first) = AsyncThrowingStream<AudioChunk, Error>.makeStream(), (other, second) = AsyncThrowingStream<AudioChunk, Error>.makeStream()
        let old = Task { try await output.play(one) }
        first.yield(Self.sound)
        await heard.next()
        let new = Task { try await output.play(other) }
        second.yield(Self.sound)
        await heard.next()
        first.finish()
        try await old.value
        #expect(await output.isPlaying)
        await output.stop()
        #expect(calls.told == ["close 1", "stop 2"])
        second.finish()
        try await new.value
        #expect(await !output.isPlaying)
    }

    /// Stopped at the very end: what is being closed is not there to be stopped.
    @Test func aReplyBeingClosedIsNotStopped() async throws {
        let calls = Calls()
        var device = silent(calls)
        let box = Box()
        device.close = { handle in
            calls.note("close " + Self.name(handle))
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                await box.output?.stop()
                done.signal()
            }
            done.wait()
        }
        let output = WindowsAudioOutput(device: device)
        box.output = output
        try await output.play(AsyncThrowingStream { $0.yield(Self.sound); $0.finish() })
        #expect(calls.told == ["close 1"])
    }

    private final class Box: @unchecked Sendable { weak var output: WindowsAudioOutput? }
}
