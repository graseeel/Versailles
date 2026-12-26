#if canImport(CoreAudio)
import AudioToolbox
import CoreAudio
#endif
import Foundation

/// Where this Mac's sound comes out, as far as the microphone is concerned. Property reads only.
struct SystemOutput: Equatable, Sendable {
    /// A number of its own for each device.
    var device: UInt32
    /// The default microphone: the way from the loudspeaker to it is what an echo canceller learns.
    var input: UInt32?
    /// In the person's ears: the microphone does not hear it.
    var isHeadphones: Bool
    /// The volume as a linear factor, 0 when muted; nil when the device does not say it in decibels.
    var gain: Float?
    /// Some process, perhaps this one, sends sound to it.
    var isRunning = true
    /// It may hold the sound back for longer than an echo canceller follows, 2 s with AirPlay.
    var mayBeLate = false
    /// The loudspeaker of the Mac itself: nothing on the way holds the sound back.
    var isInside = false

    /// Muted, or with the slider at zero. Not when it also says that it still plays there, as some USB loudspeakers do.
    static func isSilent(isMuted: Bool, slider: Float?, decibels: Float?) -> Bool {
        isMuted || slider == 0 && (decibels ?? -.infinity) <= -60
    }
}

#if canImport(CoreAudio)
extension SystemOutput {
    static func current() -> SystemOutput? {
        guard let device = device(kAudioHardwarePropertyDefaultOutputDevice) else { return nil }
        let transport = transport(of: device)
        return SystemOutput(device: device, input: self.device(kAudioHardwarePropertyDefaultInputDevice),
                            isHeadphones: isHeadphones(device), gain: gain(of: device),
                            isRunning: isRunning(device), mayBeLate: mayBeLate(transport: transport),
                            isInside: isInside(source: source(of: device), transport: transport))
    }

    /// Not the jack: an amplifier after it may be late.
    static func isInside(source: UInt32?, transport: UInt32?) -> Bool {
        source == 0x6973_706B && transport == kAudioDeviceTransportTypeBuiltIn
    }

    private static func source(of device: AudioObjectID) -> UInt32? {
        number(device, kAudioDevicePropertyDataSource, kAudioObjectPropertyScopeOutput, UInt32(0))
    }

    /// Of an aggregate nobody knows what is in it.
    static func mayBeLate(transport: UInt32?) -> Bool {
        [kAudioDeviceTransportTypeAirPlay, kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
         kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeAutoAggregate, kAudioDeviceTransportTypeVirtual]
            .contains(transport)
    }

    private static func transport(of device: AudioObjectID) -> UInt32? {
        number(device, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, UInt32(0))
    }

    /// A device that cannot say counts as running: the processes are asked then.
    private static func isRunning(_ device: AudioObjectID) -> Bool {
        number(device, kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyScopeGlobal, UInt32(0)) != 0
    }

    /// What the device says of itself. USB devices give the USB terminal types; Bluetooth that says nothing counts as
    /// headphones, unless `evenIfNotSaid` is false: at worst the microphone stays as it was. The jack of the Mac ('hdpn')
    /// says the same with loudspeakers in it: it never counts.
    static func isHeadphones(terminal: UInt32?, source: UInt32?, transport: UInt32?, evenIfNotSaid: Bool = true) -> Bool {
        if source == 0x6864_706E || transport == kAudioDeviceTransportTypeBuiltIn { return false }
        let headphones: [UInt32] = [kAudioStreamTerminalTypeHeadphones, 0x0302, 0x0402]
        if let terminal, headphones.contains(terminal) { return true }
        if terminal == kAudioStreamTerminalTypeSpeaker || terminal == 0x0301 { return false }
        return evenIfNotSaid && isBluetooth(transport)
    }

    private static func isBluetooth(_ transport: UInt32?) -> Bool {
        transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE
    }

    /// Whether this Mac's sound comes out in the person's ears, for whoever takes that for silence: only when the output
    /// says so. A Bluetooth one that says nothing may be a loudspeaker across the room.
    static func isInTheEars() -> Bool {
        device(kAudioHardwarePropertyDefaultOutputDevice).map { isHeadphones($0, evenIfNotSaid: false) } == true
    }

    private static func isHeadphones(_ device: AudioObjectID, evenIfNotSaid: Bool = true) -> Bool {
        let output = kAudioObjectPropertyScopeOutput
        var property = address(kAudioDevicePropertyStreams, output)
        var stream = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        // Only the first stream fits, and only it is asked.
        let found = AudioObjectGetPropertyData(device, &property, 0, nil, &size, &stream) == noErr
            && stream != kAudioObjectUnknown
        return isHeadphones(
            terminal: found
                ? number(stream, kAudioStreamPropertyTerminalType, kAudioObjectPropertyScopeGlobal, UInt32(0)) : nil,
            source: source(of: device), transport: transport(of: device), evenIfNotSaid: evenIfNotSaid)
    }

    /// The volume in decibels is what the loudspeaker does. The 0...1 of the slider is not linear (from 0.5625 to 0.1125
    /// are 26 dB), and `kAudioDevicePropertyVolumeScalarToDecibels` answers by another curve than the device follows.
    private static func gain(of device: AudioObjectID) -> Float? {
        let output = kAudioObjectPropertyScopeOutput
        if number(device, kAudioDevicePropertyMute, output, UInt32(0)) == 1
            || number(device, kAudioDevicePropertyVolumeScalar, output, Float32(0)) == 0 { return 0 }
        return number(device, kAudioDevicePropertyVolumeDecibels, output, Float32(0)).map { pow(10, $0 / 20) }
    }

    /// Whether nothing comes out of the default output, by its own word.
    static func isSilent() -> Bool { device(kAudioHardwarePropertyDefaultOutputDevice).map(isSilent) == true }

    static func isSilent(_ device: AudioObjectID) -> Bool {
        let output = kAudioObjectPropertyScopeOutput
        return isSilent(isMuted: number(device, kAudioDevicePropertyMute, output, UInt32(0)) == 1,
                        slider: number(device, kAudioDevicePropertyVolumeScalar, output, Float32(0)),
                        decibels: number(device, kAudioDevicePropertyVolumeDecibels, output, Float32(0)))
    }

    /// How long the default microphone says a sound takes to come out of it: the device and its stream.
    static func inputLatency() -> Duration {
        let input = kAudioObjectPropertyScopeInput
        guard let device = device(kAudioHardwarePropertyDefaultInputDevice) else { return .zero }
        var frames = number(device, kAudioDevicePropertyLatency, input, UInt32(0)) ?? 0
        frames &+= number(device, kAudioDevicePropertySafetyOffset, input, UInt32(0)) ?? 0
        var property = address(kAudioDevicePropertyStreams, input)
        var stream = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        if AudioObjectGetPropertyData(device, &property, 0, nil, &size, &stream) == noErr, stream != kAudioObjectUnknown {
            frames &+= number(stream, kAudioStreamPropertyLatency, kAudioObjectPropertyScopeGlobal, UInt32(0)) ?? 0
        }
        return latency(frames: frames, rate: number(device, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, 0.0),
                       transport: number(device, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, UInt32(0)))
    }

    /// At most half a second: a device may say anything. A Bluetooth one often says as little as the microphone of the Mac
    /// and takes 200 ms: less than that is not believed.
    static func latency(frames: UInt32, rate: Double?, transport: UInt32? = nil) -> Duration {
        let least = isBluetooth(transport) ? 0.2 : 0
        guard let rate, rate >= 1_000 else { return .seconds(least) }
        return .seconds(min(0.5, max(least, Double(frames) / rate)))
    }

    private static func device(_ selector: AudioObjectPropertySelector) -> AudioObjectID? {
        let device = number(AudioObjectID(kAudioObjectSystemObject), selector, kAudioObjectPropertyScopeGlobal,
                            AudioObjectID(kAudioObjectUnknown))
        return device == kAudioObjectUnknown ? nil : device
    }

    private static func number<Number: BitwiseCopyable>(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope,
        _ initial: Number, _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> Number? {
        var property = address(selector, scope, element)
        guard AudioObjectHasProperty(object, &property) else { return nil }
        var value = initial
        var size = UInt32(MemoryLayout<Number>.size)
        guard AudioObjectGetPropertyData(object, &property, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    fileprivate static func address(
        _ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        _ element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }
}

/// Says when the output device, its volume or its mute changes, and when it starts or stops playing, until it is
/// cancelled.
///
/// With the listener function, not the block: a Swift closure becomes a new block at every call, so the one given to
/// `AudioObjectRemovePropertyListenerBlock` never matches and the listener stays. The function finds its watch by a
/// number, so a late call after the watch is gone finds nothing.
final class SystemOutputWatch: @unchecked Sendable {
    private struct Weak { weak var watch: SystemOutputWatch? }
    private static let watches = MacLockedState<(next: UInt, byNumber: [UInt: Weak])>((1, [:]))
    private static let listener: AudioObjectPropertyListenerProc = { object, _, _, number in
        guard let number else { return noErr }
        let watch = watches.read { $0.byNumber[UInt(bitPattern: number)]?.watch }
        watch?.heard(from: object)
        return noErr
    }

    private let queue: DispatchQueue
    private let changed: @Sendable () -> Void
    private let number: UInt
    // Touched only on `queue`.
    private var listening: [(object: AudioObjectID, address: AudioObjectPropertyAddress)] = []
    private var cancelled = false

    /// `changed` runs on `queue`.
    init(queue: DispatchQueue, changed: @escaping @Sendable () -> Void) {
        self.queue = queue
        self.changed = changed
        number = Self.watches.withValue { state in
            defer { state.next += 1 }
            return state.next
        }
        Self.watches.withValue { $0.byNumber[number] = Weak(watch: self) }
        queue.async { self.listen() }
    }

    func cancel() {
        queue.async { [self] in
            cancelled = true
            forget()
            Self.watches.withValue { $0.byNumber[number] = nil }
        }
    }

    private func heard(from object: AudioObjectID) {
        queue.async { [self] in
            guard !cancelled else { return }
            // Another device: its volume is the one to follow.
            if object == AudioObjectID(kAudioObjectSystemObject) { listen() }
            changed()
        }
    }

    private func listen() {
        guard !cancelled else { return }
        forget()
        let system = AudioObjectID(kAudioObjectSystemObject)
        add(system, SystemOutput.address(kAudioHardwarePropertyDefaultOutputDevice))
        add(system, SystemOutput.address(kAudioHardwarePropertyDefaultInputDevice))
        guard let device = SystemOutput.current()?.device else { return }
        add(device, SystemOutput.address(kAudioDevicePropertyDeviceIsRunningSomewhere))
        for selector in [kAudioDevicePropertyVolumeDecibels, kAudioDevicePropertyVolumeScalar, kAudioDevicePropertyMute] {
            add(device, SystemOutput.address(selector, kAudioObjectPropertyScopeOutput,
                                             kAudioObjectPropertyElementWildcard))
        }
    }

    private func add(_ object: AudioObjectID, _ address: AudioObjectPropertyAddress) {
        var address = address
        guard AudioObjectAddPropertyListener(object, &address, Self.listener,
                                             UnsafeMutableRawPointer(bitPattern: number)) == noErr else { return }
        listening.append((object, address))
    }

    private func forget() {
        for entry in listening {
            var address = entry.address
            AudioObjectRemovePropertyListener(entry.object, &address, Self.listener,
                                              UnsafeMutableRawPointer(bitPattern: number))
        }
        listening = []
    }
}
#endif
