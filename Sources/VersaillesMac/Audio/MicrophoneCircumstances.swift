import CoreAudio
import Foundation
import IOKit
import VersaillesRuntime

/// What the Mac can say about the microphone after it failed to open.
///
/// Read only on that failure path, never while idle: one I/O Registry property and two Core Audio properties, no
/// capture and no permission. Apple laptops disconnect the built-in microphone in hardware while the lid is
/// closed, and the audio engine then fails to start (OSStatus -10875 on 21/12/2026, with the default input still
/// listed as the built-in microphone and alive). When both facts hold, the pill names the cause and the way out;
/// otherwise it keeps the generic sentence. With the lid open, another process with its audio input running (Core
/// Audio's process objects) is named as the likely cause.
public struct MicrophoneCircumstances: Equatable, Sendable {
    /// The lid is closed. Nil when the Mac has no lid or the state could not be read.
    public var lidClosed: Bool?
    /// The default input device is built in (the laptop's own microphone). Nil when it could not be read.
    public var defaultInputIsBuiltIn: Bool?
    /// Another process (never this one) has its audio input running now. Nil when it could not be read.
    public var otherAppUsesInput: Bool?

    public init(lidClosed: Bool?, defaultInputIsBuiltIn: Bool?, otherAppUsesInput: Bool? = nil) {
        self.lidClosed = lidClosed
        self.defaultInputIsBuiltIn = defaultInputIsBuiltIn
        self.otherAppUsesInput = otherAppUsesInput
    }

    /// Nothing was read: the generic sentence.
    public static let unread = MicrophoneCircumstances(lidClosed: nil, defaultInputIsBuiltIn: nil)

    /// Another app holding the input is the likely cause: only when the lid is not the cause.
    public var otherAppMayHoldInput: Bool { !lidDisconnectsInput && otherAppUsesInput == true }

    /// The sentence the pill showed before this cause was known, kept for every other failure.
    public static var genericFailure: String { genericFailure(in: Locale.preferredLanguages) }

    static func genericFailure(in languages: [String]) -> String {
        appText("Não foi possível abrir o microfone.", "Couldn't open the microphone.", preferredLanguages: languages)
    }

    /// The closed lid is what keeps the microphone off.
    public var lidDisconnectsInput: Bool { lidClosed == true && defaultInputIsBuiltIn == true }

    /// Fixed words for the log: never a device name.
    public var logLine: String {
        "mic unavailable reason=\(lidDisconnectsInput ? "lidClosed" : otherAppMayHoldInput ? "otherApp" : "unknown") "
            + "lidClosed=\(Self.token(lidClosed)) builtIn=\(Self.token(defaultInputIsBuiltIn)) "
            + "otherApp=\(Self.token(otherAppUsesInput))"
    }

    /// What the pill says (two lines at most in the 350-point error pill, measured at 15-point semibold).
    public func message(preferredLanguages: [String] = Locale.preferredLanguages) -> String {
        if otherAppMayHoldInput {
            return SpokenMessages.isPortuguese(preferredLanguages)
                ? "Outro app pode estar usando o microfone."
                : "Another app may be using the microphone."
        }
        guard lidDisconnectsInput else { return Self.genericFailure(in: preferredLanguages) }
        return SpokenMessages.isPortuguese(preferredLanguages)
            ? "Microfone desligado com a tampa fechada. Toque no atalho para digitar."
            : "Microphone is off while the lid is closed. Tap the shortcut to type."
    }

    /// Reads both facts from the system now.
    public static func current() -> MicrophoneCircumstances {
        MicrophoneCircumstances(lidClosed: readLidClosed(), defaultInputIsBuiltIn: readDefaultInputIsBuiltIn(),
                                otherAppUsesInput: readOtherProcessRunsInput())
    }

    private static func token(_ value: Bool?) -> String {
        value.map { $0 ? "true" : "false" } ?? "unknown"
    }

    /// `AppleClamshellState` of the power management root domain. A Mac without a lid has no such property.
    private static func readLidClosed() -> Bool? {
        let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard root != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(root) }
        let value = IORegistryEntryCreateCFProperty(root, "AppleClamshellState" as CFString, kCFAllocatorDefault, 0)
        return value?.takeRetainedValue() as? Bool
    }

    /// Whether a process other than this one has audio input running, from Core Audio's process objects
    /// (`kAudioHardwarePropertyProcessObjectList`, `kAudioProcessPropertyIsRunningInput`). No device name and no
    /// process name is read.
    private static func readOtherProcessRunsInput() -> Bool? {
        guard #available(macOS 14.2, *) else { return nil }
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        var processes = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard !processes.isEmpty,
              AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr else { return nil }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        for process in processes.prefix(Int(size) / MemoryLayout<AudioObjectID>.size) {
            address.mSelector = kAudioProcessPropertyPID
            var pid: pid_t = 0
            var pidSize = UInt32(MemoryLayout<pid_t>.size)
            guard AudioObjectGetPropertyData(process, &address, 0, nil, &pidSize, &pid) == noErr,
                  pid != ownPID else { continue }
            address.mSelector = kAudioProcessPropertyIsRunningInput
            var running: UInt32 = 0
            var runningSize = UInt32(MemoryLayout<UInt32>.size)
            if AudioObjectGetPropertyData(process, &address, 0, nil, &runningSize, &running) == noErr, running != 0 {
                return true
            }
        }
        return false
    }

    /// The transport type of the default input device.
    private static func readDefaultInputIsBuiltIn() -> Bool? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        address.mSelector = kAudioDevicePropertyTransportType
        var transport: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &transport) == noErr else { return nil }
        return transport == kAudioDeviceTransportTypeBuiltIn
    }
}
