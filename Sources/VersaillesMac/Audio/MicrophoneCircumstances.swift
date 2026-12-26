#if canImport(CoreAudio)
import CoreAudio
import IOKit
#elseif os(Windows)
import CWinNative
#endif
import Foundation
import VersaillesCore
import VersaillesRuntime

/// What the system can say about the microphone after it failed to open.
///
/// Read only on that failure path, never while idle. On Apple laptops the built-in microphone disconnects in
/// hardware while the lid is closed; on Windows, privacy consent, missing device, exclusive use, or mute can
/// prevent opening. When a specific cause holds, the pill names it and the way out in plain words; otherwise
/// it keeps the generic sentence.
public struct MicrophoneCircumstances: Equatable, Sendable {
    /// The lid is closed. Nil when the computer has no lid or the state could not be read.
    public var lidClosed: Bool?
    /// The default input device is built in (the laptop's own microphone). Nil when it could not be read.
    public var defaultInputIsBuiltIn: Bool?
    /// Another process (never this one) has its audio input running now. Nil when it could not be read.
    public var otherAppUsesInput: Bool?
    /// System privacy settings block microphone access (`E_ACCESSDENIED` or Windows ConsentStore Deny).
    public var accessDenied: Bool?
    /// No capture endpoint is connected or available.
    public var noMicrophone: Bool?
    /// Another application holds the microphone in exclusive mode (`AUDCLNT_E_DEVICE_IN_USE`).
    public var deviceInUse: Bool?
    /// The default microphone is muted in the system mixer.
    public var muted: Bool?

    public init(
        lidClosed: Bool?,
        defaultInputIsBuiltIn: Bool?,
        otherAppUsesInput: Bool? = nil,
        accessDenied: Bool? = nil,
        noMicrophone: Bool? = nil,
        deviceInUse: Bool? = nil,
        muted: Bool? = nil
    ) {
        self.lidClosed = lidClosed
        self.defaultInputIsBuiltIn = defaultInputIsBuiltIn
        self.otherAppUsesInput = otherAppUsesInput
        self.accessDenied = accessDenied
        self.noMicrophone = noMicrophone
        self.deviceInUse = deviceInUse
        self.muted = muted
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
        let reason: String
        if accessDenied == true { reason = "accessDenied" }
        else if noMicrophone == true { reason = "noMicrophone" }
        else if deviceInUse == true { reason = "deviceInUse" }
        else if muted == true { reason = "muted" }
        else if lidDisconnectsInput { reason = "lidClosed" }
        else if otherAppMayHoldInput { reason = "otherApp" }
        else { reason = "unknown" }
        return "mic unavailable reason=\(reason) "
            + "lidClosed=\(Self.token(lidClosed)) builtIn=\(Self.token(defaultInputIsBuiltIn)) "
            + "otherApp=\(Self.token(otherAppUsesInput))"
    }

    /// What the pill says (two lines at most in the 350-point error pill, measured at 15-point semibold).
    public func message(preferredLanguages: [String] = Locale.preferredLanguages,
                        on system: HostSystem = .current) -> String {
        let portuguese = SpokenMessages.isPortuguese(preferredLanguages)
        if accessDenied == true {
            return VoiceProblem.permissionMissing(.microphone).message(preferredLanguages: preferredLanguages, on: system)
        }
        if noMicrophone == true {
            return portuguese
                ? "Nenhum microfone encontrado. Conecte um microfone ou toque no atalho para digitar."
                : "No microphone found. Connect a microphone or tap the shortcut to type."
        }
        if deviceInUse == true {
            return portuguese
                ? "Outro app está usando o microfone em modo exclusivo."
                : "Another app is using the microphone in exclusive mode."
        }
        if muted == true {
            return portuguese
                ? "O microfone está no mudo. Ative o microfone no sistema."
                : "The microphone is muted. Unmute it in system settings."
        }
        if otherAppMayHoldInput {
            return portuguese
                ? "Outro app pode estar usando o microfone."
                : "Another app may be using the microphone."
        }
        guard lidDisconnectsInput else { return Self.genericFailure(in: preferredLanguages) }
        return portuguese
            ? "Microfone desligado com a tampa fechada. Toque no atalho para digitar."
            : "Microphone is off while the lid is closed. Tap the shortcut to type."
    }

    private static func token(_ value: Bool?) -> String {
        value.map { $0 ? "true" : "false" } ?? "unknown"
    }

    #if canImport(CoreAudio)
    /// Reads both facts from the system now.
    public static func current() -> MicrophoneCircumstances {
        MicrophoneCircumstances(lidClosed: readLidClosed(), defaultInputIsBuiltIn: readDefaultInputIsBuiltIn(),
                                otherAppUsesInput: readOtherProcessRunsInput())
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
    #elseif os(Windows)
    public static func current() -> MicrophoneCircumstances {
        current(errorCode: Int32(VERSAILLES_WIN_AUDIO_ERR_NONE),
                permissionsDenied: WindowsPermissionsProvider.isMicrophoneConsentDenied())
    }

    public static func current(errorCode: Int32, permissionsDenied: Bool) -> MicrophoneCircumstances {
        var kind: Int32 = 0
        var muted: Int32 = 0
        let hasMic = versailles_win_default_microphone_info(nil, 0, &kind, nil, nil, &muted) != 0
        let rawLid = versailles_win_lid_closed()
        let lidClosed: Bool? = rawLid < 0 ? nil : (rawLid != 0)
        let denied = permissionsDenied || errorCode == Int32(VERSAILLES_WIN_AUDIO_ERR_ACCESS_DENIED)
        let missing = !denied && (!hasMic || errorCode == Int32(VERSAILLES_WIN_AUDIO_ERR_NO_DEVICE))
        let inUse = errorCode == Int32(VERSAILLES_WIN_AUDIO_ERR_IN_USE)
        return MicrophoneCircumstances(
            lidClosed: lidClosed,
            defaultInputIsBuiltIn: hasMic ? (kind == 1) : nil,
            otherAppUsesInput: CoreAudioPlaybackProbe.anotherProcessUsesInput(),
            accessDenied: denied ? true : nil,
            noMicrophone: missing ? true : nil,
            deviceInUse: inUse ? true : nil,
            muted: hasMic && muted != 0 ? true : nil
        )
    }
    #endif
}
