import Foundation
import VersaillesCore
import WinSDK

extension Locale {
    /// See `windowsLanguages`.
    public static var preferredLanguages: [String] { windowsLanguages }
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
