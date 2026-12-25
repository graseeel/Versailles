import CWinNative
import Foundation
import VersaillesCore
import WinSDK

extension Locale {
    /// See `windowsLanguages`.
    public static var preferredLanguages: [String] { windowsLanguages }
}

/// The person's list in Windows' settings, with the languages Windows itself is not shown in.
func personLanguages() -> [String] {
    var names = [WCHAR](repeating: 0, count: 1024)
    var size = DWORD(names.count * MemoryLayout<WCHAR>.size)
    guard RegGetValueW(HKEY_CURRENT_USER, wideString("Control Panel\\International\\User Profile"), wideString("Languages"),
                       DWORD(RRF_RT_REG_MULTI_SZ), nil, &names, &size) == ERROR_SUCCESS else { return [] }
    return names.split(separator: 0).map { String(decoding: $0, as: UTF16.self) }
}

/// Gives the portable modules the person's language list. Call it before anything else in the program.
public func adoptWindowsLanguages() {
    var count: ULONG = 0, size: ULONG = 0
    guard GetUserPreferredUILanguages(DWORD(MUI_LANGUAGE_NAME), &count, nil, &size), size > 0 else { return }
    var names = [WCHAR](repeating: 0, count: Int(size))
    guard GetUserPreferredUILanguages(DWORD(MUI_LANGUAGE_NAME), &count, &names, &size) else { return }
    let languages = names.split(separator: 0).map { String(decoding: $0, as: UTF16.self) }
    if !languages.isEmpty { Locale.windowsLanguages = languages }
}

/// The zone is the Windows key, not its translated name. The C runtime and Foundation start with it before any date is read.
public func adoptWindowsTimeZone() {
    versailles_win_adopt_time_zone()
    NSTimeZone.resetSystemTimeZone()
}
