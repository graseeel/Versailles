import CWinNative
import Foundation
import Testing
import WinSDK
@testable import VersaillesWindows

@Suite(.serialized) struct WindowsTimeZoneTests {
    @Test func theWindowsKeyBecomesAnIanaZone() throws {
        let identifier = try #require(nativeString(versailles_win_time_zone_identifier()))
        #expect(TimeZone(identifier: identifier) != nil, "not an IANA zone: \(identifier)")
        var info = DYNAMIC_TIME_ZONE_INFORMATION()
        _ = GetDynamicTimeZoneInformation(&info)
        let key = String(decoding: withUnsafeBytes(of: &info.TimeZoneKeyName) { raw in
            raw.bindMemory(to: UInt16.self).prefix { $0 != 0 }
        }, as: UTF16.self)
        #expect(!key.isEmpty)
        #expect(identifier != key, "the Windows key was returned instead of an IANA identifier: \(identifier)")
    }

    @Test func adoptionChangesTheWholeProcessAndCanChangeAgain() throws {
        let original = ProcessInfo.processInfo.environment["TZ"]
        defer {
            if let original { _putenv_s("TZ", original) } else { _putenv_s("TZ", "") }
            _tzset()
            NSTimeZone.resetSystemTimeZone()
        }
        for identifier in ["America/Sao_Paulo", "Asia/Tokyo"] {
            _putenv_s("TZ", identifier)
            _tzset()
            NSTimeZone.resetSystemTimeZone()
            #expect(TimeZone.current.identifier == identifier)
            #expect(TimeZone.autoupdatingCurrent.identifier == identifier)
            #expect(Calendar.current.timeZone.identifier == identifier)
            #expect(Calendar.autoupdatingCurrent.timeZone.identifier == identifier)
        }
    }

    @Test func theShortTimePatternComesFromWindows() throws {
        let format = try #require(nativeString(versailles_win_short_time_format()))
        #expect(!format.isEmpty)
        var expected = [WCHAR](repeating: 0, count: 85)
        var locale = [WCHAR](repeating: 0, count: Int(LOCALE_NAME_MAX_LENGTH))
        let localeLength = locale.withUnsafeMutableBufferPointer { buffer in
            GetUserDefaultLocaleName(buffer.baseAddress, Int32(buffer.count))
        }
        #expect(localeLength > 1)
        let count = locale.withUnsafeBufferPointer { localeBuffer in
            expected.withUnsafeMutableBufferPointer { buffer in
                GetLocaleInfoEx(localeBuffer.baseAddress, LCTYPE(LOCALE_STIMEFORMAT), buffer.baseAddress, Int32(buffer.count))
            }
        }
        #expect(count > 1)
        #expect(format == String(decoding: expected.prefix(Int(count - 1)), as: UTF16.self))
    }
}
