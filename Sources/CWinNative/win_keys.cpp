// win_keys.cpp - The shortcut that calls the app from anywhere, and whether somebody is at the computer, with a hidden
// window of their own.

#include "win_keys.h"

#include "utf8.h"
#include "versailles_win_keys.h"
#include "win_settings.h"
#include "win_ui.h"

#include <wtsapi32.h>

#include <future>
#include <memory>

#pragma comment(lib, "wtsapi32.lib")

namespace {

constexpr int HOTKEY_ID = 0x565349; // "VSI"

HWND window = nullptr;
int hotkeyId = HOTKEY_ID;       // or the one after it: the next shortcut is registered before this one goes
UINT registeredHotkeyVk = 0;
UINT registeredHotkeyMods = 0;
std::wstring hotkeyName;

LRESULT CALLBACK keysProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    switch (msg) {
    case WM_HOTKEY:
        if (settings::tookHotkey(LOWORD(lParam), HIWORD(lParam))) return 0;
        // As on the Mac, the shortcut also closes what it opened.
        if (!ui::closeBar()) ui::fire(4);
        return 0;
    case WM_WTSSESSION_CHANGE:
        if (wParam == WTS_SESSION_LOCK || wParam == WTS_CONSOLE_DISCONNECT || wParam == WTS_REMOTE_DISCONNECT) {
            ui::fire(15);
        }
        return 0;
    case WM_POWERBROADCAST:
        if (wParam == PBT_APMSUSPEND) ui::fire(15);
        return TRUE;
    case WM_DESTROY:
        WTSUnRegisterSessionNotification(hwnd);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

} // namespace

namespace keys {

void start() {
    window = ui::hiddenWindow(L"VersaillesKeys", keysProc);
    // Windows says when the session is locked: nothing runs while it waits.
    WTSRegisterSessionNotification(window, NOTIFY_FOR_THIS_SESSION);
}

void stop() {
    if (registeredHotkeyVk) UnregisterHotKey(window, hotkeyId);
    if (window) DestroyWindow(window);
    window = nullptr;
    hotkeyId = HOTKEY_ID;
    registeredHotkeyVk = registeredHotkeyMods = 0;
    hotkeyName.clear();
}

const std::wstring& name() { return hotkeyName; }

} // namespace keys

extern "C" {

int versailles_win_ui_set_hotkey(void* handle, unsigned int modifiers, unsigned int vk, const char* name_utf8) {
    if (!handle || !window || !vk) return 0;
    auto answer = std::make_shared<std::promise<int>>();
    auto done = answer->get_future();
    ui::post(handle, [modifiers, vk, name = wideFromUtf8(name_utf8 ? name_utf8 : ""), answer] {
        if (vk != registeredHotkeyVk || modifiers != registeredHotkeyMods) {
            const int next = hotkeyId == HOTKEY_ID ? HOTKEY_ID + 1 : HOTKEY_ID;
            if (!RegisterHotKey(window, next, modifiers, vk)) return answer->set_value(0);
            if (registeredHotkeyVk) UnregisterHotKey(window, hotkeyId);
            hotkeyId = next;
            registeredHotkeyMods = modifiers;
            registeredHotkeyVk = vk;
        }
        hotkeyName = name;
        ui::redrawBar();
        answer->set_value(1);
    });
    return done.wait_for(std::chrono::seconds(3)) == std::future_status::ready ? done.get() : 0;
}

} // extern "C"
