// win_ui.cpp - Native Win32 overlay pill, highlight, pointer guide, system
// tray, global hotkey and invocation bar for Versailles. The settings window
// is in win_settings.cpp, on this thread.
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
#include <cstring>
#include <functional>
#include <future>
#include <map>
#include <memory>
#include <mutex>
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
// Engine state
// ---------------------------------------------------------------------------

struct UiEngine {
    // Threading
    HANDLE thread = nullptr;
    DWORD threadId = 0;
    HANDLE readyEvent = nullptr;
    std::atomic<bool> stopRequested{false};
    bool enableShell = false;
    bool portuguese = true;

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

    // Its buttons
    struct ControlState {
        int variant = 0;   // BarButton
        bool hovered = false;
    };
    std::map<HWND, ControlState> controls;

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

// The words this file writes by itself, in the language of the person.
const wchar_t* say(const wchar_t* portuguese, const wchar_t* english) { return !g_engine || g_engine->portuguese ? portuguese : english; }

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
// The invocation bar's buttons
// ---------------------------------------------------------------------------

enum BarButton { kBtnGlassMic, kBtnGlassSend, kBtnGlassClose };

// Hover and the hand cursor.
LRESULT CALLBACK barButtonProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR refData) {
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
            InvalidateRect(hwnd, nullptr, FALSE);
        }
        return 0;
    case WM_MOUSELEAVE:
        if (known && it->second.hovered) {
            it->second.hovered = false;
            InvalidateRect(hwnd, nullptr, FALSE);
        }
        return 0;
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

void drawInvocation(UiEngine* e, HWND hwnd, Graphics& g);
void drawInvocationButton(Graphics& g, const RectF& r, int variant, const UiEngine::ControlState& state, REAL s);

// WM_DRAWITEM of a button of the bar.
bool drawBarButton(UiEngine* e, HWND parent, const DRAWITEMSTRUCT* dis) {
    if (!e || !dis || dis->CtlType != ODT_BUTTON) return false;
    HWND item = dis->hwndItem;
    const auto it = e->controls.find(item);
    if (it == e->controls.end()) return false;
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
    POINT origin{0, 0};
    MapWindowPoints(item, parent, &origin, 1);
    const GraphicsState saved = g.Save();
    g.TranslateTransform(static_cast<REAL>(-origin.x), static_cast<REAL>(-origin.y));
    drawInvocation(e, parent, g);
    g.Restore(saved);
    drawInvocationButton(g, RectF(0, 0, static_cast<REAL>(w), static_cast<REAL>(h)), it->second.variant, it->second, S(parent, 1.0f));
    BitBlt(dis->hDC, rc.left, rc.top, w, h, memDC, 0, 0, SRCCOPY);
    SelectObject(memDC, oldBmp);
    DeleteObject(bmp);
    DeleteDC(memDC);
    return true;
}

HWND createBarButton(HWND parent, const wchar_t* text, int id, int x, int y, int w, int h,
                     int variant, HFONT font, HINSTANCE inst) {
    HWND btn = CreateWindowExW(0, L"BUTTON", text,
                               WS_CHILD | WS_VISIBLE | BS_OWNERDRAW | WS_TABSTOP,
                               x, y, w, h, parent, reinterpret_cast<HMENU>(id), inst, nullptr);
    if (!btn) return nullptr;
    if (font) SendMessageW(btn, WM_SETFONT, reinterpret_cast<WPARAM>(font), TRUE);
    UiEngine* e = g_engine;
    if (e) {
        e->controls[btn].variant = variant;
        SetWindowSubclass(btn, barButtonProc, 2, reinterpret_cast<DWORD_PTR>(e));
    }
    return btn;
}

// ---------------------------------------------------------------------------
// Status labels
// ---------------------------------------------------------------------------

const wchar_t* stateLabel(int state) {
    switch (state) {
    case 1: return say(L"Ouvindo", L"Listening");
    case 2: return say(L"Pensando", L"Thinking");
    case 3: return say(L"Agindo", L"Working");
    case 4: return say(L"Confirma\u00e7\u00e3o", L"Confirmation");
    case 5: return say(L"Falando", L"Speaking");
    case 6: return say(L"Interrompido", L"Interrupted");
    case 7: return say(L"Erro", L"Error");
    default: return say(L"Pronto", L"Ready");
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
        button(L.denyButton, false, 3, say(L"Cancelar ", L"Cancel ") + std::to_wstring(left));
        button(L.approveButton, true, 2, say(L"Confirmar", L"Confirm"));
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

// What was typed goes, whole.
void submitInvocation(UiEngine* e) {
    std::wstring words(static_cast<size_t>(GetWindowTextLengthW(e->invocationEdit)) + 1, L'\0');
    words.resize(static_cast<size_t>(GetWindowTextW(e->invocationEdit, words.data(), static_cast<int>(words.size()))));
    stopInvocationListening(e);
    // Hidden first: the request must find the person's app in front, not this bar.
    hideInvocationBar(e);
    if (!words.empty()) fireAction(e, 5, utf8FromWide(words).c_str());
}

// Esc, the button and the shortcut that opened it: nothing is asked for.
void closeInvocation(UiEngine* e) {
    stopInvocationListening(e);
    fireAction(e, 12, "");
    hideInvocationBar(e);
}

// The field has one line, and Windows would paste only the first of a text with more. All go: a line end alone would be there and
// not be drawn, so each has a space before it.
std::wstring clipboardLines() {
    std::wstring lines;
    if (const HANDLE copied = GetClipboardData(CF_UNICODETEXT)) {
        if (const auto* text = static_cast<const wchar_t*>(GlobalLock(copied))) {
            for (size_t i = 0, end = GlobalSize(copied) / sizeof(wchar_t); i < end && text[i]; ++i) {
                if (text[i] == L'\n') lines += L" \n";
                else if (text[i] != L'\r') lines += text[i];
            }
            GlobalUnlock(copied);
        }
    }
    return lines;
}

LRESULT CALLBACK invocationEditSubclassProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR refData) {
    UiEngine* e = reinterpret_cast<UiEngine*>(refData);
    if (msg == WM_KEYDOWN && e) {
        if (wParam == VK_RETURN) {
            submitInvocation(e);
            return 0;
        }
        if (wParam == VK_ESCAPE) {
            closeInvocation(e);
            return 0;
        }
    }
    if (msg == WM_PASTE && OpenClipboard(hwnd)) {
        const std::wstring lines = clipboardLines();
        CloseClipboard();
        SendMessageW(hwnd, EM_REPLACESEL, TRUE, reinterpret_cast<LPARAM>(lines.c_str()));
        return 0;
    }
    if (msg == WM_CHAR && (wParam == VK_RETURN || wParam == VK_ESCAPE)) return 0; // no beep
    if (msg == WM_PAINT && GetWindowTextLengthW(hwnd) == 0) {
        const LRESULT result = DefSubclassProc(hwnd, msg, wParam, lParam);
        HDC hdc = GetDC(hwnd);
        HGDIOBJ oldFont = SelectObject(hdc, reinterpret_cast<HFONT>(SendMessageW(hwnd, WM_GETFONT, 0, 0)));
        SetBkMode(hdc, TRANSPARENT);
        SetTextColor(hdc, dobra::inks().light ? RGB(0x1f, 0x2f, 0x49) : RGB(230, 230, 230)); // DobraPalette.promptText
        const wchar_t* hint = say(L"Digite aqui\u2026", L"Type here\u2026");
        TextOutW(hdc, S(hwnd, 3), 0, hint, lstrlenW(hint));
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
    // One that is there comes to the front as it is, with what was typed, unless it is now asked to listen.
    if (!e->invocationShown || (focusVoice && !e->invocationListening)) {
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
        fireAction(e, 14, "");
    }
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
        : e->invocationListening ? say(L"Ouvindo. Fale ou digite.", L"Listening. Speak or type.")
        : say(L"Pronto. Fale ou digite.", L"Ready. Speak or type.");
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
        g.DrawString(say(L"Falar", L"Speak"), -1, &fonts.button, RectF(r.X + 29 * s, r.Y, r.Width - 30 * s, r.Height), &line, &brush);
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
        createBarButton(e->invocationHwnd, name, id, r.left, r.top, r.right - r.left, r.bottom - r.top, variant, editFont, wc.hInstance);
    };
    button(say(L"Enviar", L"Send"), ID_INV_SEND, L.btnSend, kBtnGlassSend);
    button(say(L"Falar", L"Speak"), ID_INV_VOICE, L.btnVoice, kBtnGlassMic);
    button(say(L"Fechar", L"Close"), ID_INV_CLOSE, L.btnClose, kBtnGlassClose);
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
            submitInvocation(eng);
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
            closeInvocation(eng);
            return 0;
        }
    }
    if (msg == WM_SETFOCUS && eng) {
        SetFocus(eng->invocationEdit);
        return 0;
    }
    if (msg == WM_DRAWITEM && eng) {
        const DRAWITEMSTRUCT* dis = reinterpret_cast<const DRAWITEMSTRUCT*>(lParam);
        if (drawBarButton(eng, hwnd, dis)) return TRUE;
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
    if (!e->trayIconHandle) e->trayIconHandle = createTrayIcon();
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
    AppendMenuW(menu, MF_STRING, ID_TRAY_ABRIR, say(L"Abrir Versailles", L"Open Versailles"));
    AppendMenuW(menu, MF_STRING, ID_TRAY_FALAR, say(L"Falar agora", L"Speak now"));
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, ID_TRAY_CONFIG, say(L"Configura\u00e7\u00f5es\u2026", L"Settings\u2026"));
    AppendMenuW(menu, MF_STRING, ID_TRAY_ONBOARDING, say(L"Assistente inicial\u2026", L"Welcome guide\u2026"));
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, ID_TRAY_PARAR, say(L"Parar agente", L"Stop agent"));
    AppendMenuW(menu, MF_STRING, ID_TRAY_SAIR, say(L"Sair do Versailles", L"Quit Versailles"));

    POINT pt{};
    GetCursorPos(&pt);
    SetForegroundWindow(e->hostHwnd);
    TrackPopupMenu(menu, 0, pt.x, pt.y, 0, e->hostHwnd, nullptr);
    // Without it the next click outside would not close the menu.
    PostMessageW(e->hostHwnd, WM_NULL, 0, 0);
    DestroyMenu(menu);
}

void trayItemChosen(UiEngine* e, UINT item) {
    switch (item) {
    case ID_TRAY_ABRIR: showInvocationBar(e, 0); break;
    case ID_TRAY_FALAR: fireAction(e, 4, ""); break;
    case ID_TRAY_CONFIG: fireAction(e, 7, ""); break;
    case ID_TRAY_ONBOARDING: fireAction(e, 8, ""); break;
    case ID_TRAY_PARAR: fireAction(e, 1, ""); break;
    case ID_TRAY_SAIR: fireAction(e, 9, ""); break;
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
    // Windows' own bar was made again, after Explorer stopped or started late: every icon has to be put back.
    static const UINT barMadeAgain = RegisterWindowMessageW(L"TaskbarCreated");
    if (msg == barMadeAgain && e && e->enableShell) {
        removeTrayIcon(e);
        addTrayIcon(e);
        return 0;
    }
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
    case WM_COMMAND:
        if (e) trayItemChosen(e, LOWORD(wParam));
        return 0;
    case WM_HOTKEY:
        if (!e || settings::tookHotkey(LOWORD(lParam), HIWORD(lParam))) return 0;
        // As on the Mac, the shortcut also closes what it opened.
        if (e->invocationShown) closeInvocation(e);
        else fireAction(e, 4, "");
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

    if (e->enableShell) addTrayIcon(e);
    createInvocationBar(e);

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
    if (e->invocationEdit) {
        RemoveWindowSubclass(e->invocationEdit, invocationEditSubclassProc, 1);
    }
    if (e->invocationHwnd) DestroyWindow(e->invocationHwnd);
    if (e->invocationGlass) DestroyWindow(e->invocationGlass);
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

void* versailles_win_ui_start(int enable_shell, int portuguese, versailles_win_ui_action_callback callback, void* context) {
    UiEngine* e = new UiEngine();
    e->enableShell = enable_shell != 0;
    e->portuguese = portuguese != 0;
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

void versailles_win_ui_open_running(void) {
    const HWND running = FindWindowW(L"VersaillesUIHost", nullptr);
    DWORD pid = 0;
    if (!running || !GetWindowThreadProcessId(running, &pid)) return;
    AllowSetForegroundWindow(pid);
    PostMessageW(running, WM_COMMAND, ID_TRAY_CONFIG, 0);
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
            size_t readMs = is_complete == 2 ? 1500 : (std::min<size_t>)((std::max<size_t>)(wideFromUtf8(text).size() * 60, 6000), 60000);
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
