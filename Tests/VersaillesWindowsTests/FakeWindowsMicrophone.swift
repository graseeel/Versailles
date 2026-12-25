import CWinNative
import Foundation
import WinSDK
@testable import VersaillesWindows

/// A microphone that exists only for a test, as Windows hands one to whoever opens it: COM objects, each a pointer to its table
/// of functions. The real code opens it, waits for it and empties it; what it hears, and when, is told to it.
final class FakeWindowsMicrophone: @unchecked Sendable {
    struct Packet: Sendable {
        var samples: [Int16]
        /// `AUDCLNT_BUFFERFLAGS_*`: 1 something was lost before it, 2 it is silence, 4 its moment is wrong.
        var flags: UInt32 = 0
        /// When its first sample was heard, on the clock of `WindowsAudioInput.hostTimeNanos()`.
        var began: UInt64 = 0
    }

    /// What was asked of it.
    struct Asked: Sendable {
        /// `AUDCLNT_STREAMFLAGS_*` of the last try, and the buffer of each one, in milliseconds.
        var flags: UInt32 = 0
        var buffers: [Int64] = []
        var hadAnEventAtTheStart = false
        var stops = 0
        /// The Data1 of each interface IMMDevice::Activate was asked for.
        var activatedInterfaces: [UInt32] = []
        /// `AudioClientProperties.eCategory` each time `SetClientProperties` was called, and whether Initialize had run.
        var categories: [(category: UInt32, wasInitialized: Bool)] = []
    }

    private struct State {
        var asked = Asked()
        var isInitialized = false
        var packets: [Packet] = []
        var lent: UnsafeMutablePointer<Int16>?
        var event: HANDLE?
        var isGone = false
        var references = 0
    }

    private typealias This = UnsafeMutableRawPointer
    private typealias Out = UnsafeMutablePointer<UnsafeMutableRawPointer?>
    /// In each object, after the pointer to its table.
    private struct Object { var table: UnsafeMutablePointer<UnsafeRawPointer?>, owner: UnsafeMutableRawPointer }

    /// The buffer it insists on, in milliseconds, whatever it is asked for; nil takes what it is asked.
    private let ownBuffer: Int64?
    private let latency: Duration
    /// Optional HRESULT returned by `IAudioClient::Initialize` (e.g. `E_ACCESSDENIED`, `AUDCLNT_E_DEVICE_IN_USE`).
    private let initFailure: HRESULT
    /// Optional semaphore blocking `IAudioClient::Start` (simulates a driver that hangs while opening).
    private let startGate: DispatchSemaphore?
    private let lock = NSLock()
    private var state = State()
    private var objects: [UnsafeMutablePointer<Object>] = []
    private let (started, start) = AsyncStream<Void>.makeStream()
    private let (stopped, stop) = AsyncStream<Void>.makeStream()

    init(ownBuffer: Int64? = nil, latency: Duration = .zero, initFailure: HRESULT = S_OK, startGate: DispatchSemaphore? = nil) {
        (self.ownBuffer, self.latency, self.initFailure, self.startGate) = (ownBuffer, latency, initFailure, startGate)
        let owner = Unmanaged.passUnretained(self).toOpaque()
        objects = [Self.device, Self.client, Self.capture].map { functions in
            let table = UnsafeMutablePointer<UnsafeRawPointer?>.allocate(capacity: functions.count)
            table.initialize(from: functions, count: functions.count)
            let object = UnsafeMutablePointer<Object>.allocate(capacity: 1)
            object.initialize(to: Object(table: table, owner: owner))
            return object
        }
    }

    deinit {
        state.lent?.deallocate()
        for object in objects {
            object.pointee.table.deallocate()
            object.deallocate()
        }
    }

    /// For ``WindowsAudioInput``: everything is the real thing but the device.
    var opened: NativeMicrophone {
        Self.sequence([self])
    }

    /// Hands over each microphone in `devices` on successive open attempts (for testing mid-phrase device switches).
    /// Once exhausted, returns NULL (no microphone).
    static func sequence(_ devices: [FakeWindowsMicrophone?]) -> NativeMicrophone {
        final class Queue: @unchecked Sendable {
            private let lock = NSLock()
            private var remaining: [FakeWindowsMicrophone?]
            init(_ devices: [FakeWindowsMicrophone?]) { remaining = devices }
            func next() -> UnsafeMutableRawPointer? {
                let device = lock.withLock { () -> FakeWindowsMicrophone? in
                    guard !remaining.isEmpty else { return nil }
                    return remaining.removeFirst()
                }
                return device?.handOver(.device)
            }
        }
        let queue = Queue(devices)
        var native = NativeMicrophone()
        native.isThere = { devices.contains { $0 != nil } }
        native.start = { rate, channels, piece, voiceProcessing, onChunk, onError, context in
            versailles_win_audio_input_start(rate, channels, piece, { ctx in
                ctx.flatMap { Unmanaged<Queue>.fromOpaque($0).takeUnretainedValue().next() }
            }, Unmanaged.passUnretained(queue).toOpaque(), onChunk, onError, context, voiceProcessing ? 1 : 0)
        }
        native.stop = { handle in
            withExtendedLifetime(queue) {
                versailles_win_audio_input_stop(handle)
            }
        }
        return native
    }

    var asked: Asked { lock.withLock { state.asked } }
    /// What the code still holds of it.
    var references: Int { lock.withLock { state.references } }
    /// Returns once somebody listens to it.
    func isListenedTo() async { for await _ in started { return } }
    /// Returns once nobody holds anything of it.
    func isClosed() async { for await _ in stopped where references == 0 { return } }

    /// `tells`: whether Windows signals that there is something to take.
    func hear(_ packets: [Packet], tells: Bool = true) {
        lock.withLock {
            state.packets += packets
            if tells, let event = state.event { SetEvent(event) }
        }
    }

    /// Unplugged.
    func goAway() {
        lock.withLock {
            state.isGone = true
            if let event = state.event { SetEvent(event) }
        }
    }

    // MARK: - What Windows calls

    private enum Kind: Int { case device, client, capture }
    private static let isGone = HRESULT(bitPattern: 0x8889_0004)

    private func handOver(_ kind: Kind) -> UnsafeMutableRawPointer {
        lock.withLock { state.references += 1 }
        return UnsafeMutableRawPointer(objects[kind.rawValue])
    }

    private static func owner(_ this: This) -> FakeWindowsMicrophone {
        Unmanaged.fromOpaque(this.assumingMemoryBound(to: Object.self).pointee.owner).takeUnretainedValue()
    }

    private static func table(_ functions: [Int: UnsafeRawPointer], count: Int) -> [UnsafeRawPointer?] {
        let query: @convention(c) (This, UnsafeRawPointer, Out) -> HRESULT = { _, _, _ in HRESULT(bitPattern: 0x8000_4002) }
        let retain: @convention(c) (This) -> UInt32 = { this in FakeWindowsMicrophone.owner(this).count(1) }
        let release: @convention(c) (This) -> UInt32 = { this in FakeWindowsMicrophone.owner(this).count(-1) }
        // Nobody calls the ones left out: a call would crash the test.
        return (0..<count).map { functions[$0] ?? [unsafeBitCast(query, to: UnsafeRawPointer.self), unsafeBitCast(retain, to: UnsafeRawPointer.self),
                                                   unsafeBitCast(release, to: UnsafeRawPointer.self)].dropFirst($0).first }
    }

    private func count(_ change: Int) -> UInt32 {
        let left = lock.withLock { () -> Int in
            state.references += change
            return state.references
        }
        if left == 0 { stop.yield() }
        return UInt32(left)
    }

    /// `IMMDevice`.
    private static var device: [UnsafeRawPointer?] {
        let activate: @convention(c) (This, UnsafePointer<GUID>, UInt32, UnsafeRawPointer?, Out) -> HRESULT = { this, iid, _, _, out in
            let me = FakeWindowsMicrophone.owner(this)
            me.lock.withLock { me.state.asked.activatedInterfaces.append(iid.pointee.Data1) }
            out.pointee = me.handOver(.client)
            return S_OK
        }
        return table([3: unsafeBitCast(activate, to: UnsafeRawPointer.self)], count: 7)
    }

    /// `IAudioClient`.
    private static var client: [UnsafeRawPointer?] {
        let initialize: @convention(c) (This, Int32, UInt32, Int64, Int64, UnsafeRawPointer, UnsafeRawPointer?) -> HRESULT = { this, _, flags, buffer, _, _, _ in
            let me = FakeWindowsMicrophone.owner(this)
            return me.lock.withLock {
                me.state.asked.flags = flags
                me.state.asked.buffers.append(buffer / 10_000)
                if me.state.isGone { return FakeWindowsMicrophone.isGone }
                if me.initFailure != S_OK { return me.initFailure }
                // AUDCLNT_E_BUFDURATION_PERIOD_NOT_EQUAL
                let answer = me.ownBuffer == nil || buffer == 0 ? S_OK : HRESULT(bitPattern: 0x8889_0013)
                if answer == S_OK { me.state.isInitialized = true }
                return answer
            }
        }
        let bufferSize: @convention(c) (This, UnsafeMutablePointer<UInt32>) -> HRESULT = { this, frames in
            let me = FakeWindowsMicrophone.owner(this)
            frames.pointee = UInt32(16 * (me.ownBuffer ?? me.lock.withLock { me.state.asked.buffers.last ?? 0 }))
            return S_OK
        }
        let streamLatency: @convention(c) (This, UnsafeMutablePointer<Int64>) -> HRESULT = { this, latency in
            latency.pointee = Int64(FakeWindowsMicrophone.owner(this).latency / .nanoseconds(100))
            return S_OK
        }
        let start: @convention(c) (This) -> HRESULT = { this in
            let me = FakeWindowsMicrophone.owner(this)
            me.startGate?.wait()
            me.lock.withLock { me.state.asked.hadAnEventAtTheStart = me.state.event != nil }
            me.start.yield()
            return S_OK
        }
        let stop: @convention(c) (This) -> HRESULT = { this in
            let me = FakeWindowsMicrophone.owner(this)
            me.lock.withLock { me.state.asked.stops += 1 }
            return S_OK
        }
        let setEvent: @convention(c) (This, HANDLE?) -> HRESULT = { this, event in
            let me = FakeWindowsMicrophone.owner(this)
            me.lock.withLock { me.state.event = event }
            return S_OK
        }
        let service: @convention(c) (This, UnsafePointer<GUID>, Out) -> HRESULT = { this, iid, out in
            // IID_IAcousticEchoCancellationControl: this fake endpoint does not offer AEC.
            if iid.pointee.Data1 == 0xF4AE25B5 { return HRESULT(bitPattern: 0x8000_4002) }
            out.pointee = FakeWindowsMicrophone.owner(this).handOver(.capture)
            return S_OK
        }
        let setProperties: @convention(c) (This, UnsafeRawPointer) -> HRESULT = { this, raw in
            let me = FakeWindowsMicrophone.owner(this)
            return me.lock.withLock {
                // AudioClientProperties: cbSize, bIsOffload, eCategory, Options.
                let category = raw.advanced(by: 8).assumingMemoryBound(to: UInt32.self).pointee
                me.state.asked.categories.append((category, me.state.isInitialized))
                return S_OK
            }
        }
        return table([3: unsafeBitCast(initialize, to: UnsafeRawPointer.self), 4: unsafeBitCast(bufferSize, to: UnsafeRawPointer.self),
                      5: unsafeBitCast(streamLatency, to: UnsafeRawPointer.self), 10: unsafeBitCast(start, to: UnsafeRawPointer.self),
                      11: unsafeBitCast(stop, to: UnsafeRawPointer.self), 13: unsafeBitCast(setEvent, to: UnsafeRawPointer.self),
                      14: unsafeBitCast(service, to: UnsafeRawPointer.self), 16: unsafeBitCast(setProperties, to: UnsafeRawPointer.self)], count: 17)
    }

    /// `IAudioCaptureClient`.
    private static var capture: [UnsafeRawPointer?] {
        let take: @convention(c) (This, UnsafeMutablePointer<UnsafeMutablePointer<Int16>?>, UnsafeMutablePointer<UInt32>,
                                  UnsafeMutablePointer<UInt32>, UnsafeMutablePointer<UInt64>?, UnsafeMutablePointer<UInt64>?) -> HRESULT = { this, data, frames, flags, _, counter in
            let me = FakeWindowsMicrophone.owner(this)
            return me.lock.withLock {
                guard let next = me.state.packets.first else {
                    frames.pointee = 0
                    // AUDCLNT_S_BUFFER_EMPTY
                    return me.state.isGone ? FakeWindowsMicrophone.isGone : 0x0889_0001
                }
                let lent = UnsafeMutablePointer<Int16>.allocate(capacity: next.samples.count)
                lent.initialize(from: next.samples, count: next.samples.count)
                me.state.lent = lent
                (data.pointee, frames.pointee, flags.pointee) = (lent, UInt32(next.samples.count), next.flags)
                counter?.pointee = next.began / 100
                return S_OK
            }
        }
        let giveBack: @convention(c) (This, UInt32) -> HRESULT = { this, _ in
            let me = FakeWindowsMicrophone.owner(this)
            me.lock.withLock {
                me.state.packets.removeFirst()
                me.state.lent?.deallocate()
                me.state.lent = nil
            }
            return S_OK
        }
        return table([3: unsafeBitCast(take, to: UnsafeRawPointer.self), 4: unsafeBitCast(giveBack, to: UnsafeRawPointer.self)], count: 6)
    }
}
