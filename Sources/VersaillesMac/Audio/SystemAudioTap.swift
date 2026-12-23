import AVFoundation
import CoreAudio
import Foundation
import os

/// What this Mac plays, by a Core Audio tap (macOS 14.2): every app, this one too, in stereo, under a permission that
/// is of sound only.
///
/// The tap is read through an aggregate device with nothing else in it, so the person's output is not opened, changed or
/// slowed down, and the sound goes on to the loudspeaker as it was. Both are private to this process.
///
/// Everything but the audio callback runs on one serial queue for all taps: opening, reading, following the output and
/// closing never cross, and what one leaves is undone before the next begins.
final class SystemAudioTap: @unchecked Sendable {
    typealias OnAudio = @Sendable (AVAudioPCMBuffer, Double) -> Void

    /// The steps that touch the system, replaceable in tests. Each one that throws leaves nothing behind.
    struct System: Sendable {
        var makeTap: @Sendable () throws -> (tap: AudioObjectID, uid: String)
        var destroyTap: @Sendable (AudioObjectID) -> Void
        /// Of the audio the tap gives, which follows the output device.
        var sampleRate: @Sendable (AudioObjectID) throws -> Double
        var makeAggregate: @Sendable (_ tapUID: String) throws -> AudioObjectID
        var destroyAggregate: @Sendable (AudioObjectID) -> Void
        /// Starts the audio of an aggregate into the inbox; returns how to stop it.
        var start: @Sendable (AudioObjectID, TapInbox) throws -> @Sendable () -> Void
        var outputDevice: @Sendable () -> AudioObjectID?
        /// Calls back on the queue when the output may have changed; returns how to stop.
        var watchOutput: @Sendable (DispatchQueue, @escaping @Sendable () -> Void) -> @Sendable () -> Void
        /// Between two readings of the inbox; nil in tests, which call ``SystemAudioTap/read()``.
        var interval: Double?
    }

    struct Failure: Error, CustomNSError {
        static let errorDomain = NSOSStatusErrorDomain
        var step: String
        var status: OSStatus
        var errorCode: Int { Int(status) }
    }

    static let queue = DispatchQueue(label: "dev.versailles.audio.tap", qos: .userInteractive)
    /// Readings between two looks at the sample rate, which can change with the same device: about a second.
    private static let readingsPerRateCheck = 100

    private let system: System
    private let onAudio: OnAudio
    private let onStop: @Sendable (String) -> Void

    // On `queue` only.
    private var tap: AudioObjectID?
    private var aggregate: AudioObjectID?
    private var stopAudio: (@Sendable () -> Void)?
    private var inbox: TapInbox?
    private var device: AudioObjectID?
    private var stopWatching: (@Sendable () -> Void)?
    private var timer: (any DispatchSourceTimer)?
    private var readings = 0
    private var isClosed = false

    private init(system: System, onAudio: @escaping OnAudio, onStop: @escaping @Sendable (String) -> Void) {
        self.system = system
        self.onAudio = onAudio
        self.onStop = onStop
    }

    /// Opens a tap; the first one of an app makes the system ask the person. `onAudio` gets each block of the system
    /// with the host time of its first frame, `onStop` why the capture ended by itself.
    static func open(
        system: System, onAudio: @escaping OnAudio, onStop: @escaping @Sendable (String) -> Void
    ) async throws -> SystemAudioTap {
        let opened = SystemAudioTap(system: system, onAudio: onAudio, onStop: onStop)
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            queue.async { done.resume(with: Result { try opened.begin() }) }
        }
        return opened
    }

    /// Undoes everything; again does nothing. Returns at once.
    func close() {
        Self.queue.async { [self] in end() }
    }

    // MARK: - On the queue

    private func begin() throws {
        try build()
        stopWatching = system.watchOutput(Self.queue) { [weak self] in self?.outputMayHaveChanged() }
        guard let interval = system.interval else { return }
        let timer = DispatchSource.makeTimerSource(queue: Self.queue)
        timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.read() }
        timer.resume()
        self.timer = timer
    }

    private func end() {
        isClosed = true
        timer?.cancel()
        timer = nil
        stopWatching?()
        stopWatching = nil
        takeDown()
    }

    private func build() throws {
        do {
            device = system.outputDevice()
            let made = try system.makeTap()
            tap = made.tap
            let inbox = try TapInbox(sampleRate: system.sampleRate(made.tap))
            let aggregate = try system.makeAggregate(made.uid)
            self.aggregate = aggregate
            self.inbox = inbox
            stopAudio = try system.start(aggregate, inbox)
        } catch {
            takeDown()
            throw error
        }
    }

    /// The reverse of ``build()``, from wherever it got to.
    private func takeDown() {
        stopAudio?()
        stopAudio = nil
        if let aggregate { system.destroyAggregate(aggregate) }
        aggregate = nil
        if let tap { system.destroyTap(tap) }
        tap = nil
        if let inbox {
            // No document promises that the callback is over when the stop returns, and it writes to this memory.
            Self.queue.asyncAfter(deadline: .now() + 1) { withExtendedLifetime(inbox) {} }
        }
        inbox = nil
    }

    /// Gives what arrived since the last time.
    func read() {
        guard !isClosed, let inbox else { return }
        while let block = inbox.next() { onAudio(block.audio, block.time) }
        readings += 1
        if readings.isMultiple(of: Self.readingsPerRateCheck) { outputMayHaveChanged() }
    }

    /// The tap's format is the output's: with another device or another rate it is made again. The hole is short, and the
    /// times of the blocks tell its size.
    private func outputMayHaveChanged() {
        guard !isClosed, let tap, let inbox else { return }
        // With no output at all, waits for the next one.
        guard let now = system.outputDevice() else { return }
        guard now != device || (try? system.sampleRate(tap)) != inbox.sampleRate else { return }
        takeDown()
        do {
            try build()
        } catch {
            end()
            let failure = error as NSError
            onStop("another output: \((error as? Failure)?.step ?? failure.domain) \(failure.code)")
        }
    }
}

// MARK: - From the audio thread

/// The blocks of a tap on their way out of the audio thread.
///
/// The writer is a C function over memory allocated beforehand: no object, no allocation, no wait. The two sides tell
/// each other how far they went under a lock that both only *try*: whoever finds it taken goes on, and says it the next
/// time. So the audio thread never waits, and has nobody to wake. (`Atomic` needs macOS 15.)
final class TapInbox: @unchecked Sendable {
    /// Powers of two: 1.4 s at 48 kHz, 0.3 s at 192 kHz.
    static let frameCapacity = 65_536
    static let blockCapacity = 1_024

    private struct Entry {
        var hostTime: UInt64
        var frames: Int
    }

    private struct Shared {
        let lock: UnsafeMutablePointer<os_unfair_lock>
        let samples: UnsafeMutablePointer<Float>
        let entries: UnsafeMutablePointer<Entry>
        let frameMask: Int
        let blockMask: Int
        // Under the lock.
        var saidWritten = 0
        var saidReadBlocks = 0
        var saidReadFrames = 0
        // The writer's own.
        var blocks = 0
        var frames = 0
        var knownReadBlocks = 0
        var knownReadFrames = 0
    }

    let sampleRate: Double
    private let format: AVAudioFormat
    private let shared: UnsafeMutablePointer<Shared>
    // The reader's own.
    private var readBlocks = 0
    private var readFrames = 0
    private var knownWritten = 0

    init(sampleRate: Double) throws {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2), sampleRate > 0 else {
            throw SystemAudioTap.Failure(step: "format", status: kAudioDeviceUnsupportedFormatError)
        }
        self.sampleRate = sampleRate
        self.format = format
        let lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        let samples = UnsafeMutablePointer<Float>.allocate(capacity: Self.frameCapacity * 2)
        samples.initialize(repeating: 0, count: Self.frameCapacity * 2)
        let entries = UnsafeMutablePointer<Entry>.allocate(capacity: Self.blockCapacity)
        entries.initialize(repeating: Entry(hostTime: 0, frames: 0), count: Self.blockCapacity)
        shared = .allocate(capacity: 1)
        shared.initialize(to: Shared(lock: lock, samples: samples, entries: entries,
                                     frameMask: Self.frameCapacity - 1, blockMask: Self.blockCapacity - 1))
    }

    deinit {
        shared.pointee.lock.deallocate()
        shared.pointee.samples.deallocate()
        shared.pointee.entries.deallocate()
        shared.deallocate()
    }

    /// What ``receive`` is registered with. Valid while the inbox lives.
    var client: UnsafeMutableRawPointer { UnsafeMutableRawPointer(shared) }

    /// The audio callback. Raw pointers only: `UnsafeMutableAudioBufferListPointer` is a call into a library whose
    /// subscript is a coroutine, and that may allocate.
    static let receive: AudioDeviceIOProc = { _, _, input, time, _, _, client in
        guard let client else { return noErr }
        let shared = client.assumingMemoryBound(to: Shared.self)
        let first = input.pointee.mBuffers
        // 2 is `kAudioTimeStampHostTimeValid`.
        guard input.pointee.mNumberBuffers > 0, time.pointee.mFlags.rawValue & 2 != 0, let data = first.mData else {
            return noErr
        }
        let channels = Int(first.mNumberChannels)
        guard channels > 0 else { return noErr }
        let frames = Int(first.mDataByteSize) / (4 * channels)
        let left = data.assumingMemoryBound(to: Float.self)
        var right = left
        if channels > 1 {
            right = left + 1
        } else if input.pointee.mNumberBuffers > 1 {
            // The C struct declares one buffer; the others follow it.
            let second = (UnsafeRawPointer(input) + MemoryLayout<AudioBufferList>.size)
                .assumingMemoryBound(to: AudioBuffer.self).pointee
            if second.mNumberChannels == 1, second.mDataByteSize == first.mDataByteSize, let data = second.mData {
                right = data.assumingMemoryBound(to: Float.self)
            }
        }
        write(left: left, right: right, stride: channels, frames: frames, hostTime: time.pointee.mHostTime, to: shared)
        return noErr
    }

    private static func write(left: UnsafePointer<Float>, right: UnsafePointer<Float>, stride: Int, frames: Int,
                              hostTime: UInt64, to shared: UnsafeMutablePointer<Shared>) {
        // Full only if nobody reads: the block is lost, and the time of the next one says so.
        if frames > 0, shared.pointee.blocks - shared.pointee.knownReadBlocks <= shared.pointee.blockMask,
           shared.pointee.frames + frames - shared.pointee.knownReadFrames <= shared.pointee.frameMask + 1 {
            let samples = shared.pointee.samples
            let mask = shared.pointee.frameMask
            var slot = shared.pointee.frames
            var from = 0
            for _ in 0..<frames {
                samples[(slot & mask) * 2] = left[from]
                samples[(slot & mask) * 2 + 1] = right[from]
                slot += 1
                from += stride
            }
            shared.pointee.entries[shared.pointee.blocks & shared.pointee.blockMask] =
                Entry(hostTime: hostTime, frames: frames)
            shared.pointee.frames = slot
            shared.pointee.blocks += 1
        }
        guard os_unfair_lock_trylock(shared.pointee.lock) else { return }
        shared.pointee.saidWritten = shared.pointee.blocks
        shared.pointee.knownReadBlocks = shared.pointee.saidReadBlocks
        shared.pointee.knownReadFrames = shared.pointee.saidReadFrames
        os_unfair_lock_unlock(shared.pointee.lock)
    }

    // MARK: The reader, one thread at a time

    /// The next block, with the host time of its first frame in seconds; nil when there is none yet.
    func next() -> (audio: AVAudioPCMBuffer, time: Double)? {
        if readBlocks == knownWritten { meet() }
        guard readBlocks < knownWritten else { return nil }
        let entry = shared.pointee.entries[readBlocks & (Self.blockCapacity - 1)]
        let audio = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(entry.frames))
        if let audio, let channels = audio.floatChannelData {
            audio.frameLength = AVAudioFrameCount(entry.frames)
            for frame in 0..<entry.frames {
                let slot = (readFrames + frame) & (Self.frameCapacity - 1)
                channels[0][frame] = shared.pointee.samples[slot * 2]
                channels[1][frame] = shared.pointee.samples[slot * 2 + 1]
            }
        }
        readFrames += entry.frames
        readBlocks += 1
        // The room is given back as soon as the last block known is out.
        if readBlocks == knownWritten { meet() }
        return audio.map { ($0, AVAudioTime.seconds(forHostTime: entry.hostTime)) }
    }

    private func meet() {
        guard os_unfair_lock_trylock(shared.pointee.lock) else { return }
        knownWritten = shared.pointee.saidWritten
        shared.pointee.saidReadBlocks = readBlocks
        shared.pointee.saidReadFrames = readFrames
        os_unfair_lock_unlock(shared.pointee.lock)
    }
}

// MARK: - Core Audio

@available(macOS 14.2, *)
extension SystemAudioTap.System {
    static let live = Self(
        makeTap: {
            let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
            description.name = "Versailles"
            description.isPrivate = true
            description.muteBehavior = .unmuted
            var tap = AudioObjectID(kAudioObjectUnknown)
            try check("tap", AudioHardwareCreateProcessTap(description, &tap))
            return (tap, description.uuid.uuidString)
        },
        destroyTap: { _ = AudioHardwareDestroyProcessTap($0) },
        sampleRate: { tap in
            var address = AudioObjectPropertyAddress(
                mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            var format = AudioStreamBasicDescription()
            var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
            try check("tap format", AudioObjectGetPropertyData(tap, &address, 0, nil, &size, &format))
            guard format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
                  format.mBitsPerChannel == 32 else {
                throw SystemAudioTap.Failure(step: "tap format", status: kAudioDeviceUnsupportedFormatError)
            }
            return format.mSampleRate
        },
        makeAggregate: { tapUID in
            // No sub-device: the tap is the only thing in it and gives the clock.
            let composition: [String: Any] = [
                kAudioAggregateDeviceNameKey: "Versailles",
                kAudioAggregateDeviceUIDKey: "dev.versailles.tap." + UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: 1,
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: tapUID]],
            ]
            var aggregate = AudioObjectID(kAudioObjectUnknown)
            try check("aggregate", AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate))
            return aggregate
        },
        destroyAggregate: { _ = AudioHardwareDestroyAggregateDevice($0) },
        start: { aggregate, inbox in
            var made: AudioDeviceIOProcID?
            try check("callback", AudioDeviceCreateIOProcID(aggregate, TapInbox.receive, inbox.client, &made))
            guard let made else { throw SystemAudioTap.Failure(step: "callback", status: kAudioHardwareUnspecifiedError) }
            // A C function pointer, only handed back to Core Audio.
            nonisolated(unsafe) let callback = made
            let status = AudioDeviceStart(aggregate, callback)
            guard status == noErr else {
                AudioDeviceDestroyIOProcID(aggregate, callback)
                throw SystemAudioTap.Failure(step: "start", status: status)
            }
            return {
                AudioDeviceStop(aggregate, callback)
                AudioDeviceDestroyIOProcID(aggregate, callback)
            }
        },
        outputDevice: { SystemOutput.current()?.device },
        watchOutput: { queue, changed in
            let watch = SystemOutputWatch(queue: queue, changed: changed)
            return { watch.cancel() }
        },
        interval: 0.01)

    private static func check(_ step: String, _ status: OSStatus) throws {
        guard status == noErr else { throw SystemAudioTap.Failure(step: step, status: status) }
    }
}
