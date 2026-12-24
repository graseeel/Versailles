// win_ui.cpp - Native Win32 overlay pill, highlight, pointer guide, system
// tray, global hotkey, invocation bar and settings window for Versailles.
//
// Visual layer follows the "coss ui" dark design tokens: owner-drawn GDI+
// controls (buttons, inputs, select, switch), DWM dark/rounded chrome and
// double-buffered painting — no classic Win32 chrome.
//
// Everything runs on a dedicated UI thread. Public entry points marshal
// work through a mutex-protected command queue woken by WM_APP_DRAIN, so
// callers never touch HWNDs directly. All overlay/pointer windows are
// layered, topmost, tool-window, no-activate and excluded from capture
// (WDA_EXCLUDEFROMCAPTURE) so they never appear in screenshots.

#include "versailles_win_native.h"
#include "dobra.h"
#include "utf8.h"
#include "win_settings.h"

#include <windows.h>
#include <windowsx.h>
#include <commctrl.h>
#include <dwmapi.h>
#include <gdiplus.h>
#include <shellapi.h>
#include <wtsapi32.h>

#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <cwctype>
#include <functional>
#include <future>
#include <map>
#include <memory>
#include <mutex>
#include <sstream>
#include <string>
#include <vector>

#pragma comment(lib, "gdiplus.lib")
#pragma comment(lib, "dwmapi.lib")
#pragma comment(lib, "comctl32.lib")
#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "wtsapi32.lib")

namespace {

constexpr UINT WM_APP_DRAIN = WM_APP + 1;
constexpr UINT_PTR IDT_PILL_ANIM = 1;
constexpr UINT_PTR IDT_HIGHLIGHT_PULSE = 2;
constexpr UINT_PTR IDT_POINTER_PULSE = 3;
constexpr UINT_PTR IDT_ANSWER_READ = 4;
constexpr UINT_PTR IDT_PILL_READ = 5;
constexpr UINT_PTR IDT_INPUT_BACK = 6;
constexpr UINT_PTR IDT_ANSWER_GLASS = 7;
constexpr UINT_PTR IDT_INVOCATION_VOICE = 8;
constexpr int HOTKEY_ID = 0x565349; // "VSI"

// ---------------------------------------------------------------------------
// coss ui design tokens, in the Mac's navy and ice (dobra.h)
// ---------------------------------------------------------------------------
namespace coss {

constexpr COLORREF kBg = RGB(10, 16, 38);              // #0A1026 --background
constexpr COLORREF kFrameBg = RGB(8, 13, 32);         // #080D20 outer Frame
constexpr COLORREF kCardBg = RGB(17, 26, 56);          // #111A38 card/FramePanel
constexpr COLORREF kPopoverBg = RGB(21, 32, 74);       // #15204A --popover
constexpr COLORREF kInputBg = RGB(12, 20, 48);         // #0C1430 input fill
constexpr COLORREF kFg = RGB(255, 255, 255);           // #FFFFFF --foreground
constexpr COLORREF kFgSecondary = RGB(213, 220, 240);  // #D5DCF0
constexpr COLORREF kMutedFg = RGB(163, 177, 212);      // #A3B1D4 --muted-foreground
constexpr COLORREF kSubtleFg = RGB(135, 148, 186);     // #8794BA captions

constexpr COLORREF kPrimary = RGB(169, 237, 255);
constexpr COLORREF kPrimaryHover = RGB(255, 255, 255);
constexpr COLORREF kPrimaryPressed = RGB(143, 214, 236);
constexpr COLORREF kPrimaryFg = RGB(6, 20, 50);       // #061432 on white buttons

constexpr COLORREF kOutlineBg = RGB(26, 38, 80);       // #1A2650
constexpr COLORREF kOutlineHover = RGB(37, 52, 106);    // #25346A hover
constexpr COLORREF kOutlinePressed = RGB(46, 63, 124);  // #2E3F7C

constexpr COLORREF kBorderColor = RGB(37, 49, 92);     // #25315C window border
constexpr COLORREF kSeparator = RGB(28, 38, 80);       // #1C2650 hairlines
constexpr COLORREF kFrameBorder = RGB(26, 36, 72);     // #1A2448 frame edge
constexpr COLORREF kPanelBorder = RGB(34, 48, 95);     // #22305F panel edge
constexpr COLORREF kInputBorderColor = RGB(43, 58, 112);   // #2B3A70
constexpr COLORREF kInputBorderHoverColor = RGB(74, 95, 158); // #4A5F9E
constexpr COLORREF kGhostHover = RGB(26, 38, 80);         // #1A2650 ghost hover
constexpr COLORREF kTrackOff = RGB(37, 49, 92);        // #25315C switch track
constexpr COLORREF kThumbOff = RGB(163, 177, 212);     // #A3B1D4
constexpr COLORREF kThumbOn = RGB(6, 20, 50);         // #061432
constexpr COLORREF kMenuItemHover = RGB(34, 48, 99);   // #223063

// GDI+ Color versions (with alpha) for translucent fills/borders.
const Gdiplus::Color kBorder = Gdiplus::Color(255, 34, 48, 95);          // #22305F
const Gdiplus::Color kBorderSubtle = Gdiplus::Color(255, 28, 38, 80);    // #1C2650
const Gdiplus::Color kInputBorder = Gdiplus::Color(255, 43, 58, 112);
const Gdiplus::Color kInputBorderHover = Gdiplus::Color(255, 74, 95, 158);
const Gdiplus::Color kFocusBorder = Gdiplus::Color(255, 169, 237, 255);
const Gdiplus::Color kFocusRing = Gdiplus::Color(58, 169, 237, 255);
const Gdiplus::Color kDestructiveFill = Gdiplus::Color(26, 239, 68, 68);   // rgba(239,68,68,.10)
const Gdiplus::Color kDestructiveBorder = Gdiplus::Color(87, 239, 68, 68); // rgba(239,68,68,.34)
const Gdiplus::Color kDestructiveHoverFill = Gdiplus::Color(38, 239, 68, 68);
const Gdiplus::Color kDestructiveHoverBorder = Gdiplus::Color(120, 239, 68, 68);

// Semantic colors.
constexpr COLORREF kSuccessDot = RGB(16, 185, 129);    // #10B981
constexpr COLORREF kSuccessText = RGB(52, 211, 153);   // #34D399
constexpr COLORREF kWarningDot = RGB(245, 158, 11);    // #F59E0B
constexpr COLORREF kWarningText = RGB(251, 191, 36);   // #FBBF24
constexpr COLORREF kDestructiveDot = RGB(239, 68, 68); // #EF4444
constexpr COLORREF kDestructiveText = RGB(248, 113, 113); // #F87171

const Gdiplus::Color kSuccessBadgeFill = Gdiplus::Color(34, 16, 185, 129);
const Gdiplus::Color kSuccessBadgeBorder = Gdiplus::Color(72, 16, 185, 129);
const Gdiplus::Color kWarningBadgeFill = Gdiplus::Color(34, 245, 158, 11);
const Gdiplus::Color kWarningBadgeBorder = Gdiplus::Color(72, 245, 158, 11);
const Gdiplus::Color kDestructiveBadgeFill = Gdiplus::Color(34, 239, 68, 68);
const Gdiplus::Color kDestructiveBadgeBorder = Gdiplus::Color(78, 239, 68, 68);
const Gdiplus::Color kInfoBadgeFill = Gdiplus::Color(34, 59, 130, 246);
const Gdiplus::Color kInfoBadgeBorder = Gdiplus::Color(72, 59, 130, 246);

} // namespace coss

// ---------------------------------------------------------------------------
// Engine state
// ---------------------------------------------------------------------------

struct UiEngine {
    // Threading
    HANDLE thread = nullptr;
    DWORD threadId = 0;
    HANDLE readyEvent = nullptr;
    std::atomic<bool> stopRequested{false};
    bool enableShell = false;

    // Callback into Swift
    versailles_win_ui_action_callback callback = nullptr;
    void* callbackContext = nullptr;

    // Host window (hidden, never activated) + command queue
    HWND hostHwnd = nullptr;
    std::mutex queueMutex;
    std::vector<std::function<void()>> queue;

    // Overlay pill state (UI thread only except pillScreenRect/pillVisible)
    HWND pillHwnd = nullptr;
    int pillState = 0;
    std::string pillTitle;
    std::string pillDetail;
    std::string confirmId;
    std::string confirmSummary;
    std::string confirmRisk;
    std::string confirmHint;
    std::string confirmInvitation;
    double confirmDeadline = 0; // dobra::seconds()
    std::atomic<float> audioLevel{0.0f};
    std::mutex pillRectMutex;
    RECT pillScreenRect{};
    /// Pill button hit rects in layered-window client coords, set by renderPill.
    RECT pillApproveRectLocal{};
    RECT pillDenyRectLocal{};
    RECT pillStopRectLocal{};
    int pillHoverButton = 0; // 0=none, 1=stop, 2=approve, 3=deny
    std::atomic<bool> pillVisible{false};
    bool pillOnScreen = false;  // also while it leaves
    int pillDrawnState = 0;
    dobra::Motion pillMotion;
    dobra::Glass pillGlass;
    bool pillHolding = false; // a failure or a notice still being read

    // Streaming answer panel (same layered surface and placement as the pill).
    HWND answerHwnd = nullptr;
    dobra::Glass answerGlass;
    std::string answerText;
    bool answerComplete = false;
    bool answerVisible = false;
    bool answerAutoScroll = true;
    int answerScroll = 0;
    int answerContentHeight = 0;
    int answerViewportHeight = 0;
    std::atomic<bool> answerShown{false};
    std::mutex answerRectMutex;
    RECT answerScreenRect{};

    // Highlight + pointer state
    HWND highlightHwnd = nullptr;
    double hlX = 0, hlY = 0, hlW = 0, hlH = 0;
    int hlStyle = 0;
    double hlStart = 0;
    bool hlVisible = false;

    HWND pointerHwnd = nullptr;
    double ptrX = 0, ptrY = 0;
    int ptrMode = 0;
    double ptrStart = 0;

    // Shell state
    HICON trayIconHandle = nullptr;
    bool trayAdded = false;
    int hotkeyId = HOTKEY_ID;       // or the one after it: the next shortcut is registered before this one goes
    UINT registeredHotkeyVk = 0;
    UINT registeredHotkeyMods = 0;
    std::wstring hotkeyName;

    // Invocation bar
    HWND invocationHwnd = nullptr;
    HWND invocationGlass = nullptr; // behind it: the edge and the shadow
    dobra::Glass invocationBehind;
    COLORREF invocationField = 0;   // the field's color over that glass
    HWND invocationEdit = nullptr;
    std::string invocationStatusText;
    bool invocationShown = false;
    bool invocationHears = false;     // opened to speak or type: it shows the listening, not the pill
    bool invocationListening = false; // the microphone is open for it
    HFONT invocationFont = nullptr;

    // Settings window
    HWND settingsHwnd = nullptr;
    HWND settingsProvider = nullptr;   // coss::Select trigger (owner-drawn)
    HWND settingsBaseURL = nullptr;    // EDIT child
    HWND settingsModel = nullptr;      // EDIT child
    HWND settingsApiKey = nullptr;     // EDIT child (password)
    HWND settingsShareDecision = nullptr; // coss::Switch (shared-key services)
    HWND settingsSttEnabled = nullptr;// coss::Switch
    HWND settingsSttModel = nullptr;   // EDIT child
    HWND settingsPersonalWords = nullptr; // EDIT child (comma-separated)
    HWND settingsSilent = nullptr;     // coss::Switch
    HWND settingsBrowserHistory = nullptr; // coss::Switch
    HWND settingsLowersSound = nullptr;    // coss::Switch
    HWND settingsVoice = nullptr;          // coss::Button, opens the voice menu
    std::string voiceStatusText, voiceMenuText;
    std::string settingsStatusText;
    int settingsStatusOk = -1;
    std::string settingsHardwareText;
    std::string settingsPermissionsText;
    bool settingsOnboarding = false;
    int selectedProvider = 0;

    // Select dropdown popup
    HWND selectPopup = nullptr;
    HWND selectAnchor = nullptr;
    int selectHover = -1;

    // Shared control state (buttons, switches, select trigger, inputs)
    struct ControlState {
        int variant = 0;   // CossVariant
        bool hovered = false;
        bool pressed = false;
        bool on = false;   // switch state / select-open state
        bool focused = false;
    };
    std::map<HWND, ControlState> controls;

    struct InputFieldBox {
        HWND parent = nullptr;
        HWND edit = nullptr;
        RECT box{};         // outer visual rect in parent client coords
        bool hovered = false;
        bool focused = false;
    };
    std::vector<InputFieldBox> inputBoxes;

    // Settings layout (computed per DPI)
    struct SettingsLayout {
        int clientW = 0;
        int clientH = 0;
        int footerTop = 0;
        RECT frame1{}, panel1{};
        RECT frame2{}, panel2{};
        RECT frame3{}, panel3{};
        RECT lblProvider{}, selProvider{};
        RECT lblBaseURL{}, boxBaseURL{};
        RECT lblModel{}, boxModel{}, lblApiKey{}, boxApiKey{};
        RECT rowShareDecision{}, swShareDecision{};
        RECT statusSlot{};
        RECT rowStt{}, swStt{};
        RECT lblSttModel{}, boxSttModel{};
        RECT rowPersonalWords{}, boxPersonalWords{};
        RECT rowSilent{}, swSilent{};
        RECT rowBrowserHistory{}, swBrowserHistory{};
        RECT rowLowersSound{}, swLowersSound{};
        RECT rowVoice{}, btnVoice{};
        RECT btnTest{}, btnClose{}, btnSave{};
    };
    SettingsLayout settingsLayout;

    // Settings window fonts (HFONT, created in relayoutSettings)
    HFONT setFontTitle = nullptr;
    HFONT setFontHeading = nullptr;
    HFONT setFontLabel = nullptr;
    HFONT setFontBody = nullptr;
    HFONT setFontSmall = nullptr;
    HFONT setFontMono = nullptr;
    HFONT setFontEdit = nullptr;

    // GDI+
    ULONG_PTR gdiplusToken = 0;
};

UiEngine* g_engine = nullptr;

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------

void fireAction(UiEngine* engine, int actionId, const char* payload) {
    if (engine && engine->callback) {
        engine->callback(actionId, payload ? payload : "", engine->callbackContext);
    }
}

void postCommand(UiEngine* engine, std::function<void()> command) {
    if (!engine) return;
    {
        std::lock_guard<std::mutex> lock(engine->queueMutex);
        engine->queue.push_back(std::move(command));
    }
    if (engine->hostHwnd) {
        PostMessageW(engine->hostHwnd, WM_APP_DRAIN, 0, 0);
    }
}

// ---------------------------------------------------------------------------
// DPI scaling
// ---------------------------------------------------------------------------

UINT dpiForWindow(HWND hwnd) {
    if (hwnd) {
        UINT dpi = GetDpiForWindow(hwnd);
        if (dpi != 0) return dpi;
    }
    HDC dc = GetDC(nullptr);
    int dpi = dc ? GetDeviceCaps(dc, LOGPIXELSX) : 96;
    if (dc) ReleaseDC(nullptr, dc);
    return dpi ? static_cast<UINT>(dpi) : 96;
}

int S(HWND hwnd, int px) {
    return MulDiv(px, static_cast<int>(dpiForWindow(hwnd)), 96);
}

float S(HWND hwnd, float px) {
    return px * static_cast<float>(dpiForWindow(hwnd)) / 96.0f;
}

// ---------------------------------------------------------------------------
// Flat JSON helpers (string/bool values only)
// ---------------------------------------------------------------------------

std::string jsonEscape(const std::string& value) {
    std::string out;
    out.reserve(value.size() + 8);
    for (char c : value) {
        switch (c) {
        case '"': out += "\\\""; break;
        case '\\': out += "\\\\"; break;
        case '\n': out += "\\n"; break;
        case '\r': out += "\\r"; break;
        case '\t': out += "\\t"; break;
        default:
            if (static_cast<unsigned char>(c) < 0x20) {
                char buf[8];
                snprintf(buf, sizeof(buf), "\\u%04x", c);
                out += buf;
            } else {
                out += c;
            }
        }
    }
    return out;
}

size_t jsonFindKey(const std::string& json, const std::string& key, size_t from = 0) {
    std::string needle = "\"" + key + "\"";
    return json.find(needle, from);
}

std::string jsonGetString(const std::string& json, const std::string& key, const std::string& fallback) {
    size_t pos = jsonFindKey(json, key);
    if (pos == std::string::npos) return fallback;
    pos = json.find(':', pos + key.size() + 2);
    if (pos == std::string::npos) return fallback;
    ++pos;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t' || json[pos] == '\n' || json[pos] == '\r')) ++pos;
    if (pos >= json.size() || json[pos] != '"') return fallback;
    ++pos;
    std::string out;
    while (pos < json.size()) {
        char c = json[pos++];
        if (c == '"') break;
        if (c == '\\' && pos < json.size()) {
            char esc = json[pos++];
            switch (esc) {
            case 'n': out += '\n'; break;
            case 'r': out += '\r'; break;
            case 't': out += '\t'; break;
            case '"': out += '"'; break;
            case '\\': out += '\\'; break;
            case '/': out += '/'; break;
            case 'u':
                if (pos + 4 <= json.size()) {
                    unsigned code = 0;
                    for (int i = 0; i < 4; ++i) {
                        char h = json[pos++];
                        code <<= 4;
                        if (h >= '0' && h <= '9') code += h - '0';
                        else if (h >= 'a' && h <= 'f') code += h - 'a' + 10;
                        else if (h >= 'A' && h <= 'F') code += h - 'A' + 10;
                    }
                    if (code < 0x80) {
                        out += static_cast<char>(code);
                    } else if (code < 0x800) {
                        out += static_cast<char>(0xC0 | (code >> 6));
                        out += static_cast<char>(0x80 | (code & 0x3F));
                    } else {
                        out += static_cast<char>(0xE0 | (code >> 12));
                        out += static_cast<char>(0x80 | ((code >> 6) & 0x3F));
                        out += static_cast<char>(0x80 | (code & 0x3F));
                    }
                }
                break;
            default: out += esc; break;
            }
        } else {
            out += c;
        }
    }
    return out;
}

bool jsonGetBool(const std::string& json, const std::string& key, bool fallback) {
    size_t pos = jsonFindKey(json, key);
    if (pos == std::string::npos) return fallback;
    pos = json.find(':', pos + key.size() + 2);
    if (pos == std::string::npos) return fallback;
    pos = json.find_first_not_of(" \t\n\r", pos + 1);
    if (pos == std::string::npos) return fallback;
    if (json.compare(pos, 4, "true") == 0) return true;
    if (json.compare(pos, 5, "false") == 0) return false;
    return fallback;
}

// ---------------------------------------------------------------------------
// GDI+ drawing helpers
// ---------------------------------------------------------------------------

using namespace Gdiplus;

struct LayeredSurface {
    HDC screenDC = nullptr;
    HDC memDC = nullptr;
    HBITMAP dib = nullptr;
    void* bits = nullptr;
    int width = 0;
    int height = 0;

    LayeredSurface() = default;
    LayeredSurface(const LayeredSurface&) = delete;
    ~LayeredSurface() { destroy(); }

    bool create(int w, int h) {
        destroy();
        width = w;
        height = h;
        screenDC = GetDC(nullptr);
        if (!screenDC) return false;
        memDC = CreateCompatibleDC(screenDC);
        if (!memDC) { releaseDC(); return false; }
        // BITMAPV4HEADER with an alpha mask yields a 32bppPARGB DIB, so
        // GDI+ writes premultiplied alpha that UpdateLayeredWindow expects.
        BITMAPV4HEADER bmi{};
        bmi.bV4Size = sizeof(BITMAPV4HEADER);
        bmi.bV4Width = w;
        bmi.bV4Height = -h; // top-down
        bmi.bV4Planes = 1;
        bmi.bV4BitCount = 32;
        bmi.bV4V4Compression = BI_BITFIELDS;
        bmi.bV4RedMask = 0x00FF0000;
        bmi.bV4GreenMask = 0x0000FF00;
        bmi.bV4BlueMask = 0x000000FF;
        bmi.bV4AlphaMask = 0xFF000000;
        bmi.bV4CSType = LCS_sRGB;
        dib = CreateDIBSection(memDC, reinterpret_cast<BITMAPINFO*>(&bmi), DIB_RGB_COLORS, &bits, nullptr, 0);
        if (!dib) { cleanupDC(); return false; }
        // Zero -> fully transparent.
        memset(bits, 0, static_cast<size_t>(w) * h * 4);
        SelectObject(memDC, dib);
        return true;
    }

    void destroy() {
        // The DC first: Windows does not delete a bitmap still selected in one.
        cleanupDC();
        if (dib) { DeleteObject(dib); dib = nullptr; }
        bits = nullptr;
        width = height = 0;
    }
    void releaseDC() { if (screenDC) { ReleaseDC(nullptr, screenDC); screenDC = nullptr; } }
    void cleanupDC() { if (memDC) { DeleteDC(memDC); memDC = nullptr; } releaseDC(); }
};

void presentLayered(HWND hwnd, LayeredSurface& surface, int x, int y) {
    if (!hwnd || !surface.memDC) return;
    SIZE size{surface.width, surface.height};
    POINT dst{x, y};
    POINT src{0, 0};
    BLENDFUNCTION blend{AC_SRC_OVER, 0, 255, AC_SRC_ALPHA};
    UpdateLayeredWindow(hwnd, surface.screenDC, &dst, &size, surface.memDC, &src, 0, &blend, ULW_ALPHA);
}

void roundRectPath(GraphicsPath& path, const RectF& rect, REAL radius) {
    REAL d = radius * 2;
    path.Reset();
    path.AddArc(rect.X, rect.Y, d, d, 180, 90);
    path.AddArc(rect.X + rect.Width - d, rect.Y, d, d, 270, 90);
    path.AddArc(rect.X + rect.Width - d, rect.Y + rect.Height - d, d, d, 0, 90);
    path.AddArc(rect.X, rect.Y + rect.Height - d, d, d, 90, 90);
    path.CloseFigure();
}

RectF inflateRect(const RectF& r, REAL amount) {
    return RectF(r.X - amount, r.Y - amount, r.Width + amount * 2, r.Height + amount * 2);
}

RECT inflateRectPx(const RECT& r, int amount) {
    return RECT{r.left - amount, r.top - amount, r.right + amount, r.bottom + amount};
}

// Measures text bounds inside a box; wrapping is allowed so callers get
// the wrapped height for multi-line content.
SizeF measureText(Graphics& g, const std::wstring& text, Font& font, REAL boxWidth) {
    StringFormat format;
    RectF layout(0, 0, boxWidth, 10000);
    RectF bounds;
    g.MeasureString(text.c_str(), -1, &font, layout, &format, &bounds);
    return SizeF(bounds.Width, bounds.Height);
}

// Draws wrapped text clipped to a rect.
void drawWrappedText(Graphics& g, const std::wstring& text, Font& font, Brush& brush, const RectF& box) {
    StringFormat format;
    format.SetTrimming(StringTrimmingEllipsisCharacter);
    RectF layout = box;
    g.DrawString(text.c_str(), -1, &font, layout, &format, &brush);
}

// GDI+ FontFamily isn't copyable/assignable, so probe the preferred face and
// hand back a plain name for the caller to construct with.
const wchar_t* pickFamily(const wchar_t* preferred, const wchar_t* fallback) {
    FontFamily probe(preferred);
    return probe.GetLastStatus() == Ok ? preferred : fallback;
}

// GDI+ Font view of an HFONT (caller keeps the HFONT alive).
std::unique_ptr<Font> fontFromHfont(HFONT hfont) {
    if (!hfont) return nullptr;
    LOGFONTW lf{};
    if (GetObjectW(hfont, sizeof(lf), &lf) == 0) return nullptr;
    INT style = FontStyleRegular;
    if (lf.lfWeight >= FW_SEMIBOLD) style |= FontStyleBold;
    if (lf.lfItalic) style |= FontStyleItalic;
    REAL em = static_cast<REAL>(-lf.lfHeight);
    if (em <= 0) em = 13;
    return std::make_unique<Font>(lf.lfFaceName, em, style, UnitPixel);
}

Color colorFromRgb(COLORREF c, BYTE alpha = 255) {
    return Color(alpha, static_cast<BYTE>(GetRValue(c)),
                 static_cast<BYTE>(GetGValue(c)), static_cast<BYTE>(GetBValue(c)));
}

HFONT makeFont(HWND hwnd, int px, int weight, const wchar_t* face = L"Segoe UI") {
    int h = -MulDiv(px, static_cast<int>(dpiForWindow(hwnd)), 96);
    return CreateFontW(h, 0, 0, 0, weight, 0, 0, 0, DEFAULT_CHARSET,
                       OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                       DEFAULT_PITCH | FF_SWISS, face);
}

// ---------------------------------------------------------------------------
// DWM chrome helper
// ---------------------------------------------------------------------------

void applyCossWindowChrome(HWND hwnd, bool caption) {
    if (!hwnd) return;
    BOOL dark = TRUE;
    DwmSetWindowAttribute(hwnd, 20 /*DWMWA_USE_IMMERSIVE_DARK_MODE*/, &dark, sizeof(dark));
    int corner = 2; // DWMWCP_ROUND
    DwmSetWindowAttribute(hwnd, 33 /*DWMWA_WINDOW_CORNER_PREFERENCE*/, &corner, sizeof(corner));
    COLORREF border = coss::kBorderColor;
    DwmSetWindowAttribute(hwnd, 34 /*DWMWA_BORDER_COLOR*/, &border, sizeof(border));
    if (caption) {
        COLORREF captionColor = coss::kBg;
        COLORREF textColor = coss::kFg;
        DwmSetWindowAttribute(hwnd, 35 /*DWMWA_CAPTION_COLOR*/, &captionColor, sizeof(captionColor));
        DwmSetWindowAttribute(hwnd, 36 /*DWMWA_TEXT_COLOR*/, &textColor, sizeof(textColor));
    }
}

// ---------------------------------------------------------------------------
// coss owner-drawn controls
// ---------------------------------------------------------------------------

// Button variants stored in ControlState::variant.
enum CossVariant {
    kBtnPrimary = 1,
    kBtnOutline = 2,
    kBtnGhost = 3,
    kBtnDestructive = 4,
    kBtnSelect = 6,   // select trigger (same visuals as an input)
    kBtnSwitch = 7,   // toggle switch (state in ControlState::on)
    kBtnGlassMic = 8, // the invocation bar's
    kBtnGlassSend = 9,
    kBtnGlassClose = 10,
};

void invalidateControl(UiEngine* e, HWND control) {
    (void)e;
    // Invalidating the owner-draw control itself makes Windows route a
    // WM_PAINT through the parent as WM_DRAWITEM.
    if (control) InvalidateRect(control, nullptr, FALSE);
}

// Subclass for owner-drawn buttons / switches / select trigger: hover,
// press and hand-cursor feedback. Toggle switches flip ControlState::on.
LRESULT CALLBACK cossControlProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam,
                                 UINT_PTR, DWORD_PTR refData) {
    UiEngine* e = reinterpret_cast<UiEngine*>(refData);
    if (!e) return DefSubclassProc(hwnd, msg, wParam, lParam);
    auto it = e->controls.find(hwnd);
    bool known = it != e->controls.end();
    switch (msg) {
    case WM_MOUSEMOVE:
        if (known && !it->second.hovered) {
            it->second.hovered = true;
            TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd, 0};
            TrackMouseEvent(&tme);
            invalidateControl(e, hwnd);
        }
        return 0;
    case WM_MOUSELEAVE:
        if (known && it->second.hovered) {
            it->second.hovered = false;
            invalidateControl(e, hwnd);
        }
        return 0;
    case WM_LBUTTONDOWN:
        if (known) {
            it->second.pressed = true;
            invalidateControl(e, hwnd);
        }
        return DefSubclassProc(hwnd, msg, wParam, lParam);
    case WM_LBUTTONUP:
        if (known) {
            it->second.pressed = false;
            invalidateControl(e, hwnd);
            if (it->second.variant == kBtnSwitch) {
                it->second.on = !it->second.on;
                invalidateControl(e, hwnd);
            }
        }
        return DefSubclassProc(hwnd, msg, wParam, lParam);
    case WM_KEYDOWN:
        if (known && it->second.variant == kBtnSwitch && wParam == VK_SPACE) {
            it->second.on = !it->second.on;
            invalidateControl(e, hwnd);
            return 0;
        }
        break;
    case WM_SETCURSOR:
        if (known && LOWORD(lParam) == HTCLIENT) {
            SetCursor(LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_HAND)));
            return TRUE;
        }
        break;
    case WM_NCDESTROY:
        e->controls.erase(hwnd);
        break;
    }
    return DefSubclassProc(hwnd, msg, wParam, lParam);
}

// Paints one coss button variant into a rect. `state` supplies hover/press/on.
void paintCossButton(Graphics& g, const RectF& rc, int variant,
                     const UiEngine::ControlState& state, const std::wstring& label,
                     HFONT fontH, HWND dpiHwnd) {
    REAL radius = S(dpiHwnd, 8);
    bool hovered = state.hovered;
    bool pressed = state.pressed;

    RectF box = rc;
    GraphicsPath path;
    roundRectPath(path, box, radius);

    auto fillRound = [&](const Color& c, REAL grow = 0) {
        GraphicsPath p;
        roundRectPath(p, grow == 0 ? box : inflateRect(box, -grow), radius);
        SolidBrush b(c);
        g.FillPath(&b, &p);
    };

    COLORREF fillRgb = 0, borderRgb = 0, textRgb = coss::kFg;
    bool drawBorder = false;
    bool drawFill = true;

    switch (variant) {
    case kBtnPrimary:
        fillRgb = pressed ? coss::kPrimaryPressed : (hovered ? coss::kPrimaryHover : coss::kPrimary);
        textRgb = coss::kPrimaryFg;
        break;
    case kBtnOutline:
        fillRgb = pressed ? coss::kOutlinePressed : (hovered ? coss::kOutlineHover : coss::kOutlineBg);
        textRgb = coss::kFg;
        drawBorder = true;
        borderRgb = coss::kInputBorderColor;
        break;
    case kBtnGhost:
        drawFill = hovered || pressed;
        if (drawFill) fillRgb = pressed ? coss::kOutlinePressed : coss::kGhostHover;
        textRgb = hovered ? coss::kFg : coss::kFgSecondary;
        break;
    case kBtnDestructive:
        textRgb = coss::kDestructiveText;
        drawBorder = true;
        {
            GraphicsPath p;
            roundRectPath(p, box, radius);
            SolidBrush b(hovered ? coss::kDestructiveHoverFill : coss::kDestructiveFill);
            g.FillPath(&b, &p);
            Pen pen(hovered ? coss::kDestructiveHoverBorder : coss::kDestructiveBorder, 1.0f);
            g.DrawPath(&pen, &p);
        }
        drawFill = false;
        break;
    case kBtnSelect:
        fillRgb = coss::kInputBg;
        textRgb = coss::kFg;
        drawBorder = true;
        borderRgb = hovered ? coss::kInputBorderHoverColor : coss::kInputBorderColor;
        break;
    default:
        fillRgb = coss::kOutlineBg;
        break;
    }

    if (variant == kBtnSwitch) {
        // 38x22 pill track + 16px thumb.
        REAL tw = S(dpiHwnd, 38), th = S(dpiHwnd, 22);
        RectF track(box.X + (box.Width - tw) / 2, box.Y + (box.Height - th) / 2, tw, th);
        GraphicsPath tp;
        roundRectPath(tp, track, th / 2);
        SolidBrush tb(state.on ? colorFromRgb(coss::kPrimary) : colorFromRgb(coss::kTrackOff));
        g.FillPath(&tb, &tp);
        if (!state.on) {
            Pen tp2(Color(255, 58, 58, 66), 1.0f);
            g.DrawPath(&tp2, &tp);
        }
        REAL thumb = S(dpiHwnd, 16);
        REAL tx = state.on ? track.X + tw - thumb - S(dpiHwnd, 3) : track.X + S(dpiHwnd, 3);
        REAL ty = track.Y + (th - thumb) / 2;
        SolidBrush thb(state.on ? colorFromRgb(coss::kThumbOn) : colorFromRgb(coss::kThumbOff));
        g.FillEllipse(&thb, tx, ty, thumb, thumb);
        return;
    }

    if (drawFill) {
        SolidBrush fb(Color(255, GetRValue(fillRgb), GetGValue(fillRgb), GetBValue(fillRgb)));
        g.FillPath(&fb, &path);
    }
    if (drawBorder) {
        Pen bp(Color(255, GetRValue(borderRgb), GetGValue(borderRgb), GetBValue(borderRgb)), 1.0f);
        g.DrawPath(&bp, &path);
        // Subtle 1px bottom inner shadow for outline/primary-adjacent depth.
        if (variant == kBtnOutline) {
            Pen sp(Color(40, 0, 0, 0), 1.0f);
            g.DrawLine(&sp, box.X + radius, box.Y + box.Height - 1.5f,
                       box.X + box.Width - radius, box.Y + box.Height - 1.5f);
        }
    }

    // Select trigger: left-aligned label + vector chevron on the right.
    if (variant == kBtnSelect) {
        std::unique_ptr<Font> sfnt = fontFromHfont(fontH);
        if (sfnt && !label.empty()) {
            SolidBrush tb(Color(255, GetRValue(textRgb), GetGValue(textRgb), GetBValue(textRgb)));
            StringFormat sf;
            sf.SetLineAlignment(StringAlignmentCenter);
            sf.SetTrimming(StringTrimmingEllipsisCharacter);
            RectF tr(box.X + S(dpiHwnd, 12), box.Y,
                     box.Width - S(dpiHwnd, 44), box.Height);
            g.DrawString(label.c_str(), -1, sfnt.get(), tr, &sf, &tb);
        }
        REAL cx = box.X + box.Width - S(dpiHwnd, 20);
        REAL cy = box.Y + box.Height / 2;
        REAL s = S(dpiHwnd, 4);
        Pen ch(Color(255, GetRValue(coss::kMutedFg), GetGValue(coss::kMutedFg), GetBValue(coss::kMutedFg)),
               S(dpiHwnd, 1.5f));
        ch.SetStartCap(LineCapRound);
        ch.SetEndCap(LineCapRound);
        g.DrawLine(&ch, cx - s, cy - s * 0.3f, cx, cy + s * 0.5f);
        g.DrawLine(&ch, cx, cy + s * 0.5f, cx + s, cy - s * 0.3f);
        return;
    }

    // Text.
    std::unique_ptr<Font> f = fontFromHfont(fontH);
    if (!f) return;
    SolidBrush tb(Color(255, GetRValue(textRgb), GetGValue(textRgb), GetBValue(textRgb)));
    StringFormat sf;
    sf.SetAlignment(StringAlignmentCenter);
    sf.SetLineAlignment(StringAlignmentCenter);
    sf.SetTrimming(StringTrimmingEllipsisCharacter);
    RectF textRect = box;
    if (!label.empty()) {
        g.DrawString(label.c_str(), -1, f.get(), textRect, &sf, &tb);
    }
}

void drawInvocation(UiEngine* e, HWND hwnd, Graphics& g);
void drawInvocationButton(Graphics& g, const RectF& r, int variant, const UiEngine::ControlState& state, REAL s);

// WM_DRAWITEM dispatcher for owner-drawn children. Returns true when the
// item was a coss control and got painted.
bool drawOwnerDrawItem(UiEngine* e, HWND parent, const DRAWITEMSTRUCT* dis) {
    if (!e || !dis || dis->CtlType != ODT_BUTTON) return false;
    HWND item = dis->hwndItem;
    auto it = e->controls.find(item);
    int variant = it != e->controls.end() ? it->second.variant : kBtnOutline;
    UiEngine::ControlState state;
    if (it != e->controls.end()) state = it->second;
    if ((dis->itemState & ODS_DISABLED) && variant != kBtnSwitch) {
        // Dimmed pass: reuse ghost look.
        variant = kBtnGhost;
    }
    // Double-buffer the item.
    RECT rc = dis->rcItem;
    int w = rc.right - rc.left, h = rc.bottom - rc.top;
    if (w <= 0 || h <= 0) return true;
    HDC memDC = CreateCompatibleDC(dis->hDC);
    HBITMAP bmp = CreateCompatibleBitmap(dis->hDC, w, h);
    HGDIOBJ oldBmp = SelectObject(memDC, bmp);
    Graphics g(memDC);
    g.SetSmoothingMode(SmoothingModeAntiAlias);
    g.SetTextRenderingHint(TextRenderingHintAntiAliasGridFit);
    g.SetCompositingQuality(CompositingQualityHighQuality);
    if (variant >= kBtnGlassMic) {
        g.SetCompositingQuality(CompositingQualityDefault); // the same blending as the glass around it
        POINT origin{0, 0};
        MapWindowPoints(item, parent, &origin, 1);
        const GraphicsState saved = g.Save();
        g.TranslateTransform(static_cast<REAL>(-origin.x), static_cast<REAL>(-origin.y));
        drawInvocation(e, parent, g);
        g.Restore(saved);
        drawInvocationButton(g, RectF(0, 0, static_cast<REAL>(w), static_cast<REAL>(h)), variant, state, S(parent, 1.0f));
        BitBlt(dis->hDC, rc.left, rc.top, w, h, memDC, 0, 0, SRCCOPY);
        SelectObject(memDC, oldBmp);
        DeleteObject(bmp);
        DeleteDC(memDC);
        return true;
    }
    // Clear behind the control: the select trigger and the switches sit on a
    // card panel, so their anti-aliased edges blend into kCardBg; everything
    // else sits on the window background.
    const int kind = it != e->controls.end() ? it->second.variant : variant;
    COLORREF clearRgb = (kind == kBtnSelect || kind == kBtnSwitch) ? coss::kCardBg : coss::kBg;
    SolidBrush clear(Color(255, GetRValue(clearRgb), GetGValue(clearRgb), GetBValue(clearRgb)));
    g.FillRectangle(&clear, 0, 0, w, h);
    HFONT hf = reinterpret_cast<HFONT>(SendMessageW(item, WM_GETFONT, 0, 0));
    std::wstring text;
    int len = GetWindowTextLengthW(item);
    if (len > 0) {
        text.resize(static_cast<size_t>(len + 1));
        GetWindowTextW(item, text.data(), len + 1);
        text.resize(static_cast<size_t>(len));
    }
    // Inset the painted control slightly so the 1px border's anti-aliased
    // edge never clips against the HWND boundary.
    REAL inset = (variant == kBtnSelect) ? 1.0f : 0.5f;
    RectF box(inset, inset, static_cast<REAL>(w) - inset * 2, static_cast<REAL>(h) - inset * 2);
    paintCossButton(g, box, variant, state, text, hf, parent);
    BitBlt(dis->hDC, rc.left, rc.top, w, h, memDC, 0, 0, SRCCOPY);
    SelectObject(memDC, oldBmp);
    DeleteObject(bmp);
    DeleteDC(memDC);
    return true;
}

HWND createCossButton(HWND parent, const wchar_t* text, int id, int x, int y, int w, int h,
                      int variant, HFONT font, HINSTANCE inst) {
    HWND btn = CreateWindowExW(0, L"BUTTON", text,
                               WS_CHILD | WS_VISIBLE | BS_OWNERDRAW | WS_TABSTOP,
                               x, y, w, h, parent, reinterpret_cast<HMENU>(id), inst, nullptr);
    if (!btn) return nullptr;
    if (font) SendMessageW(btn, WM_SETFONT, reinterpret_cast<WPARAM>(font), TRUE);
    UiEngine* e = g_engine;
    if (e) {
        e->controls[btn].variant = variant;
        SetWindowSubclass(btn, cossControlProc, 2, reinterpret_cast<DWORD_PTR>(e));
    }
    return btn;
}

// ---------------------------------------------------------------------------
// Borderless coss::Input (outer box painted by the parent)
// ---------------------------------------------------------------------------

UiEngine::InputFieldBox* findInputBox(UiEngine* e, HWND edit) {
    for (auto& box : e->inputBoxes) {
        if (box.edit == edit) return &box;
    }
    return nullptr;
}

UiEngine::InputFieldBox* ensureInputBox(UiEngine* e, HWND parent, HWND edit, const RECT& box) {
    for (auto& b : e->inputBoxes) {
        if (b.edit == edit) {
            b.box = box;
            return &b;
        }
    }
    UiEngine::InputFieldBox b;
    b.parent = parent;
    b.edit = edit;
    b.box = box;
    e->inputBoxes.push_back(b);
    return &e->inputBoxes.back();
}

void positionInputEdit(UiEngine* e, UiEngine::InputFieldBox& box) {
    if (!box.edit || !box.parent) return;
    int insetX = S(box.parent, 12);
    int insetY = S(box.parent, 4);
    int editH = (box.box.bottom - box.box.top) - insetY * 2;
    if (editH < S(box.parent, 18)) editH = S(box.parent, 18);
    int editY = box.box.top + ((box.box.bottom - box.box.top) - editH) / 2;
    SetWindowPos(box.edit, nullptr,
                 box.box.left + insetX, editY,
                 (box.box.right - box.box.left) - insetX * 2, editH,
                 SWP_NOZORDER | SWP_NOACTIVATE);
}

// Subclass for EDIT children: focus/hover drive the parent's painted frame.
LRESULT CALLBACK cossEditProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam,
                              UINT_PTR, DWORD_PTR refData) {
    UiEngine* e = reinterpret_cast<UiEngine*>(refData);
    if (!e) return DefSubclassProc(hwnd, msg, wParam, lParam);
    UiEngine::InputFieldBox* box = findInputBox(e, hwnd);
    switch (msg) {
    case WM_SETFOCUS:
    case WM_KILLFOCUS:
        if (box) {
            box->focused = (msg == WM_SETFOCUS);
            if (box->parent) {
                RECT rc = inflateRectPx(box->box, S(box->parent, 4));
                InvalidateRect(box->parent, &rc, FALSE);
            }
        }
        break;
    case WM_MOUSEMOVE:
        if (box && !box->hovered) {
            box->hovered = true;
            TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd, 0};
            TrackMouseEvent(&tme);
            if (box->parent) {
                RECT rc = inflateRectPx(box->box, S(box->parent, 4));
                InvalidateRect(box->parent, &rc, FALSE);
            }
        }
        break;
    case WM_MOUSELEAVE:
        if (box && box->hovered) {
            box->hovered = false;
            if (box->parent) {
                RECT rc = inflateRectPx(box->box, S(box->parent, 4));
                InvalidateRect(box->parent, &rc, FALSE);
            }
        }
        break;
    }
    return DefSubclassProc(hwnd, msg, wParam, lParam);
}

HWND createCossInput(HWND parent, int id, const RECT& box, bool password, HFONT font,
                     HINSTANCE inst, const wchar_t* cue) {
    DWORD style = WS_CHILD | WS_VISIBLE | ES_AUTOHSCROLL | WS_TABSTOP;
    if (password) style |= ES_PASSWORD;
    HWND edit = CreateWindowExW(0, L"EDIT", L"", style,
                                box.left, box.top, box.right - box.left, box.bottom - box.top,
                                parent, reinterpret_cast<HMENU>(id), inst, nullptr);
    if (!edit) return nullptr;
    if (font) SendMessageW(edit, WM_SETFONT, reinterpret_cast<WPARAM>(font), TRUE);
    UiEngine* e = g_engine;
    if (e) {
        UiEngine::InputFieldBox* ib = ensureInputBox(e, parent, edit, box);
        positionInputEdit(e, *ib);
        SetWindowSubclass(edit, cossEditProc, 3, reinterpret_cast<DWORD_PTR>(e));
    }
    if (cue && *cue) {
#ifdef EM_SETCUEBANNER
        SendMessageW(edit, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(cue));
#endif
    }
    return edit;
}

// Paints all coss::Input containers belonging to `parent`.
void paintInputBoxes(UiEngine* e, HWND parent, Graphics& g) {
    for (auto& box : e->inputBoxes) {
        if (box.parent != parent) continue;
        RectF rc(static_cast<REAL>(box.box.left), static_cast<REAL>(box.box.top),
                 static_cast<REAL>(box.box.right - box.box.left),
                 static_cast<REAL>(box.box.bottom - box.box.top));
        REAL radius = S(parent, 8);
        GraphicsPath path;
        roundRectPath(path, rc, radius);
        SolidBrush fill(Color(255, GetRValue(coss::kInputBg), GetGValue(coss::kInputBg), GetBValue(coss::kInputBg)));
        g.FillPath(&fill, &path);
        Color border = box.focused ? coss::kFocusBorder
                     : box.hovered ? coss::kInputBorderHover : coss::kInputBorder;
        Pen pen(border, 1.0f);
        g.DrawPath(&pen, &path);
        if (box.focused) {
            // Soft 2px focus ring just outside the container.
            GraphicsPath ringPath;
            roundRectPath(ringPath, inflateRect(rc, S(parent, 2)), radius + S(parent, 2));
            Pen ring(coss::kFocusRing, S(parent, 2.0f));
            g.DrawPath(&ring, &ringPath);
        }
    }
}

// ---------------------------------------------------------------------------
// Select dropdown (coss::Select)
// ---------------------------------------------------------------------------

const wchar_t* kProviderItems[] = {
    L"QuebraGalho",
    L"QuebraGalho (Anthropic)",
    L"OpenCode",
    L"OpenCode (Plano Go)",
    L"openAICompatible",
    L"anthropic",
    L"gemini",
    L"jev",
    L"OpenRouter",
    L"Claude (assinatura)",
};
constexpr int kProviderCount = 10;

std::string providerLabelUtf8(int index) {
    if (index < 0 || index >= kProviderCount) return {};
    return utf8FromWide(kProviderItems[index]);
}

int providerIndexForLabel(const std::string& utf8) {
    std::wstring wanted = wideFromUtf8(utf8);
    for (int i = 0; i < kProviderCount; ++i) {
        if (_wcsicmp(kProviderItems[i], wanted.c_str()) == 0) return i;
    }
    return -1;
}

// Keeps the select trigger's window text in sync with selectedProvider —
// WM_DRAWITEM reads the label via GetWindowText.
void syncSelectTriggerText(UiEngine* e) {
    if (e->settingsProvider && e->selectedProvider >= 0 && e->selectedProvider < kProviderCount) {
        SetWindowTextW(e->settingsProvider, kProviderItems[e->selectedProvider]);
        invalidateControl(e, e->settingsProvider);
    }
}

std::string editTextUtf8(HWND hwnd) {
    if (!hwnd) return {};
    int len = GetWindowTextLengthW(hwnd);
    if (len <= 0) return {};
    std::wstring buf(static_cast<size_t>(len + 1), L'\0');
    GetWindowTextW(hwnd, buf.data(), len + 1);
    buf.resize(static_cast<size_t>(len));
    return utf8FromWide(buf);
}

void setEditTextUtf8(HWND hwnd, const std::string& value) {
    if (hwnd) SetWindowTextW(hwnd, wideFromUtf8(value).c_str());
}

// Preset auto-fill on provider switch: only overwrite fields that are empty
// or still hold a known preset value, so custom endpoints survive.
void applyProviderPreset(UiEngine* e, const std::string& provider) {
    static const char* kPresetURLs[] = {
        "https://api.quebragalho.dev/v1",
        "https://api.quebragalho.dev",
        "https://opencode.ai/inference/anthropic",
        "https://opencode.ai/inference/openai/v1",
        "https://opencode.ai/inference/go/anthropic",
        "https://opencode.ai/inference/go/openai/v1",
        "https://api.openai.com/v1",
        "https://api.anthropic.com",
        "https://openrouter.ai/api/v1",
    };
    std::string currentURL = editTextUtf8(e->settingsBaseURL);
    bool urlIsPreset = currentURL.empty();
    for (const char* preset : kPresetURLs) {
        if (currentURL == preset) { urlIsPreset = true; break; }
    }
    std::string newURL;
    std::string newModel;
    bool clearURL = false;
    if (provider == "QuebraGalho") {
        newURL = "https://api.quebragalho.dev/v1";
        newModel = "muse-ember-1.1";
    } else if (provider == "QuebraGalho (Anthropic)") {
        newURL = "https://api.quebragalho.dev";
        newModel = "muse-ember-1.1";
    } else if (provider == "OpenCode") {
        newURL = "https://opencode.ai/inference/anthropic";
        newModel = "claude-haiku-5-5";
    } else if (provider == "OpenCode (Plano Go)") {
        newURL = "https://opencode.ai/inference/go/anthropic";
        newModel = "claude-haiku-5-5";
    } else if (provider == "openAICompatible") {
        newURL = "https://api.openai.com/v1";
    } else if (provider == "anthropic") {
        newURL = "https://api.anthropic.com";
    } else if (provider == "gemini" || provider == "jev" || provider == "Claude (assinatura)") {
        clearURL = true;
    } else if (provider == "OpenRouter") {
        newURL = "https://openrouter.ai/api/v1";
    }
    if (urlIsPreset) {
        if (clearURL) setEditTextUtf8(e->settingsBaseURL, "");
        else if (!newURL.empty()) setEditTextUtf8(e->settingsBaseURL, newURL);
    }
    std::string currentModel = editTextUtf8(e->settingsModel);
    if (provider == "Claude (assinatura)") newModel = "sonnet";
    // "sonnet" is only that preset's: no other provider keeps it.
    if (currentModel == "sonnet" ||
        (!newModel.empty() && (currentModel.empty() || currentModel == "muse-ember-1.1" || currentModel == "claude-haiku-5-5"))) {
        setEditTextUtf8(e->settingsModel, newModel);
    }
}

void updateProviderFields(UiEngine* e) {
    if (!e) return;
    std::string label = (e->selectedProvider >= 0 && e->selectedProvider < kProviderCount)
        ? providerLabelUtf8(e->selectedProvider) : "";
    bool subscription = label == "Claude (assinatura)";
    bool openCode = label == "OpenCode" || label == "OpenCode (Plano Go)";
    bool sharedKey = openCode || label == "QuebraGalho" || label == "QuebraGalho (Anthropic)";
    EnableWindow(e->settingsBaseURL, (subscription || openCode) ? FALSE : TRUE);
    EnableWindow(e->settingsApiKey, subscription ? FALSE : TRUE);
    if (e->settingsShareDecision) {
        EnableWindow(e->settingsShareDecision, sharedKey ? TRUE : FALSE);
        if (!sharedKey) e->controls[e->settingsShareDecision].on = false;
        invalidateControl(e, e->settingsShareDecision);
    }
    if (e->settingsBaseURL) InvalidateRect(e->settingsBaseURL, nullptr, FALSE);
    if (e->settingsApiKey) InvalidateRect(e->settingsApiKey, nullptr, FALSE);
}

void closeSelectPopup(UiEngine* e) {
    if (e->selectPopup) {
        DestroyWindow(e->selectPopup);
        e->selectPopup = nullptr;
    }
    e->selectAnchor = nullptr;
    e->selectHover = -1;
    if (e->settingsProvider) {
        auto it = e->controls.find(e->settingsProvider);
        if (it != e->controls.end()) it->second.on = false;
        invalidateControl(e, e->settingsProvider);
    }
}

void applyProviderSelection(UiEngine* e, int index) {
    if (index < 0 || index >= kProviderCount) return;
    e->selectedProvider = index;
    syncSelectTriggerText(e);
    applyProviderPreset(e, providerLabelUtf8(index));
    updateProviderFields(e);
}

LRESULT CALLBACK selectPopupProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam);

void openSelectPopup(UiEngine* e) {
    if (!e || !e->settingsProvider || !e->settingsHwnd) return;
    if (e->selectPopup) {
        closeSelectPopup(e);
        return;
    }
    static bool registered = false;
    if (!registered) {
        WNDCLASSEXW wc{};
        wc.cbSize = sizeof(wc);
        wc.lpfnWndProc = selectPopupProc;
        wc.hInstance = GetModuleHandleW(nullptr);
        wc.lpszClassName = L"VersaillesSelectPopup";
        wc.hbrBackground = CreateSolidBrush(coss::kPopoverBg);
        RegisterClassExW(&wc);
        registered = true;
    }
    RECT anchor{};
    GetWindowRect(e->settingsProvider, &anchor);
    int w = anchor.right - anchor.left;
    int itemH = S(e->settingsHwnd, 34);
    int pad = S(e->settingsHwnd, 6);
    int h = pad * 2 + itemH * kProviderCount;
    int x = anchor.left;
    int y = anchor.bottom + S(e->settingsHwnd, 4);
    // Clamp inside the primary work area.
    RECT work{};
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
    if (x + w > work.right) x = work.right - w;
    if (x < work.left) x = work.left;
    if (y + h > work.bottom) y = anchor.top - h - S(e->settingsHwnd, 4);
    if (y < work.top) y = work.top;

    e->selectPopup = CreateWindowExW(
        WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
        L"VersaillesSelectPopup", L"",
        WS_POPUP,
        x, y, w, h,
        nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    if (!e->selectPopup) return;
    SetWindowLongPtrW(e->selectPopup, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(e));
    applyCossWindowChrome(e->selectPopup, false);
    e->selectAnchor = e->settingsProvider;
    e->selectHover = e->selectedProvider;
    if (auto it = e->controls.find(e->settingsProvider); it != e->controls.end()) {
        it->second.on = true;
        invalidateControl(e, e->settingsProvider);
    }
    ShowWindow(e->selectPopup, SW_SHOW);
    SetForegroundWindow(e->selectPopup);
    SetFocus(e->selectPopup);
}

int selectPopupItemAt(HWND hwnd, int clientY) {
    int itemH = S(hwnd, 34);
    int pad = S(hwnd, 6);
    int index = (clientY - pad) / itemH;
    if (index < 0 || index >= kProviderCount) return -1;
    if (clientY < pad || clientY >= pad + itemH * kProviderCount) return -1;
    return index;
}

LRESULT CALLBACK selectPopupProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    UiEngine* e = reinterpret_cast<UiEngine*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (!e && msg != WM_NCDESTROY && msg != WM_DESTROY) {
        return DefWindowProcW(hwnd, msg, wParam, lParam);
    }
    switch (msg) {
    case WM_PAINT: {
        PAINTSTRUCT ps;
        HDC hdc = BeginPaint(hwnd, &ps);
        RECT rc{};
        GetClientRect(hwnd, &rc);
        int w = rc.right - rc.left, h = rc.bottom - rc.top;
        HDC memDC = CreateCompatibleDC(hdc);
        HBITMAP bmp = CreateCompatibleBitmap(hdc, w, h);
        HGDIOBJ oldBmp = SelectObject(memDC, bmp);
        Graphics g(memDC);
        g.SetSmoothingMode(SmoothingModeAntiAlias);
        g.SetTextRenderingHint(TextRenderingHintAntiAliasGridFit);
        SolidBrush bg(Color(255, GetRValue(coss::kPopoverBg), GetGValue(coss::kPopoverBg), GetBValue(coss::kPopoverBg)));
        g.FillRectangle(&bg, 0, 0, w, h);
        // 1px border.
        Pen borderPen(coss::kBorder, 1.0f);
        g.DrawRectangle(&borderPen, 0.5f, 0.5f, w - 1.0f, h - 1.0f);

        FontFamily family(pickFamily(L"Segoe UI Variable Text", L"Segoe UI"));
        Font itemFont(&family, S(hwnd, 13.0f), FontStyleRegular, UnitPixel);
        SolidBrush textBrush(Color(255, GetRValue(coss::kFg), GetGValue(coss::kFg), GetBValue(coss::kFg)));
        SolidBrush hoverBrush(Color(255, GetRValue(coss::kMenuItemHover), GetGValue(coss::kMenuItemHover), GetBValue(coss::kMenuItemHover)));
        Pen checkPen(Color(255, GetRValue(coss::kFg), GetGValue(coss::kFg), GetBValue(coss::kFg)), S(hwnd, 1.6f));
        checkPen.SetStartCap(LineCapRound);
        checkPen.SetEndCap(LineCapRound);
        checkPen.SetLineJoin(LineJoinRound);

        int itemH = S(hwnd, 34);
        int pad = S(hwnd, 6);
        for (int i = 0; i < kProviderCount; ++i) {
            int iy = pad + i * itemH;
            if (e && i == e->selectHover) {
                RectF hr(static_cast<REAL>(pad + S(hwnd, 3)), static_cast<REAL>(iy + S(hwnd, 2)),
                         static_cast<REAL>(w - pad * 2 - S(hwnd, 6)), static_cast<REAL>(itemH - S(hwnd, 4)));
                GraphicsPath hp;
                roundRectPath(hp, hr, S(hwnd, 6));
                g.FillPath(&hoverBrush, &hp);
            }
            // Checkmark on the selected item (right side).
            if (e && i == e->selectedProvider) {
                REAL cx = static_cast<REAL>(w - pad - S(hwnd, 16));
                REAL cy = static_cast<REAL>(iy + itemH / 2);
                REAL s = S(hwnd, 4);
                g.DrawLine(&checkPen, cx - s, cy, cx - s * 0.25f, cy + s * 0.75f);
                g.DrawLine(&checkPen, cx - s * 0.25f, cy + s * 0.75f, cx + s, cy - s * 0.8f);
            }
            StringFormat sf;
            sf.SetLineAlignment(StringAlignmentCenter);
            sf.SetTrimming(StringTrimmingEllipsisCharacter);
            RectF tr(static_cast<REAL>(pad + S(hwnd, 12)), static_cast<REAL>(iy),
                     static_cast<REAL>(w - pad * 2 - S(hwnd, 40)), static_cast<REAL>(itemH));
            g.DrawString(kProviderItems[i], -1, &itemFont, tr, &sf, &textBrush);
        }
        BitBlt(hdc, 0, 0, w, h, memDC, 0, 0, SRCCOPY);
        SelectObject(memDC, oldBmp);
        DeleteObject(bmp);
        DeleteDC(memDC);
        EndPaint(hwnd, &ps);
        return 0;
    }
    case WM_MOUSEMOVE: {
        int idx = selectPopupItemAt(hwnd, GET_Y_LPARAM(lParam));
        if (idx != e->selectHover) {
            e->selectHover = idx;
            InvalidateRect(hwnd, nullptr, FALSE);
        }
        TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd, 0};
        TrackMouseEvent(&tme);
        return 0;
    }
    case WM_MOUSELEAVE:
        if (e->selectHover != -1) {
            e->selectHover = -1;
            InvalidateRect(hwnd, nullptr, FALSE);
        }
        return 0;
    case WM_LBUTTONDOWN: {
        int idx = selectPopupItemAt(hwnd, GET_Y_LPARAM(lParam));
        if (idx >= 0 && e) {
            applyProviderSelection(e, idx);
            closeSelectPopup(e);
            SetFocus(e->settingsHwnd);
        }
        return 0;
    }
    case WM_KEYDOWN:
        if (!e) break;
        if (wParam == VK_UP || wParam == VK_DOWN) {
            int cur = e->selectHover < 0 ? e->selectedProvider : e->selectHover;
            int next = cur + (wParam == VK_DOWN ? 1 : -1);
            if (next < 0) next = kProviderCount - 1;
            if (next >= kProviderCount) next = 0;
            e->selectHover = next;
            InvalidateRect(hwnd, nullptr, FALSE);
            return 0;
        }
        if (wParam == VK_RETURN) {
            int idx = e->selectHover >= 0 ? e->selectHover : e->selectedProvider;
            applyProviderSelection(e, idx);
            closeSelectPopup(e);
            SetFocus(e->settingsHwnd);
            return 0;
        }
        if (wParam == VK_ESCAPE) {
            closeSelectPopup(e);
            SetFocus(e->settingsHwnd);
            return 0;
        }
        break;
    case WM_ACTIVATE:
        if (e && LOWORD(wParam) == WA_INACTIVE) {
            closeSelectPopup(e);
        }
        return 0;
    case WM_ERASEBKGND:
        return 1;
    case WM_DESTROY:
        if (e) {
            e->selectPopup = nullptr;
            e->selectAnchor = nullptr;
            e->selectHover = -1;
            if (e->settingsProvider) {
                auto it = e->controls.find(e->settingsProvider);
                if (it != e->controls.end()) it->second.on = false;
                invalidateControl(e, e->settingsProvider);
            }
        }
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

// ---------------------------------------------------------------------------
// Status labels
// ---------------------------------------------------------------------------

const wchar_t* stateLabel(int state) {
    switch (state) {
    case 1: return L"Ouvindo";
    case 2: return L"Pensando";
    case 3: return L"Agindo";
    case 4: return L"Confirma\u00e7\u00e3o";
    case 5: return L"Falando";
    case 6: return L"Interrompido";
    case 7: return L"Erro";
    default: return L"Pronto";
    }
}

std::wstring pillStateTitle(UiEngine* e) {
    return e->pillTitle.empty() ? std::wstring(stateLabel(e->pillState)) : wideFromUtf8(e->pillTitle);
}

// ---------------------------------------------------------------------------
// Pill (status overlay) rendering — the Mac app's Dobra (dobra.h)
// ---------------------------------------------------------------------------

struct PillFonts {
    FontFamily strong, plain;
    Font title, detail, hint, button;
    explicit PillFonts(REAL s)
        : strong(pickFamily(L"Segoe UI Variable Text Semibold", L"Segoe UI Semibold")),
          plain(pickFamily(L"Segoe UI Variable Text", L"Segoe UI")),
          title(&strong, 15 * s, FontStyleRegular, UnitPixel), detail(&plain, 13 * s, FontStyleRegular, UnitPixel),
          hint(&plain, 12 * s, FontStyleRegular, UnitPixel), button(&strong, 14 * s, FontStyleRegular, UnitPixel) {}
};

struct PillLayout {
    int width = 0;
    int height = 0;
    REAL markX = 0, textX = 0, textW = 0;
    std::wstring message; // two or more lines in the place of the title and its detail
    REAL messageH = 0;
    std::wstring hint;
    REAL hintH = 0;
    RECT stopButton{};
    RECT approveButton{};
    RECT denyButton{};
};

PillLayout computePillLayout(UiEngine* e, Graphics& g, PillFonts& fonts, REAL s) {
    PillLayout L;
    const int state = e->pillState;
    const bool confirming = state == 4;
    const std::wstring detail = wideFromUtf8(e->pillDetail);
    const bool button = !confirming && (state != 0);
    const REAL controls = confirming ? (108 + 10 + 100) * s : button ? 36 * s : 0;
    const REAL right = controls + (confirming ? 20 : state == 7 ? 18 : 10) * s;
    L.markX = (confirming ? 18 : 14) * s;
    L.textX = L.markX + ((state == 1 ? 77 : 32) + (confirming ? 8 : 12)) * s;

    // A failure or a question says it all by itself.
    if (confirming) L.message = wideFromUtf8(e->confirmSummary);
    else if (!detail.empty() && (state == 7 || (state == 6 && detail.back() == L'?'))) L.message = detail;

    if (L.message.empty()) {
        static const float widths[] = {162, 230, 190, 168, 0, 190, 220, 232};
        const REAL title = measureText(g, pillStateTitle(e), fonts.title, 10000).Width;
        const REAL words = detail.empty() ? title : max(title, measureText(g, detail, fonts.detail, 10000).Width);
        L.width = static_cast<int>(min(640 * s, max(widths[state & 7] * s, L.textX + words + right + 8 * s)));
        L.height = static_cast<int>(dobra::kCapsule * s);
    } else {
        if (confirming) L.hint = wideFromUtf8(e->confirmHint.empty() ? e->confirmInvitation : e->confirmHint);
        const REAL line = fonts.title.GetHeight(&g);
        // Wide enough for two lines; what needs more grows down: nothing the person approves is cut.
        for (REAL width = (confirming ? 460 : 232) * s;; width += 10 * s) {
            L.width = static_cast<int>(width);
            L.messageH = measureText(g, L.message, fonts.title, width - L.textX - right).Height;
            if (!L.hint.empty()) L.hintH = measureText(g, L.hint, fonts.hint, width - L.textX - right).Height;
            if ((L.messageH <= 2.5f * line && L.hintH <= line) || width >= 640 * s) break;
        }
        L.height = static_cast<int>(max(dobra::kCapsule * s, L.messageH + L.hintH + 18 * s));
    }
    L.textW = L.width - L.textX - right;

    const auto place = [&](REAL fromRight, REAL width) {
        return RECT{static_cast<LONG>(L.width - fromRight - width), static_cast<LONG>((L.height - 36 * s) / 2),
                    static_cast<LONG>(L.width - fromRight), static_cast<LONG>((L.height + 36 * s) / 2)};
    };
    if (confirming) {
        L.approveButton = place(10 * s, 100 * s);
        L.denyButton = place(120 * s, 108 * s);
    } else if (button) {
        L.stopButton = place(10 * s, 36 * s);
    }
    return L;
}

// Draws a coss Badge pill (tinted fill + border + dot + text).
void drawBadge(Graphics& g, const RectF& rc, const std::wstring& text, Font& font,
               COLORREF dotColor, const Color& fill, const Color& border, const Color& textColor) {
    GraphicsPath path;
    roundRectPath(path, rc, rc.Height / 2);
    SolidBrush fb(fill);
    g.FillPath(&fb, &path);
    Pen bp(border, 1.0f);
    g.DrawPath(&bp, &path);
    // Dot.
    REAL dot = rc.Height * 0.32f;
    REAL dx = rc.X + rc.Height * 0.32f;
    REAL dy = rc.Y + (rc.Height - dot) / 2;
    SolidBrush db(Color(255, GetRValue(dotColor), GetGValue(dotColor), GetBValue(dotColor)));
    g.FillEllipse(&db, dx, dy, dot, dot);
    // Text after dot.
    SolidBrush tb(textColor);
    StringFormat sf;
    sf.SetLineAlignment(StringAlignmentCenter);
    sf.SetTrimming(StringTrimmingEllipsisCharacter);
    RectF tr(rc.X + rc.Height * 0.75f, rc.Y, rc.Width - rc.Height * 0.85f, rc.Height);
    g.DrawString(text.c_str(), -1, &font, tr, &sf, &tb);
}

// Runs `draw` into `g`, `opacity` of it.
template <typename Draw>
void drawFaded(Graphics& g, int width, int height, double opacity, Draw draw) {
    if (opacity <= 0.01) return;
    if (opacity >= 0.99) { draw(g); return; }
    Bitmap layer(width, height, PixelFormat32bppPARGB);
    {
        Graphics lg(&layer);
        lg.SetSmoothingMode(SmoothingModeAntiAlias);
        lg.SetTextRenderingHint(TextRenderingHintAntiAlias);
        draw(lg);
    }
    ColorMatrix matrix = {{{1, 0, 0, 0, 0}, {0, 1, 0, 0, 0}, {0, 0, 1, 0, 0}, {0, 0, 0, static_cast<REAL>(opacity), 0}, {0, 0, 0, 0, 1}}};
    ImageAttributes attributes;
    attributes.SetColorMatrix(&matrix);
    g.DrawImage(&layer, Rect(0, 0, width, height), 0, 0, width, height, UnitPixel, &attributes);
}

// The Mac's capsule buttons. Returns the color of what goes on it.
Color drawGlassButton(Graphics& g, const RectF& r, bool primary, bool hovered) {
    GraphicsPath path;
    roundRectPath(path, r, r.Height / 2);
    const dobra::Inks inks = dobra::inks();
    SolidBrush fill(primary ? dobra::rgb(inks.light ? (hovered ? 0x0652b8 : 0x0865df) : hovered ? 0xffffff : dobra::kAction)
                            : dobra::rgb(inks.text, inks.light ? (hovered ? 0.16 : 0.09) : hovered ? 0.27 : 0.14));
    g.FillPath(&fill, &path);
    if (!primary) {
        GraphicsPath edge;
        roundRectPath(edge, inflateRect(r, -0.5f), r.Height / 2 - 0.5f);
        Pen pen(dobra::rgb(inks.text, inks.light ? 0.14 : 0.22));
        g.DrawPath(&pen, &edge);
    }
    return dobra::rgb(!primary ? inks.text : inks.light ? 0xffffff : dobra::kPrimaryButtonText);
}

void drawPillFace(UiEngine* e, Graphics& g, const RectF& card, const PillLayout& L, PillFonts& fonts, REAL s, double now) {
    const int state = e->pillState;
    const dobra::Inks inks = dobra::inks();
    const PointF icon(card.X + L.markX + 16 * s, card.Y + card.Height / 2);
    const REAL markX = card.X + L.markX, markY = icon.Y - 16 * s;
    switch (state) {
    case 2: dobra::thinkingRing(g, markX, markY, s, now); break;
    case 4:
        dobra::shieldIcon(g, icon, s, dobra::rgb(e->confirmRisk == "high" ? inks.error : inks.confirmation));
        break;
    case 6: dobra::pauseIcon(g, icon, s, dobra::rgb(inks.interrupted)); break;
    case 7: dobra::errorIcon(g, icon, s, dobra::rgb(inks.error)); break;
    case 1:
        dobra::ribbon(g, markX, markY, 32 * s);
        dobra::voiceBars(g, markX + 38 * s, icon.Y, s, e->audioLevel.load(), now);
        break;
    default: {
        const bool moving = state == 3 || state == 5;
        const double sway = moving ? 1.5 * std::sin(5 * std::fmod(now, 2 * 3.14159265358979)) : 0;
        dobra::ribbon(g, markX, markY + static_cast<REAL>(sway) * s, 32 * s);
    }
    }

    SolidBrush primary(dobra::rgb(inks.text)), secondary(dobra::rgb(inks.detail));
    const REAL textX = card.X + L.textX;
    StringFormat line;
    line.SetFormatFlags(StringFormatFlagsNoWrap);
    line.SetTrimming(StringTrimmingEllipsisCharacter);
    line.SetLineAlignment(StringAlignmentCenter);
    if (!L.message.empty()) {
        const REAL y = card.Y + (card.Height - L.messageH - L.hintH) / 2;
        drawWrappedText(g, L.message, fonts.title, primary, RectF(textX, y, L.textW, L.messageH + 1));
        if (!L.hint.empty()) drawWrappedText(g, L.hint, fonts.hint, secondary, RectF(textX, y + L.messageH, L.textW, L.hintH + 1));
    } else {
        const std::wstring title = pillStateTitle(e), detail = wideFromUtf8(e->pillDetail);
        const REAL titleH = detail.empty() ? card.Height : 20 * s;
        const REAL y = detail.empty() ? card.Y : card.Y + (card.Height - 38 * s) / 2;
        g.DrawString(title.c_str(), -1, &fonts.title, RectF(textX, y, L.textW, titleH), &line, &primary);
        if (!detail.empty()) g.DrawString(detail.c_str(), -1, &fonts.detail, RectF(textX, y + 20 * s, L.textW, 18 * s), &line, &secondary);
    }

    const auto button = [&](const RECT& rc, bool primary, int id, const std::wstring& label) {
        const RectF r(card.X + rc.left, card.Y + rc.top, static_cast<REAL>(rc.right - rc.left), static_cast<REAL>(rc.bottom - rc.top));
        const Color ink = drawGlassButton(g, r, primary, e->pillHoverButton == id);
        const PointF middle(r.X + r.Width / 2, r.Y + r.Height / 2);
        if (label.empty()) {
            if (state >= 6) dobra::closeIcon(g, middle, s, ink);
            else dobra::stopIcon(g, middle, s, ink);
            return;
        }
        StringFormat center;
        center.SetAlignment(StringAlignmentCenter);
        center.SetLineAlignment(StringAlignmentCenter);
        SolidBrush brush(ink);
        g.DrawString(label.c_str(), -1, &fonts.button, r, &center, &brush);
    };
    if (state == 4) {
        const int left = max(0, static_cast<int>(std::ceil(e->confirmDeadline - now)));
        button(L.denyButton, false, 3, L"Cancelar " + std::to_wstring(left));
        button(L.approveButton, true, 2, L"Confirmar");
    } else if (L.stopButton.right > L.stopButton.left) {
        button(L.stopButton, false, 1, L"");
    }
}

// Draws the pill as it is now, and again for as long as something in it moves.
void renderPill(UiEngine* e) {
    if (!e->pillHwnd || (!e->pillVisible.load() && !e->pillOnScreen)) return;
    const REAL s = dpiForWindow(e->pillHwnd) / 96.0f;
    const double now = dobra::seconds();
    PillFonts fonts(s);
    PillLayout layout;
    {
        LayeredSurface scratch;
        if (!scratch.create(8, 8)) return;
        Graphics measureG(scratch.memDC);
        layout = computePillLayout(e, measureG, fonts, s);
    }

    dobra::Motion& motion = e->pillMotion;
    if (e->pillVisible.load()) {
        const bool newWords = !e->pillOnScreen || motion.closing || e->pillDrawnState != e->pillState;
        const double width = layout.width / s, height = layout.height / s;
        if (newWords || motion.toWidth != width || motion.toHeight != height) {
            motion = dobra::Motion::transition(e->pillOnScreen ? &motion : nullptr, now, width, height, false, newWords);
        }
        e->pillDrawnState = e->pillState;
    }
    if (dobra::reducedMotion()) motion.start = motion.asked = now - 10;
    const dobra::Motion::Frame frame = motion.frame(now);
    if (motion.closing && frame.done) {
        KillTimer(e->pillHwnd, IDT_PILL_ANIM);
        ShowWindow(e->pillHwnd, SW_HIDE);
        e->pillOnScreen = false;
        return;
    }

    // From the top edge of the work area: the drop leaves it.
    const int margin = static_cast<int>(30 * s), top = static_cast<int>(18 * s);
    const int surfW = static_cast<int>(max(180.0, max(motion.fromWidth, motion.toWidth)) * s) + margin * 2;
    const int surfH = top + static_cast<int>(max(motion.fromHeight, motion.toHeight) * s) + margin;
    LayeredSurface surface;
    if (!surface.create(surfW, surfH)) return;
    RECT workArea{};
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &workArea, 0);
    const int x = workArea.left + (workArea.right - workArea.left - surfW) / 2;
    const int y = workArea.top;
    Graphics g(surface.memDC);
    g.SetSmoothingMode(SmoothingModeAntiAlias);
    g.SetTextRenderingHint(TextRenderingHintAntiAlias);

    const REAL middle = surfW / 2.0f;
    if (frame.drop >= 0) {
        dobra::glassDrop(g, middle, top + dobra::kCapsule / 2 * s, s, frame.drop, (1 - frame.opacity) * dobra::ease(frame.drop / 0.09));
    }
    const REAL width = static_cast<REAL>(frame.width * s), height = static_cast<REAL>(frame.height * s);
    const RectF card(middle - width / 2, top + static_cast<REAL>(frame.offset() * s), width, height);
    const REAL radius = min(28 * s, height / 2);
    drawFaded(g, surfW, surfH, frame.opacity, [&](Graphics& g) { e->pillGlass.draw(g, x, y, surfW, surfH, card, radius, s); });
    drawFaded(g, surfW, surfH, frame.opacity * frame.content, [&](Graphics& g) {
        GraphicsPath inside;
        roundRectPath(inside, card, radius);
        g.SetClip(&inside);
        drawPillFace(e, g, card, layout, fonts, s, now);
    });

    presentLayered(e->pillHwnd, surface, x, y);
    ShowWindow(e->pillHwnd, SW_SHOWNOACTIVATE);
    e->pillOnScreen = true;

    {
        std::lock_guard<std::mutex> lock(e->pillRectMutex);
        const int left = static_cast<int>(middle) - layout.width / 2;
        // The visible card where it comes to rest, without its shadow.
        e->pillScreenRect = {x + left, y + top, x + left + layout.width, y + top + layout.height};
        // Nothing can be pressed before it can be read.
        const bool ready = !motion.closing && frame.content >= 0.99;
        const auto local = [&](const RECT& rc) {
            return ready ? RECT{left + rc.left, top + rc.top, left + rc.right, top + rc.bottom} : RECT{};
        };
        e->pillApproveRectLocal = local(layout.approveButton);
        e->pillDenyRectLocal = local(layout.denyButton);
        e->pillStopRectLocal = local(layout.stopButton);
    }

    const int state = e->pillState;
    // At rest, what is behind the glass still moves.
    SetTimer(e->pillHwnd, IDT_PILL_ANIM, !frame.done ? 15 : state >= 1 && state <= 5 && state != 4 ? 33 : 100, nullptr);
}

void showPill(UiEngine* e) {
    e->pillVisible.store(true);
    renderPill(e);
}

// The marks of an action leave with it: the highlight and where the pointer was going.
void clearMarks(UiEngine* e) {
    e->hlVisible = false;
    for (HWND hwnd : {e->highlightHwnd, e->pointerHwnd}) {
        if (hwnd) ShowWindow(hwnd, SW_HIDE);
    }
    if (e->highlightHwnd) KillTimer(e->highlightHwnd, IDT_HIGHLIGHT_PULSE);
    if (e->pointerHwnd) KillTimer(e->pointerHwnd, IDT_POINTER_PULSE);
}

void hidePill(UiEngine* e) {
    clearMarks(e);
    e->pillVisible.store(false);
    e->pillHolding = false;
    e->pillHoverButton = 0;
    if (e->pillHwnd) KillTimer(e->pillHwnd, IDT_PILL_READ);
    if (!e->pillOnScreen || e->pillMotion.closing) return;
    const dobra::Motion& last = e->pillMotion;
    e->pillMotion = dobra::Motion::transition(&last, dobra::seconds(), last.toWidth, last.toHeight, true, false);
    renderPill(e);
}

// Whether the pill and the answer let the mouse (and lookups by point) reach what is under them.
void setInputThrough(UiEngine* e, bool through) {
    for (HWND hwnd : {e->pillHwnd, e->answerHwnd}) {
        if (!hwnd) continue;
        LONG_PTR style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
        LONG_PTR wanted = through ? (style | WS_EX_TRANSPARENT) : (style & ~static_cast<LONG_PTR>(WS_EX_TRANSPARENT));
        if (wanted != style) SetWindowLongPtrW(hwnd, GWL_EXSTYLE, wanted);
    }
}

void hideAnswer(UiEngine* e) {
    if (!e) return;
    if (e->answerHwnd) {
        KillTimer(e->answerHwnd, IDT_ANSWER_READ);
        KillTimer(e->answerHwnd, IDT_ANSWER_GLASS);
        ShowWindow(e->answerHwnd, SW_HIDE);
    }
    e->answerVisible = false;
    e->answerShown.store(false);
    e->answerText.clear();
    e->answerComplete = false;
    e->answerScroll = 0;
    {
        std::lock_guard<std::mutex> lock(e->answerRectMutex);
        e->answerScreenRect = {};
    }
}

// ---------------------------------------------------------------------------
// Streaming answer panel
// ---------------------------------------------------------------------------

void renderAnswer(UiEngine* e) {
    if (!e || !e->answerHwnd || !e->answerVisible) return;
    HWND hwnd = e->answerHwnd;
    const REAL s = dpiForWindow(hwnd) / 96.0f;
    FontFamily family(pickFamily(L"Segoe UI Variable Text", L"Segoe UI"));
    Font font(&family, 17 * s, FontStyleRegular, UnitPixel);
    const std::wstring text = wideFromUtf8(e->answerText);
    const REAL leading = 58 * s, trailing = 24 * s;
    REAL textW = 400 * s, padY = 0;
    int contentH = 0, viewportH = 0;
    {
        LayeredSurface scratch;
        if (!scratch.create(8, 8)) return;
        Graphics measureG(scratch.memDC);
        const SizeF size = measureText(measureG, text, font, textW);
        const REAL line = font.GetHeight(&measureG);
        textW = min(textW, max(68 * s, std::ceil(size.Width) + 1));
        contentH = static_cast<int>(std::ceil(max(size.Height, line)));
        viewportH = min(contentH, static_cast<int>(std::ceil(5 * line))); // the rest scrolls
        padY = (dobra::kCapsule * s - line) / 2;
    }
    const int maxScroll = max(0, contentH - viewportH);
    if (e->answerAutoScroll) e->answerScroll = maxScroll;
    e->answerScroll = min(max(0, e->answerScroll), maxScroll);
    e->answerContentHeight = contentH;
    e->answerViewportHeight = viewportH;

    const int cardW = static_cast<int>(leading + textW + trailing), cardH = static_cast<int>(viewportH + padY * 2);
    const int margin = static_cast<int>(30 * s);
    RECT workArea{};
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &workArea, 0);
    const int x = workArea.left + (workArea.right - workArea.left - cardW) / 2;
    // Under the pill, which keeps showing the state and its stop button.
    int y = workArea.top + static_cast<int>(18 * s);
    if (e->pillVisible.load()) {
        std::lock_guard<std::mutex> lock(e->pillRectMutex);
        y = e->pillScreenRect.bottom + static_cast<int>(10 * s);
    }
    LayeredSurface surface;
    if (!surface.create(cardW + margin * 2, cardH + margin * 2)) return;
    Graphics g(surface.memDC);
    g.SetSmoothingMode(SmoothingModeAntiAlias);
    g.SetTextRenderingHint(TextRenderingHintAntiAlias);
    const RectF card(static_cast<REAL>(margin), static_cast<REAL>(margin), static_cast<REAL>(cardW), static_cast<REAL>(cardH));
    e->answerGlass.draw(g, x - margin, y - margin, surface.width, surface.height, card, 28 * s, s);
    dobra::ribbon(g, card.X + 14 * s, card.Y + 12 * s, 32 * s);

    const int ink = dobra::inks().text;
    SolidBrush words(dobra::rgb(ink));
    StringFormat format;
    format.SetTrimming(StringTrimmingNone);
    const RectF viewport(card.X + leading, card.Y + padY, textW, static_cast<REAL>(viewportH));
    g.SetClip(viewport);
    g.DrawString(text.c_str(), -1, &font, RectF(viewport.X, viewport.Y - e->answerScroll, textW, static_cast<REAL>(contentH) + 1), &format, &words);
    g.ResetClip();
    if (maxScroll > 0) {
        const REAL bar = viewport.Height * viewportH / contentH;
        GraphicsPath path;
        roundRectPath(path, RectF(card.GetRight() - 13 * s, viewport.Y + (viewport.Height - bar) * e->answerScroll / maxScroll, 3 * s, bar), 1.5f * s);
        SolidBrush brush(dobra::rgb(ink, 0.35));
        g.FillPath(&brush, &path);
    }

    presentLayered(hwnd, surface, x - margin, y - margin);
    ShowWindow(hwnd, SW_SHOWNOACTIVATE);
    SetTimer(hwnd, IDT_ANSWER_GLASS, 100, nullptr);
    {
        std::lock_guard<std::mutex> lock(e->answerRectMutex);
        e->answerScreenRect = {x, y, x + cardW, y + cardH};
    }
    e->answerShown.store(true);
}

// ---------------------------------------------------------------------------
// Highlight window (the Mac's TargetMark)
// ---------------------------------------------------------------------------

void renderHighlight(UiEngine* e) {
    if (!e->highlightHwnd || !e->hlVisible) return;
    const REAL s = dpiForWindow(e->highlightHwnd) / 96.0f;
    const int pad = static_cast<int>(std::ceil(8 * s));
    int w = static_cast<int>(e->hlW) + pad * 2;
    int h = static_cast<int>(e->hlH) + pad * 2;
    if (w < 4 || h < 4) return;
    int x = static_cast<int>(e->hlX) - pad;
    int y = static_cast<int>(e->hlY) - pad;

    LayeredSurface surface;
    if (!surface.create(w, h)) return;
    Graphics g(surface.memDC);
    g.SetSmoothingMode(SmoothingModeAntiAlias);

    // One dip and back, as on the Mac.
    const double t = dobra::seconds() - e->hlStart;
    const double opacity = e->hlStyle != 2 ? 1 : 1 - 0.55 * dobra::ease(t < 0.4 ? t / 0.4 : 2 - t / 0.4);
    if (e->hlStyle == 2 && t >= 0.8) KillTimer(e->highlightHwnd, IDT_HIGHLIGHT_PULSE);

    const REAL line = 2 * s;
    GraphicsPath path;
    roundRectPath(path, RectF(pad + line / 2, pad + line / 2, w - pad * 2 - line, h - pad * 2 - line), 8 * s);
    if (e->hlStyle == 1) {
        SolidBrush fill(dobra::rgb(dobra::kReflection, 0.23));
        g.FillPath(&fill, &path);
    }
    for (int i = 6; i > 0; --i) {
        Pen glow(dobra::rgb(i > 3 ? dobra::kReflection : 0x1162ff, 0.16 * opacity), line + i * 2 * s);
        g.DrawPath(&glow, &path);
    }
    Pen pen(dobra::rgb(0xffffff, opacity), line);
    g.DrawPath(&pen, &path);
    presentLayered(e->highlightHwnd, surface, x, y);
    ShowWindow(e->highlightHwnd, SW_SHOWNOACTIVATE);
}

// ---------------------------------------------------------------------------
// Pointer guide window (the Mac's AzougueCursor)
// ---------------------------------------------------------------------------

void renderPointer(UiEngine* e) {
    if (!e->pointerHwnd || e->ptrMode == 0) {
        if (e->pointerHwnd) ShowWindow(e->pointerHwnd, SW_HIDE);
        return;
    }
    const REAL s = dpiForWindow(e->pointerHwnd) / 96.0f;
    const int tip = static_cast<int>(28 * s), size = static_cast<int>(72 * s);
    LayeredSurface surface;
    if (!surface.create(size, size)) return;
    Graphics g(surface.memDC);
    g.SetSmoothingMode(SmoothingModeAntiAlias);
    const PointF at(static_cast<REAL>(tip), static_cast<REAL>(tip));
    const double t = dobra::seconds() - e->ptrStart;
    if (e->ptrMode == 2 && t < 0.38) {
        const double grown = dobra::ease(t / 0.38);
        const REAL radius = static_cast<REAL>(24 * s * (0.2 + 0.8 * grown));
        Pen ring(dobra::rgb(0x29abff, 1 - grown), 2 * s);
        g.DrawEllipse(&ring, at.X - radius, at.Y - radius, radius * 2, radius * 2);
    } else if (e->ptrMode == 2) {
        KillTimer(e->pointerHwnd, IDT_POINTER_PULSE);
    }
    dobra::arrow(g, at, s);
    if (e->ptrMode == 3) {
        const double turn = std::fmod(t, 1.1) / 0.55;
        const double opacity = 1 - 0.65 * dobra::ease(turn < 1 ? turn : 2 - turn);
        GraphicsPath caret;
        roundRectPath(caret, RectF(at.X + 33 * s, at.Y + 10 * s, 5 * s, 18 * s), 2.5f * s);
        SolidBrush fill(dobra::rgb(0x29abff, opacity));
        g.FillPath(&fill, &caret);
        Pen line(dobra::rgb(0xffffff, opacity), 1.5f * s);
        g.DrawPath(&line, &caret);
    }
    presentLayered(e->pointerHwnd, surface, static_cast<int>(e->ptrX) - tip, static_cast<int>(e->ptrY) - tip);
    ShowWindow(e->pointerHwnd, SW_SHOWNOACTIVATE);
}

// ---------------------------------------------------------------------------
// Invocation bar — the Mac's panel
// ---------------------------------------------------------------------------

constexpr int ID_INV_EDIT = 2001;
constexpr int ID_INV_SEND = 2003;
constexpr int ID_INV_VOICE = 2004;
constexpr int ID_INV_CLOSE = 2005;

struct InvocationLayout {
    int w = 0, h = 0;
    RECT field{}, edit{};
    RECT btnVoice{}, btnClose{}, btnSend{};
};

InvocationLayout computeInvocationLayout(HWND hwnd) {
    InvocationLayout L;
    const auto rect = [&](int x, int y, int w, int h) {
        return RECT{S(hwnd, x), S(hwnd, y), S(hwnd, x + w), S(hwnd, y + h)};
    };
    L.w = S(hwnd, 420);
    L.h = S(hwnd, 120);
    L.btnClose = rect(420 - 14 - 28, 16, 28, 28);
    L.btnVoice = rect(420 - 14 - 28 - 10 - 88, 14, 88, 32);
    L.field = rect(14, 60, 392, 46);
    L.btnSend = rect(420 - 14 - 8 - 30, 68, 30, 30);
    L.edit = rect(26, 72, 334, 23);
    return L;
}

LRESULT CALLBACK invocationBarProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam);
void hideInvocationBar(UiEngine* e);
void showInvocationBar(UiEngine* e, int focusVoice);

// The bar listens, or no longer does.
void setInvocationListening(UiEngine* e, bool listening) {
    e->invocationListening = listening;
    if (!e->invocationHwnd) return;
    if (listening) SetTimer(e->invocationHwnd, IDT_INVOCATION_VOICE, 33, nullptr);
    else KillTimer(e->invocationHwnd, IDT_INVOCATION_VOICE);
    RedrawWindow(e->invocationHwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
}

// The person types, or is done with the bar: it hears nothing more.
void stopInvocationListening(UiEngine* e) {
    if (!e->invocationListening) return;
    setInvocationListening(e, false);
    fireAction(e, 13, "");
}

LRESULT CALLBACK invocationEditSubclassProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR refData) {
    UiEngine* e = reinterpret_cast<UiEngine*>(refData);
    if (msg == WM_KEYDOWN && e) {
        if (wParam == VK_RETURN) {
            wchar_t buffer[2048]{};
            GetWindowTextW(hwnd, buffer, 2047);
            std::string text = utf8FromWide(buffer);
            stopInvocationListening(e);
            // Hidden first: the request must find the person's app in front, not this bar.
            hideInvocationBar(e);
            if (!text.empty()) {
                fireAction(e, 5, text.c_str());
            }
            return 0;
        }
        if (wParam == VK_ESCAPE) {
            stopInvocationListening(e);
            fireAction(e, 12, "");
            postCommand(e, [e] { hideInvocationBar(e); });
            return 0;
        }
    }
    if (msg == WM_CHAR && (wParam == VK_RETURN || wParam == VK_ESCAPE)) return 0; // no beep
    if (msg == WM_PAINT && GetWindowTextLengthW(hwnd) == 0) {
        const LRESULT result = DefSubclassProc(hwnd, msg, wParam, lParam);
        HDC hdc = GetDC(hwnd);
        HGDIOBJ oldFont = SelectObject(hdc, reinterpret_cast<HFONT>(SendMessageW(hwnd, WM_GETFONT, 0, 0)));
        SetBkMode(hdc, TRANSPARENT);
        SetTextColor(hdc, dobra::inks().light ? RGB(0x1f, 0x2f, 0x49) : RGB(230, 230, 230)); // DobraPalette.promptText
        TextOutW(hdc, S(hwnd, 3), 0, L"Digite aqui\u2026", 12);
        SelectObject(hdc, oldFont);
        ReleaseDC(hwnd, hdc);
        return result;
    }
    return DefSubclassProc(hwnd, msg, wParam, lParam);
}

void positionInvocationBar(HWND hwnd) {
    UiEngine* e = g_engine;
    InvocationLayout L = computeInvocationLayout(hwnd);
    RECT workArea{};
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &workArea, 0);
    int x = workArea.left + (workArea.right - workArea.left - L.w) / 2;
    // The pill's place, or under it while it is there.
    int y = workArea.top + S(hwnd, 18);
    if (e && e->pillVisible.load()) {
        std::lock_guard<std::mutex> lock(e->pillRectMutex);
        y = e->pillScreenRect.bottom + S(hwnd, 10);
    }
    // A window with an edit cannot be translucent: this one ends inside the glass drawn behind it, which has the edge and the
    // shadow, and shows the same glass, as it was when the bar came: a field that changes as one types would flicker.
    if (e && !IsWindowVisible(hwnd)) {
        const REAL s = S(hwnd, 1.0f);
        const int margin = S(hwnd, 30);
        LayeredSurface surface;
        if (e->invocationGlass && surface.create(L.w + margin * 2, L.h + margin * 2)) {
            Graphics g(surface.memDC);
            e->invocationBehind.draw(g, x - margin, y - margin, surface.width, surface.height,
                                     RectF(static_cast<REAL>(margin), static_cast<REAL>(margin), static_cast<REAL>(L.w), static_cast<REAL>(L.h)), 28 * s, s);
            presentLayered(e->invocationGlass, surface, x - margin, y - margin);
            // The field has one color, the mean of the glass under it: an edit has no other.
            const dobra::Inks inks = dobra::inks();
            double sum[3]{}, count = 0;
            for (int row = L.field.top; row < L.field.bottom; row += 3) {
                for (int column = L.field.left; column < L.field.right; column += 3, ++count) {
                    const uint32_t p = e->invocationBehind.pixels[static_cast<size_t>(row + margin) * surface.width + column + margin];
                    for (int i = 0; i < 3; ++i) sum[i] += p >> (16 - 8 * i) & 255;
                }
            }
            const double fill = inks.light ? 0.065 : 0.1;
            const auto part = [&](int i) {
                return static_cast<BYTE>(sum[i] / count * (1 - fill) + (inks.text >> (16 - 8 * i) & 255) * fill + 0.5);
            };
            e->invocationField = RGB(part(0), part(1), part(2));
        }
    }
    const int radius = S(hwnd, 28);
    SetWindowRgn(hwnd, CreateRoundRectRgn(1, 1, L.w, L.h, radius * 2, radius * 2), TRUE);
    SetWindowPos(hwnd, HWND_TOPMOST, x, y, L.w, L.h, SWP_NOACTIVATE | SWP_SHOWWINDOW);
    // Keep children glued to the layout.
    if (e) {
        if (e->invocationGlass) SetWindowPos(e->invocationGlass, hwnd, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
        const auto place = [](HWND child, const RECT& r) {
            if (child) SetWindowPos(child, nullptr, r.left, r.top, r.right - r.left, r.bottom - r.top, SWP_NOZORDER | SWP_NOACTIVATE);
        };
        place(e->invocationEdit, L.edit);
        place(GetDlgItem(hwnd, ID_INV_VOICE), L.btnVoice);
        place(GetDlgItem(hwnd, ID_INV_CLOSE), L.btnClose);
        place(GetDlgItem(hwnd, ID_INV_SEND), L.btnSend);
    }
}

// The bar takes the keyboard while the person types. Gives it back to the app right behind, which is the one a request is about.
void giveFocusBack(UiEngine* e) {
    if (!e->invocationHwnd || GetForegroundWindow() != e->invocationHwnd) return;
    for (HWND next = GetTopWindow(nullptr); next; next = GetWindow(next, GW_HWNDNEXT)) {
        DWORD pid = 0;
        GetWindowThreadProcessId(next, &pid);
        DWORD cloaked = 0;
        DwmGetWindowAttribute(next, DWMWA_CLOAKED, &cloaked, sizeof(cloaked));
        const LONG_PTR style = GetWindowLongPtrW(next, GWL_EXSTYLE);
        if (pid == GetCurrentProcessId() || cloaked || !IsWindowVisible(next) || IsIconic(next)
            || (style & (WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE)) || GetWindowTextLengthW(next) == 0) continue;
        SetForegroundWindow(next);
        return;
    }
}

void showInvocationBar(UiEngine* e, int focusVoice) {
    if (!e->invocationHwnd) return;
    SetWindowTextW(e->invocationEdit, L"");
    const int state = e->pillState;
    e->invocationHears = focusVoice && (!e->pillVisible.load() || state <= 1 || state >= 6);
    if (e->invocationHears) {
        // It takes the pill's place.
        e->invocationStatusText.clear();
        KillTimer(e->pillHwnd, IDT_PILL_ANIM);
        KillTimer(e->pillHwnd, IDT_PILL_READ);
        ShowWindow(e->pillHwnd, SW_HIDE);
        e->pillVisible.store(false);
        e->pillOnScreen = e->pillHolding = false;
        hideAnswer(e);
    }
    setInvocationListening(e, e->invocationHears);
    positionInvocationBar(e->invocationHwnd);
    ShowWindow(e->invocationHwnd, SW_SHOW);
    e->invocationShown = true;
    SetForegroundWindow(e->invocationHwnd);
    SetFocus(e->invocationEdit);
}

void hideInvocationBar(UiEngine* e) {
    if (e->invocationHwnd) {
        giveFocusBack(e);
        ShowWindow(e->invocationHwnd, SW_HIDE);
        if (e->invocationGlass) ShowWindow(e->invocationGlass, SW_HIDE);
    }
    e->invocationShown = e->invocationHears = false;
    setInvocationListening(e, false);
}

// What is behind the bar's children: the glass, the mark, the title and the field.
void drawInvocation(UiEngine* e, HWND hwnd, Graphics& g) {
    const InvocationLayout L = computeInvocationLayout(hwnd);
    const REAL s = S(hwnd, 1.0f);
    const int margin = S(hwnd, 30);
    if (!e->invocationBehind.pixels.empty()) {
        Bitmap glass(L.w + margin * 2, L.h + margin * 2, (L.w + margin * 2) * 4, PixelFormat32bppPARGB,
                     reinterpret_cast<BYTE*>(e->invocationBehind.pixels.data()));
        g.DrawImage(&glass, 0, 0, margin, margin, L.w, L.h, UnitPixel);
    }
    dobra::ribbon(g, 14 * s, 14 * s, 32 * s);

    PillFonts fonts(s);
    const dobra::Inks inks = dobra::inks();
    SolidBrush primary(dobra::rgb(inks.text)), secondary(dobra::rgb(inks.detail));
    StringFormat line;
    line.SetFormatFlags(StringFormatFlagsNoWrap);
    line.SetTrimming(StringTrimmingEllipsisCharacter);
    line.SetLineAlignment(StringAlignmentCenter);
    const std::wstring title = !e->invocationStatusText.empty() ? wideFromUtf8(e->invocationStatusText)
        : e->invocationListening ? L"Ouvindo. Fale ou digite." : L"Pronto. Fale ou digite.";
    const REAL width = L.btnVoice.left - 60 * s;
    g.DrawString(title.c_str(), -1, &fonts.title, RectF(54 * s, 11 * s, width, 21 * s), &line, &primary);
    g.DrawString(e->hotkeyName.c_str(), -1, &fonts.hint, RectF(54 * s, 31 * s, width, 17 * s), &line, &secondary);

    GraphicsPath field;
    roundRectPath(field, RectF(L.field.left + s / 2, L.field.top + s / 2, L.field.right - L.field.left - s, L.field.bottom - L.field.top - s), 14 * s);
    SolidBrush fill(colorFromRgb(e->invocationField));
    g.FillPath(&fill, &field);
    Pen border(inks.light ? dobra::rgb(0x1355b8, 0.45) : dobra::rgb(dobra::kAction, 0.65), s);
    g.DrawPath(&border, &field);
}

void drawInvocationButton(Graphics& g, const RectF& r, int variant, const UiEngine::ControlState& state, REAL s) {
    const Color ink = drawGlassButton(g, r, variant == kBtnGlassSend, state.hovered);
    const PointF middle(r.X + r.Width / 2, r.Y + r.Height / 2);
    if (variant == kBtnGlassSend) dobra::sendIcon(g, middle, s, ink);
    else if (variant == kBtnGlassClose) dobra::closeIcon(g, middle, s, ink);
    else if (g_engine && g_engine->invocationListening) {
        dobra::voiceBars(g, middle.X - 19.5f * s, middle.Y, s, g_engine->audioLevel.load(), dobra::seconds());
    } else {
        dobra::microphoneIcon(g, PointF(r.X + 19 * s, middle.Y), s, ink);
        PillFonts fonts(s);
        StringFormat line;
        line.SetLineAlignment(StringAlignmentCenter);
        SolidBrush brush(ink);
        g.DrawString(L"Falar", -1, &fonts.button, RectF(r.X + 29 * s, r.Y, r.Width - 30 * s, r.Height), &line, &brush);
    }
}

void createInvocationBar(UiEngine* e) {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = DefWindowProcW;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"VersaillesInvocationBar";
    wc.hbrBackground = nullptr;
    RegisterClassExW(&wc);

    InvocationLayout L = computeInvocationLayout(nullptr);
    e->invocationGlass = CreateWindowExW(
        WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED | WS_EX_TRANSPARENT,
        L"VersaillesOverlayFx", L"", WS_POPUP, 0, 0, 8, 8,
        nullptr, nullptr, wc.hInstance, nullptr);
    e->invocationHwnd = CreateWindowExW(
        WS_EX_TOPMOST | WS_EX_TOOLWINDOW,
        L"VersaillesInvocationBar", L"Versailles",
        WS_POPUP,
        0, 0, L.w, L.h,
        nullptr, nullptr, wc.hInstance, nullptr
    );
    if (!e->invocationHwnd) return;
    const int square = 1; // DWMWCP_DONOTROUND: the region has the shape
    DwmSetWindowAttribute(e->invocationHwnd, 33 /*DWMWA_WINDOW_CORNER_PREFERENCE*/, &square, sizeof(square));
    const COLORREF noBorder = 0xFFFFFFFE; // DWMWA_COLOR_NONE
    DwmSetWindowAttribute(e->invocationHwnd, 34 /*DWMWA_BORDER_COLOR*/, &noBorder, sizeof(noBorder));

    // Store engine for the dedicated window proc, then swap it in before
    // any child traffic arrives.
    SetWindowLongPtrW(e->invocationHwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(e));
    SetWindowLongPtrW(e->invocationHwnd, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(invocationBarProc));

    HFONT editFont = makeFont(e->invocationHwnd, 16, FW_NORMAL);
    e->invocationFont = editFont;

    // Borderless edit over the painted input area.
    e->invocationEdit = CreateWindowExW(0, L"EDIT", L"",
                                        WS_CHILD | WS_VISIBLE | ES_AUTOHSCROLL,
                                        L.edit.left, L.edit.top,
                                        L.edit.right - L.edit.left, L.edit.bottom - L.edit.top,
                                        e->invocationHwnd, reinterpret_cast<HMENU>(ID_INV_EDIT), wc.hInstance, nullptr);
    SendMessageW(e->invocationEdit, WM_SETFONT, reinterpret_cast<WPARAM>(editFont), TRUE);
    SetWindowSubclass(e->invocationEdit, invocationEditSubclassProc, 1, reinterpret_cast<DWORD_PTR>(e));

    const auto button = [&](const wchar_t* name, int id, const RECT& r, int variant) {
        createCossButton(e->invocationHwnd, name, id, r.left, r.top, r.right - r.left, r.bottom - r.top, variant, editFont, wc.hInstance);
    };
    button(L"Enviar", ID_INV_SEND, L.btnSend, kBtnGlassSend);
    button(L"Falar", ID_INV_VOICE, L.btnVoice, kBtnGlassMic);
    button(L"Fechar", ID_INV_CLOSE, L.btnClose, kBtnGlassClose);
}

LRESULT CALLBACK invocationBarProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    UiEngine* eng = reinterpret_cast<UiEngine*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (msg == WM_TIMER && wParam == IDT_INVOCATION_VOICE) {
        InvalidateRect(GetDlgItem(hwnd, ID_INV_VOICE), nullptr, FALSE);
        return 0;
    }
    if (msg == WM_COMMAND && eng) {
        int id = LOWORD(wParam);
        if (id == ID_INV_EDIT && HIWORD(wParam) == EN_CHANGE && GetWindowTextLengthW(eng->invocationEdit) > 0) {
            stopInvocationListening(eng);
            return 0;
        }
        if (id == ID_INV_SEND) {
            wchar_t buffer[2048]{};
            GetWindowTextW(eng->invocationEdit, buffer, 2047);
            std::string text = utf8FromWide(buffer);
            stopInvocationListening(eng);
            hideInvocationBar(eng);
            if (!text.empty()) fireAction(eng, 5, text.c_str());
            return 0;
        }
        if (id == ID_INV_VOICE && eng->invocationListening) {
            stopInvocationListening(eng);
            SetFocus(eng->invocationEdit);
            return 0;
        }
        if (id == ID_INV_VOICE) {
            // The pill that listens takes its place.
            hideInvocationBar(eng);
            fireAction(eng, 6, "toggle");
            return 0;
        }
        if (id == ID_INV_CLOSE) {
            stopInvocationListening(eng);
            fireAction(eng, 12, "");
            hideInvocationBar(eng);
            return 0;
        }
    }
    if (msg == WM_SETFOCUS && eng) {
        SetFocus(eng->invocationEdit);
        return 0;
    }
    if (msg == WM_DRAWITEM && eng) {
        const DRAWITEMSTRUCT* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lParam);
        if (drawOwnerDrawItem(eng, hwnd, dis)) return TRUE;
    }
    if (msg == WM_PAINT) {
        PAINTSTRUCT ps;
        HDC hdc = BeginPaint(hwnd, &ps);
        RECT rc{};
        GetClientRect(hwnd, &rc);
        int w = rc.right - rc.left, h = rc.bottom - rc.top;
        HDC memDC = CreateCompatibleDC(hdc);
        HBITMAP bmp = CreateCompatibleBitmap(hdc, w, h);
        HGDIOBJ oldBmp = SelectObject(memDC, bmp);
        Graphics g(memDC);
        g.SetSmoothingMode(SmoothingModeAntiAlias);
        g.SetTextRenderingHint(TextRenderingHintAntiAliasGridFit);
        if (eng) drawInvocation(eng, hwnd, g);
        BitBlt(hdc, 0, 0, w, h, memDC, 0, 0, SRCCOPY);
        SelectObject(memDC, oldBmp);
        DeleteObject(bmp);
        DeleteDC(memDC);
        EndPaint(hwnd, &ps);
        return 0;
    }
    if (msg == WM_CTLCOLOREDIT || msg == WM_CTLCOLORSTATIC) { // STATIC: a disabled edit
        HDC hdc = reinterpret_cast<HDC>(wParam);
        const int ink = dobra::inks().text;
        const COLORREF field = eng ? eng->invocationField : 0;
        SetTextColor(hdc, RGB(ink >> 16 & 255, ink >> 8 & 255, ink & 255));
        SetBkColor(hdc, field);
        SetDCBrushColor(hdc, field);
        return reinterpret_cast<LRESULT>(GetStockObject(DC_BRUSH));
    }
    if (msg == WM_ERASEBKGND) {
        return 1;
    }
    if (msg == WM_DESTROY) {
        if (eng) {
            eng->invocationHwnd = nullptr;
            eng->invocationEdit = nullptr;
            eng->invocationShown = false;
        }
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

// ---------------------------------------------------------------------------
// Settings & onboarding window — coss layout
// ---------------------------------------------------------------------------

constexpr int ID_SET_PROVIDER = 3001;
constexpr int ID_SET_BASEURL = 3002;
constexpr int ID_SET_MODEL = 3003;
constexpr int ID_SET_APIKEY = 3004;
constexpr int ID_SET_STT_ENABLED = 3005;
constexpr int ID_SET_STT_MODEL = 3006;
constexpr int ID_SET_SILENT = 3007;
constexpr int ID_SET_STATUS = 3008;
constexpr int ID_SET_TEST = 3009;
constexpr int ID_SET_SAVE = 3010;
constexpr int ID_SET_CLOSE = 3011;
constexpr int ID_SET_BROWSER_HISTORY = 3012;
constexpr int ID_SET_LOWERS_SOUND = 3013;
constexpr int ID_SET_SHARE_DECISION = 3014;
constexpr int ID_SET_PERSONAL_WORDS = 3015;
constexpr int ID_SET_VOICE = 3016;

std::string settingsFormJSON(UiEngine* e) {
    auto checkedOf = [&](HWND hwnd) -> bool {
        if (!hwnd || !e) return false;
        auto it = e->controls.find(hwnd);
        return it != e->controls.end() && it->second.on;
    };
    std::string json = "{";
    json += "\"providerType\":\"" + jsonEscape(providerLabelUtf8(e->selectedProvider)) + "\",";
    json += "\"baseURL\":\"" + jsonEscape(editTextUtf8(e->settingsBaseURL)) + "\",";
    json += "\"model\":\"" + jsonEscape(editTextUtf8(e->settingsModel)) + "\",";
    json += "\"apiKey\":\"" + jsonEscape(editTextUtf8(e->settingsApiKey)) + "\",";
    json += "\"shareForDecision\":" + std::string(checkedOf(e->settingsShareDecision) ? "true" : "false") + ",";
    json += "\"sttEnabled\":" + std::string(checkedOf(e->settingsSttEnabled) ? "true" : "false") + ",";
    json += "\"sttModel\":\"" + jsonEscape(editTextUtf8(e->settingsSttModel)) + "\",";
    json += "\"personalWords\":\"" + jsonEscape(editTextUtf8(e->settingsPersonalWords)) + "\",";
    json += "\"silentMode\":" + std::string(checkedOf(e->settingsSilent) ? "true" : "false") + ",";
    json += "\"useBrowserHistory\":" + std::string(checkedOf(e->settingsBrowserHistory) ? "true" : "false") + ",";
    json += "\"lowersSound\":" + std::string(checkedOf(e->settingsLowersSound) ? "true" : "false");
    json += "}";
    return json;
}

void populateSettingsForm(UiEngine* e, const std::string& json) {
    setEditTextUtf8(e->settingsBaseURL, jsonGetString(json, "baseURL", ""));
    setEditTextUtf8(e->settingsModel, jsonGetString(json, "model", ""));
    setEditTextUtf8(e->settingsSttModel, jsonGetString(json, "sttModel", ""));
    setEditTextUtf8(e->settingsPersonalWords, jsonGetString(json, "personalWords", ""));
    e->settingsHardwareText = jsonGetString(json, "hardwareSummary", "");
    e->settingsPermissionsText = jsonGetString(json, "permissionsSummary", "");
    // API key: the field is always cleared on open; a cue banner tells the
    // user an existing key is preserved when the field is left empty.
    bool hasKey = jsonGetBool(json, "hasApiKey", false);
    setEditTextUtf8(e->settingsApiKey, "");
    if (e->settingsApiKey) {
#ifdef EM_SETCUEBANNER
        SendMessageW(e->settingsApiKey, EM_SETCUEBANNER, TRUE,
                     reinterpret_cast<LPARAM>(hasKey ? L"Chave salva (vazio mant\u00e9m)" : L"API Key"));
#endif
    }
    int idx = providerIndexForLabel(jsonGetString(json, "providerType", "QuebraGalho"));
    if (idx >= 0) {
        e->selectedProvider = idx;
        syncSelectTriggerText(e);
    }
    auto setSwitch = [&](HWND hwnd, bool on) {
        if (hwnd && e) {
            e->controls[hwnd].on = on;
            invalidateControl(e, hwnd);
        }
    };
    setSwitch(e->settingsShareDecision, jsonGetBool(json, "shareForDecision", false));
    setSwitch(e->settingsSttEnabled, jsonGetBool(json, "sttEnabled", false));
    setSwitch(e->settingsSilent, jsonGetBool(json, "silentMode", false));
    setSwitch(e->settingsBrowserHistory, jsonGetBool(json, "useBrowserHistory", true));
    setSwitch(e->settingsLowersSound, jsonGetBool(json, "lowersSound", true));
    updateProviderFields(e);
    if (e->settingsHwnd) InvalidateRect(e->settingsHwnd, nullptr, FALSE);
}

// ---------------------------------------------------------------------------
// Settings layout + painting
// ---------------------------------------------------------------------------

void freeSettingsFonts(UiEngine* e) {
    for (HFONT* f : {&e->setFontTitle, &e->setFontHeading, &e->setFontLabel,
                     &e->setFontBody, &e->setFontSmall, &e->setFontMono, &e->setFontEdit}) {
        if (*f) { DeleteObject(*f); *f = nullptr; }
    }
}

void computeSettingsLayout(UiEngine* e, HWND hwnd) {
    UiEngine::SettingsLayout& L = e->settingsLayout;
    int W = S(hwnd, 580);
    int padX = S(hwnd, 20);
    int contentW = W - padX * 2;
    L.clientW = W;

    auto px = [&](int v) { return S(hwnd, v); };

    // Compact header: 14px top pad + ~42px title/subtitle block + 8px gap.
    int y = px(14) + px(42) + px(8);

    // Frame metrics.
    int framePad = px(4);
    int headerH = px(26);
    int panelPadX = px(14);
    int panelPadY = px(10);
    int labelH = px(15);
    int fieldGap = px(4);
    int ctrlH = px(32);
    int rowGap = px(8);
    int colGap = px(12);
    int innerW = contentW - framePad * 2 - panelPadX * 2;
    int contentRight = padX + contentW;
    int frameGap = px(6);

    // ---- Frame 1: Provedor de IA (2x2 grid + shared-key decision toggle) ----
    int panelTop1 = y + headerH + framePad;
    L.frame1.left = padX; L.frame1.top = y; L.frame1.right = contentRight;
    L.panel1.left = padX + framePad; L.panel1.top = panelTop1; L.panel1.right = contentRight - framePad;
    int fieldBlock = labelH + fieldGap + ctrlH; // 51
    int shareRowH = px(26);
    int statusSlotH = px(24);
    int panel1ContentH = fieldBlock * 2 + rowGap * 3 + shareRowH + statusSlotH;
    int panel1H = panelPadY * 2 + panel1ContentH;
    L.panel1.bottom = panelTop1 + panel1H;
    L.frame1.bottom = L.panel1.bottom + framePad;

    int cy = panelTop1 + panelPadY;
    int fx = L.panel1.left + panelPadX;
    int colW1 = (innerW - colGap) * 44 / 100;
    int colW2 = innerW - colGap - colW1;
    int colX2 = fx + colW1 + colGap;
    auto placeField = [&](RECT& lbl, RECT& ctrl, int lx, int ly, int cw) {
        lbl = {lx, ly, lx + cw, ly + labelH};
        ctrl = {lx, ly + labelH + fieldGap, lx + cw, ly + labelH + fieldGap + ctrlH};
    };
    // Row 1: Provedor (select) | Base URL.
    placeField(L.lblProvider, L.selProvider, fx, cy, colW1);
    placeField(L.lblBaseURL, L.boxBaseURL, colX2, cy, colW2);
    cy += fieldBlock + rowGap;
    // Row 2: Modelo | API Key.
    placeField(L.lblModel, L.boxModel, fx, cy, colW1);
    placeField(L.lblApiKey, L.boxApiKey, colX2, cy, colW2);
    cy += fieldBlock + rowGap;
    // Row 3: Shared-key decision toggle (QuebraGalho / OpenCode).
    L.rowShareDecision = {fx, cy, L.panel1.right - panelPadX, cy + shareRowH};
    L.swShareDecision = {L.panel1.right - panelPadX - px(38), cy + (shareRowH - px(22)) / 2,
                         L.panel1.right - panelPadX, cy + (shareRowH - px(22)) / 2 + px(22)};
    cy += shareRowH + rowGap;
    // Inline status alert slot at the bottom of the panel.
    L.statusSlot = {fx, cy, L.panel1.right - panelPadX, cy + statusSlotH};

    y = L.frame1.bottom + frameGap;

    // ---- Frame 2: Voz e comportamento ----
    int rowH1 = px(38);
    int rowH2 = px(36);
    int sepH = px(8);
    int panel2ContentH = rowH1 + px(6) + rowH2 + sepH + rowH2 + px(6) + rowH2;
    int panel2H = panelPadY * 2 + panel2ContentH;
    int panelTop2 = y + headerH + framePad;
    L.frame2.left = padX; L.frame2.top = y; L.frame2.right = contentRight;
    L.frame2.bottom = y + headerH + panel2H + framePad * 2;
    L.panel2.left = padX + framePad; L.panel2.top = panelTop2; L.panel2.right = contentRight - framePad;
    L.panel2.bottom = panelTop2 + panel2H;

    int p2x = L.panel2.left + panelPadX;
    int p2w = L.panel2.right - L.panel2.left - panelPadX * 2;
    cy = panelTop2 + panelPadY;
    L.rowStt = {p2x, cy, p2x + p2w, cy + rowH1};
    // Right cluster in row 1: [Modelo STT input 150x28] + 12px gap + [switch].
    L.swStt = {L.panel2.right - panelPadX - px(38), cy + (rowH1 - px(22)) / 2,
               L.panel2.right - panelPadX, cy + (rowH1 - px(22)) / 2 + px(22)};
    int sttInputW = px(150), sttInputH = px(28);
    int sttInputRight = L.swStt.left - px(12);
    L.boxSttModel = {sttInputRight - sttInputW, cy + (rowH1 - sttInputH) / 2,
                     sttInputRight, cy + (rowH1 - sttInputH) / 2 + sttInputH};
    L.lblSttModel = {};
    cy += rowH1 + px(6);
    // Row 2: Palavras que você usa (comma-separated input on the right).
    L.rowPersonalWords = {p2x, cy, p2x + p2w, cy + rowH2};
    int wordsInputW = px(230), wordsInputH = px(28);
    L.boxPersonalWords = {L.panel2.right - panelPadX - wordsInputW, cy + (rowH2 - wordsInputH) / 2,
                          L.panel2.right - panelPadX, cy + (rowH2 - wordsInputH) / 2 + wordsInputH};
    cy += rowH2 + sepH;
    // Two half-width rows side by side, twice: with one row each the window would not fit 1080p at 150%.
    auto placeSwitch = [&](RECT& row, RECT& sw, int left, int right) {
        row = {left, cy, right, cy + rowH2};
        sw = {right - px(38), cy + (rowH2 - px(22)) / 2, right, cy + (rowH2 - px(22)) / 2 + px(22)};
    };
    int half = (p2w - px(24)) / 2;
    placeSwitch(L.rowSilent, L.swSilent, p2x, p2x + half);
    placeSwitch(L.rowLowersSound, L.swLowersSound, p2x + p2w - half, p2x + p2w);
    cy += rowH2 + px(6);
    placeSwitch(L.rowBrowserHistory, L.swBrowserHistory, p2x, p2x + half);
    placeSwitch(L.rowVoice, L.btnVoice, p2x + p2w - half, p2x + p2w);
    L.btnVoice = {p2x + p2w - px(78), cy + (rowH2 - px(28)) / 2, p2x + p2w, cy + (rowH2 - px(28)) / 2 + px(28)};

    y = L.frame2.bottom + frameGap;

    // ---- Frame 3: Sistema (compact FramePanel, painted) ----
    int panel3H = px(70);
    L.frame3.left = padX; L.frame3.top = y; L.frame3.right = contentRight; L.frame3.bottom = y + panel3H;
    L.panel3 = L.frame3;

    y = L.frame3.bottom + frameGap;

    // ---- Footer ----
    L.footerTop = y;
    int footerH = px(8) + px(34) + px(8);
    L.clientH = L.footerTop + footerH;
    int btnY = L.footerTop + px(8);
    int btnH = px(34);
    int btnGap = px(8);
    L.btnSave = {W - padX - px(88), btnY, W - padX, btnY + btnH};
    L.btnClose = {L.btnSave.left - btnGap - px(76), btnY, L.btnSave.left - btnGap, btnY + btnH};
    L.btnTest = {padX, btnY, padX + px(132), btnY + btnH};
}

void relayoutSettings(UiEngine* e) {
    if (!e->settingsHwnd) return;
    HWND hwnd = e->settingsHwnd;
    freeSettingsFonts(e);
    e->setFontTitle = makeFont(hwnd, 20, FW_SEMIBOLD);
    e->setFontHeading = makeFont(hwnd, 13, FW_SEMIBOLD);
    e->setFontLabel = makeFont(hwnd, 13, FW_MEDIUM);
    e->setFontBody = makeFont(hwnd, 13, FW_NORMAL);
    e->setFontSmall = makeFont(hwnd, 11, FW_NORMAL);
    e->setFontMono = makeFont(hwnd, 11, FW_NORMAL, L"Cascadia Mono");
    e->setFontEdit = makeFont(hwnd, 13, FW_NORMAL);

    // Re-apply fonts: children keep the HFONT handle, so it must stay valid
    // across DPI changes (old handles were just deleted above).
    HWND fontChildren[] = {
        e->settingsProvider, e->settingsBaseURL, e->settingsModel, e->settingsApiKey,
        e->settingsShareDecision, e->settingsSttModel, e->settingsPersonalWords,
        e->settingsSttEnabled, e->settingsSilent,
        e->settingsBrowserHistory, e->settingsLowersSound, e->settingsVoice,
        GetDlgItem(hwnd, ID_SET_TEST), GetDlgItem(hwnd, ID_SET_CLOSE), GetDlgItem(hwnd, ID_SET_SAVE),
    };
    for (HWND c : fontChildren) {
        if (c) SendMessageW(c, WM_SETFONT, reinterpret_cast<WPARAM>(e->setFontEdit), TRUE);
    }

    computeSettingsLayout(e, hwnd);
    UiEngine::SettingsLayout& L = e->settingsLayout;

    // Resize the window so the client matches the layout.
    DWORD style = static_cast<DWORD>(GetWindowLongPtrW(hwnd, GWL_STYLE));
    DWORD exStyle = static_cast<DWORD>(GetWindowLongPtrW(hwnd, GWL_EXSTYLE));
    RECT want{0, 0, L.clientW, L.clientH};
    AdjustWindowRectEx(&want, style, FALSE, exStyle);
    SetWindowPos(hwnd, nullptr, 0, 0, want.right - want.left, want.bottom - want.top,
                 SWP_NOMOVE | SWP_NOZORDER | SWP_NOACTIVATE);

    // Position child controls.
    auto move = [](HWND c, const RECT& rc) {
        if (c) SetWindowPos(c, nullptr, rc.left, rc.top, rc.right - rc.left, rc.bottom - rc.top,
                            SWP_NOZORDER | SWP_NOACTIVATE);
    };
    move(e->settingsProvider, L.selProvider);
    for (auto& box : e->inputBoxes) {
        if (box.parent == hwnd) {
            box.box = (box.edit == e->settingsBaseURL) ? L.boxBaseURL
                     : (box.edit == e->settingsModel) ? L.boxModel
                     : (box.edit == e->settingsApiKey) ? L.boxApiKey
                     : (box.edit == e->settingsSttModel) ? L.boxSttModel
                     : (box.edit == e->settingsPersonalWords) ? L.boxPersonalWords : box.box;
            positionInputEdit(e, box);
        }
    }
    move(e->settingsShareDecision, L.swShareDecision);
    move(e->settingsSttEnabled, L.swStt);
    move(e->settingsSilent, L.swSilent);
    move(e->settingsBrowserHistory, L.swBrowserHistory);
    move(e->settingsLowersSound, L.swLowersSound);
    move(e->settingsVoice, L.btnVoice);
    // Footer buttons are children too — they were created with fixed ids.
    HWND testBtn = GetDlgItem(hwnd, ID_SET_TEST);
    HWND closeBtn = GetDlgItem(hwnd, ID_SET_CLOSE);
    HWND saveBtn = GetDlgItem(hwnd, ID_SET_SAVE);
    move(testBtn, L.btnTest);
    move(closeBtn, L.btnClose);
    move(saveBtn, L.btnSave);
    InvalidateRect(hwnd, nullptr, TRUE);
}

// Draws a frame + inner panel chrome; returns nothing (rects precomputed).
void drawSettingsChrome(UiEngine* e, HWND hwnd, Graphics& g) {
    UiEngine::SettingsLayout& L = e->settingsLayout;
    auto px = [&](float v) { return v * static_cast<float>(dpiForWindow(hwnd)) / 96.0f; };

    // GDI+ fonts derived from the HFONTs.
    std::unique_ptr<Font> fTitle = fontFromHfont(e->setFontTitle);
    std::unique_ptr<Font> fHeading = fontFromHfont(e->setFontHeading);
    std::unique_ptr<Font> fLabel = fontFromHfont(e->setFontLabel);
    std::unique_ptr<Font> fBody = fontFromHfont(e->setFontBody);
    std::unique_ptr<Font> fSmall = fontFromHfont(e->setFontSmall);

    SolidBrush bgBrush(Color(255, GetRValue(coss::kBg), GetGValue(coss::kBg), GetBValue(coss::kBg)));
    g.FillRectangle(&bgBrush, 0, 0, L.clientW, L.clientH);
    if (!fTitle || !fHeading || !fLabel || !fBody || !fSmall) return;

    SolidBrush fgBrush(Color(255, GetRValue(coss::kFg), GetGValue(coss::kFg), GetBValue(coss::kFg)));
    SolidBrush secondaryBrush(Color(255, GetRValue(coss::kFgSecondary), GetGValue(coss::kFgSecondary), GetBValue(coss::kFgSecondary)));
    SolidBrush mutedBrush(Color(255, GetRValue(coss::kMutedFg), GetGValue(coss::kMutedFg), GetBValue(coss::kMutedFg)));
    SolidBrush subtleBrush(Color(255, GetRValue(coss::kSubtleFg), GetGValue(coss::kSubtleFg), GetBValue(coss::kSubtleFg)));

    StringFormat leftFmt;
    leftFmt.SetLineAlignment(StringAlignmentCenter);

    // ---- Header ----
    const wchar_t* titleText = e->settingsOnboarding ? L"Bem-vindo ao Versailles" : L"Configura\u00e7\u00f5es";
    const wchar_t* subText = L"Conecte um provedor de IA e ajuste o comportamento do agente.";
    g.DrawString(titleText, -1, fTitle.get(), PointF(px(24), px(20)), &leftFmt, &fgBrush);
    g.DrawString(subText, -1, fBody.get(), PointF(px(24), px(50)), &leftFmt, &mutedBrush);

    auto drawFrame = [&](const RECT& frame, const RECT& panel, const wchar_t* heading, const wchar_t* hint) {
        REAL fr = px(14);
        RectF frRc(static_cast<REAL>(frame.left), static_cast<REAL>(frame.top),
                   static_cast<REAL>(frame.right - frame.left), static_cast<REAL>(frame.bottom - frame.top));
        GraphicsPath fp;
        roundRectPath(fp, frRc, fr);
        SolidBrush fb(Color(255, GetRValue(coss::kFrameBg), GetGValue(coss::kFrameBg), GetBValue(coss::kFrameBg)));
        g.FillPath(&fb, &fp);
        Pen fpen(coss::kFrameBorder, 1.0f);
        g.DrawPath(&fpen, &fp);
        // Inner panel.
        RectF pn(static_cast<REAL>(panel.left), static_cast<REAL>(panel.top),
                 static_cast<REAL>(panel.right - panel.left), static_cast<REAL>(panel.bottom - panel.top));
        GraphicsPath pp;
        roundRectPath(pp, pn, px(11));
        SolidBrush pb(Color(255, GetRValue(coss::kCardBg), GetGValue(coss::kCardBg), GetBValue(coss::kCardBg)));
        g.FillPath(&pb, &pp);
        Pen ppen(coss::kPanelBorder, 1.0f);
        g.DrawPath(&ppen, &pp);
        if (heading) {
            SolidBrush hb(Color(255, GetRValue(coss::kFgSecondary), GetGValue(coss::kFgSecondary), GetBValue(coss::kFgSecondary)));
            g.DrawString(heading, -1, fHeading.get(),
                         PointF(static_cast<REAL>(frame.left + px(16)), static_cast<REAL>(frame.top + px(9))), &leftFmt, &hb);
        }
        if (hint && *hint) {
            StringFormat rf;
            rf.SetAlignment(StringAlignmentFar);
            rf.SetLineAlignment(StringAlignmentCenter);
            SolidBrush hb2(Color(255, GetRValue(coss::kSubtleFg), GetGValue(coss::kSubtleFg), GetBValue(coss::kSubtleFg)));
            RectF hr(static_cast<REAL>(frame.left), static_cast<REAL>(frame.top + px(4)),
                     static_cast<REAL>(frame.right - frame.left - px(16)), px(26));
            g.DrawString(hint, -1, fSmall.get(), hr, &rf, &hb2);
        }
    };

    drawFrame(L.frame1, L.panel1, L"Provedor de IA", L"Salvo no Credential Manager");
    drawFrame(L.frame2, L.panel2, L"Voz e comportamento", nullptr);

    // ---- Frame 3: Sistema (compact panel) ----
    {
        RectF pn(static_cast<REAL>(L.panel3.left), static_cast<REAL>(L.panel3.top),
                 static_cast<REAL>(L.panel3.right - L.panel3.left), static_cast<REAL>(L.panel3.bottom - L.panel3.top));
        GraphicsPath pp;
        roundRectPath(pp, pn, px(11));
        SolidBrush pb(Color(255, GetRValue(coss::kCardBg), GetGValue(coss::kCardBg), GetBValue(coss::kCardBg)));
        g.FillPath(&pb, &pp);
        Pen ppen(coss::kPanelBorder, 1.0f);
        g.DrawPath(&ppen, &pp);

        int ix = L.panel3.left + px(16);
        int iy = L.panel3.top + px(12);
        // Hardware line.
        g.DrawString(L"Hardware", -1, fSmall.get(), PointF(static_cast<REAL>(ix), static_cast<REAL>(iy)), &leftFmt, &subtleBrush);
        std::wstring hw = wideFromUtf8(e->settingsHardwareText);
        // Ellipsized hardware value next to the label.
        REAL hwX = static_cast<REAL>(ix) + px(70);
        REAL availW = static_cast<REAL>(L.panel3.right - px(16)) - hwX;
        StringFormat hwFmt;
        hwFmt.SetTrimming(StringTrimmingEllipsisCharacter);
        hwFmt.SetLineAlignment(StringAlignmentCenter);
        g.DrawString(hw.c_str(), -1, fBody.get(),
                     RectF(hwX, static_cast<REAL>(iy - px(1)), availW, px(18)), &hwFmt,
                     &secondaryBrush);

        // Permissions badges row.
        struct PermBadge { std::wstring label; COLORREF dot; Color fill; Color border; Color text; };
        std::vector<PermBadge> badges;
        auto parsePerms = [&](const std::string& utf8) {
            std::wstring w = wideFromUtf8(utf8);
            // Split on commas.
            size_t start = 0;
            while (start <= w.size()) {
                size_t comma = w.find(L',', start);
                std::wstring part = w.substr(start, comma == std::wstring::npos ? std::wstring::npos : comma - start);
                // Trim.
                size_t b = part.find_first_not_of(L" \t");
                size_t en = part.find_last_not_of(L" \t");
                if (b != std::wstring::npos) part = part.substr(b, en - b + 1);
                size_t colon = part.find(L':');
                if (colon != std::wstring::npos) {
                    std::wstring key = part.substr(0, colon);
                    std::wstring val = part.substr(colon + 1);
                    size_t vb = val.find_first_not_of(L" \t");
                    size_t ve = val.find_last_not_of(L" \t");
                    if (vb != std::wstring::npos) val = val.substr(vb, ve - vb + 1);
                    for (auto& c : val) c = static_cast<wchar_t>(towlower(c));
                    std::wstring label;
                    if (key == L"screenRecording") label = L"Tela";
                    else if (key == L"accessibility") label = L"Acessibilidade";
                    else if (key == L"microphone") label = L"Microfone";
                    else if (key == L"speechRecognition") label = L"Voz";
                    else if (key == L"inputMonitoring") label = L"Entrada";
                    else continue;
                    COLORREF dot = coss::kSubtleFg;
                    Color fill = Color(30, 113, 113, 122);
                    Color bord = Color(72, 113, 113, 122);
                    Color txt = Color(255, GetRValue(coss::kMutedFg), GetGValue(coss::kMutedFg), GetBValue(coss::kMutedFg));
                    if (val == L"granted") {
                        dot = coss::kSuccessDot;
                        fill = coss::kSuccessBadgeFill;
                        bord = coss::kSuccessBadgeBorder;
                        txt = Color(255, GetRValue(coss::kSuccessText), GetGValue(coss::kSuccessText), GetBValue(coss::kSuccessText));
                    } else if (val == L"denied") {
                        dot = coss::kDestructiveDot;
                        fill = coss::kDestructiveBadgeFill;
                        bord = coss::kDestructiveBadgeBorder;
                        txt = Color(255, GetRValue(coss::kDestructiveText), GetGValue(coss::kDestructiveText), GetBValue(coss::kDestructiveText));
                    } else { // unknown / notDetermined / anything else -> amber
                        dot = coss::kWarningDot;
                        fill = coss::kWarningBadgeFill;
                        bord = coss::kWarningBadgeBorder;
                        txt = Color(255, GetRValue(coss::kWarningText), GetGValue(coss::kWarningText), GetBValue(coss::kWarningText));
                    }
                    badges.push_back({label, dot, fill, bord, txt});
                }
                if (comma == std::wstring::npos) break;
                start = comma + 1;
            }
        };
        parsePerms(e->settingsPermissionsText);

        REAL bx = static_cast<REAL>(ix);
        REAL by = static_cast<REAL>(iy + px(26));
        REAL badgeH = px(22);
        for (auto& badge : badges) {
            SizeF ts = measureText(g, badge.label, *fSmall, 400);
            REAL bw = ts.Width + px(26);
            if (bx + bw > static_cast<REAL>(L.panel3.right - px(16)) && bx > static_cast<REAL>(ix)) {
                bx = static_cast<REAL>(ix);
                by += badgeH + px(6);
            }
            drawBadge(g, RectF(bx, by, bw, badgeH), badge.label, *fSmall,
                      badge.dot, badge.fill, badge.border, badge.text);
            bx += bw + px(8);
        }
    }

    // ---- Field labels (inside panels) ----
    auto drawFieldLabel = [&](const RECT& rc, const wchar_t* text) {
        StringFormat lf;
        lf.SetLineAlignment(StringAlignmentCenter);
        SolidBrush lb(Color(255, GetRValue(coss::kFgSecondary), GetGValue(coss::kFgSecondary), GetBValue(coss::kFgSecondary)));
        g.DrawString(text, -1, fLabel.get(),
                     RectF(static_cast<REAL>(rc.left), static_cast<REAL>(rc.top),
                           static_cast<REAL>(rc.right - rc.left), static_cast<REAL>(rc.bottom - rc.top)), &lf, &lb);
    };
    drawFieldLabel(L.lblProvider, L"Provedor");
    drawFieldLabel(L.lblBaseURL, L"Base URL");
    drawFieldLabel(L.lblModel, L"Modelo");
    drawFieldLabel(L.lblApiKey, L"API Key");
    g.DrawString(L"Usar a mesma chave tamb\u00e9m para decidir (QuebraGalho / OpenCode)", -1, fSmall.get(),
                 RectF(static_cast<REAL>(L.rowShareDecision.left), static_cast<REAL>(L.rowShareDecision.top),
                       static_cast<REAL>(L.swShareDecision.left - L.rowShareDecision.left - px(10)),
                       static_cast<REAL>(L.rowShareDecision.bottom - L.rowShareDecision.top)),
                 &leftFmt, &secondaryBrush);

    // Frame 2 rows: title + description left, switch right (switch is a child).
    auto drawRowLabel = [&](const RECT& row, const wchar_t* title, const wchar_t* desc) {
        g.DrawString(title, -1, fLabel.get(),
                     PointF(static_cast<REAL>(row.left), static_cast<REAL>(row.top + px(2))), &leftFmt,
                     &fgBrush);
        g.DrawString(desc, -1, fSmall.get(),
                     PointF(static_cast<REAL>(row.left), static_cast<REAL>(row.top + px(19))), &leftFmt,
                     &mutedBrush);
    };
    drawRowLabel(L.rowStt, L"Voz pela internet", L"Usa o provedor acima, se ele transcrever \u00e1udio");
    drawRowLabel(L.rowPersonalWords, L"Palavras que voc\u00ea usa", L"Nomes separados por v\u00edrgula");
    drawRowLabel(L.rowSilent, L"Modo silencioso", L"Desativa respostas faladas por voz");
    drawRowLabel(L.rowLowersSound, L"Abaixar o som", L"Enquanto voc\u00ea fala");
    drawRowLabel(L.rowBrowserHistory, L"Hist\u00f3rico dos navegadores",
                 L"Lido s\u00f3 neste computador");
    drawRowLabel(L.rowVoice, L"Voz neste computador", wideFromUtf8(e->voiceStatusText).c_str());

    // Separators inside frame 2 panel.
    {
        Pen sepPen(Color(255, GetRValue(coss::kSeparator), GetGValue(coss::kSeparator), GetBValue(coss::kSeparator)), 1.0f);
        int sep1Y = (L.rowPersonalWords.bottom + L.rowSilent.top) / 2;
        g.DrawLine(&sepPen, static_cast<REAL>(L.panel2.left + px(16)), static_cast<REAL>(sep1Y) + 0.5f,
                   static_cast<REAL>(L.panel2.right - px(16)), static_cast<REAL>(sep1Y) + 0.5f);
    }

    // ---- coss::Input containers ----
    paintInputBoxes(e, hwnd, g);

    // ---- Status alert inside frame 1 ----
    if (!e->settingsStatusText.empty() && e->settingsStatusOk >= 0) {
        bool ok = e->settingsStatusOk != 0;
        RectF ar(static_cast<REAL>(L.statusSlot.left), static_cast<REAL>(L.statusSlot.top),
                 static_cast<REAL>(L.statusSlot.right - L.statusSlot.left),
                 static_cast<REAL>(L.statusSlot.bottom - L.statusSlot.top));
        GraphicsPath ap;
        roundRectPath(ap, ar, px(8));
        Color fill = ok ? Color(30, 16, 185, 129) : Color(30, 239, 68, 68);
        Color bord = ok ? Color(72, 16, 185, 129) : Color(78, 239, 68, 68);
        SolidBrush fb(fill);
        g.FillPath(&fb, &ap);
        Pen bp(bord, 1.0f);
        g.DrawPath(&bp, &ap);
        COLORREF dot = ok ? coss::kSuccessDot : coss::kDestructiveDot;
        COLORREF txt = ok ? coss::kSuccessText : coss::kDestructiveText;
        REAL d = px(8);
        SolidBrush db(Color(255, GetRValue(dot), GetGValue(dot), GetBValue(dot)));
        g.FillEllipse(&db, ar.X + px(12), ar.Y + (ar.Height - d) / 2, d, d);
        SolidBrush tb(Color(255, GetRValue(txt), GetGValue(txt), GetBValue(txt)));
        StringFormat af;
        af.SetLineAlignment(StringAlignmentCenter);
        af.SetTrimming(StringTrimmingEllipsisCharacter);
        RectF tr(ar.X + px(28), ar.Y, ar.Width - px(36), ar.Height);
        g.DrawString(wideFromUtf8(e->settingsStatusText).c_str(), -1, fSmall.get(), tr, &af, &tb);
    }

    // ---- Footer ----
    Pen footPen(Color(255, GetRValue(coss::kSeparator), GetGValue(coss::kSeparator), GetBValue(coss::kSeparator)), 1.0f);
    g.DrawLine(&footPen, 0.0f, static_cast<REAL>(L.footerTop) + 0.5f,
               static_cast<REAL>(L.clientW), static_cast<REAL>(L.footerTop) + 0.5f);
}

void destroySelectPopupIfOpen(UiEngine* e) {
    closeSelectPopup(e);
}

void openVoiceMenu(UiEngine* e) {
    HMENU menu = CreatePopupMenu();
    if (!menu) return;
    std::vector<std::string> commands;
    std::istringstream lines(e->voiceMenuText);
    for (std::string line; std::getline(lines, line);) {
        const size_t first = line.find('\t'), second = first == std::string::npos ? first : line.find('\t', first + 1);
        if (second == std::string::npos) {
            AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
            continue;
        }
        const std::string flags = line.substr(0, first);
        commands.push_back(line.substr(first + 1, second - first - 1));
        AppendMenuW(menu, MF_STRING | (flags.find('c') != std::string::npos ? MF_CHECKED : 0)
                              | (flags.find('d') != std::string::npos ? MF_GRAYED : 0),
                    commands.size(), wideFromUtf8(line.substr(second + 1)).c_str());
    }
    RECT button{};
    GetWindowRect(e->settingsVoice, &button);
    const int picked = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY | TPM_RIGHTALIGN, button.right, button.bottom, 0,
                                      e->settingsHwnd, nullptr);
    DestroyMenu(menu);
    if (picked > 0 && static_cast<size_t>(picked) <= commands.size()) fireAction(e, 14, commands[picked - 1].c_str());
}

LRESULT CALLBACK settingsProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    UiEngine* e = reinterpret_cast<UiEngine*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (msg == WM_COMMAND && e) {
        int id = LOWORD(wParam);
        if (id == ID_SET_PROVIDER && HIWORD(wParam) == BN_CLICKED) {
            openSelectPopup(e);
            return 0;
        }
        if (id == ID_SET_VOICE) {
            openVoiceMenu(e);
            return 0;
        }
        if (id == ID_SET_TEST) {
            std::string json = settingsFormJSON(e);
            fireAction(e, 11, json.c_str());
            return 0;
        }
        if (id == ID_SET_SAVE) {
            std::string json = settingsFormJSON(e);
            fireAction(e, 10, json.c_str());
            return 0;
        }
        if (id == ID_SET_CLOSE) {
            closeSelectPopup(e);
            ShowWindow(hwnd, SW_HIDE);
            return 0;
        }
    }
    if (msg == WM_DRAWITEM && e) {
        const DRAWITEMSTRUCT* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lParam);
        if (drawOwnerDrawItem(e, hwnd, dis)) return TRUE;
    }
    if (msg == WM_MOUSEMOVE && e) {
        // Hover tracking for input boxes' padding area.
        int x = GET_X_LPARAM(lParam), y = GET_Y_LPARAM(lParam);
        for (auto& box : e->inputBoxes) {
            if (box.parent != hwnd) continue;
            bool inside = x >= box.box.left && x < box.box.right && y >= box.box.top && y < box.box.bottom;
            if (inside != box.hovered) {
                box.hovered = inside;
                RECT rc = inflateRectPx(box.box, S(hwnd, 4));
                InvalidateRect(hwnd, &rc, FALSE);
            }
        }
        return 0;
    }
    if (msg == WM_PAINT && e) {
        PAINTSTRUCT ps;
        HDC hdc = BeginPaint(hwnd, &ps);
        RECT rc{};
        GetClientRect(hwnd, &rc);
        int w = rc.right - rc.left, h = rc.bottom - rc.top;
        HDC memDC = CreateCompatibleDC(hdc);
        HBITMAP bmp = CreateCompatibleBitmap(hdc, w, h);
        HGDIOBJ oldBmp = SelectObject(memDC, bmp);
        Graphics g(memDC);
        g.SetSmoothingMode(SmoothingModeAntiAlias);
        g.SetTextRenderingHint(TextRenderingHintAntiAliasGridFit);
        g.SetCompositingQuality(CompositingQualityHighQuality);
        drawSettingsChrome(e, hwnd, g);
        BitBlt(hdc, 0, 0, w, h, memDC, 0, 0, SRCCOPY);
        SelectObject(memDC, oldBmp);
        DeleteObject(bmp);
        DeleteDC(memDC);
        EndPaint(hwnd, &ps);
        return 0;
    }
    if (msg == WM_ERASEBKGND) {
        return 1;
    }
    if (msg == WM_CTLCOLOREDIT || msg == WM_CTLCOLORSTATIC) { // STATIC: a disabled edit
        HDC hdc = reinterpret_cast<HDC>(wParam);
        SetTextColor(hdc, coss::kFg);
        SetBkColor(hdc, coss::kInputBg);
        static HBRUSH inputBrush = CreateSolidBrush(coss::kInputBg);
        return reinterpret_cast<LRESULT>(inputBrush);
    }
    if (msg == WM_CLOSE) {
        closeSelectPopup(e);
        ShowWindow(hwnd, SW_HIDE);
        return 0;
    }
    if (msg == WM_DPICHANGED && e) {
        RECT* suggested = reinterpret_cast<RECT*>(lParam);
        // relayoutSettings recomputes the client size for the new DPI and
        // resizes the window itself; keep the suggested position only.
        relayoutSettings(e);
        if (suggested) {
            SetWindowPos(hwnd, nullptr, suggested->left, suggested->top, 0, 0,
                         SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE);
        }
        return 0;
    }
    if (msg == WM_DESTROY) {
        if (e) {
            e->settingsHwnd = nullptr;
            e->settingsProvider = nullptr;
            e->settingsBaseURL = nullptr;
            e->settingsModel = nullptr;
            e->settingsApiKey = nullptr;
            e->settingsShareDecision = nullptr;
            e->settingsSttEnabled = nullptr;
            e->settingsSttModel = nullptr;
            e->settingsPersonalWords = nullptr;
            e->settingsSilent = nullptr;
            e->settingsBrowserHistory = nullptr;
            e->settingsLowersSound = nullptr;
            e->settingsVoice = nullptr;
            e->settingsHardwareText.clear();
            e->settingsPermissionsText.clear();
            e->inputBoxes.clear();
            freeSettingsFonts(e);
        }
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

HICON createTrayIcon();

void createSettingsWindow(UiEngine* e) {
    // Reuse the tray squircle icon for the titlebar; create it if the tray
    // hasn't been initialized yet.
    if (!e->trayIconHandle) {
        e->trayIconHandle = createTrayIcon();
    }
    HICON captionIcon = e->trayIconHandle;

    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = settingsProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"VersaillesSettings";
    wc.hbrBackground = CreateSolidBrush(coss::kBg);
    wc.hCursor = LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_ARROW));
    wc.hIcon = captionIcon;
    wc.hIconSm = captionIcon;
    RegisterClassExW(&wc);

    // Initial size; relayoutSettings resizes to the exact client height.
    e->settingsHwnd = CreateWindowExW(
        WS_EX_APPWINDOW,
        L"VersaillesSettings", L"Versailles - Configura\u00e7\u00f5es",
        WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX,
        CW_USEDEFAULT, CW_USEDEFAULT, S(nullptr, 640), S(nullptr, 780),
        nullptr, nullptr, wc.hInstance, nullptr
    );
    if (!e->settingsHwnd) return;
    SetWindowLongPtrW(e->settingsHwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(e));
    if (captionIcon) {
        SendMessageW(e->settingsHwnd, WM_SETICON, ICON_SMALL, reinterpret_cast<LPARAM>(captionIcon));
        SendMessageW(e->settingsHwnd, WM_SETICON, ICON_BIG, reinterpret_cast<LPARAM>(captionIcon));
    }
    applyCossWindowChrome(e->settingsHwnd, true);

    relayoutSettings(e);
    UiEngine::SettingsLayout& L = e->settingsLayout;
    HWND hwnd = e->settingsHwnd;
    HINSTANCE inst = wc.hInstance;

    // Select trigger (owner-drawn button showing the current provider).
    e->settingsProvider = createCossButton(hwnd, L"", ID_SET_PROVIDER,
                                           L.selProvider.left, L.selProvider.top,
                                           L.selProvider.right - L.selProvider.left,
                                           L.selProvider.bottom - L.selProvider.top,
                                           kBtnSelect, e->setFontEdit, inst);
    // The trigger paints its own label — subclass handles state; text comes
    // from selectedProvider via WM_DRAWITEM's GetWindowText. Keep the window
    // text synced in applyProviderSelection/populate instead.

    // Inputs.
    e->settingsBaseURL = createCossInput(hwnd, ID_SET_BASEURL, L.boxBaseURL, false,
                                         e->setFontEdit, inst, L"https://api.exemplo.com/v1");
    e->settingsModel = createCossInput(hwnd, ID_SET_MODEL, L.boxModel, false,
                                       e->setFontEdit, inst, L"nome-do-modelo");
    e->settingsApiKey = createCossInput(hwnd, ID_SET_APIKEY, L.boxApiKey, true,
                                        e->setFontEdit, inst, L"API Key");
    e->settingsShareDecision = createCossButton(hwnd, L"Usar tamb\u00e9m para decidir", ID_SET_SHARE_DECISION,
                                                L.swShareDecision.left, L.swShareDecision.top,
                                                L.swShareDecision.right - L.swShareDecision.left,
                                                L.swShareDecision.bottom - L.swShareDecision.top,
                                                kBtnSwitch, e->setFontEdit, inst);
    e->settingsSttModel = createCossInput(hwnd, ID_SET_STT_MODEL, L.boxSttModel, false,
                                          e->setFontEdit, inst, L"whisper-1");
    e->settingsPersonalWords = createCossInput(hwnd, ID_SET_PERSONAL_WORDS, L.boxPersonalWords, false,
                                               e->setFontEdit, inst, L"GitHub, Versailles");

    // Switches.
    e->settingsSttEnabled = createCossButton(hwnd, L"", ID_SET_STT_ENABLED,
                                             L.swStt.left, L.swStt.top,
                                             L.swStt.right - L.swStt.left,
                                             L.swStt.bottom - L.swStt.top,
                                             kBtnSwitch, e->setFontEdit, inst);
    e->settingsSilent = createCossButton(hwnd, L"", ID_SET_SILENT,
                                         L.swSilent.left, L.swSilent.top,
                                         L.swSilent.right - L.swSilent.left,
                                         L.swSilent.bottom - L.swSilent.top,
                                         kBtnSwitch, e->setFontEdit, inst);
    e->settingsBrowserHistory = createCossButton(hwnd, L"Hist\u00f3rico dos navegadores", ID_SET_BROWSER_HISTORY,
                                                 L.swBrowserHistory.left, L.swBrowserHistory.top,
                                                 L.swBrowserHistory.right - L.swBrowserHistory.left,
                                                 L.swBrowserHistory.bottom - L.swBrowserHistory.top,
                                                 kBtnSwitch, e->setFontEdit, inst);
    e->settingsLowersSound = createCossButton(hwnd, L"Abaixar o som", ID_SET_LOWERS_SOUND,
                                              L.swLowersSound.left, L.swLowersSound.top,
                                              L.swLowersSound.right - L.swLowersSound.left,
                                              L.swLowersSound.bottom - L.swLowersSound.top,
                                              kBtnSwitch, e->setFontEdit, inst);
    e->settingsVoice = createCossButton(hwnd, L"Escolher", ID_SET_VOICE,
                                        L.btnVoice.left, L.btnVoice.top,
                                        L.btnVoice.right - L.btnVoice.left,
                                        L.btnVoice.bottom - L.btnVoice.top,
                                        kBtnOutline, e->setFontEdit, inst);

    // Footer buttons.
    createCossButton(hwnd, L"Testar conex\u00e3o", ID_SET_TEST,
                     L.btnTest.left, L.btnTest.top,
                     L.btnTest.right - L.btnTest.left, L.btnTest.bottom - L.btnTest.top,
                     kBtnOutline, e->setFontEdit, inst);
    createCossButton(hwnd, L"Fechar", ID_SET_CLOSE,
                     L.btnClose.left, L.btnClose.top,
                     L.btnClose.right - L.btnClose.left, L.btnClose.bottom - L.btnClose.top,
                     kBtnGhost, e->setFontEdit, inst);
    createCossButton(hwnd, L"Salvar", ID_SET_SAVE,
                     L.btnSave.left, L.btnSave.top,
                     L.btnSave.right - L.btnSave.left, L.btnSave.bottom - L.btnSave.top,
                     kBtnPrimary, e->setFontEdit, inst);

    // Position children once more (relayout ran before children existed).
    relayoutSettings(e);
    syncSelectTriggerText(e);
    e->settingsOnboarding = false;
}

// ---------------------------------------------------------------------------
// Tray icon + menu
// ---------------------------------------------------------------------------

HICON createTrayIcon() {
    Bitmap bitmap(32, 32, PixelFormat32bppARGB);
    {
        Graphics g(&bitmap);
        g.SetSmoothingMode(SmoothingModeAntiAlias);
        dobra::ribbon(g, 0, 0, 32);
    }
    HICON icon = nullptr;
    bitmap.GetHICON(&icon);
    return icon;
}

constexpr UINT WM_APP_TRAY = WM_APP + 2;
constexpr UINT ID_TRAY_ABRIR = 1001;
constexpr UINT ID_TRAY_FALAR = 1002;
constexpr UINT ID_TRAY_CONFIG = 1003;
constexpr UINT ID_TRAY_ONBOARDING = 1004;
constexpr UINT ID_TRAY_PARAR = 1005;
constexpr UINT ID_TRAY_SAIR = 1006;

void addTrayIcon(UiEngine* e) {
    if (e->trayAdded || !e->hostHwnd) return;
    e->trayIconHandle = createTrayIcon();
    NOTIFYICONDATAW nid{};
    nid.cbSize = sizeof(nid);
    nid.hWnd = e->hostHwnd;
    nid.uID = 1;
    nid.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP;
    nid.uCallbackMessage = WM_APP_TRAY;
    nid.hIcon = e->trayIconHandle;
    wcscpy_s(nid.szTip, L"Versailles");
    if (Shell_NotifyIconW(NIM_ADD, &nid)) {
        e->trayAdded = true;
    }
}

void removeTrayIcon(UiEngine* e) {
    if (!e->trayAdded) return;
    NOTIFYICONDATAW nid{};
    nid.cbSize = sizeof(nid);
    nid.hWnd = e->hostHwnd;
    nid.uID = 1;
    Shell_NotifyIconW(NIM_DELETE, &nid);
    e->trayAdded = false;
}

void showTrayMenu(UiEngine* e) {
    HMENU menu = CreatePopupMenu();
    AppendMenuW(menu, MF_STRING, ID_TRAY_ABRIR, L"Abrir Versailles");
    AppendMenuW(menu, MF_STRING, ID_TRAY_FALAR, L"Falar agora");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, ID_TRAY_CONFIG, L"Configura\u00e7\u00f5es...");
    AppendMenuW(menu, MF_STRING, ID_TRAY_ONBOARDING, L"Assistente inicial...");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, ID_TRAY_PARAR, L"Parar agente");
    AppendMenuW(menu, MF_STRING, ID_TRAY_SAIR, L"Sair");

    POINT pt{};
    GetCursorPos(&pt);
    SetForegroundWindow(e->hostHwnd);
    int cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_NONOTIFY, pt.x, pt.y, 0, e->hostHwnd, nullptr);
    DestroyMenu(menu);

    switch (cmd) {
    case ID_TRAY_ABRIR: showInvocationBar(e, 0); break;
    case ID_TRAY_FALAR: showInvocationBar(e, 1); break;
    case ID_TRAY_CONFIG: fireAction(e, 7, ""); break;
    case ID_TRAY_ONBOARDING: fireAction(e, 8, ""); break;
    case ID_TRAY_PARAR: fireAction(e, 1, ""); break;
    case ID_TRAY_SAIR: fireAction(e, 9, ""); break;
    default: break;
    }
}

// ---------------------------------------------------------------------------
// Window procedures
// ---------------------------------------------------------------------------

LRESULT CALLBACK pillProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    UiEngine* e = g_engine;
    switch (msg) {
    case WM_MOUSEACTIVATE:
        return MA_NOACTIVATE;
    case WM_MOUSEMOVE: {
        if (!e) break;
        int x = GET_X_LPARAM(lParam), y = GET_Y_LPARAM(lParam);
        int hit = 0;
        {
            std::lock_guard<std::mutex> lock(e->pillRectMutex);
            auto inside = [&](const RECT& rc) {
                return rc.left > 0 && x >= rc.left && x < rc.right && y >= rc.top && y < rc.bottom;
            };
            if (inside(e->pillApproveRectLocal)) hit = 2;
            else if (inside(e->pillDenyRectLocal)) hit = 3;
            else if (inside(e->pillStopRectLocal)) hit = 1;
        }
        if (hit != e->pillHoverButton) {
            e->pillHoverButton = hit;
            renderPill(e);
        }
        TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd, 0};
        TrackMouseEvent(&tme);
        return 0;
    }
    case WM_MOUSELEAVE:
        if (e && e->pillHoverButton != 0) {
            e->pillHoverButton = 0;
            renderPill(e);
        }
        return 0;
    case WM_SETCURSOR:
        if (e && e->pillHoverButton != 0) {
            SetCursor(LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_HAND)));
            return TRUE;
        }
        break;
    case WM_LBUTTONDOWN: {
        if (!e) break;
        int x = GET_X_LPARAM(lParam), y = GET_Y_LPARAM(lParam);
        {
            std::lock_guard<std::mutex> lock(e->pillRectMutex);
            auto inside = [&](const RECT& rc) {
                return rc.left > 0 && x >= rc.left && x < rc.right && y >= rc.top && y < rc.bottom;
            };
            if (inside(e->pillApproveRectLocal)) {
                fireAction(e, 2, e->confirmId.c_str());
                postCommand(e, [e] { hidePill(e); });
                return 0;
            }
            if (inside(e->pillDenyRectLocal)) {
                fireAction(e, 3, e->confirmId.c_str());
                postCommand(e, [e] { hidePill(e); });
                return 0;
            }
            if (inside(e->pillStopRectLocal) && e->pillState < 6) {
                fireAction(e, 1, "");
                return 0;
            }
        }
        // A click takes a failure or a notice away before its time.
        if (e->pillState >= 6) hidePill(e);
        return 0;
    }
    case WM_TIMER:
        if (wParam == IDT_INPUT_BACK && e) {
            KillTimer(hwnd, IDT_INPUT_BACK);
            setInputThrough(e, false);
            return 0;
        }
        if (wParam == IDT_PILL_READ && e) {
            hidePill(e);
            return 0;
        }
        if (wParam == IDT_PILL_ANIM && e) {
            if (e->pillState == 4 && e->pillVisible.load() && dobra::seconds() >= e->confirmDeadline) {
                fireAction(e, 3, e->confirmId.c_str());
                hidePill(e);
                return 0;
            }
            renderPill(e);
            return 0;
        }
        break;
    case WM_DESTROY:
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

LRESULT CALLBACK answerProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    UiEngine* e = g_engine;
    if (!e) return DefWindowProcW(hwnd, msg, wParam, lParam);
    switch (msg) {
    case WM_MOUSEACTIVATE:
        return MA_NOACTIVATE;
    case WM_LBUTTONDOWN:
    case WM_RBUTTONDOWN:
        // While it is being written the next words would only bring it back.
        if (e->answerComplete) hideAnswer(e);
        return 0;
    case WM_MOUSEWHEEL: {
        if (!e->answerVisible) return 0;
        e->answerAutoScroll = false;
        int delta = GET_WHEEL_DELTA_WPARAM(wParam);
        int line = max(1, S(hwnd, 24));
        e->answerScroll -= MulDiv(delta, line, WHEEL_DELTA);
        int maxScroll = max(0, e->answerContentHeight - e->answerViewportHeight);
        e->answerScroll = min(max(0, e->answerScroll), maxScroll);
        renderAnswer(e);
        return 0;
    }
    case WM_TIMER:
        if (wParam == IDT_ANSWER_READ) {
            hideAnswer(e);
            return 0;
        }
        if (wParam == IDT_ANSWER_GLASS) {
            renderAnswer(e);
            return 0;
        }
        break;
    case WM_DESTROY:
        if (e->answerHwnd == hwnd) {
            e->answerHwnd = nullptr;
            e->answerShown.store(false);
        }
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

LRESULT CALLBACK overlayProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    UiEngine* e = g_engine;
    switch (msg) {
    case WM_TIMER:
        if (!e) break;
        if (wParam == IDT_HIGHLIGHT_PULSE) {
            renderHighlight(e);
            return 0;
        }
        if (wParam == IDT_POINTER_PULSE) {
            renderPointer(e);
            return 0;
        }
        break;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

LRESULT CALLBACK hostProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    UiEngine* e = g_engine;
    switch (msg) {
    case WM_APP_DRAIN: {
        if (!e) break;
        std::vector<std::function<void()>> commands;
        {
            std::lock_guard<std::mutex> lock(e->queueMutex);
            commands.swap(e->queue);
        }
        for (auto& command : commands) command();
        return 0;
    }
    case WM_APP_TRAY:
        if (e) {
            switch (LOWORD(lParam)) {
            case WM_LBUTTONUP: showInvocationBar(e, 0); break;
            case WM_RBUTTONUP: showTrayMenu(e); break;
            }
        }
        return 0;
    case WM_HOTKEY:
        if (e && !settings::tookHotkey(LOWORD(lParam), HIWORD(lParam))) fireAction(e, 4, "");
        return 0;
    case WM_WTSSESSION_CHANGE:
        if (e && (wParam == WTS_SESSION_LOCK || wParam == WTS_CONSOLE_DISCONNECT || wParam == WTS_REMOTE_DISCONNECT)) {
            fireAction(e, 15, "");
        }
        return 0;
    case WM_POWERBROADCAST:
        if (e && wParam == PBT_APMSUSPEND) fireAction(e, 15, "");
        return TRUE;
    case WM_DESTROY:
        WTSUnRegisterSessionNotification(hwnd);
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

// ---------------------------------------------------------------------------
// Window creation helpers
// ---------------------------------------------------------------------------

constexpr DWORD kOverlayExStyle = WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE | WS_EX_LAYERED;

void excludeFromCapture(HWND hwnd) {
    SetWindowDisplayAffinity(hwnd, WDA_EXCLUDEFROMCAPTURE);
}

HWND createOverlayWindow(const wchar_t* className, WNDPROC proc, int width, int height) {
    return CreateWindowExW(
        kOverlayExStyle, className, L"",
        WS_POPUP,
        0, 0, width, height,
        nullptr, nullptr, GetModuleHandleW(nullptr), nullptr
    );
}

void registerOverlayClasses() {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = answerProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"VersaillesAnswer";
    RegisterClassExW(&wc);

    wc.lpfnWndProc = pillProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"VersaillesPill";
    RegisterClassExW(&wc);

    wc.lpfnWndProc = overlayProc;
    wc.lpszClassName = L"VersaillesOverlayFx";
    RegisterClassExW(&wc);
}

// ---------------------------------------------------------------------------
// UI thread
// ---------------------------------------------------------------------------

DWORD WINAPI uiThreadProc(LPVOID param) {
    UiEngine* e = static_cast<UiEngine*>(param);
    g_engine = e;

    GdiplusStartupInput gdiplusInput{};
    gdiplusInput.GdiplusVersion = 1;
    GdiplusStartup(&e->gdiplusToken, &gdiplusInput, nullptr);

    INITCOMMONCONTROLSEX icc{};
    icc.dwSize = sizeof(icc);
    icc.dwICC = ICC_STANDARD_CLASSES | ICC_WIN95_CLASSES;
    InitCommonControlsEx(&icc);

    // Hidden host window: receives the command queue, tray and hotkey msgs.
    WNDCLASSEXW hostClass{};
    hostClass.cbSize = sizeof(hostClass);
    hostClass.lpfnWndProc = hostProc;
    hostClass.hInstance = GetModuleHandleW(nullptr);
    hostClass.lpszClassName = L"VersaillesUIHost";
    hostClass.hCursor = LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_ARROW));
    RegisterClassExW(&hostClass);
    e->hostHwnd = CreateWindowExW(
        WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
        L"VersaillesUIHost", L"VersaillesUIHost",
        WS_POPUP,
        0, 0, 10, 10,
        nullptr, nullptr, hostClass.hInstance, nullptr
    );
    // Windows says when the session is locked: nothing runs while it waits.
    WTSRegisterSessionNotification(e->hostHwnd, NOTIFY_FOR_THIS_SESSION);

    registerOverlayClasses();

    // Pill (created hidden; shown via UpdateLayeredWindow).
    e->pillHwnd = createOverlayWindow(L"VersaillesPill", pillProc, 8, 8);
    if (e->pillHwnd) {
        excludeFromCapture(e->pillHwnd);
        ShowWindow(e->pillHwnd, SW_HIDE);
    }

    e->answerHwnd = createOverlayWindow(L"VersaillesAnswer", answerProc, 8, 8);
    if (e->answerHwnd) {
        excludeFromCapture(e->answerHwnd);
        ShowWindow(e->answerHwnd, SW_HIDE);
    }

    // Highlight (click-through).
    {
        HWND hwnd = CreateWindowExW(
            kOverlayExStyle | WS_EX_TRANSPARENT,
            L"VersaillesOverlayFx", L"",
            WS_POPUP, 0, 0, 8, 8,
            nullptr, nullptr, GetModuleHandleW(nullptr), nullptr
        );
        e->highlightHwnd = hwnd;
        if (hwnd) {
            excludeFromCapture(hwnd);
            ShowWindow(hwnd, SW_HIDE);
        }
    }

    // Pointer guide (click-through).
    {
        HWND hwnd = CreateWindowExW(
            kOverlayExStyle | WS_EX_TRANSPARENT,
            L"VersaillesOverlayFx", L"",
            WS_POPUP, 0, 0, 44, 44,
            nullptr, nullptr, GetModuleHandleW(nullptr), nullptr
        );
        e->pointerHwnd = hwnd;
        if (hwnd) {
            excludeFromCapture(hwnd);
            ShowWindow(hwnd, SW_HIDE);
        }
    }

    if (e->enableShell) {
        addTrayIcon(e);
        // Default hotkey Ctrl+Alt+Space, or Ctrl+Shift+Space when another app (Claude, for one) already has it.
        for (UINT mods : {MOD_CONTROL | MOD_ALT, MOD_CONTROL | MOD_SHIFT}) {
            if (!RegisterHotKey(e->hostHwnd, HOTKEY_ID, mods, VK_SPACE)) continue;
            e->registeredHotkeyMods = mods;
            e->registeredHotkeyVk = VK_SPACE;
            e->hotkeyName = mods & MOD_SHIFT ? L"Ctrl+Shift+Space" : L"Ctrl+Alt+Space";
            break;
        }
        createInvocationBar(e);
        createSettingsWindow(e);
    }

    SetEvent(e->readyEvent);

    MSG msg{};
    while (!e->stopRequested.load() && GetMessageW(&msg, nullptr, 0, 0) > 0) {
        if (settings::dialogMessage(&msg)) continue;
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }

    // Cleanup (timers die with their windows).
    settings::close();
    if (e->registeredHotkeyVk) {
        UnregisterHotKey(e->hostHwnd, e->hotkeyId);
    }
    removeTrayIcon(e);
    if (e->trayIconHandle) {
        DestroyIcon(e->trayIconHandle);
        e->trayIconHandle = nullptr;
    }
    closeSelectPopup(e);
    if (e->invocationEdit) {
        RemoveWindowSubclass(e->invocationEdit, invocationEditSubclassProc, 1);
    }
    if (e->invocationHwnd) DestroyWindow(e->invocationHwnd);
    if (e->invocationGlass) DestroyWindow(e->invocationGlass);
    if (e->settingsHwnd) DestroyWindow(e->settingsHwnd);
    freeSettingsFonts(e);
    if (e->invocationFont) { DeleteObject(e->invocationFont); e->invocationFont = nullptr; }
    if (e->hostHwnd) {
        DestroyWindow(e->hostHwnd);
        e->hostHwnd = nullptr;
    }
    if (e->gdiplusToken) {
        GdiplusShutdown(e->gdiplusToken);
        e->gdiplusToken = 0;
    }
    g_engine = nullptr;
    return 0;
}

} // namespace

extern "C" {

void* versailles_win_ui_start(int enable_shell, versailles_win_ui_action_callback callback, void* context) {
    UiEngine* e = new UiEngine();
    e->enableShell = enable_shell != 0;
    e->callback = callback;
    e->callbackContext = context;
    e->readyEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    e->thread = CreateThread(nullptr, 0, uiThreadProc, e, 0, &e->threadId);
    if (!e->thread) {
        delete e;
        return nullptr;
    }
    WaitForSingleObject(e->readyEvent, 8000);
    CloseHandle(e->readyEvent);
    e->readyEvent = nullptr;
    return e;
}

void versailles_win_ui_stop(void* handle) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    e->stopRequested.store(true);
    if (e->hostHwnd) {
        PostThreadMessageW(e->threadId, WM_QUIT, 0, 0);
    }
    if (e->thread) {
        WaitForSingleObject(e->thread, 5000);
        CloseHandle(e->thread);
    }
    delete e;
}

void versailles_win_ui_overlay_show(void* handle, int state_code, const char* title_utf8, const char* detail_utf8) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, state_code, title = std::string(title_utf8 ? title_utf8 : ""),
                    detail = std::string(detail_utf8 ? detail_utf8 : "")] {
        // Only `overlay_confirm` puts a question on the screen, as on the Mac.
        if (state_code == 4 || (state_code == 0 && e->pillHolding)) return;
        if (e->invocationShown && e->invocationHears) {
            if (state_code <= 1 || state_code >= 6) {
                e->pillState = state_code;
                if (state_code == 7) e->invocationStatusText = detail;
                setInvocationListening(e, state_code == 1);
                if (state_code == 1 && GetWindowTextLengthW(e->invocationEdit) > 0) stopInvocationListening(e); // typed before it opened
                return;
            }
            hideInvocationBar(e);
        }
        if (state_code == 0 && !e->pillVisible.load()) { // the bar was closed: no "Pronto" after it
            e->pillState = 0;
            return;
        }
        if (state_code != 3) clearMarks(e);
        // An answer still being read stays while the microphone waits for the next request.
        if (state_code != 0 && !(state_code == 1 && e->answerComplete)) hideAnswer(e);
        // The session ends right after a failure or a notice: its words stay for as long as on the Mac.
        e->pillHolding = !detail.empty() && (state_code == 6 || state_code == 7);
        e->pillState = state_code;
        e->pillTitle = title;
        e->pillDetail = detail;
        if (e->pillHwnd) {
            showPill(e);
            if (e->answerVisible) renderAnswer(e);
            if (e->pillHolding) SetTimer(e->pillHwnd, IDT_PILL_READ, state_code == 7 ? 6000 : 3000, nullptr);
            else if (state_code == 0) SetTimer(e->pillHwnd, IDT_PILL_READ, 1500, nullptr);
            else KillTimer(e->pillHwnd, IDT_PILL_READ);
        }
    });
}

void versailles_win_ui_overlay_confirm_hint(void* handle, const char* hint_utf8) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, hint = std::string(hint_utf8 ? hint_utf8 : "")] {
        if (e->pillState != 4 || !e->pillVisible.load()) return;
        e->confirmHint = hint;
        renderPill(e);
    });
}

void versailles_win_ui_overlay_confirm_invitation(void* handle, const char* invitation_utf8) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, invitation = std::string(invitation_utf8 ? invitation_utf8 : "")] {
        if (e->pillState != 4 || !e->pillVisible.load()) return;
        e->confirmInvitation = invitation;
        renderPill(e);
    });
}

void versailles_win_ui_overlay_answer(void* handle, const char* text_utf8, int is_complete) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, text = std::string(text_utf8 ? text_utf8 : ""), is_complete] {
        // A question on the screen is never covered.
        if (!e->answerHwnd || text.empty() || (e->pillState == 4 && e->pillVisible.load())) return;
        e->answerText = text;
        e->answerComplete = is_complete != 0;
        e->answerVisible = true;
        if (is_complete) {
            e->answerAutoScroll = false;
            size_t readMs = (std::min<size_t>)((std::max<size_t>)(wideFromUtf8(text).size() * 60, 6000), 60000);
            SetTimer(e->answerHwnd, IDT_ANSWER_READ, static_cast<UINT>(readMs), nullptr);
        } else {
            e->answerAutoScroll = true;
            KillTimer(e->answerHwnd, IDT_ANSWER_READ);
        }
        renderAnswer(e);
    });
}

void versailles_win_ui_overlay_set_audio_level(void* handle, float level) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    e->audioLevel.store(level < 0 ? 0 : (level > 1 ? 1 : level));
}

void versailles_win_ui_overlay_highlight(void* handle, double x, double y, double width, double height, int style) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, x, y, width, height, style] {
        e->hlX = x; e->hlY = y; e->hlW = width; e->hlH = height; e->hlStyle = style;
        e->hlVisible = (width > 0 && height > 0);
        e->hlStart = dobra::seconds();
        KillTimer(e->highlightHwnd, IDT_HIGHLIGHT_PULSE);
        if (e->hlVisible) {
            if (style == 2) SetTimer(e->highlightHwnd, IDT_HIGHLIGHT_PULSE, 15, nullptr);
            renderHighlight(e);
        } else {
            if (e->highlightHwnd) ShowWindow(e->highlightHwnd, SW_HIDE);
        }
    });
}

void versailles_win_ui_overlay_pointer_intent(void* handle, double x, double y) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, x, y] {
        e->ptrX = x; e->ptrY = y;
        renderPointer(e);
    });
}

void versailles_win_ui_pointer_update(void* handle, double x, double y, int mode) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, x, y, mode] {
        e->ptrX = x; e->ptrY = y; e->ptrMode = mode;
        if (mode == 0) {
            if (e->pointerHwnd) ShowWindow(e->pointerHwnd, SW_HIDE);
            KillTimer(e->pointerHwnd, IDT_POINTER_PULSE);
        } else {
            e->ptrStart = dobra::seconds();
            if (mode == 1) KillTimer(e->pointerHwnd, IDT_POINTER_PULSE);
            else SetTimer(e->pointerHwnd, IDT_POINTER_PULSE, mode == 2 ? 15 : 33, nullptr);
            renderPointer(e);
        }
    });
}

void versailles_win_ui_overlay_confirm(void* handle, const char* request_id_utf8, const char* summary_utf8, const char* risk_utf8, int timeout_seconds) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, id = std::string(request_id_utf8 ? request_id_utf8 : ""),
                    summary = std::string(summary_utf8 ? summary_utf8 : ""),
                    risk = std::string(risk_utf8 ? risk_utf8 : ""), timeout_seconds] {
        e->confirmId = id;
        e->confirmSummary = summary;
        e->confirmRisk = risk;
        e->confirmHint.clear();
        e->confirmInvitation.clear();
        e->pillHolding = false;
        KillTimer(e->pillHwnd, IDT_PILL_READ);
        hideAnswer(e);
        e->confirmDeadline = dobra::seconds() + (timeout_seconds > 0 ? timeout_seconds : 30);
        e->pillState = 4;
        showPill(e);
    });
}

void versailles_win_ui_overlay_hide(void* handle) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e] {
        if (!e->pillHolding) hidePill(e);
        // A whole answer stays for as long as it takes to read, as on the Mac.
        if (!e->answerComplete) hideAnswer(e);
    });
}

void versailles_win_ui_let_input_through(void) {
    UiEngine* e = g_engine;
    if (!e || !e->pillHwnd) return;
    setInputThrough(e, true);
    // ponytail: a person's click on "Parar" in these 400 ms also goes through; Esc twice still stops.
    postCommand(e, [e] { SetTimer(e->pillHwnd, IDT_INPUT_BACK, 400, nullptr); });
}

int versailles_win_ui_is_own_point(void* handle, double x, double y) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return 0;
    if (e->answerShown.load()) {
        std::lock_guard<std::mutex> lock(e->answerRectMutex);
        if (x >= e->answerScreenRect.left && x < e->answerScreenRect.right &&
            y >= e->answerScreenRect.top && y < e->answerScreenRect.bottom) return 1;
    }
    if (!e->pillVisible.load()) return 0;
    std::lock_guard<std::mutex> lock(e->pillRectMutex);
    return (x >= e->pillScreenRect.left && x < e->pillScreenRect.right &&
            y >= e->pillScreenRect.top && y < e->pillScreenRect.bottom) ? 1 : 0;
}

void versailles_win_ui_show_invocation(void* handle, int focus_voice) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, focus_voice] { showInvocationBar(e, focus_voice); });
}

int versailles_win_ui_invocation_give_way(void* handle) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return 1;
    auto answer = std::make_shared<std::promise<int>>();
    std::future<int> free = answer->get_future();
    postCommand(e, [e, answer] {
        const bool typing = e->invocationShown && GetWindowTextLengthW(e->invocationEdit) > 0;
        if (e->invocationShown && !typing) {
            const bool heard = e->invocationHears;
            hideInvocationBar(e);
            if (heard) {
                e->pillState = 1;
                e->pillTitle.clear();
                e->pillDetail.clear();
                showPill(e);
            }
        }
        answer->set_value(typing ? 0 : 1);
    });
    return free.wait_for(std::chrono::seconds(1)) == std::future_status::ready ? free.get() : 1;
}

void versailles_win_ui_hide_invocation(void* handle) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e] { hideInvocationBar(e); });
}

void versailles_win_ui_invocation_set_status(void* handle, const char* status_utf8) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, status = std::string(status_utf8 ? status_utf8 : "")] {
        e->invocationStatusText = status;
        if (e->invocationHwnd) InvalidateRect(e->invocationHwnd, nullptr, FALSE);
    });
}

void versailles_win_ui_set_theme(void* handle, int theme) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, theme] {
        liquid::barTheme = theme;
        // The pill and the answer draw themselves again all the time; the bar's glass, only when it comes.
        if (!e->invocationShown) return;
        ShowWindow(e->invocationHwnd, SW_HIDE);
        positionInvocationBar(e->invocationHwnd);
        RedrawWindow(e->invocationHwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
    });
}

void versailles_win_ui_open_settings(void* handle, const char* description_utf8, const char* section_utf8, int hidden) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, description = std::string(description_utf8 ? description_utf8 : ""),
                    section = std::string(section_utf8 ? section_utf8 : ""), hidden] {
        if (!e->trayIconHandle) e->trayIconHandle = createTrayIcon();
        settings::open(description, section, hidden != 0, e->trayIconHandle, [e](const std::string& change) { fireAction(e, 16, change.c_str()); });
    });
}

void versailles_win_ui_update_settings(void* handle, const char* description_utf8) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [description = std::string(description_utf8 ? description_utf8 : "")] { settings::update(description); });
}

void versailles_win_ui_show_settings(void* handle, const char* initial_state_json_utf8, int onboarding_mode) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, json = std::string(initial_state_json_utf8 ? initial_state_json_utf8 : ""), onboarding_mode] {
        if (!e->settingsHwnd) {
            createSettingsWindow(e);
        }
        e->settingsOnboarding = onboarding_mode != 0;
        populateSettingsForm(e, json);
        // Center on the primary work area each time it is shown.
        if (e->settingsHwnd) {
            RECT work{};
            SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
            RECT wr{};
            GetWindowRect(e->settingsHwnd, &wr);
            int w = wr.right - wr.left, h = wr.bottom - wr.top;
            int x = work.left + (work.right - work.left - w) / 2;
            int y = work.top + (work.bottom - work.top - h) / 2;
            // Clamp inside the work area so the window never overflows.
            int margin = S(e->settingsHwnd, 8);
            if (x < work.left + margin) x = work.left + margin;
            if (x + w > work.right - margin) x = work.right - margin - w;
            if (y < work.top + margin) y = work.top + margin;
            if (y + h > work.bottom - margin) y = work.bottom - margin - h;
            SetWindowPos(e->settingsHwnd, HWND_TOP, x, y, 0, 0, SWP_NOSIZE | SWP_NOACTIVATE);
            ShowWindow(e->settingsHwnd, SW_SHOW);
            SetForegroundWindow(e->settingsHwnd);
        }
    });
}

void versailles_win_ui_settings_set_test_result(void* handle, const char* message_utf8, int ok) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, message = std::string(message_utf8 ? message_utf8 : ""), ok] {
        e->settingsStatusText = message;
        e->settingsStatusOk = ok;
        if (e->settingsHwnd) InvalidateRect(e->settingsHwnd, nullptr, FALSE);
    });
}

void versailles_win_ui_settings_set_voice(void* handle, const char* status_utf8, const char* menu_utf8) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, status = std::string(status_utf8 ? status_utf8 : ""), menu = std::string(menu_utf8 ? menu_utf8 : "")] {
        e->voiceStatusText = status;
        e->voiceMenuText = menu;
        if (e->settingsHwnd) InvalidateRect(e->settingsHwnd, &e->settingsLayout.rowVoice, FALSE);
    });
}

int versailles_win_ui_set_hotkey(void* handle, unsigned int modifiers, unsigned int vk, const char* name_utf8) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e || !e->hostHwnd || !vk) return 0;
    auto answer = std::make_shared<std::promise<int>>();
    auto done = answer->get_future();
    postCommand(e, [e, modifiers, vk, name = wideFromUtf8(name_utf8 ? name_utf8 : ""), answer] {
        if (vk != e->registeredHotkeyVk || modifiers != e->registeredHotkeyMods) {
            const int next = e->hotkeyId == HOTKEY_ID ? HOTKEY_ID + 1 : HOTKEY_ID;
            if (!RegisterHotKey(e->hostHwnd, next, modifiers, vk)) return answer->set_value(0);
            if (e->registeredHotkeyVk) UnregisterHotKey(e->hostHwnd, e->hotkeyId);
            e->hotkeyId = next;
            e->registeredHotkeyMods = modifiers;
            e->registeredHotkeyVk = vk;
        }
        e->hotkeyName = name;
        if (e->invocationHwnd) InvalidateRect(e->invocationHwnd, nullptr, FALSE);
        answer->set_value(1);
    });
    return done.wait_for(std::chrono::seconds(3)) == std::future_status::ready ? done.get() : 0;
}

} // extern "C"
