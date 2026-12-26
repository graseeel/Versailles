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

#include <atomic>
#include <cstring>
#include <future>
#include <memory>
#include <mutex>

#pragma comment(lib, "wtsapi32.lib")

namespace {

// GUID_CONSOLE_DISPLAY_STATE and GUID_LIDSWITCH_STATE_CHANGE (defined locally so no extra SDK lib is needed).
const GUID kDisplayState = {0x6FE69556, 0x704A, 0x47A0, {0x8F, 0x24, 0xC2, 0x8D, 0x93, 0x6F, 0xDA, 0x47}};
const GUID kLidSwitch = {0xBA3E0F4D, 0xB817, 0x4094, {0xA2, 0xD1, 0xD5, 0x63, 0x79, 0xE6, 0xA0, 0xF3}};

std::mutex presenceMutex;
versailles_win_presence_callback presenceCallback = nullptr;
void* presenceContext = nullptr;
std::atomic<int> lidState{-1}; // -1 unknown, 0 open, 1 closed

void notifyPresence(int signal) {
    std::lock_guard<std::mutex> lock(presenceMutex);
    if (presenceCallback) presenceCallback(signal, presenceContext);
}

constexpr UINT WM_APP_SHORTCUT = WM_APP + 1;  // wParam: when it went down, lParam: WM_HOTKEY
constexpr UINT WM_APP_UNHOOK = WM_APP + 2;
constexpr UINT WM_APP_MODE = WM_APP + 3;      // wParam: modifier chord, lParam: physical mask
constexpr UINT WM_APP_ACCEPTED = WM_APP + 4;  // lParam: accepted callback, wParam: its context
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
    bool hookInstalled = false;
    bool isModifierChord = false;
    unsigned int physicalModifiers = 0;
    // Of those, the ones the agent let go to act: Windows has them up, and only the person's hand knows.
    unsigned int letGoByAgent = 0;
    unsigned int chordTarget = 0;
};

thread_local Keys* t_keys = nullptr;

// When Windows stamped a key or a message, on the clock of what is heard. One of long ago is no stamp of this one.
uint64_t moment(DWORD stamp) {
    const DWORD age = GetTickCount() - stamp;
    const uint64_t now = versailles_win_host_time();
    return age < 1000 ? now - age * 1'000'000ull : now;
}

LRESULT CALLBACK keyProc(int code, WPARAM message, LPARAM data);
void selectModeOnKeysThread(Keys& keys, bool modifierChord, unsigned int chordMask);

unsigned int normalizedModifier(const KBDLLHOOKSTRUCT& key) {
    UINT scan = key.scanCode | ((key.flags & LLKHF_EXTENDED) ? 0xE000 : 0);
    UINT vk = key.vkCode;
    if (vk == VK_SHIFT || vk == VK_CONTROL || vk == VK_MENU) {
        const UINT distinct = MapVirtualKeyW(scan, MAPVK_VSC_TO_VK_EX);
        if (distinct) vk = distinct;
    }
    switch (vk) {
    case VK_LCONTROL: return 1 << 0;
    case VK_RCONTROL: return 1 << 1;
    case VK_LMENU: return 1 << 2;
    case VK_RMENU: return 1 << 3;
    case VK_LSHIFT: return 1 << 4;
    case VK_RSHIFT: return 1 << 5;
    case VK_LWIN: return 1 << 6;
    case VK_RWIN: return 1 << 7;
    default: return 0;
    }
}

unsigned int normalizedKey(const KBDLLHOOKSTRUCT& key) {
    if (normalizedModifier(key)) {
        UINT scan = key.scanCode | ((key.flags & LLKHF_EXTENDED) ? 0xE000 : 0);
        if (key.vkCode == VK_SHIFT || key.vkCode == VK_CONTROL || key.vkCode == VK_MENU) {
            const UINT distinct = MapVirtualKeyW(scan, MAPVK_VSC_TO_VK_EX);
            if (distinct) return distinct;
        }
    }
    return key.vkCode;
}

void follow(Keys& keys, bool follows) {
    if (follows == keys.isFollowing) return;
    keys.isFollowing = follows;
    if (follows) SetTimer(keys.window, TIMER_LOOK, LOOK_MS, nullptr);
    else KillTimer(keys.window, TIMER_LOOK);
    const bool needsHook = follows || keys.isModifierChord;
    if (needsHook == keys.hookInstalled) return;
    keys.hookInstalled = needsHook;
    if (needsHook) {
        if (!keys.hook) keys.hook = SetWindowsHookExW(WH_KEYBOARD_LL, keyProc, GetModuleHandleW(nullptr), 0);
        keys.hookInstalled = keys.hook != nullptr;
    } else {
        // Later: this may be running inside the hook.
        PostMessageW(keys.window, WM_APP_UNHOOK, 0, 0);
    }
}

int tell(Keys& keys, int event, UINT key, uintptr_t detail, uint64_t at) {
    const int answer = keys.callback(event, key, detail, at, keys.context);
    follow(keys, answer != 0);
    return answer;
}

// What this thread was told of the modifiers. A release told to nobody leaves it wrong, so whoever hears it asks Windows too.
uintptr_t chordDetail(const Keys& keys) { return keys.physicalModifiers | keys.letGoByAgent << 8; }

LRESULT CALLBACK keyProc(int code, WPARAM message, LPARAM data) {
    if (code == HC_ACTION && t_keys) {
        const auto* key = reinterpret_cast<const KBDLLHOOKSTRUCT*>(data);
        const bool isDown = message == WM_KEYDOWN || message == WM_SYSKEYDOWN;
        if (t_keys->isModifierChord) {
            const unsigned int modifier = normalizedModifier(*key);
            if (key->dwExtraInfo == VERSAILLES_WIN_AGENT_TAG || (key->flags & LLKHF_INJECTED)) {
                if (key->dwExtraInfo == VERSAILLES_WIN_AGENT_TAG) {
                    if (isDown) t_keys->letGoByAgent &= ~modifier;
                    else t_keys->letGoByAgent |= modifier & t_keys->physicalModifiers;
                }
                return CallNextHookEx(nullptr, code, message, data);
            }
            if (modifier) {
                t_keys->letGoByAgent &= ~modifier;
                if (isDown) t_keys->physicalModifiers |= modifier;
                else t_keys->physicalModifiers &= ~modifier;
                const int answer = tell(*t_keys, VERSAILLES_WIN_KEYS_MODIFIER, normalizedKey(*key), chordDetail(*t_keys), moment(key->time));
                if (answer == 2) return 1;
                return CallNextHookEx(nullptr, code, message, data);
            }
        }
        if (t_keys->isFollowing || t_keys->isModifierChord) {
            if (tell(*t_keys, isDown ? VERSAILLES_WIN_KEYS_DOWN : VERSAILLES_WIN_KEYS_UP,
                     normalizedKey(*key), key->dwExtraInfo, moment(key->time)) == 2) return 1;
        }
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
        if (keys->isFollowing) {
            tell(*keys, VERSAILLES_WIN_KEYS_LOOK, 0, keys->isModifierChord ? chordDetail(*keys) : 0, versailles_win_host_time());
        }
        return 0;
    case WM_APP_UNHOOK:
        if (!keys->hookInstalled && keys->hook) {
            UnhookWindowsHookEx(keys->hook);
            keys->hook = nullptr;
        }
        return 0;
    case WM_APP_MODE:
        selectModeOnKeysThread(*keys, wParam != 0, static_cast<unsigned int>(lParam));
        return 0;
    case WM_APP_ACCEPTED:
        if (lParam) {
            const auto accepted = reinterpret_cast<versailles_win_shortcut_accepted_callback>(lParam);
            accepted(reinterpret_cast<void*>(wParam));
        }
        return 0;
    case WM_DESTROY:
        if (keys->hook) UnhookWindowsHookEx(keys->hook);
        keys->hookInstalled = false;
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

void selectMode(bool modifierChord, unsigned int chordMask) {
    if (!held) return;
    SendMessageW(held->window, WM_APP_MODE, modifierChord ? 1 : 0, chordMask);
}

void accepted(versailles_win_shortcut_accepted_callback callback, void* context) {
    if (!held || !callback) return;
    SendMessageW(held->window, WM_APP_ACCEPTED, reinterpret_cast<WPARAM>(context), reinterpret_cast<LPARAM>(callback));
}

void selectModeOnKeysThread(Keys& keys, bool modifierChord, unsigned int chordMask) {
    keys.isModifierChord = modifierChord;
    keys.chordTarget = chordMask;
    keys.physicalModifiers = keys.letGoByAgent = 0;
    keys.isFollowing = false;
    KillTimer(keys.window, TIMER_LOOK);
    const bool needsHook = modifierChord;
    if (needsHook == keys.hookInstalled) return;
    keys.hookInstalled = needsHook;
    if (needsHook) {
        if (!keys.hook) keys.hook = SetWindowsHookExW(WH_KEYBOARD_LL, keyProc, GetModuleHandleW(nullptr), 0);
        keys.hookInstalled = keys.hook != nullptr;
    } else {
        PostMessageW(keys.window, WM_APP_UNHOOK, 0, 0);
    }
}

constexpr int HOTKEY_ID = 0x5653; // "VS"

HWND window = nullptr;
HPOWERNOTIFY displayNotify = nullptr;
HPOWERNOTIFY lidNotify = nullptr;
int hotkeyId = HOTKEY_ID;       // or the one after it: the next shortcut is registered before this one goes
UINT registeredHotkeyVk = 0;
UINT registeredHotkeyMods = 0;
UINT registeredChordMask = 0;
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
        switch (wParam) {
        case WTS_SESSION_LOCK:
            notifyPresence(VERSAILLES_WIN_PRESENCE_LOCKED);
            ui::fire(15);
            break;
        case WTS_SESSION_UNLOCK:
            notifyPresence(VERSAILLES_WIN_PRESENCE_UNLOCKED);
            ui::fire(20);
            break;
        case WTS_CONSOLE_DISCONNECT:
        case WTS_REMOTE_DISCONNECT:
            notifyPresence(VERSAILLES_WIN_PRESENCE_SESSION_RESIGNED);
            ui::fire(15);
            break;
        case WTS_CONSOLE_CONNECT:
        case WTS_REMOTE_CONNECT:
            notifyPresence(VERSAILLES_WIN_PRESENCE_SESSION_ACTIVATED);
            ui::fire(20);
            break;
        default:
            break;
        }
        return 0;
    case WM_POWERBROADCAST:
        if (wParam == PBT_APMSUSPEND) {
            notifyPresence(VERSAILLES_WIN_PRESENCE_WILL_SLEEP);
            ui::fire(15);
            return TRUE;
        }
        if (wParam == PBT_APMRESUMEAUTOMATIC || wParam == PBT_APMRESUMESUSPEND) {
            notifyPresence(VERSAILLES_WIN_PRESENCE_DID_WAKE);
            return TRUE;
        }
        if (wParam == PBT_POWERSETTINGCHANGE && lParam) {
            const auto* setting = reinterpret_cast<const POWERBROADCAST_SETTING*>(lParam);
            if (setting->DataLength >= sizeof(DWORD)) {
                DWORD value = 0;
                std::memcpy(&value, setting->Data, sizeof(DWORD));
                if (IsEqualGUID(setting->PowerSetting, kDisplayState)) {
                    notifyPresence(value == 0 ? VERSAILLES_WIN_PRESENCE_DISPLAY_OFF : VERSAILLES_WIN_PRESENCE_DISPLAY_ON);
                } else if (IsEqualGUID(setting->PowerSetting, kLidSwitch)) {
                    lidState.store(value == 0 ? 1 : 0, std::memory_order_relaxed);
                }
            }
            return TRUE;
        }
        return TRUE;
    case WM_DESTROY:
        if (displayNotify) {
            UnregisterPowerSettingNotification(displayNotify);
            displayNotify = nullptr;
        }
        if (lidNotify) {
            UnregisterPowerSettingNotification(lidNotify);
            lidNotify = nullptr;
        }
        WTSUnRegisterSessionNotification(hwnd);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

} // namespace

namespace keys {

void start() {
    window = ui::hiddenWindow(L"VersaillesKeys", keysProc);
    // Windows says when the session is locked, display turns off, or lid closes: nothing runs while it waits.
    WTSRegisterSessionNotification(window, NOTIFY_FOR_THIS_SESSION);
    displayNotify = RegisterPowerSettingNotification(window, &kDisplayState, DEVICE_NOTIFY_WINDOW_HANDLE);
    lidNotify = RegisterPowerSettingNotification(window, &kLidSwitch, DEVICE_NOTIFY_WINDOW_HANDLE);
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
    registeredHotkeyVk = registeredHotkeyMods = registeredChordMask = 0;
    hotkeyName.clear();
}

const std::wstring& name() { return hotkeyName; }

} // namespace keys

extern "C" {

int versailles_win_ui_set_hotkey(void* handle, unsigned int modifiers, unsigned int vk, const char* name_utf8,
                                versailles_win_keys_callback callback, void* context,
                                versailles_win_shortcut_accepted_callback accepted_callback, void* accepted_context) {
    if (!handle || !window || !vk || !callback) return 0;
    auto answer = std::make_shared<std::promise<int>>();
    auto done = answer->get_future();
    ui::post(handle, [modifiers, vk, name = wideFromUtf8(name_utf8 ? name_utf8 : ""), answer, callback, context,
                      accepted_callback, accepted_context] {
        if (!prepare(callback, context)) return answer->set_value(0);
        if (vk != registeredHotkeyVk || modifiers != registeredHotkeyMods || registeredChordMask) {
            const int next = hotkeyId == HOTKEY_ID ? HOTKEY_ID + 1 : HOTKEY_ID;
            if (!RegisterHotKey(window, next, modifiers | MOD_NOREPEAT, vk)) return answer->set_value(0);
            if (registeredHotkeyVk) UnregisterHotKey(window, hotkeyId);
            hotkeyId = next;
            registeredHotkeyMods = modifiers;
            registeredHotkeyVk = vk;
            registeredChordMask = 0;
            selectMode(false, 0);
        }
        hotkeyName = name;
        accepted(accepted_callback, accepted_context);
        ui::redrawBar();
        answer->set_value(1);
    });
    return done.wait_for(std::chrono::seconds(3)) == std::future_status::ready ? done.get() : 0;
}

int versailles_win_ui_set_modifier_chord(void* handle, unsigned int physical_modifiers, const char* name_utf8,
                                         versailles_win_keys_callback callback, void* context,
                                         versailles_win_shortcut_accepted_callback accepted_callback, void* accepted_context) {
    if (!handle || !window || !physical_modifiers || !callback) return 0;
    auto answer = std::make_shared<std::promise<int>>();
    auto done = answer->get_future();
    ui::post(handle, [physical_modifiers, name = wideFromUtf8(name_utf8 ? name_utf8 : ""), answer, callback, context,
                      accepted_callback, accepted_context] {
        if (!prepare(callback, context)) return answer->set_value(0);
        if (physical_modifiers != registeredChordMask || registeredHotkeyVk) {
            const bool wasChord = held && held->isModifierChord;
            const unsigned int previousMask = held ? held->chordTarget : 0;
            selectMode(true, physical_modifiers);
            if (!held || !held->hookInstalled) {
                // A failed replacement changes nothing: restore the mode that was working before.
                selectMode(wasChord, previousMask);
                return answer->set_value(0);
            }
            if (registeredHotkeyVk) UnregisterHotKey(window, hotkeyId);
            registeredHotkeyVk = registeredHotkeyMods = 0;
            registeredChordMask = physical_modifiers;
        }
        hotkeyName = name;
        accepted(accepted_callback, accepted_context);
        ui::redrawBar();
        answer->set_value(1);
    });
    return done.wait_for(std::chrono::seconds(3)) == std::future_status::ready ? done.get() : 0;
}

void versailles_win_keys_set_presence_callback(versailles_win_presence_callback callback, void* context) {
    std::lock_guard<std::mutex> lock(presenceMutex);
    presenceCallback = callback;
    presenceContext = context;
}

int versailles_win_session_facts(int* out_locked, int* out_on_screen) {
    int locked = 0;
    int onScreen = 1;
    LPWSTR buffer = nullptr;
    DWORD bytes = 0;
    if (WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE, WTS_CURRENT_SESSION, WTSSessionInfoEx, &buffer, &bytes)
        && buffer && bytes >= sizeof(WTSINFOEXW)) {
        const auto* info = reinterpret_cast<const WTSINFOEXW*>(buffer);
        if (info->Level == 1) {
            const auto& level1 = info->Data.WTSInfoExLevel1;
            onScreen = (level1.SessionState == WTSActive) ? 1 : 0;
            if (level1.SessionFlags == WTS_SESSIONSTATE_LOCK) locked = 1;
            else if (level1.SessionFlags == WTS_SESSIONSTATE_UNLOCK) locked = 0;
        }
        WTSFreeMemory(buffer);
    }
    // Confirm the active input desktop name when available: "Winlogon" means locked.
    if (!locked) {
        if (HDESK desktop = OpenInputDesktop(0, FALSE, DESKTOP_READOBJECTS)) {
            wchar_t name[64]{};
            DWORD needed = 0;
            if (GetUserObjectInformationW(desktop, UOI_NAME, name, sizeof(name), &needed)
                && _wcsicmp(name, L"Default") != 0) {
                locked = 1;
            }
            CloseDesktop(desktop);
        }
    }
    if (out_locked) *out_locked = locked;
    if (out_on_screen) *out_on_screen = onScreen;
    return 1;
}

int versailles_win_lid_closed(void) {
    return lidState.load(std::memory_order_relaxed);
}

} // extern "C"
