// Low-level keyboard/mouse hooks on a dedicated message-loop thread.
// WH_KEYBOARD_LL / WH_MOUSE_LL callbacks run in this process on the
// installing thread, so the procs find their watcher through a
// thread_local pointer set at the top of the thread proc.

#include "versailles_win_native.h"
#include "versailles_win_hands.h"

#include <windows.h>

#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

namespace {

constexpr double kMoveMinDistancePx = 3.0;
constexpr auto kMoveMinInterval = std::chrono::milliseconds(40);

// In the order of the bits of versailles_win_hooks_held_modifiers.
constexpr int kModifiers[] = {VK_LSHIFT, VK_RSHIFT, VK_LCONTROL, VK_RCONTROL, VK_LMENU, VK_RMENU, VK_LWIN, VK_RWIN};
// Written on the hook threads: what the keyboard said last, and how many of them are listening.
std::atomic<int> g_heldModifiers{0};
std::atomic<int> g_keyboardHooks{0};

int modifierBit(DWORD vkCode) {
    for (int index = 0; index < 8; ++index) {
        if (kModifiers[index] == static_cast<int>(vkCode)) return 1 << index;
    }
    return 0;
}

int64_t unixTimeMs() {
    FILETIME fileTime{};
    GetSystemTimeAsFileTime(&fileTime);
    ULARGE_INTEGER ticks{};
    ticks.LowPart = fileTime.dwLowDateTime;
    ticks.HighPart = fileTime.dwHighDateTime;
    // FILETIME counts 100 ns intervals since 1601-01-01; Unix epoch is
    // 11644473600 s later.
    ticks.QuadPart -= 116444736000000000ULL;
    return static_cast<int64_t>(ticks.QuadPart / 10000ULL);
}

struct HookWatcher {
    DWORD threadId = 0;
    HANDLE thread = nullptr;
    HANDLE readyEvent = nullptr;
    HHOOK keyboardHook = nullptr;
    HHOOK mouseHook = nullptr;
    bool includeMouse = true;
    uintptr_t agentTag = 0;
    versailles_win_input_callback callback = nullptr;
    void* context = nullptr;
    // Move-throttle state; only touched on the hook thread.
    bool hasLastMove = false;
    LONG lastMoveX = 0;
    LONG lastMoveY = 0;
    std::chrono::steady_clock::time_point lastMoveTime{};
};

thread_local HookWatcher* t_hookWatcher = nullptr;

bool keyboardIsInjectedOrOurs(const KBDLLHOOKSTRUCT* kb, uintptr_t agentTag) {
    // LLKHF_INJECTED is 0x10; 0x01 is LLKHF_EXTENDED and must not be tested.
    if ((kb->flags & (LLKHF_INJECTED | LLKHF_LOWER_IL_INJECTED)) != 0) return true;
    return agentTag != 0 && kb->dwExtraInfo == agentTag;
}

bool mouseIsInjectedOrOurs(const MSLLHOOKSTRUCT* ms, uintptr_t agentTag) {
    if ((ms->flags & (LLMHF_INJECTED | LLMHF_LOWER_IL_INJECTED)) != 0) return true;
    return agentTag != 0 && ms->dwExtraInfo == agentTag;
}

LRESULT CALLBACK keyboardProc(int nCode, WPARAM wParam, LPARAM lParam) {
    HookWatcher* watcher = t_hookWatcher;
    if (nCode == HC_ACTION && watcher && watcher->callback) {
        const auto* kb = reinterpret_cast<const KBDLLHOOKSTRUCT*>(lParam);
        const bool isTheirs = !keyboardIsInjectedOrOurs(kb, watcher->agentTag);
        const bool isDown = wParam == WM_KEYDOWN || wParam == WM_SYSKEYDOWN;
        const int bit = isTheirs ? modifierBit(kb->vkCode) : 0;
        if (bit) {
            if (isDown) g_heldModifiers.fetch_or(bit);
            else g_heldModifiers.fetch_and(~bit);
        }
        if (isTheirs && isDown) {
            if (watcher->includeMouse) {
                POINT point{};
                GetCursorPos(&point);
                const int kind = bit != 0 ? 4 : (kb->vkCode == VK_ESCAPE ? 0 : 3);
                watcher->callback(kind, static_cast<double>(point.x), static_cast<double>(point.y),
                                  unixTimeMs(), watcher->context);
            } else if (bit == 0) {
                watcher->callback(3, 0, 0, 0, watcher->context);
            }
        }
    }
    return CallNextHookEx(nullptr, nCode, wParam, lParam);
}

LRESULT CALLBACK mouseProc(int nCode, WPARAM wParam, LPARAM lParam) {
    HookWatcher* watcher = t_hookWatcher;
    if (nCode == HC_ACTION && watcher && watcher->callback) {
        const auto* ms = reinterpret_cast<const MSLLHOOKSTRUCT*>(lParam);
        if (!mouseIsInjectedOrOurs(ms, watcher->agentTag)) {
            if (wParam == WM_LBUTTONDOWN || wParam == WM_RBUTTONDOWN || wParam == WM_MBUTTONDOWN) {
                watcher->callback(2, static_cast<double>(ms->pt.x), static_cast<double>(ms->pt.y),
                                  unixTimeMs(), watcher->context);
                watcher->lastMoveTime = std::chrono::steady_clock::now();
            } else if (wParam == WM_MOUSEMOVE) {
                const auto now = std::chrono::steady_clock::now();
                if (!watcher->hasLastMove) {
                    // First observed move only establishes the baseline;
                    // comparing against (0,0) would emit a phantom move.
                    watcher->lastMoveX = ms->pt.x;
                    watcher->lastMoveY = ms->pt.y;
                    watcher->hasLastMove = true;
                    watcher->lastMoveTime = now;
                } else {
                    const double dx = static_cast<double>(ms->pt.x - watcher->lastMoveX);
                    const double dy = static_cast<double>(ms->pt.y - watcher->lastMoveY);
                    const bool movedFar = (dx * dx + dy * dy) >= kMoveMinDistancePx * kMoveMinDistancePx;
                    if (movedFar && now - watcher->lastMoveTime >= kMoveMinInterval) {
                        watcher->callback(1, static_cast<double>(ms->pt.x), static_cast<double>(ms->pt.y),
                                          unixTimeMs(), watcher->context);
                        watcher->lastMoveX = ms->pt.x;
                        watcher->lastMoveY = ms->pt.y;
                        watcher->lastMoveTime = now;
                    }
                }
            }
        }
    }
    return CallNextHookEx(nullptr, nCode, wParam, lParam);
}

DWORD WINAPI hookThreadProc(LPVOID param) {
    HookWatcher* watcher = static_cast<HookWatcher*>(param);
    t_hookWatcher = watcher;

    POINT cursor{};
    GetCursorPos(&cursor);
    watcher->lastMoveX = cursor.x;
    watcher->lastMoveY = cursor.y;
    watcher->lastMoveTime = std::chrono::steady_clock::now();

    watcher->keyboardHook = SetWindowsHookExW(WH_KEYBOARD_LL, keyboardProc, GetModuleHandleW(nullptr), 0);
    if (watcher->includeMouse) {
        watcher->mouseHook = SetWindowsHookExW(WH_MOUSE_LL, mouseProc, GetModuleHandleW(nullptr), 0);
    }
    if (watcher->keyboardHook && g_keyboardHooks.fetch_add(1) == 0) {
        // Held since before anyone listened.
        int held = 0;
        for (int key : kModifiers) held |= GetAsyncKeyState(key) < 0 ? modifierBit(static_cast<DWORD>(key)) : 0;
        g_heldModifiers.store(held);
    }
    SetEvent(watcher->readyEvent);

    MSG message;
    while (GetMessageW(&message, nullptr, 0, 0) > 0) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    if (watcher->keyboardHook) {
        g_keyboardHooks.fetch_sub(1);
        UnhookWindowsHookEx(watcher->keyboardHook);
    }
    if (watcher->mouseHook) UnhookWindowsHookEx(watcher->mouseHook);
    watcher->keyboardHook = nullptr;
    watcher->mouseHook = nullptr;
    t_hookWatcher = nullptr;
    return 0;
}

std::string menuUtf8(const wchar_t* text) {
    if (!text) return "";
    const int needed = WideCharToMultiByte(CP_UTF8, 0, text, -1, nullptr, 0, nullptr, nullptr);
    if (needed <= 1) return "";
    std::vector<char> buffer(static_cast<size_t>(needed), '\0');
    if (WideCharToMultiByte(CP_UTF8, 0, text, -1, buffer.data(), needed, nullptr, nullptr) <= 0) return "";
    return std::string(buffer.data());
}

std::string menuJson(const std::string& text) {
    std::string out = "\"";
    for (const unsigned char c : text) {
        switch (c) {
            case '\"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char escaped[7];
                    snprintf(escaped, sizeof(escaped), "\\u%04x", c);
                    out += escaped;
                } else {
                    out += static_cast<char>(c);
                }
        }
    }
    return out + "\"";
}

struct MenuItemJSON {
    std::wstring title;
    std::wstring accelerator;
    UINT command = 0;
    bool enabled = false;
    HMENU submenu = nullptr;
};

// Classic Win32 menu labels mark access keys with '&' ("E&xit", "S&ave As...") and escape a literal '&' as "&&".
std::wstring stripMnemonic(const std::wstring& raw) {
    std::wstring out;
    out.reserve(raw.size());
    for (size_t index = 0; index < raw.size(); ++index) {
        if (raw[index] == L'&') {
            if (index + 1 < raw.size() && raw[index + 1] == L'&') {
                out.push_back(L'&');
                ++index;
            }
            continue;
        }
        out.push_back(raw[index]);
    }
    return out;
}

std::vector<MenuItemJSON> menuItems(HMENU menu) {
    std::vector<MenuItemJSON> items;
    const int count = GetMenuItemCount(menu);
    for (int index = 0; index < count; ++index) {
        wchar_t text[512] = {};
        MENUITEMINFOW info{};
        info.cbSize = sizeof(info);
        info.fMask = MIIM_FTYPE | MIIM_ID | MIIM_STATE | MIIM_SUBMENU | MIIM_STRING;
        info.dwTypeData = text;
        info.cch = ARRAYSIZE(text);
        if (!GetMenuItemInfoW(menu, index, TRUE, &info)) continue;
        if (info.fType & MFT_SEPARATOR) continue;
        MenuItemJSON item;
        const std::wstring all = text;
        const size_t tab = all.find(L'\t');
        item.title = stripMnemonic(all.substr(0, tab));
        if (tab != std::wstring::npos) item.accelerator = all.substr(tab + 1);
        item.command = info.wID;
        item.enabled = (info.fState & (MFS_DISABLED | MFS_GRAYED)) == 0;
        item.submenu = info.hSubMenu;
        items.push_back(item);
    }
    return items;
}

// A program greys and names its items only when their menu is about to open: these are the messages of that, and nothing shows.
void updateMenus(HWND window, HMENU bar, DWORD limit) {
    const ULONGLONG until = GetTickCount64() + limit;
    const auto tell = [&](UINT message, HMENU menu, LPARAM place) {
        const ULONGLONG now = GetTickCount64();
        DWORD_PTR answer = 0;
        return now < until && SendMessageTimeoutW(window, message, reinterpret_cast<WPARAM>(menu), place, SMTO_ABORTIFHUNG,
                                                  static_cast<UINT>(until - now), &answer) != 0;
    };
    if (!tell(WM_INITMENU, bar, 0)) return;
    const int count = GetMenuItemCount(bar);
    for (int index = 0; index < count; ++index) {
        const HMENU menu = GetSubMenu(bar, index);
        if (menu && !tell(WM_INITMENUPOPUP, menu, MAKELPARAM(index, FALSE))) return;
    }
}

std::string menuItemsJson(HMENU menu, int depth = 0) {
    std::string out = "[";
    bool first = true;
    for (const auto& item : menuItems(menu)) {
        if (!first) out += ",";
        first = false;
        out += "{\"title\":" + menuJson(menuUtf8(item.title.c_str()));
        out += ",\"enabled\":" + std::string(item.enabled ? "true" : "false");
        out += ",\"command\":" + std::to_string(item.command);
        if (!item.accelerator.empty()) out += ",\"accelerator\":" + menuJson(menuUtf8(item.accelerator.c_str()));
        if (item.submenu && depth < 8) out += ",\"items\":" + menuItemsJson(item.submenu, depth + 1);
        out += "}";
    }
    return out + "]";
}

char* menuJsonCopy(const std::string& text) {
    char* copy = static_cast<char*>(std::malloc(text.size() + 1));
    if (copy) std::memcpy(copy, text.c_str(), text.size() + 1);
    return copy;
}

void* startHooks(uintptr_t agent_tag, versailles_win_input_callback callback, void* context, bool include_mouse) {
    try {
        if (!callback) return nullptr;
        auto* watcher = new HookWatcher();
        watcher->includeMouse = include_mouse;
        watcher->agentTag = agent_tag;
        watcher->callback = callback;
        watcher->context = context;
        watcher->readyEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
        if (!watcher->readyEvent) {
            delete watcher;
            return nullptr;
        }
        watcher->thread = CreateThread(nullptr, 0, hookThreadProc, watcher, 0, &watcher->threadId);
        if (!watcher->thread) {
            CloseHandle(watcher->readyEvent);
            delete watcher;
            return nullptr;
        }
        WaitForSingleObject(watcher->readyEvent, 5000);
        return watcher;
    } catch (...) {
        return nullptr;
    }
}

} // namespace

extern "C" {

void* versailles_win_hooks_start(uintptr_t agent_tag, versailles_win_input_callback callback, void* context) {
    return startHooks(agent_tag, callback, context, true);
}

void* versailles_win_hooks_start_keyboard(uintptr_t agent_tag, versailles_win_input_callback callback, void* context) {
    return startHooks(agent_tag, callback, context, false);
}

void versailles_win_hooks_stop(void* handle) {
    try {
        HookWatcher* watcher = static_cast<HookWatcher*>(handle);
        if (!watcher) return;
        if (watcher->threadId != 0) {
            PostThreadMessageW(watcher->threadId, WM_QUIT, 0, 0);
        }
        if (watcher->thread) {
            WaitForSingleObject(watcher->thread, 5000);
            CloseHandle(watcher->thread);
        }
        if (watcher->readyEvent) CloseHandle(watcher->readyEvent);
        delete watcher;
    } catch (...) {
    }
}

int versailles_win_hooks_held_modifiers(void) {
    return g_keyboardHooks.load() > 0 ? g_heldModifiers.load() : -1;
}

char* versailles_win_menu_bar(void* window, uint32_t update_ms) {
    try {
        const HWND hwnd = static_cast<HWND>(window);
        if (!hwnd || !IsWindow(hwnd)) return nullptr;
        const HMENU bar = GetMenu(hwnd);
        if (!bar) return nullptr;
        if (update_ms > 0) updateMenus(hwnd, bar, update_ms);
        std::string out = "[";
        bool first = true;
        const int count = GetMenuItemCount(bar);
        for (int index = 0; index < count; ++index) {
            wchar_t title[512] = {};
            MENUITEMINFOW info{};
            info.cbSize = sizeof(info);
            info.fMask = MIIM_SUBMENU | MIIM_STRING;
            info.dwTypeData = title;
            info.cch = ARRAYSIZE(title);
            if (!GetMenuItemInfoW(bar, index, TRUE, &info)) continue;
            if (!first) out += ",";
            first = false;
            out += "{\"title\":" + menuJson(menuUtf8(stripMnemonic(title).c_str()));
            if (info.hSubMenu) out += ",\"items\":" + menuItemsJson(info.hSubMenu);
            out += "}";
        }
        return menuJsonCopy(out + "]");
    } catch (...) {
        return nullptr;
    }
}

int versailles_win_press_menu_command(void* window, uint32_t command) {
    const HWND hwnd = static_cast<HWND>(window);
    if (!hwnd || !IsWindow(hwnd)) return 1;
    // A window that waits for a dialog of its own takes no command from its menu.
    if (command == 0 || command >= 0xFFFF || !IsWindowEnabled(hwnd)) return 2;
    return PostMessageW(hwnd, WM_COMMAND, MAKEWPARAM(command, 0), 0) ? 0 : 2;
}

} // extern "C"
