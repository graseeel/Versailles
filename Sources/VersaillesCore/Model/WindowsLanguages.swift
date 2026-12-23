#if os(Windows)
import Foundation
import WinSDK

/// Foundation on Windows always answers "en-001" here, so a Portuguese app asked its questions in English. This is the
/// person's list, as on the Mac. Each module that reads it declares it again: its own comes before Foundation's.
extension Locale {
    public static var preferredLanguages: [String] { windowsLanguages }

    public static let windowsLanguages: [String] = {
        var count: ULONG = 0, size: ULONG = 0
        guard GetUserPreferredUILanguages(DWORD(MUI_LANGUAGE_NAME), &count, nil, &size), size > 0 else { return ["en"] }
        var names = [WCHAR](repeating: 0, count: Int(size))
        guard GetUserPreferredUILanguages(DWORD(MUI_LANGUAGE_NAME), &count, &names, &size) else { return ["en"] }
        return names.split(separator: 0).map { String(decoding: $0, as: UTF16.self) }
    }()
}
#endif
