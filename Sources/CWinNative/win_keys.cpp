// The shortcut that calls the app, from its keys going down until they come up. See versailles_win_keys.h.
//
// The press is a hot key of Windows, which costs nothing while it waits. Windows has no word for the release: a low-level
// keyboard hook tells of it, and it is there only while the shortcut is held.

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "win_keys.h"
#include "versailles_win_native.h"

#include "utf8.h"
#include "versailles_win_keys.h"
#include "win_settings.h"
#include "win_ui.h"

#include <wtsapi32.h>

#include <future>
#include <memory>

#pragma comment(lib, "wtsapi32.lib")

namespace {

constexpr UINT WM_APP_SHORTCUT = WM_APP + 1;  // wParam: when it went down, lParam: WM_HOTKEY
constexpr UINT WM_APP_UNHOOK = WM_APP + 2;
constexpr UINT_PTR TIMER_LOOK = 1;
constexpr UINT LOOK_MS = 250;

struct Keys {
    versailles_win_keys_callback callback = nullptr;
    void* context = nullptr;
    HANDLE thread = nullptr;
    HANDLE ready = nullptr;
    HWND window = nullptr;
    // Of its thread only.
    HHOOK hook = nullptr;
    bool isFollowing = false;
};

thread_local Keys* t_keys = nullptr;

// When Windows stamped a key or a message, on the clock of what is heard. One of long ago is no stamp of this one.
uint64_t moment(DWORD stamp) {
    const DWORD age = GetTickCount() - stamp;
    const uint64_t now = versailles_win_host_time();
    return age < 1000 ? now - age * 1'000'000ull : now;
}

LRESULT CALLBACK keyProc(int code, WPARAM message, LPARAM data);

void follow(Keys& keys, bool follows) {
    if (follows == keys.isFollowing) return;
    keys.isFollowing = follows;
    if (follows) {
        SetTimer(keys.window, TIMER_LOOK, LOOK_MS, nullptr);
        if (!keys.hook) keys.hook = SetWindowsHookExW(WH_KEYBOARD_LL, keyProc, GetModuleHandleW(nullptr), 0);
    } else {
        KillTimer(keys.window, TIMER_LOOK);
        // Later: this may be running inside the hook.
        PostMessageW(keys.window, WM_APP_UNHOOK, 0, 0);
    }
}

int tell(Keys& keys, int event, UINT key, uintptr_t detail, uint64_t at) {
    const int answer = keys.callback(event, key, detail, at, keys.context);
    follow(keys, answer != 0);
    return answer;
}

LRESULT CALLBACK keyProc(int code, WPARAM message, LPARAM data) {
    if (code == HC_ACTION && t_keys && t_keys->isFollowing) {
        const auto* key = reinterpret_cast<const KBDLLHOOKSTRUCT*>(data);
        const bool isDown = message == WM_KEYDOWN || message == WM_SYSKEYDOWN;
        if (tell(*t_keys, isDown ? VERSAILLES_WIN_KEYS_DOWN : VERSAILLES_WIN_KEYS_UP, key->vkCode, key->dwExtraInfo, moment(key->time)) == 2) return 1;
    }
    return CallNextHookEx(nullptr, code, message, data);
}

LRESULT CALLBACK heldProc(HWND window, UINT message, WPARAM wParam, LPARAM lParam) {
    Keys* keys = t_keys;
    if (!keys) return DefWindowProcW(window, message, wParam, lParam);
    switch (message) {
    case WM_APP_SHORTCUT:
        // The ear first: a key that comes up while the press is being told waits for this thread.
        follow(*keys, true);
        // It may have come up before that, and nobody would tell.
        if (tell(*keys, VERSAILLES_WIN_KEYS_SHORTCUT, HIWORD(lParam), LOWORD(lParam) & 0xF, moment(static_cast<DWORD>(wParam))) != 0) {
            tell(*keys, VERSAILLES_WIN_KEYS_LOOK, 0, 0, versailles_win_host_time());
            return 1;
        }
        return 0;
    case WM_TIMER:
        if (keys->isFollowing) tell(*keys, VERSAILLES_WIN_KEYS_LOOK, 0, 0, versailles_win_host_time());
        return 0;
    case WM_APP_UNHOOK:
        if (!keys->isFollowing && keys->hook) {
            UnhookWindowsHookEx(keys->hook);
            keys->hook = nullptr;
        }
        return 0;
    case WM_DESTROY:
        if (keys->hook) UnhookWindowsHookEx(keys->hook);
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(window, message, wParam, lParam);
}

DWORD WINAPI keysThreadProc(LPVOID param) {
    auto* keys = static_cast<Keys*>(param);
    t_keys = keys;
    // While a key is held every other one of the computer waits for this thread.
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST);
    WNDCLASSEXW type{};
    type.cbSize = sizeof(type);
    type.lpfnWndProc = heldProc;
    type.hInstance = GetModuleHandleW(nullptr);
    type.lpszClassName = L"VersaillesHeldKey";
    RegisterClassExW(&type);
    keys->window = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, type.lpszClassName, L"", WS_POPUP, 0, 0, 0, 0,
                                   nullptr, nullptr, type.hInstance, nullptr);
    const bool hasWindow = keys->window != nullptr;
    SetEvent(keys->ready);
    MSG message;
    while (hasWindow && GetMessageW(&message, nullptr, 0, 0) > 0) DispatchMessageW(&message);
    t_keys = nullptr;
    return 0;
}

// Only the UI thread creates and joins the thread that follows a key. The latter never waits on the UI thread.
std::unique_ptr<Keys> held;

bool prepare(versailles_win_keys_callback callback, void* context) {
    if (held) return true;
    auto keys = std::make_unique<Keys>();
    keys->callback = callback;
    keys->context = context;
    keys->ready = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!keys->ready) return false;
    keys->thread = CreateThread(nullptr, 0, keysThreadProc, keys.get(), 0, nullptr);
    if (keys->thread) WaitForSingleObject(keys->ready, INFINITE);
    CloseHandle(keys->ready);
    if (!keys->thread) return false;
    if (!keys->window) {
        WaitForSingleObject(keys->thread, INFINITE);
        CloseHandle(keys->thread);
        return false;
    }
    held = std::move(keys);
    return true;
}

constexpr int HOTKEY_ID = 0x5653; // "VS"

HWND window = nullptr;
int hotkeyId = HOTKEY_ID;       // or the one after it: the next shortcut is registered before this one goes
UINT registeredHotkeyVk = 0;
UINT registeredHotkeyMods = 0;
std::wstring hotkeyName;

LRESULT CALLBACK keysProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    switch (msg) {
    case WM_HOTKEY:
        if (settings::tookHotkey(LOWORD(lParam) & 0xF, HIWORD(lParam))) return 0;
        if (held && SendMessageW(held->window, WM_APP_SHORTCUT, GetMessageTime(), lParam)) return 0;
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
    if (held) {
        PostMessageW(held->window, WM_CLOSE, 0, 0);
        WaitForSingleObject(held->thread, INFINITE);
        CloseHandle(held->thread);
        held.reset();
    }
    if (window) DestroyWindow(window);
    window = nullptr;
    hotkeyId = HOTKEY_ID;
    registeredHotkeyVk = registeredHotkeyMods = 0;
    hotkeyName.clear();
}

const std::wstring& name() { return hotkeyName; }

} // namespace keys

extern "C" {

int versailles_win_ui_set_hotkey(void* handle, unsigned int modifiers, unsigned int vk, const char* name_utf8,
                                versailles_win_keys_callback callback, void* context) {
    if (!handle || !window || !vk || !callback) return 0;
    auto answer = std::make_shared<std::promise<int>>();
    auto done = answer->get_future();
    ui::post(handle, [modifiers, vk, name = wideFromUtf8(name_utf8 ? name_utf8 : ""), answer, callback, context] {
        if (!prepare(callback, context)) return answer->set_value(0);
        if (vk != registeredHotkeyVk || modifiers != registeredHotkeyMods) {
            const int next = hotkeyId == HOTKEY_ID ? HOTKEY_ID + 1 : HOTKEY_ID;
            if (!RegisterHotKey(window, next, modifiers | MOD_NOREPEAT, vk)) return answer->set_value(0);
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
