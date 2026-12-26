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

// Base deadzone in logical DIPs (96 DPI): at 96/144/192 DPI Windows SM_CXDRAG is
// 4/6/8 px (diagonal 5.66/8.49/11.31 px), and +-2 px optical jitter at 100% also
// reaches 5.66 px. Scaling by monitor DPI keeps the same apparent distance (6/9/12 px).
constexpr double kMoveMinDistanceDip = 6.0;
constexpr int64_t kMoveMinIntervalMs = 40;
constexpr int64_t kMoveIdleResetMs = 500;
constexpr WPARAM kSpiSetLogicalDpiOverride = 0x009F;

int64_t steadyTimeMs() {
    return std::chrono::duration_cast<std::chrono::milliseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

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
    HWND displayWindow = nullptr;
    std::vector<versailles_win_monitor_dpi> monitors;
    versailles_win_mouse_filter mouseFilter{};
};

thread_local HookWatcher* t_hookWatcher = nullptr;

uint32_t dpiForMonitor(HMONITOR mon) {
    if (!mon) return 96;
    using GetDpiForMonitorFn = HRESULT(WINAPI*)(HMONITOR, int, UINT*, UINT*);
    static const auto fn = []() -> GetDpiForMonitorFn {
        HMODULE shcore = LoadLibraryW(L"shcore.dll");
        return shcore ? reinterpret_cast<GetDpiForMonitorFn>(GetProcAddress(shcore, "GetDpiForMonitor")) : nullptr;
    }();
    UINT dx = 0, dy = 0;
    return (fn && SUCCEEDED(fn(mon, 0 /*MDT_EFFECTIVE_DPI*/, &dx, &dy)) && dx >= 96) ? static_cast<uint32_t>(dx) : 96;
}

void refreshMonitorDpis(HookWatcher* watcher) {
    std::vector<versailles_win_monitor_dpi> updated;
    EnumDisplayMonitors(nullptr, nullptr, [](HMONITOR mon, HDC, LPRECT, LPARAM lParam) -> BOOL {
        auto* list = reinterpret_cast<std::vector<versailles_win_monitor_dpi>*>(lParam);
        MONITORINFO info{};
        info.cbSize = sizeof(info);
        if (GetMonitorInfoW(mon, &info)) {
            list->push_back(versailles_win_monitor_dpi{
                static_cast<int32_t>(info.rcMonitor.left),
                static_cast<int32_t>(info.rcMonitor.top),
                static_cast<int32_t>(info.rcMonitor.right),
                static_cast<int32_t>(info.rcMonitor.bottom),
                dpiForMonitor(mon)
            });
        }
        return TRUE;
    }, reinterpret_cast<LPARAM>(&updated));
    watcher->monitors = std::move(updated);
}

LRESULT CALLBACK displayChangeProc(HWND hwnd, UINT message, WPARAM wParam, LPARAM lParam) {
    if (message == WM_DISPLAYCHANGE
        || message == WM_DPICHANGED
        || (message == WM_SETTINGCHANGE && wParam == kSpiSetLogicalDpiOverride)) {
        if (t_hookWatcher) refreshMonitorDpis(t_hookWatcher);
    }
    return DefWindowProcW(hwnd, message, wParam, lParam);
}

HWND createDisplayWindow() {
    static constexpr wchar_t kClassName[] = L"VersaillesHookDisplay";
    static const ATOM registered = []() -> ATOM {
        WNDCLASSEXW wc{};
        wc.cbSize = sizeof(wc);
        wc.lpfnWndProc = displayChangeProc;
        wc.hInstance = GetModuleHandleW(nullptr);
        wc.lpszClassName = kClassName;
        return RegisterClassExW(&wc);
    }();
    if (!registered) return nullptr;
    return CreateWindowExW(
        WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
        kClassName,
        L"",
        WS_POPUP,
        0, 0, 0, 0,
        nullptr, nullptr, GetModuleHandleW(nullptr), nullptr
    );
}

bool keyboardIsInjectedOrOurs(const KBDLLHOOKSTRUCT* kb, uintptr_t agentTag) {
    // LLKHF_INJECTED is 0x10; 0x01 is LLKHF_EXTENDED and must not be tested.
    if ((kb->flags & (LLKHF_INJECTED | LLKHF_LOWER_IL_INJECTED)) != 0) return true;
    return agentTag != 0 && kb->dwExtraInfo == agentTag;
}

bool mouseIsInjectedOrOurs(uint32_t flags, uintptr_t extraInfo, uintptr_t agentTag) {
    if ((flags & (LLMHF_INJECTED | LLMHF_LOWER_IL_INJECTED)) != 0) return true;
    return agentTag != 0 && extraInfo == agentTag;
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
        const uint32_t dpi = versailles_win_hooks_dpi_at(
            watcher->monitors.data(),
            watcher->monitors.size(),
            static_cast<int32_t>(ms->pt.x),
            static_cast<int32_t>(ms->pt.y)
        );
        const int kind = versailles_win_hooks_classify_mouse(
            &watcher->mouseFilter,
            static_cast<uint32_t>(wParam),
            static_cast<int32_t>(ms->pt.x),
            static_cast<int32_t>(ms->pt.y),
            static_cast<uint32_t>(ms->flags),
            static_cast<uintptr_t>(ms->dwExtraInfo),
            steadyTimeMs(),
            dpi
        );
        if (kind >= 0) {
            watcher->callback(kind, static_cast<double>(ms->pt.x), static_cast<double>(ms->pt.y),
                              unixTimeMs(), watcher->context);
            if (kind == 2 && versailles_win_ui_takes_press(ms->pt.x, ms->pt.y, wParam == WM_LBUTTONDOWN)) return 1;
        }
    }
    return CallNextHookEx(nullptr, nCode, wParam, lParam);
}

DWORD WINAPI hookThreadProc(LPVOID param) {
    HookWatcher* watcher = static_cast<HookWatcher*>(param);
    t_hookWatcher = watcher;

    if (watcher->includeMouse) {
        SetThreadDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
        watcher->displayWindow = createDisplayWindow();
        refreshMonitorDpis(watcher);
    }

    POINT cursor{};
    watcher->mouseFilter.agent_tag = watcher->agentTag;
    if (GetPhysicalCursorPos(&cursor) || GetCursorPos(&cursor)) {
        watcher->mouseFilter.has_position = 1;
        watcher->mouseFilter.anchor_x = static_cast<int32_t>(cursor.x);
        watcher->mouseFilter.anchor_y = static_cast<int32_t>(cursor.y);
        watcher->mouseFilter.last_x = static_cast<int32_t>(cursor.x);
        watcher->mouseFilter.last_y = static_cast<int32_t>(cursor.y);
    }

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
    if (watcher->displayWindow) {
        DestroyWindow(watcher->displayWindow);
        watcher->displayWindow = nullptr;
    }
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

uint32_t versailles_win_hooks_dpi_at(
    const versailles_win_monitor_dpi* monitors,
    size_t count,
    int32_t x,
    int32_t y
) {
    if (!monitors || count == 0) return 96;
    uint32_t nearestDpi = 96;
    double nearestDistSq = -1.0;
    for (size_t i = 0; i < count; ++i) {
        const auto& m = monitors[i];
        const uint32_t dpi = m.dpi >= 96 ? m.dpi : 96;
        if (x >= m.left && x < m.right && y >= m.top && y < m.bottom) return dpi;
        const int32_t maxX = m.right > m.left ? m.right - 1 : m.left;
        const int32_t maxY = m.bottom > m.top ? m.bottom - 1 : m.top;
        const double clampedX = x < m.left ? static_cast<double>(m.left)
            : (x > maxX ? static_cast<double>(maxX) : static_cast<double>(x));
        const double clampedY = y < m.top ? static_cast<double>(m.top)
            : (y > maxY ? static_cast<double>(maxY) : static_cast<double>(y));
        const double dx = static_cast<double>(x) - clampedX;
        const double dy = static_cast<double>(y) - clampedY;
        const double distSq = dx * dx + dy * dy;
        if (nearestDistSq < 0.0 || distSq < nearestDistSq) {
            nearestDistSq = distSq;
            nearestDpi = dpi;
        }
    }
    return nearestDpi;
}

int versailles_win_hooks_classify_mouse(
    versailles_win_mouse_filter* filter,
    uint32_t message,
    int32_t x,
    int32_t y,
    uint32_t flags,
    uintptr_t extra_info,
    int64_t now_ms,
    uint32_t dpi
) {
    if (!filter) return -1;
    if (mouseIsInjectedOrOurs(flags, extra_info, filter->agent_tag)) {
        if (message == WM_MOUSEMOVE
            || message == WM_LBUTTONDOWN || message == WM_LBUTTONUP
            || message == WM_RBUTTONDOWN || message == WM_RBUTTONUP
            || message == WM_MBUTTONDOWN || message == WM_MBUTTONUP) {
            // Keep the anchor at where synthetic/agent input moved the cursor so a
            // subsequent 0 px WM_MOUSEMOVE or 1-2 px jitter never looks like a jump.
            filter->anchor_x = x;
            filter->anchor_y = y;
            filter->last_x = x;
            filter->last_y = y;
            filter->has_position = 1;
            filter->has_last_event = 0;
            filter->has_emitted = 0;
        }
        return -1;
    }
    if (message == WM_LBUTTONDOWN || message == WM_RBUTTONDOWN || message == WM_MBUTTONDOWN) {
        filter->anchor_x = x;
        filter->anchor_y = y;
        filter->last_x = x;
        filter->last_y = y;
        filter->has_position = 1;
        filter->last_event_ms = now_ms;
        filter->has_last_event = 1;
        return 2;
    }
    if (message == WM_MOUSEMOVE) {
        if (!filter->has_position) {
            filter->anchor_x = x;
            filter->anchor_y = y;
            filter->last_x = x;
            filter->last_y = y;
            filter->has_position = 1;
            filter->last_event_ms = now_ms;
            filter->has_last_event = 1;
            return -1;
        }
        if (x == filter->last_x && y == filter->last_y) return -1;
        if (filter->has_last_event && now_ms - filter->last_event_ms >= kMoveIdleResetMs) {
            filter->anchor_x = filter->last_x;
            filter->anchor_y = filter->last_y;
        }
        filter->last_x = x;
        filter->last_y = y;
        filter->last_event_ms = now_ms;
        filter->has_last_event = 1;
        const double dx = static_cast<double>(x) - static_cast<double>(filter->anchor_x);
        const double dy = static_cast<double>(y) - static_cast<double>(filter->anchor_y);
        const uint32_t effectiveDpi = dpi >= 96 ? dpi : 96;
        const double minDistancePx = kMoveMinDistanceDip * (static_cast<double>(effectiveDpi) / 96.0);
        if ((dx * dx + dy * dy) < minDistancePx * minDistancePx) return -1;
        if (filter->has_emitted && now_ms - filter->last_emit_ms < kMoveMinIntervalMs) return -1;
        filter->anchor_x = x;
        filter->anchor_y = y;
        filter->last_emit_ms = now_ms;
        filter->has_emitted = 1;
        return 1;
    }
    return -1;
}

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
