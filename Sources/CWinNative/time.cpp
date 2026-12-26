// time.cpp - The Windows time zone by its stable key, never by its translated display name.

#include "versailles_win_native.h"
#include "utf8.h"

#include <windows.h>

#include <_foundation_unicode/ucal.h>

#include <cstdlib>
#include <cstring>
#include <ctime>
#include <memory>
#include <string>
#include <vector>

namespace {

char* copy(const std::string& text) {
    if (text.empty()) return nullptr;
    char* out = static_cast<char*>(std::malloc(text.size() + 1));
    if (out) std::memcpy(out, text.c_str(), text.size() + 1);
    return out;
}

std::wstring windowsZoneKey() {
    DYNAMIC_TIME_ZONE_INFORMATION info{};
    if (GetDynamicTimeZoneInformation(&info) == TIME_ZONE_ID_INVALID) return {};
    return std::wstring(info.TimeZoneKeyName);
}

std::string windowsRegion() {
    wchar_t name[LOCALE_NAME_MAX_LENGTH]{};
    if (GetUserDefaultLocaleName(name, ARRAYSIZE(name)) <= 0) return {};
    const std::wstring locale(name);
    const size_t dash = locale.find_last_of(L'-');
    if (dash == std::wstring::npos || dash + 3 > locale.size()) return {};
    const std::string code = utf8FromWide(locale.substr(dash + 1, 2));
    return code.size() == 2 ? code : std::string();
}

} // namespace

extern "C" {

char* versailles_win_time_zone_identifier(void) {
    const std::wstring key = windowsZoneKey();
    if (key.empty()) return nullptr;
    UErrorCode status = U_ZERO_ERROR;
    std::vector<UChar> identifier(256);
    const std::string region = windowsRegion();
    const int32_t length = ucal_getTimeZoneIDForWindowsID(
        reinterpret_cast<const UChar*>(key.c_str()), static_cast<int32_t>(key.size()), region.empty() ? nullptr : region.c_str(),
        identifier.data(), static_cast<int32_t>(identifier.size()), &status);
    if (U_FAILURE(status) || length <= 0 || length >= static_cast<int32_t>(identifier.size())) return nullptr;
    return copy(utf8FromWide(std::wstring(reinterpret_cast<const wchar_t*>(identifier.data()), static_cast<size_t>(length))));
}

char* versailles_win_short_time_format(void) {
    wchar_t format[85]{};
    const int length = GetLocaleInfoEx(LOCALE_NAME_USER_DEFAULT, LOCALE_STIMEFORMAT, format, ARRAYSIZE(format));
    return length > 1 ? copy(utf8FromWide(std::wstring(format, static_cast<size_t>(length - 1)))) : nullptr;
}

void versailles_win_adopt_time_zone(void) {
    const std::unique_ptr<char, decltype(&versailles_win_free)> identifier(
        versailles_win_time_zone_identifier(), &versailles_win_free);
    if (!identifier) return;
    _putenv_s("TZ", identifier.get());
    _tzset();
}

} // extern "C"
