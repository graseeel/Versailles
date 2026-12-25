// win_tray.cpp - The icon by the clock and its menu, with a hidden window of their own.

#include "win_tray.h"

#include "dobra.h"
#include "versailles_win_tray.h"
#include "win_ui.h"

#include <shellapi.h>

#pragma comment(lib, "gdiplus.lib")
#pragma comment(lib, "shell32.lib")

namespace {

constexpr wchar_t WINDOW_CLASS[] = L"VersaillesTray";
constexpr UINT WM_APP_TRAY = WM_APP + 2;
constexpr UINT ID_TRAY_ABRIR = 1001;
constexpr UINT ID_TRAY_FALAR = 1002;
constexpr UINT ID_TRAY_CONFIG = 1003;
constexpr UINT ID_TRAY_ONBOARDING = 1004;
constexpr UINT ID_TRAY_PARAR = 1005;
constexpr UINT ID_TRAY_SAIR = 1006;

HWND window = nullptr;
HICON mark = nullptr;
bool wanted = false; // the icon, by who started this
bool added = false;

void addIcon() {
    if (added || !window) return;
    NOTIFYICONDATAW nid{};
    nid.cbSize = sizeof(nid);
    nid.hWnd = window;
    nid.uID = 1;
    nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
    nid.uCallbackMessage = WM_APP_TRAY;
    nid.hIcon = tray::icon();
    wcscpy_s(nid.szTip, L"Versailles");
    if (Shell_NotifyIconW(NIM_ADD, &nid)) {
        added = true;
    }
}

void removeIcon() {
    if (!added) return;
    NOTIFYICONDATAW nid{};
    nid.cbSize = sizeof(nid);
    nid.hWnd = window;
    nid.uID = 1;
    Shell_NotifyIconW(NIM_DELETE, &nid);
    added = false;
}

void showMenu() {
    HMENU menu = CreatePopupMenu();
    AppendMenuW(menu, MF_STRING, ID_TRAY_ABRIR, ui::say(L"Abrir Versailles", L"Open Versailles"));
    AppendMenuW(menu, MF_STRING, ID_TRAY_FALAR, ui::say(L"Falar agora", L"Speak now"));
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, ID_TRAY_CONFIG, ui::say(L"Configura\u00e7\u00f5es\u2026", L"Settings\u2026"));
    AppendMenuW(menu, MF_STRING, ID_TRAY_ONBOARDING, ui::say(L"Assistente inicial\u2026", L"Welcome guide\u2026"));
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, ID_TRAY_PARAR, ui::say(L"Parar agente", L"Stop agent"));
    AppendMenuW(menu, MF_STRING, ID_TRAY_SAIR, ui::say(L"Sair do Versailles", L"Quit Versailles"));

    POINT pt{};
    GetCursorPos(&pt);
    SetForegroundWindow(window);
    TrackPopupMenu(menu, 0, pt.x, pt.y, 0, window, nullptr);
    // Without it the next click outside would not close the menu.
    PostMessageW(window, WM_NULL, 0, 0);
    DestroyMenu(menu);
}

void itemChosen(UINT item) {
    switch (item) {
    case ID_TRAY_ABRIR: ui::showBar(); break;
    case ID_TRAY_FALAR: ui::fire(4); break;
    case ID_TRAY_CONFIG: ui::fire(7); break;
    case ID_TRAY_ONBOARDING: ui::fire(8); break;
    case ID_TRAY_PARAR: ui::fire(1); break;
    case ID_TRAY_SAIR: ui::fire(9); break;
    }
}

LRESULT CALLBACK trayProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    // Windows' own bar was made again, after Explorer stopped or started late: every icon has to be put back.
    static const UINT barMadeAgain = RegisterWindowMessageW(L"TaskbarCreated");
    if (msg == barMadeAgain && wanted) {
        removeIcon();
        addIcon();
        return 0;
    }
    switch (msg) {
    case WM_APP_TRAY:
        switch (LOWORD(lParam)) {
        case WM_LBUTTONUP: ui::showBar(); break;
        case WM_RBUTTONUP: showMenu(); break;
        }
        return 0;
    case WM_COMMAND:
        itemChosen(LOWORD(wParam));
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

} // namespace

namespace tray {

void start(bool withIcon) {
    wanted = withIcon;
    window = ui::hiddenWindow(WINDOW_CLASS, trayProc);
    if (wanted) addIcon();
}

void stop() {
    removeIcon();
    if (window) DestroyWindow(window);
    window = nullptr;
    if (mark) DestroyIcon(mark);
    mark = nullptr;
}

HICON icon() {
    if (mark) return mark;
    Gdiplus::Bitmap bitmap(32, 32, PixelFormat32bppARGB);
    {
        Gdiplus::Graphics g(&bitmap);
        g.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
        dobra::ribbon(g, 0, 0, 32);
    }
    bitmap.GetHICON(&mark);
    return mark;
}

} // namespace tray

extern "C" {

void versailles_win_ui_open_running(void) {
    const HWND running = FindWindowW(WINDOW_CLASS, nullptr);
    DWORD pid = 0;
    if (!running || !GetWindowThreadProcessId(running, &pid)) return;
    AllowSetForegroundWindow(pid);
    PostMessageW(running, WM_COMMAND, ID_TRAY_CONFIG, 0);
}

} // extern "C"
