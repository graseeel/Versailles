// Keyboard navigation for the invocation bar, installed without changing win_ui.cpp.
// Only Tab is handled here. Every other key keeps the bar's original procedures,
// including the hardware checks for sending and the confirmation buttons.

#include "versailles_win_bar_keys.h"

#include <windows.h>
#include <commctrl.h>
#include <initializer_list>

namespace {

constexpr UINT_PTR kSubclassID = 41;

struct BarControls {
    HWND bar = nullptr;
    HWND field = nullptr;
    HWND buttons[3] = {nullptr, nullptr, nullptr};
    size_t used = 0;

    HWND at(size_t index) const {
        return index == 0 ? field : buttons[index - 1];
    }

    size_t count() const { return used; }

    void add(HWND control) {
        if (!control || !IsWindowVisible(control) || !IsWindowEnabled(control)) return;
        if (used == 0) {
            field = control;
        } else {
            buttons[used - 1] = control;
        }
        ++used;
    }
};

BarControls controls(HWND bar) {
    BarControls found;
    found.bar = bar;
    if (HWND field = GetDlgItem(bar, 2001)) found.add(field);
    for (const int id : {2003, 2004, 2005}) {
        if (HWND button = GetDlgItem(bar, id)) found.add(button);
    }
    return found;
}

LRESULT CALLBACK tabProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam,
                         UINT_PTR, DWORD_PTR) {
    if (msg == WM_KEYDOWN && wParam == VK_TAB) {
        const HWND bar = GetAncestor(hwnd, GA_ROOT);
        const BarControls found = controls(bar);
        const size_t count = found.count();
        if (count > 1) {
            size_t current = count;
            for (size_t index = 0; index < count; ++index) {
                if (found.at(index) == hwnd) { current = index; break; }
            }
            const bool backwards = (GetKeyState(VK_SHIFT) & 0x8000) != 0;
            if (current < count) {
                const size_t next = backwards
                    ? (current + count - 1) % count
                    : (current + 1) % count;
                SetFocus(found.at(next));
                return 0;
            }
            if (hwnd == bar) {
                SetFocus(found.at(backwards ? count - 1 : 0));
                return 0;
            }
        }
    }
    if (msg == WM_CHAR && wParam == VK_TAB) return 0;
    if (msg == WM_NCDESTROY) RemoveWindowSubclass(hwnd, tabProc, kSubclassID);
    return DefSubclassProc(hwnd, msg, wParam, lParam);
}

BOOL CALLBACK installOnChild(HWND hwnd, LPARAM) {
    SetWindowSubclass(hwnd, tabProc, kSubclassID, 0);
    return TRUE;
}

} // namespace

extern "C" int32_t versailles_win_bar_keys_install(uintptr_t invocation_hwnd) {
    const HWND bar = reinterpret_cast<HWND>(invocation_hwnd);
    if (!bar || !IsWindow(bar)) return 0;
    SetWindowSubclass(bar, tabProc, kSubclassID, 0);
    EnumChildWindows(bar, installOnChild, 0);
    return 1;
}
