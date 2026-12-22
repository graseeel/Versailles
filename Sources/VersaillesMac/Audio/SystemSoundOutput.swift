import AudioToolbox
import CoreAudio

/// The outputs of this Mac, through Core Audio. Property reads and writes only: no permission and no sound.
public struct SystemSoundOutput: SoundOutput {
    public init() {}

    public func outputToLower() -> String? {
        guard let device: AudioObjectID = Self.read(kAudioHardwarePropertyDefaultOutputDevice, of: Self.system),
              device != kAudioObjectUnknown, !Self.isWorn(device),
              Self.read(kAudioDevicePropertyMute, of: device, scope: kAudioObjectPropertyScopeOutput) != UInt32(1) else { return nil }
        var volume = Self.volume, settable = DarwinBoolean(false)
        guard AudioObjectIsPropertySettable(device, &volume, &settable) == noErr, settable.boolValue else { return nil }
        return Self.name(of: device)
    }

    public func volume(of output: String) -> Float? {
        guard let device = Self.device(named: output) else { return nil }
        return Self.read(Self.volume.mSelector, of: device, scope: Self.volume.mScope)
    }

    public func setVolume(_ volume: Float, of output: String) -> Bool {
        guard let device = Self.device(named: output) else { return false }
        var address = Self.volume, value = volume
        return AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float>.size), &value) == noErr
    }

    /// Whether an output plays into the ears, where the microphone does not hear it. A Bluetooth one counts as worn
    /// unless it says it is a loudspeaker.
    static func isWorn(transport: UInt32?, source: UInt32?, terminals: [UInt32]) -> Bool {
        // The jack of the older Macs: the same device as the loudspeakers, with another source.
        if source == fourCharacters("hdpn") { return true }
        // Core Audio's own types, and the USB ones some drivers hand over as they are.
        if terminals.contains(where: { [kAudioStreamTerminalTypeHeadphones, 0x0302, 0x0401, 0x0402].contains($0) }) { return true }
        guard transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE else { return false }
        return !terminals.contains { [kAudioStreamTerminalTypeSpeaker, 0x0301].contains($0) }
    }

    private static func isWorn(_ device: AudioObjectID) -> Bool {
        isWorn(transport: read(kAudioDevicePropertyTransportType, of: device),
               source: read(kAudioDevicePropertyDataSource, of: device, scope: kAudioObjectPropertyScopeOutput),
               terminals: streams(of: device).compactMap { read(kAudioStreamPropertyTerminalType, of: $0) })
    }

    static func fourCharacters(_ text: String) -> UInt32 { text.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    // MARK: Properties

    private static let system = AudioObjectID(kAudioObjectSystemObject)
    /// What the volume keys and the slider of the system move.
    private static let volume = AudioObjectPropertyAddress(
        mSelector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume, mScope: kAudioObjectPropertyScopeOutput,
        mElement: kAudioObjectPropertyElementMain)

    private static func device(named name: String) -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name = name as CFString, device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &name) {
            AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &device)
        }
        return status == noErr && device != kAudioObjectUnknown ? device : nil
    }

    private static func streams(of device: AudioObjectID) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: kAudioObjectPropertyScopeOutput,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var streams = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &streams) == noErr else { return [] }
        return streams
    }

    /// A property of one number.
    private static func read<Value: Numeric & BitwiseCopyable>(
        _ selector: AudioObjectPropertySelector, of object: AudioObjectID,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> Value? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var value: Value = 0, size = UInt32(MemoryLayout<Value>.size)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func name(of device: AudioObjectID) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
