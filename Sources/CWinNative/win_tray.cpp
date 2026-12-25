// win_tray.cpp - The icon by the clock and its menu, with a hidden window of their own: on Windows, what the menu bar item
// is on the Mac. Here it is only drawn and asked. What it says and what it offers come from WindowsTray.swift.

#include "win_tray.h"

#include "dobra.h"
#include "utf8.h"
#include "versailles_win_tray.h"
#include "win_ui.h"

#include <windowsx.h>
#include <shellapi.h>

#include <sstream>
#include <vector>

#pragma comment(lib, "gdiplus.lib")
#pragma comment(lib, "shell32.lib")

using namespace Gdiplus;

namespace {

constexpr wchar_t WINDOW_CLASS[] = L"VersaillesTray";
constexpr UINT WM_APP_TRAY = WM_APP + 2;
constexpr int ACTION_CLOSE = 9;
constexpr int ACTION_CHOSEN = 17;
constexpr int ACTION_SHOW = 21; // a second launch: show the app, as Settings

struct Item {
    UINT id = 0; // 0: a divider
    std::string kind;
    std::wstring title;
};

HWND window = nullptr;
HICON mark = nullptr;
bool wanted = false; // the icon, by who started this
bool added = false;

int look = 0;
std::wstring tip;
std::vector<Item> items;

// What is on the bar, drawn again only when one of these changes.
struct {
    HICON icon = nullptr;
    int look = 0, size = 0;
    COLORREF ink = 0;
} drawn;

// `MenuIcon` of the Mac app, point by point, in its square of 24.
void draw(Graphics& graphics, int look, int size, Color ink) {
    graphics.SetSmoothingMode(SmoothingModeAntiAlias);
    graphics.SetPixelOffsetMode(PixelOffsetModeHalf);
    graphics.ScaleTransform(static_cast<REAL>(size) / 24, static_cast<REAL>(size) / 24);

    GraphicsPath fold;
    PointF at(1, 6);
    const auto line = [&](REAL x, REAL y) {
        fold.AddLine(at, PointF(x, y));
        at = PointF(x, y);
    };
    const auto curve = [&](REAL x, REAL y, REAL cx, REAL cy) {
        const PointF to(x, y);
        fold.AddBezier(at, PointF(at.X + (cx - at.X) * 2 / 3, at.Y + (cy - at.Y) * 2 / 3),
                       PointF(x + (cx - x) * 2 / 3, y + (cy - y) * 2 / 3), to);
        at = to;
    };
    curve(3, 4, 0.3f, 3);
    line(10, 7);
    curve(10, 9, 11.8f, 7.9f);
    line(8.4f, 10);
    line(12, 17);
    if (look == 0) {
        line(18, 5);
        curve(21.6f, 3.6f, 19.2f, 2.4f);
        curve(22.6f, 7.3f, 24, 4.7f);
    } else {
        // The right side is folded down: what is going on is said over it.
        line(13.6f, 13.7f);
        curve(17, 12.7f, 14.8f, 11.6f);
        curve(18, 16, 19.1f, 13.8f);
    }
    line(16, 20);
    curve(8.8f, 20, 12.3f, 25.6f);
    line(5.3f, 12.7f);
    curve(2.9f, 12, 3.2f, 14.2f);
    fold.CloseFigure();
    SolidBrush brush(ink);
    graphics.FillPath(&brush, &fold);

    Pen pen(ink, 2.3f);
    pen.SetStartCap(LineCapRound);
    pen.SetEndCap(LineCapRound);
    pen.SetLineJoin(LineJoinRound);
    const auto mark = [&](REAL x, REAL y, REAL dx, REAL dy) { graphics.DrawLine(&pen, x, y, x + dx, y + dy); };
    switch (look) {
    case 1: // listening
        mark(14, 4, 0, 6);
        mark(18, 1, 0, 12);
        mark(22, 4, 0, 6);
        break;
    case 2: // thinking
        pen.SetWidth(3);
        for (const REAL x : {13.0f, 17.8f, 22.0f}) mark(x, 7, 0.1f, 0);
        break;
    case 3: // acting
    case 5: // speaking
        mark(15, 7, 6, -5);
        mark(14, 2, 0, -1.2f);
        mark(21, 8.8f, 2, 0);
        break;
    case 4: { // awaiting confirmation
        const PointF tick[] = {PointF(13, 7), PointF(16, 10), PointF(23, 2)};
        graphics.DrawLines(&pen, tick, 3);
        break;
    }
    case 6: // interrupted
        pen.SetWidth(3);
        mark(15, 3, 0, 8);
        mark(21, 3, 0, 8);
        break;
    case 7: // error
        mark(18, 2, 0, 5);
        mark(18, 11, 0.1f, 0);
        break;
    }
}

// The color of the bar is not the one of the programs: it has a setting of its own.
COLORREF inkOfTheBar() {
    HIGHCONTRASTW contrast{sizeof(contrast)};
    if (SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0) && (contrast.dwFlags & HCF_HIGHCONTRASTON)) {
        return GetSysColor(COLOR_WINDOWTEXT);
    }
    DWORD light = 0, size = sizeof(light);
    RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", L"SystemUsesLightTheme",
                 RRF_RT_REG_DWORD, nullptr, &light, &size);
    return light ? RGB(0, 0, 0) : RGB(255, 255, 255);
}

int sizeOnTheBar() {
    const HWND bar = FindWindowW(L"Shell_TrayWnd", nullptr);
    const UINT dpi = bar ? GetDpiForWindow(bar) : GetDpiForSystem();
    return GetSystemMetricsForDpi(SM_CXSMICON, dpi ? dpi : 96);
}

HICON iconForTheBar() {
    const int size = sizeOnTheBar();
    const COLORREF ink = inkOfTheBar();
    if (drawn.icon && drawn.look == look && drawn.size == size && drawn.ink == ink) return drawn.icon;
    Bitmap bitmap(size, size, PixelFormat32bppARGB);
    {
        Graphics graphics(&bitmap);
        draw(graphics, look, size, Color(255, GetRValue(ink), GetGValue(ink), GetBValue(ink)));
    }
    HICON made = nullptr;
    if (bitmap.GetHICON(&made) != Ok) return drawn.icon;
    if (drawn.icon) DestroyIcon(drawn.icon);
    drawn.icon = made;
    drawn.look = look;
    drawn.size = size;
    drawn.ink = ink;
    return made;
}

NOTIFYICONDATAW mine() {
    NOTIFYICONDATAW nid{};
    nid.cbSize = sizeof(nid);
    nid.hWnd = window;
    nid.uID = 1;
    return nid;
}

// Puts the icon there, or changes the one that is.
void showIcon() {
    if (!wanted || !window || tip.empty()) return;
    NOTIFYICONDATAW nid = mine();
    nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP;
    nid.uCallbackMessage = WM_APP_TRAY;
    nid.hIcon = iconForTheBar();
    const auto say = [&] {
        wcsncpy_s(nid.szTip, tip.c_str(), _TRUNCATE);
        return Shell_NotifyIconW(NIM_MODIFY, &nid) != FALSE;
    };
    if (added && say()) return;
    // Windows keeps the first tip for good, and a screen reader says it before the tip of now. So it is added without one.
    nid.uFlags &= ~NIF_TIP;
    added = Shell_NotifyIconW(NIM_ADD, &nid) != FALSE;
    if (!added) return;
    nid.uFlags |= NIF_TIP;
    say();
    // From this version on Windows also tells about the keyboard: before it, only the mouse reached the menu.
    nid.uVersion = NOTIFYICON_VERSION_4;
    Shell_NotifyIconW(NIM_SETVERSION, &nid);
}

void removeIcon() {
    if (!added) return;
    NOTIFYICONDATAW nid = mine();
    Shell_NotifyIconW(NIM_DELETE, &nid);
    added = false;
}

std::vector<Item> itemsIn(const std::string& menu) {
    std::vector<Item> items;
    std::istringstream lines(menu);
    for (std::string line; std::getline(lines, line);) {
        const size_t kind = line.find('\t'), title = kind == std::string::npos ? kind : line.find('\t', kind + 1);
        Item item;
        if (title != std::string::npos) {
            item.id = static_cast<UINT>(std::strtoul(line.c_str(), nullptr, 10));
            item.kind = line.substr(kind + 1, title - kind - 1);
            // One `&` alone would underline the letter after it.
            for (const wchar_t letter : wideFromUtf8(line.substr(title + 1))) item.title += letter == L'&' ? L"&&" : std::wstring(1, letter);
        }
        items.push_back(item);
    }
    return items;
}

void itemChosen(UINT id);

void showMenu(int x, int y) {
    HMENU menu = CreatePopupMenu();
    for (const Item& item : items) {
        if (item.id) AppendMenuW(menu, item.kind == "off" ? MF_GRAYED : MF_STRING, item.id, item.title.c_str());
        else AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        if (item.kind == "main") SetMenuDefaultItem(menu, item.id, FALSE);
    }
    SetForegroundWindow(window);
    // The choice comes back here: a WM_COMMAND from another program is not a click of the person.
    const UINT chosen = TrackPopupMenuEx(
        menu, TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_BOTTOMALIGN | (GetSystemMetrics(SM_MENUDROPALIGNMENT) ? TPM_RIGHTALIGN : TPM_LEFTALIGN),
        x, y, window, nullptr);
    // Without it the next click outside would not close the menu.
    PostMessageW(window, WM_NULL, 0, 0);
    DestroyMenu(menu);
    if (chosen) itemChosen(chosen);
}

void itemChosen(UINT id) { ui::fire(ACTION_CHOSEN, std::to_string(id).c_str()); }

void iconChosen() {
    for (const Item& item : items) {
        if (item.kind == "main") return itemChosen(item.id);
    }
}

UINT showMessage() {
    static const UINT message = RegisterWindowMessageW(L"Versailles.Show");
    return message;
}

UINT closeMessage() {
    static const UINT message = RegisterWindowMessageW(L"Versailles.Close");
    return message;
}

LRESULT CALLBACK trayProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    // Windows' own bar was made again, after Explorer stopped or started late: every icon has to be put back.
    static const UINT barMadeAgain = RegisterWindowMessageW(L"TaskbarCreated");
    if (msg == barMadeAgain) {
        added = false;
        showIcon();
        return 0;
    }
    if (msg == showMessage()) {
        ui::fire(ACTION_SHOW);
        return 0;
    }
    if (msg == closeMessage()) {
        ui::fire(ACTION_CLOSE);
        return 0;
    }
    switch (msg) {
    case WM_APP_TRAY:
        switch (LOWORD(lParam)) {
        case NIN_SELECT:    // the mouse
        case NIN_KEYSELECT: // the keyboard
            iconChosen();
            break;
        case WM_CONTEXTMENU: // either
            showMenu(GET_X_LPARAM(wParam), GET_Y_LPARAM(wParam));
            break;
        }
        return 0;
    case WM_COMMAND:
        // Another program can send this. Only the menu, by what TrackPopupMenuEx returns, chooses an item.
        return 0;
    case WM_SETTINGCHANGE: // the color of the bar
    case WM_DISPLAYCHANGE:
    case WM_DPICHANGED:
        if (added) showIcon();
        break;
    case WM_CLOSE:
        // Left to Windows, this window would go and the app would stay, with nothing on the screen to close it by.
        // The installer uses Versailles.Close; this still ends a close asked of the window itself.
        ui::fire(ACTION_CLOSE);
        return 0;
    case WM_ENDSESSION:
        // The person is leaving Windows, or something needs the files of the app.
        if (wParam) ui::fire(ACTION_CLOSE);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

} // namespace

namespace tray {

void start(bool withIcon) {
    wanted = withIcon;
    window = ui::hiddenWindow(WINDOW_CLASS, trayProc);
}

void stop() {
    removeIcon();
    if (window) DestroyWindow(window);
    window = nullptr;
    if (mark) DestroyIcon(mark);
    mark = nullptr;
    if (drawn.icon) DestroyIcon(drawn.icon);
    drawn.icon = nullptr;
    look = 0;
    tip.clear();
    items.clear();
}

HICON icon() {
    if (mark) return mark;
    Bitmap bitmap(32, 32, PixelFormat32bppARGB);
    {
        Graphics g(&bitmap);
        g.SetSmoothingMode(SmoothingModeAntiAlias);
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
    PostMessageW(running, showMessage(), 0, 0);
}

void versailles_win_ui_set_tray(void* handle, int state_code, const char* tip_utf8, const char* menu_utf8) {
    if (!handle) return;
    ui::post(handle, [state_code, says = wideFromUtf8(tip_utf8), offers = std::string(menu_utf8 ? menu_utf8 : "")] {
        look = state_code;
        tip = says;
        items = itemsIn(offers);
        showIcon();
    });
}

void versailles_win_tray_draw(int state_code, int size, uint32_t rgb, uint32_t* pixels) {
    ULONG_PTR token = 0;
    GdiplusStartupInput input;
    if (GdiplusStartup(&token, &input, nullptr) != Ok) return;
    {
        Bitmap bitmap(size, size, size * 4, PixelFormat32bppPARGB, reinterpret_cast<BYTE*>(pixels));
        Graphics graphics(&bitmap);
        graphics.Clear(Color(0, 0, 0, 0));
        draw(graphics, state_code, size, Color(0xFF000000 | rgb));
    }
    GdiplusShutdown(token);
}

} // extern "C"
