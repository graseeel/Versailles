#if canImport(CoreAudio)
import CoreAudio
import CryptoKit
#elseif os(Windows)
import CWinNative
#endif
import Foundation
import VersaillesRuntime

/// The default microphone, as far as it says how a voice arrives. Property reads only; its name is never read.
struct MicrophoneInUse: Equatable, Sendable {
    /// Tells one microphone from another on this computer, and says nothing of which it is.
    var key: String
    var kind: FailureReportVoice.Microphone
    var sampleRate: Double
    var channels: Int

    /// The identifier of a headset may be its Bluetooth address.
    static func key(of identifier: String) -> String {
        #if canImport(CryptoKit)
        SHA256.hash(data: Data(identifier.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        #elseif os(Windows)
        var hex = [CChar](repeating: 0, count: 65)
        let bytes = Array(identifier.utf8)
        let ok = bytes.withUnsafeBufferPointer { buffer in
            versailles_win_sha256_bytes(buffer.baseAddress, buffer.count, &hex) != 0
        }
        guard ok else { return "" }
        let utf8 = hex.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(String(decoding: utf8, as: UTF8.self).prefix(12))
        #else
        return ""
        #endif
    }

    #if canImport(CoreAudio)
    static func current() -> MicrophoneInUse? {
        var device = AudioObjectID(kAudioObjectUnknown)
        guard read(kAudioHardwarePropertyDefaultInputDevice, of: AudioObjectID(kAudioObjectSystemObject), into: &device),
              device != kAudioObjectUnknown else { return nil }
        var identifier: Unmanaged<CFString>?, transport: UInt32 = 0, rate: Float64 = 0
        guard read(kAudioDevicePropertyDeviceUID, of: device, into: &identifier),
              let identifier = identifier?.takeRetainedValue() as String? else { return nil }
        _ = read(kAudioDevicePropertyTransportType, of: device, into: &transport)
        _ = read(kAudioDevicePropertyNominalSampleRate, of: device, into: &rate)
        return MicrophoneInUse(key: key(of: identifier), kind: kind(of: transport), sampleRate: rate, channels: channels(of: device))
    }

    static func kind(of transport: UInt32) -> FailureReportVoice.Microphone {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        case kAudioDeviceTransportTypeUSB: .usb
        default: .other
        }
    }

    private static func channels(of device: AudioObjectID) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: kAudioObjectPropertyScopeInput, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let bytes = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { bytes.deallocate() }
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, bytes) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(bytes.assumingMemoryBound(to: AudioBufferList.self))
            .reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func read<Value>(_ selector: AudioObjectPropertySelector, of object: AudioObjectID, into value: inout Value) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<Value>.size)
        return withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0) == noErr }
    }
    #elseif os(Windows)
    static func current() -> MicrophoneInUse? {
        var idBuffer = [CChar](repeating: 0, count: 512)
        var kindCode: Int32 = 0, rate: Int32 = 0, channels: Int32 = 0, muted: Int32 = 0
        guard versailles_win_default_microphone_info(&idBuffer, Int32(idBuffer.count), &kindCode, &rate, &channels, &muted) != 0 else {
            return nil
        }
        let id = String(decoding: idBuffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard !id.isEmpty else { return nil }
        return MicrophoneInUse(key: key(of: id), kind: kind(ofWindowsKind: kindCode),
                               sampleRate: Double(rate), channels: Int(channels))
    }

    static func kind(ofWindowsKind code: Int32) -> FailureReportVoice.Microphone {
        switch code {
        case 1: .builtIn
        case 2: .bluetooth
        case 3: .usb
        default: .other
        }
    }
    #endif
}

/// How loud the person's voice arrives at each microphone, learned from the requests made with the shortcut, which need no
/// minimum. One number for each microphone, kept on this computer and sent nowhere.
public struct MicrophoneVoiceMemory: @unchecked Sendable {
    static let key = "Versailles.wake.voiceLevels"
    // UserDefaults is documented as thread-safe.
    private let defaults: UserDefaults
    private let microphone: @Sendable () -> String?

    public init() { self.init(defaults: .standard, microphone: { MicrophoneInUse.current()?.key }) }

    init(defaults: UserDefaults, microphone: @escaping @Sendable () -> String?) {
        self.defaults = defaults
        self.microphone = microphone
    }

    private var levels: [String: Double] { defaults.dictionary(forKey: Self.key) as? [String: Double] ?? [:] }

    public var level: Float? {
        guard let microphone = microphone(), let level = levels[microphone], level > 0, level <= 1 else { return nil }
        return Float(level)
    }

    /// The last requests count more than the old ones, and none decides alone.
    public func learn(_ heard: Float) {
        guard heard.isFinite, heard > 0, heard <= 1, let microphone = microphone() else { return }
        var levels = levels
        let known = levels[microphone] ?? Double(heard)
        levels[microphone] = known + 0.3 * (Double(heard) - known)
        defaults.set(levels, forKey: Self.key)
    }
}
