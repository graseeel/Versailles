import Foundation
import WinSDK
import CWinNative
import VersaillesCore
import VersaillesPlatform

/// Reports Windows permission state. Screen capture, accessibility,
/// input monitoring and speech recognition are gated by the process token
/// (UIA/SendInput/WASAPI need no consent prompt on desktop Windows), so
/// they report `.granted`; the microphone additionally honors the
/// CapabilityAccessManager consent registry value.
public struct WindowsPermissionsProvider: PermissionsProvider, Sendable {
    /// Opens a `ms-settings:` URI; injectable for tests.
    public typealias SettingsURLOpener = @Sendable (String) throws -> Void
    /// Reads `"Value"` from a ConsentStore subkey path (e.g. `"microphone"` or `"microphone\\NonPackaged"`).
    typealias ConsentReader = @Sendable (_ subkey: String) -> String?

    private let urlOpener: SettingsURLOpener
    private let consentReader: ConsentReader?
    private let hasMicrophone: @Sendable () -> Bool

    public init(urlOpener: SettingsURLOpener? = nil, hasMicrophone: @escaping @Sendable () -> Bool = { versailles_win_has_microphone() != 0 }) {
        self.urlOpener = urlOpener ?? Self.shellExecuteSettings
        self.consentReader = nil
        self.hasMicrophone = hasMicrophone
    }

    init(
        urlOpener: SettingsURLOpener? = nil,
        consentReader: @escaping ConsentReader,
        hasMicrophone: @escaping @Sendable () -> Bool
    ) {
        self.urlOpener = urlOpener ?? Self.shellExecuteSettings
        self.consentReader = consentReader
        self.hasMicrophone = hasMicrophone
    }

    private static func shellExecuteSettings(_ uri: String) throws {
        var wide = wideString(uri)
        let result = wide.withUnsafeMutableBufferPointer { buffer in
            ShellExecuteW(nil, nil, buffer.baseAddress, nil, nil, Int32(SW_SHOWNORMAL))
        }
        guard let result, Int(bitPattern: UnsafeRawPointer(result)) > 32 else {
            throw VersaillesError.system(operation: "permissions.openSettings", code: lastWin32Error())
        }
    }

    public func status(_ permission: Permission) async -> PermissionStatus {
        switch permission {
        case .accessibility, .screenRecording, .inputMonitoring, .speechRecognition:
            return .granted
        case .microphone:
            if microphoneConsentDenied() { return .denied }
            return hasMicrophone() ? .granted : .unknown
        }
    }

    public func request(_ permission: Permission) async -> PermissionStatus {
        await status(permission)
    }

    public func openSystemSettings(for permission: Permission) async {
        try? urlOpener(Self.settingsURI(for: permission))
    }

    /// Where the microphones are, to choose one or to see that there is none.
    public func openSoundSettings() { try? urlOpener("ms-settings:sound") }

    /// The `ms-settings:` deep link for each permission's Settings pane.
    public static func settingsURI(for permission: Permission) -> String {
        switch permission {
        case .microphone: return "ms-settings:privacy-microphone"
        case .speechRecognition: return "ms-settings:privacy-speech"
        case .accessibility: return "ms-settings:easeofaccess"
        case .screenRecording: return "ms-settings:display"
        case .inputMonitoring: return "ms-settings:privacy-general"
        }
    }

    /// True when Windows privacy settings deny microphone access either globally or for desktop (`NonPackaged`) apps.
    public static func isMicrophoneConsentDenied() -> Bool {
        isDenied { consentStoreValue(root: $0, name: $1, valueName: "Value") }
    }

    /// Whether the wake listening may open the microphone: consent given, and a device there. Never asks.
    static func microphoneMayOpen(
        denied: Bool? = nil,
        hasMicrophone: Bool = versailles_win_has_microphone() != 0
    ) -> Bool {
        !((denied ?? isMicrophoneConsentDenied()) || !hasMicrophone)
    }

    /// Both the top-level `microphone` toggle and the desktop-apps `microphone\NonPackaged` toggle block Win32 apps.
    private func microphoneConsentDenied() -> Bool {
        if let consentReader {
            return Self.isConsentDenied(reading: consentReader)
        }
        return Self.isDenied { Self.consentStoreValue(root: $0, name: $1, valueName: "Value") }
    }

    /// One switch is for every program and, below it, one for the programs of the desktop, as this one: either blocks it, for the person
    /// or for the whole computer.
    static func isDenied(_ value: (_ root: HKEY, _ name: String) -> String?) -> Bool {
        [HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE].contains { root in
            ["microphone", "microphone\\NonPackaged"].contains { value(root, $0)?.caseInsensitiveCompare("Deny") == .orderedSame }
        }
    }

    private static func isConsentDenied(reading read: ConsentReader) -> Bool {
        for subkey in ["microphone", "microphone\\NonPackaged"] {
            if let value = read(subkey), value.caseInsensitiveCompare("Deny") == .orderedSame {
                return true
            }
        }
        return false
    }

    private static func consentStoreValue(root: HKEY, name: String, valueName: String) -> String? {
        let subkey = wideString("SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\CapabilityAccessManager\\ConsentStore\\\(name)")
        let value = wideString(valueName)
        var data = [WCHAR](repeating: 0, count: 64)
        var byteCount = DWORD(data.count * MemoryLayout<WCHAR>.size)
        var type: DWORD = 0
        let status = subkey.withUnsafeBufferPointer { subkeyBuffer in
            value.withUnsafeBufferPointer { valueBuffer in
                data.withUnsafeMutableBufferPointer { dataBuffer in
                    RegGetValueW(
                        root,
                        subkeyBuffer.baseAddress,
                        valueBuffer.baseAddress,
                        DWORD(RRF_RT_REG_SZ),
                        &type,
                        dataBuffer.baseAddress,
                        &byteCount
                    )
                }
            }
        }
        guard status == ERROR_SUCCESS, byteCount > MemoryLayout<WCHAR>.size else { return nil }
        let charCount = min(Int(byteCount) / MemoryLayout<WCHAR>.size, data.count)
        var scalars = String.UnicodeScalarView()
        for unit in data[..<charCount] where unit != 0 {
            if let scalar = UnicodeScalar(UInt32(unit)) {
                scalars.append(scalar)
            }
        }
        return String(scalars)
    }
}
