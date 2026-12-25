#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <wtsapi32.h>

#include "versailles_win_screen.h"

extern "C" int versailles_win_is_locked(void) {
    LPWSTR answer = nullptr;
    DWORD size = 0;
    if (!WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, WTS_CURRENT_SESSION, WTSSessionInfoEx, &answer, &size)) return 0;
    const auto* info = reinterpret_cast<const WTSINFOEXW*>(answer);
    const bool locked = size >= sizeof(WTSINFOEXW) && info->Level == 1 &&
        info->Data.WTSInfoExLevel1.SessionFlags == WTS_SESSIONSTATE_LOCK;
    WTSFreeMemory(answer);
    return locked ? 1 : 0;
}
