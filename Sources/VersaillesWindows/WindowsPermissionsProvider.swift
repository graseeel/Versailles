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

    private let urlOpener: SettingsURLOpener

    public init(urlOpener: SettingsURLOpener? = nil) {
        self.urlOpener = urlOpener ?? Self.shellExecuteSettings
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
            return versailles_win_has_microphone() != 0 ? .granted : .unknown
        }
    }

    public func request(_ permission: Permission) async -> PermissionStatus {
        await status(permission)
    }

    public func openSystemSettings(for permission: Permission) async {
        try? urlOpener(Self.settingsURI(for: permission))
    }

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

    /// The CapabilityAccessManager consent store records "Deny" for a
    /// blocked microphone; an absent value means consent was never asked.
    private func microphoneConsentDenied() -> Bool {
        for root in [HKEY_CURRENT_USER, HKEY_LOCAL_MACHINE] {
            if let value = consentStoreValue(root: root, name: "microphone", valueName: "Value"),
               value.caseInsensitiveCompare("Deny") == .orderedSame {
                return true
            }
        }
        return false
    }

    private func consentStoreValue(root: HKEY, name: String, valueName: String) -> String? {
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
