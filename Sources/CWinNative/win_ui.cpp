// win_ui.cpp - Native Win32 overlay pill, highlight, pointer guide and
// invocation bar for Versailles. The settings window (win_settings.cpp), the
// icon by the clock (win_tray.cpp) and the shortcut (win_keys.cpp) are on
// this thread too, and reach this file through win_ui.h.
//
// Everything runs on a dedicated UI thread. Public entry points marshal
// work through a mutex-protected command queue woken by WM_APP_DRAIN, so
// callers never touch HWNDs directly. All overlay/pointer windows are
// layered, topmost, tool-window, no-activate and excluded from capture
// (WDA_EXCLUDEFROMCAPTURE) so they never appear in screenshots.

#include "versailles_win_native.h"
#include "dobra.h"
#include "utf8.h"
#include "win_keys.h"
#include "win_settings.h"
#include "win_tray.h"
#include "win_ui.h"

#include <windows.h>
#include <windowsx.h>
#include <commctrl.h>
#include <dwmapi.h>
#include <gdiplus.h>
#include <shobjidl.h>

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

namespace {

constexpr UINT WM_APP_DRAIN = WM_APP + 1;
constexpr UINT_PTR IDT_PILL_ANIM = 1;
constexpr UINT_PTR IDT_HIGHLIGHT_PULSE = 2;
constexpr UINT_PTR IDT_POINTER_PULSE = 3;
constexpr UINT_PTR IDT_PILL_READ = 5;
constexpr UINT_PTR IDT_INPUT_BACK = 6;
constexpr UINT_PTR IDT_INVOCATION_VOICE = 8;
constexpr UINT_PTR IDT_ACTION_READ = 9;
constexpr UINT_PTR IDT_MICROPHONE = 10;

// ---------------------------------------------------------------------------
// Engine state
// ---------------------------------------------------------------------------

// One line of the answer: a stretch of its text.
struct AnswerLine {
    size_t start, length;
    double width; // points
    bool ended;   // by the text itself, not by the width
};

// One word being heard live, on one line that only ever moves left (LiveWordsLayout).
struct LiveWord {
    size_t id = 0;
    std::wstring text;
    double x = 0;         // points from the start of the sentence
    double arrivedAt = 0; // dobra::seconds() when this word arrived or changed
};

struct LiveWordsState {
    static constexpr double kGap = 4.0;
    static constexpr size_t kKept = 26;
    static constexpr double kNoticeHold = 0.9; // InvocationPanelModel.noticeHold

    std::wstring text;
    std::vector<LiveWord> words;
    double shift = 0;
    double shiftFrom = 0;
    double shiftAt = 0;
    double available = 0; // points
    float scale = 0;
    bool newest = false;
    double noticedAt = 0;
    double drawnAt = 0;

    void clear() {
        text.clear();
        words.clear();
        shift = shiftFrom = shiftAt = drawnAt = 0;
        newest = false;
    }

    double currentShift(double now, bool reduced) const {
        const double dur = reduced ? 0.12 : 0.24;
        const double t = dobra::ease((now - shiftAt) / dur);
        return shiftFrom + (shift - shiftFrom) * t;
    }

    bool animating(double now, bool reduced) const {
        const double shiftDur = reduced ? 0.12 : 0.24;
        if (std::abs(shift - shiftFrom) > 0.01 && drawnAt < shiftAt + shiftDur) return true;
        if (reduced) return false;
        for (const LiveWord& w : words) {
            if (drawnAt < w.arrivedAt + 0.16) return true;
        }
        return false;
    }
};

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
    double confirmReady = 0;    // dobra::seconds(): nobody has read it before
    double confirmDeadline = 0; // the same clock
    std::atomic<float> audioLevel{0.0f};
    std::mutex pillRectMutex;
    RECT pillScreenRect{};
    /// Pill button hit rects in layered-window client coords, set by renderPill.
    RECT pillApproveRectLocal{};
    RECT pillDenyRectLocal{};
    RECT pillStopRectLocal{};
    RECT pillRetryRectLocal{};
    int pillHoverButton = 0; // 0=none, 1=stop or close, 2=approve, 3=deny, 4=try again
    int pillPressed = 0;     // the button of the question that the person's hand holds down
    std::atomic<bool> pillVisible{false};
    bool pillOnScreen = false;  // also while it leaves
    int pillDrawnState = 0;
    dobra::Motion pillMotion;
    dobra::Glass pillGlass;
    bool pillHolding = false; // a failure or a notice still being read
    double actionReadable = 0;           // dobra::seconds(): what is being done was read
    std::function<void()> afterAction;   // what waits for it

    // The answer, written in the pill, from the size it had. Lengths in points, times of dobra::seconds().
    bool answerVisible = false;
    bool answerComplete = false;
    bool answerLeaving = false;  // its words go while the pill closes
    std::wstring answerText;
    std::vector<AnswerLine> answerLines;
    float answerScale = 0;       // the pixels per point they were broken for
    std::vector<std::pair<size_t, double>> answerArrivals; // up to which letter the text had come, and when
    double answerBegan = 0;
    bool answerFadesIn = false;  // there was no pill to write it in
    std::wstring answerTitle;    // of the state the pill came from
    dobra::Spring answerWidth, answerHeight;
    double answerScroll = 0, answerScrollLimit = 0;
    int answerMark = 0, answerMarkBefore = 0; // AnswerMark
    double answerMarkChanged = 0;
    bool answerPointed = false;
    POINT answerPointer{};       // the pointer when it came: one that does not move is not over it
    HHOOK answerKeys = nullptr;
    bool transcribing = false;   // A30: "Ainda transcrevendo / Esc cancela"
    HHOOK transcribingKeys = nullptr;

    // The microphone still open (OpenMicrophonePill), at the top or under an answer
    HWND microphoneHwnd = nullptr;
    dobra::Glass microphoneGlass;
    bool microphoneShown = false;
    double microphoneBegan = 0;
    bool microphoneHovered = false;
    int micTotal = 0;            // whole window in seconds, for the countdown ring
    bool micIsOfTheSession = false;
    bool sessionListensToo = false; // under the notice of a window that is still to close
    double micDeadline = 0;      // dobra::seconds() when the open window expires (0 = no countdown)
    int micFace = 0;             // 0 = ready, 1 = words, 2 = explanation
    std::wstring micText;
    LiveWordsState micWords;
    RECT microphoneScreenRect{}; // with pillRectMutex

    // The `@` list under the bar (AppMentionListView), and the tags in the field.
    HWND mentionHwnd = nullptr;
    dobra::Glass mentionGlass;
    std::vector<std::pair<std::wstring, std::wstring>> mentionRows; // name, path
    std::vector<std::wstring> mentionTags;                          // each "@Name" tagged, in order
    std::map<std::wstring, std::unique_ptr<Gdiplus::Bitmap>> mentionIcons;
    int mentionSelected = 0;
    bool mentionOpen = false;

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
    double ptrAngle = 0;
    double ptrLandingFrom = 0;
    bool ptrSettled = false;

    // Invocation bar
    HWND invocationHwnd = nullptr;
    HWND invocationGlass = nullptr; // behind it: the edge and the shadow
    dobra::Glass invocationBehind;
    liquid::Behind invocationBackdrop; // pre-captured taller backdrop for flicker-free vertical growth
    COLORREF invocationField = 0;   // the field's color over that glass
    HWND invocationEdit = nullptr;
    std::string invocationStatusText;
    std::string invocationTalkHint;
    bool invocationShown = false;
    bool invocationHears = false;     // opened to speak or type: it shows the listening, not the pill
    bool invocationListening = false; // the microphone is open for it
    bool invocationSendPressed = false;
    bool invocationSendArmed = false;
    bool invocationHadText = false;
    int invocationLastH = 0;
    HFONT invocationFont = nullptr;
    UINT pillDpi = 0;
    UINT invocationDpi = 0;
    LiveWordsState liveWords;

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
// Taken from the start of an engine until its thread is gone: the windows of a second one would be written into the first, from another thread.
std::atomic<bool> g_taken{false};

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

UINT dpiForMonitor(HMONITOR mon) {
    if (!mon) return 0;
    using GetDpiForMonitorFn = HRESULT(WINAPI*)(HMONITOR, int, UINT*, UINT*);
    static const auto fn = []() -> GetDpiForMonitorFn {
        HMODULE shcore = LoadLibraryW(L"shcore.dll");
        return shcore ? reinterpret_cast<GetDpiForMonitorFn>(GetProcAddress(shcore, "GetDpiForMonitor")) : nullptr;
    }();
    UINT dx = 0, dy = 0;
    return (fn && SUCCEEDED(fn(mon, 0 /*MDT_EFFECTIVE_DPI*/, &dx, &dy)) && dx > 0) ? dx : 0;
}

// Work area and DPI of the monitor holding the active foreground window (skipping our own overlays).
RECT activeMonitorWorkArea(HWND fallback, UINT* outDpi = nullptr) {
    HWND target = GetForegroundWindow();
    if (target) {
        DWORD pid = 0;
        GetWindowThreadProcessId(target, &pid);
        if (pid == GetCurrentProcessId()) target = nullptr;
    }
    HMONITOR mon = target ? MonitorFromWindow(target, MONITOR_DEFAULTTONEAREST) : nullptr;
    if (!mon && fallback) mon = MonitorFromWindow(fallback, MONITOR_DEFAULTTONEAREST);
    if (!mon) mon = MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
    MONITORINFO mi{sizeof(mi)};
    RECT work{};
    if (mon && GetMonitorInfoW(mon, &mi)) work = mi.rcWork;
    else SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
    if (outDpi) {
        UINT d = dpiForMonitor(mon);
        if (d) *outDpi = d;
    }
    return work;
}

UINT dpiForWindow(HWND hwnd) {
    if (g_engine && hwnd) {
        if ((hwnd == g_engine->pillHwnd || hwnd == g_engine->microphoneHwnd) && g_engine->pillDpi) return g_engine->pillDpi;
        if ((hwnd == g_engine->invocationHwnd || hwnd == g_engine->invocationEdit) && g_engine->invocationDpi) return g_engine->invocationDpi;
    }
    UINT activeDpi = 0;
    activeMonitorWorkArea(hwnd, &activeDpi);
    if (activeDpi != 0) return activeDpi;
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

bool fromTheHand();
void submitInvocation(UiEngine* e);

// Hover, the hand cursor, and hardware-input gating on the Send button.
LRESULT CALLBACK barButtonProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR refData) {
    UiEngine* e = reinterpret_cast<UiEngine*>(refData);
    if (!e) return DefSubclassProc(hwnd, msg, wParam, lParam);
    auto it = e->controls.find(hwnd);
    bool known = it != e->controls.end();
    if (known && it->second.variant == kBtnGlassSend) {
        if (msg == BM_CLICK) return 0; // another program's BM_CLICK never submits
        if (msg == WM_LBUTTONDOWN) {
            if (!fromTheHand()) {
                e->invocationSendPressed = false;
                return 0;
            }
            e->invocationSendPressed = true;
        } else if (msg == WM_LBUTTONUP) {
            const bool hand = e->invocationSendPressed && fromTheHand();
            e->invocationSendPressed = false;
            if (!hand) return 0;
            e->invocationSendArmed = true;
            const LRESULT result = DefSubclassProc(hwnd, msg, wParam, lParam);
            e->invocationSendArmed = false;
            return result;
        } else if (msg == WM_CAPTURECHANGED) {
            e->invocationSendPressed = false;
        } else if (msg == WM_KEYUP && wParam == VK_SPACE) {
            if (GetFocus() == hwnd && fromTheHand()) {
                e->invocationSendArmed = true;
                const LRESULT result = DefSubclassProc(hwnd, msg, wParam, lParam);
                e->invocationSendArmed = false;
                return result;
            }
            return 0;
        } else if (msg == WM_KEYDOWN && wParam == VK_RETURN) {
            if (GetFocus() == hwnd && fromTheHand()) submitInvocation(e);
            return 0;
        }
    }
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
    RECT retryButton{};
    RECT approveButton{};
    RECT denyButton{};
};

// Whether a detail string ends with a question mark once trailing whitespace is ignored (PillReadingTime.isQuestion).
bool endsWithQuestionMark(const std::wstring& text) {
    size_t end = text.size();
    while (end > 0 && iswspace(text[end - 1])) --end;
    return end > 0 && text[end - 1] == L'?';
}

PillLayout computePillLayout(UiEngine* e, Graphics& g, PillFonts& fonts, REAL s) {
    PillLayout L;
    const int state = e->pillState;
    const bool confirming = state == 4;
    const std::wstring detail = wideFromUtf8(e->pillDetail);
    const bool button = !confirming && (state != 0);
    const REAL controls = (confirming ? 108 + 10 + 100 : state == 7 ? 124 + 10 + 36 : button ? 36 : 0) * s;
    const REAL right = controls + (confirming ? 20 : state == 7 ? 18 : 10) * s;
    L.markX = (confirming ? 18 : 14) * s;
    L.textX = L.markX + ((state == 1 ? 77 : 32) + (confirming ? 8 : 12)) * s;

    // A failure or a question says it all by itself.
    if (confirming) L.message = wideFromUtf8(e->confirmSummary);
    else if (!detail.empty() && (state == 7 || (state == 6 && endsWithQuestionMark(detail)))) L.message = detail;

    if (L.message.empty()) {
        static const float widths[] = {162, 230, 190, 168, 0, 190, 220, 232};
        const bool showsLive = state == 1 && e->liveWords.newest && !e->liveWords.words.empty();
        if (showsLive) {
            L.width = static_cast<int>(420 * s);
            L.height = static_cast<int>(dobra::kCapsule * s);
        } else {
            const REAL title = measureText(g, pillStateTitle(e), fonts.title, 10000).Width;
            const REAL words = detail.empty() ? title : max(title, measureText(g, detail, fonts.detail, 10000).Width);
            const bool notice = state == 0 && !e->pillTitle.empty();
            const REAL least = e->transcribing ? 270 : notice ? 396 : detail.empty() ? widths[state & 7] : 350;
            L.width = static_cast<int>(min(640 * s, max(least * s, L.textX + words + right + 8 * s)));
            L.height = static_cast<int>(dobra::kCapsule * s);
        }
    } else {
        if (confirming) L.hint = wideFromUtf8(e->confirmHint.empty() ? e->confirmInvitation : e->confirmHint);
        const REAL line = fonts.title.GetHeight(&g);
        // Wide enough for two lines; what needs more grows down: nothing the person approves is cut.
        for (REAL width = confirming ? 460 * s : 396 * s + controls;; width += 10 * s) {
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
        if (state == 7) L.retryButton = place(56 * s, 124 * s);
    }
    return L;
}

void setOpacity(ImageAttributes& attributes, double opacity) {
    ColorMatrix matrix = {{{1, 0, 0, 0, 0}, {0, 1, 0, 0, 0}, {0, 0, 1, 0, 0}, {0, 0, 0, static_cast<REAL>(opacity), 0}, {0, 0, 0, 0, 1}}};
    attributes.SetColorMatrix(&matrix);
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
    ImageAttributes attributes;
    setOpacity(attributes, opacity);
    g.DrawImage(&layer, Rect(0, 0, width, height), 0, 0, width, height, UnitPixel, &attributes);
}

// The Mac's capsule buttons. Returns the color of what goes on it.
Color drawGlassButton(Graphics& g, const RectF& r, bool primary, bool hovered) {
    GraphicsPath path;
    roundRectPath(path, r, r.Height / 2);
    if (liquid::highContrast()) {
        const COLORREF bg = GetSysColor(primary ? COLOR_HIGHLIGHT : COLOR_BTNFACE);
        const COLORREF fg = GetSysColor(primary ? COLOR_HIGHLIGHTTEXT : COLOR_BTNTEXT);
        const COLORREF edgeCol = GetSysColor(COLOR_WINDOWTEXT);
        SolidBrush fill(colorFromRgb(bg));
        g.FillPath(&fill, &path);
        GraphicsPath edge;
        roundRectPath(edge, inflateRect(r, -0.75f), max(1.0f, r.Height / 2 - 0.75f));
        Pen pen(colorFromRgb(edgeCol), hovered ? 2.0f : 1.5f);
        g.DrawPath(&pen, &edge);
        return colorFromRgb(fg);
    }
    const dobra::Inks inks = dobra::inks();
    const int blue = liquid::paper() ? (hovered ? 0x0d4294 : 0x1355b8) : (hovered ? 0x0652b8 : 0x0865df);
    SolidBrush fill(primary ? dobra::rgb(inks.light ? blue : hovered ? 0xffffff : dobra::kAction)
                            : dobra::rgb(inks.text, inks.light ? (hovered ? 0.16 : 0.09) : hovered ? 0.27 : 0.14));
    g.FillPath(&fill, &path);
    if (!primary) {
        GraphicsPath edge;
        roundRectPath(edge, inflateRect(r, -0.5f), r.Height / 2 - 0.5f);
        Pen pen(dobra::rgb(inks.text, inks.light ? 0.14 : liquid::navy() ? 0.0 : 0.22));
        g.DrawPath(&pen, &edge);
    }
    return dobra::rgb(!primary ? inks.text : inks.light ? 0xffffff : dobra::kPrimaryButtonText);
}

// Forward declarations for live words drawn in the listening pill and invocation bar (LiveWordsLine).
void updateLiveWords(LiveWordsState& live, const std::wstring& incoming, double availablePt, REAL s, double now);
void drawLiveWords(Graphics& g, LiveWordsState& live, const RectF& area, REAL s, double now);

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
    } else if (state == 1 && e->liveWords.newest && !e->liveWords.words.empty()) {
        drawLiveWords(g, e->liveWords, RectF(textX, card.Y + (card.Height - 28 * s) / 2, max(40.0f * s, L.textW - 6 * s), 28 * s), s, now);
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
        if (state == 7) button(L.retryButton, false, 4, say(L"Tentar de novo", L"Try Again"));
    }
}

// ---------------------------------------------------------------------------
// Live words while speaking (LiveWordsLine, LiveWordsLayout). Lengths in points.
// ---------------------------------------------------------------------------

struct LiveWordsFont {
    FontFamily family;
    Font font;
    StringFormat format;
    explicit LiveWordsFont(REAL s)
        : family(pickFamily(L"Segoe UI Variable Text", L"Segoe UI")), font(&family, 16 * s, FontStyleRegular, UnitPixel),
          format(StringFormat::GenericTypographic()) {
        format.SetFormatFlags(format.GetFormatFlags() | StringFormatFlagsMeasureTrailingSpaces | StringFormatFlagsNoWrap);
    }
    REAL width(Graphics& g, const std::wstring& word) const {
        if (word.empty()) return 0;
        RectF bounds;
        g.MeasureString(word.c_str(), static_cast<INT>(word.size()), &font, PointF(0, 0), &format, &bounds);
        return bounds.Width;
    }
};

void updateLiveWords(LiveWordsState& live, const std::wstring& incoming, double availablePt, REAL s, double now) {
    size_t first = 0, last = incoming.size();
    while (first < last && iswspace(incoming[first])) ++first;
    while (last > first && iswspace(incoming[last - 1])) --last;
    const std::wstring trimmed = incoming.substr(first, last - first);
    if (trimmed.empty()) {
        live.clear();
        return;
    }

    std::vector<std::wstring> spoken;
    for (size_t i = 0; i < trimmed.size();) {
        while (i < trimmed.size() && iswspace(trimmed[i])) ++i;
        const size_t start = i;
        while (i < trimmed.size() && !iswspace(trimmed[i])) ++i;
        if (i > start) spoken.push_back(trimmed.substr(start, i - start));
    }
    if (spoken.empty()) {
        live.clear();
        return;
    }

    LayeredSurface scratch;
    if (!scratch.create(8, 8)) return;
    Graphics g(scratch.memDC);
    g.SetTextRenderingHint(TextRenderingHintAntiAlias);
    const LiveWordsFont font(s);

    const bool reduced = dobra::reducedMotion();
    const double prevShift = live.currentShift(now, reduced);
    double newShift = live.shift;
    // Another sentence, not this one rewritten: the line starts over.
    if (!live.words.empty()) {
        const size_t lastId = live.words.back().id;
        if (spoken.size() < lastId + 1 && (spoken.front() != live.words.front().text || spoken.size() * 2 < lastId)) {
            newShift = 0;
        }
    }

    double x = 0;
    std::vector<LiveWord> placed;
    placed.reserve(spoken.size());
    for (size_t i = 0; i < spoken.size(); ++i) {
        double arrived = now;
        for (const LiveWord& old : live.words) {
            if (old.id == i && old.text == spoken[i]) {
                arrived = old.arrivedAt;
                break;
            }
        }
        placed.push_back({i, spoken[i], x, reduced ? now - 1 : arrived});
        x += static_cast<double>(font.width(g, spoken[i]) / s) + LiveWordsState::kGap;
    }
    // Leave room for GDI+ right glyph overhang so the last letter is never clipped at the right edge.
    const double end = max(0.0, x + 2.0);
    if (availablePt > 0) {
        newShift = end <= availablePt ? min(newShift, max(0.0, end - availablePt * 0.4)) : max(newShift, end - availablePt);
    }
    if (placed.size() > LiveWordsState::kKept) {
        placed.erase(placed.begin(), placed.end() - LiveWordsState::kKept);
    }

    live.text = trimmed;
    live.words = std::move(placed);
    live.available = availablePt;
    live.scale = s;
    if (std::abs(newShift - live.shift) > 0.01) {
        live.shiftFrom = prevShift;
        live.shift = newShift;
        live.shiftAt = now;
    } else if (newShift == 0 && prevShift != 0) {
        live.shiftFrom = live.shift = 0;
        live.shiftAt = now;
    }
}

void drawLiveWords(Graphics& g, LiveWordsState& live, const RectF& area, REAL s, double now) {
    const int w = static_cast<int>(std::ceil(area.Width)), h = static_cast<int>(std::ceil(area.Height));
    if (w <= 0 || h <= 0 || live.words.empty()) return;
    const double availablePt = area.Width / s;
    if (std::abs(availablePt - live.available) > 1.0 || s != live.scale) {
        updateLiveWords(live, live.text, availablePt, s, now);
    }
    const bool reduced = dobra::reducedMotion();
    const double shift = live.currentShift(now, reduced);
    const int ink = dobra::inks().text;

    Bitmap strip(w, h, PixelFormat32bppPARGB);
    {
        Graphics wg(&strip);
        wg.SetTextRenderingHint(TextRenderingHintAntiAlias);
        const LiveWordsFont font(s);
        const REAL above = (h - font.font.GetHeight(&wg)) / 2;
        for (const LiveWord& word : live.words) {
            const REAL x = static_cast<REAL>((word.x - shift) * s);
            const REAL wordW = font.width(wg, word.text);
            if (x + wordW < 0 || x > w) continue;
            const double opacity = reduced ? 1.0 : dobra::ease((now - word.arrivedAt) / 0.14);
            if (opacity <= 0.01) continue;
            SolidBrush brush(dobra::rgb(ink, opacity));
            wg.DrawString(word.text.c_str(), static_cast<INT>(word.text.size()), &font.font, PointF(x, above), &font.format, &brush);
        }
    }
    // Once the line moves left, what leaves fades out at the leading 16% instead of being cut.
    if (shift > 0.5) {
        const int fadeCols = max(1, static_cast<int>(std::ceil(w * 0.16)));
        BitmapData data;
        Rect all(0, 0, w, h);
        if (strip.LockBits(&all, ImageLockModeRead | ImageLockModeWrite, PixelFormat32bppPARGB, &data) == Ok) {
            for (int row = 0; row < h; ++row) {
                BYTE* part = static_cast<BYTE*>(data.Scan0) + row * data.Stride;
                for (int col = 0; col < fadeCols && col < w; ++col, part += 4) {
                    const double kept = (col + 0.5) / fadeCols;
                    for (int i = 0; i < 4; ++i) part[i] = static_cast<BYTE>(part[i] * kept + 0.5);
                }
            }
            strip.UnlockBits(&data);
        }
    }
    live.drawnAt = now;
    g.DrawImage(&strip, static_cast<INT>(std::floor(area.X + 0.5)), static_cast<INT>(std::floor(area.Y + 0.5)), w, h);
}

// ---------------------------------------------------------------------------
// The answer, written in the pill (AnswerLayout, AnswerPill). Lengths in points.
// ---------------------------------------------------------------------------

constexpr double kAnswerLine = 23, kAnswerText = 400, kAnswerLeading = 58, kAnswerTrailing = 24;
constexpr size_t kAnswerLines = 5; // past them the pill stops growing and the answer scrolls

enum AnswerMark { kMarkRibbon, kMarkCopy, kMarkCopied, kMarkThinking };

struct AnswerFont {
    FontFamily family;
    Font font;
    StringFormat format; // with no room around the words: pieces of a line drawn apart fall where they would be together
    explicit AnswerFont(REAL s)
        : family(pickFamily(L"Segoe UI Variable Text", L"Segoe UI")), font(&family, 17 * s, FontStyleRegular, UnitPixel),
          format(StringFormat::GenericTypographic()) {
        format.SetFormatFlags(format.GetFormatFlags() | StringFormatFlagsMeasureTrailingSpaces | StringFormatFlagsNoWrap);
    }
    REAL width(Graphics& g, const wchar_t* text, size_t length) const {
        RectF bounds;
        if (length) g.MeasureString(text, static_cast<INT>(length), &font, PointF(0, 0), &format, &bounds);
        return bounds.Width;
    }
};

// Where each word goes: the lines are broken at one width, so a word already on the screen never moves to another while the
// rest is still being written. The size of the pill follows from it.
SizeF breakAnswer(UiEngine* e, REAL s) {
    LayeredSurface scratch;
    if (!scratch.create(8, 8)) return SizeF(150, dobra::kCapsule);
    Graphics g(scratch.memDC);
    g.SetTextRenderingHint(TextRenderingHintAntiAlias);
    const AnswerFont font(s);
    const std::wstring& text = e->answerText;
    const auto width = [&](size_t start, size_t length) { return static_cast<double>(font.width(g, text.c_str() + start, length) / s); };
    std::vector<AnswerLine>& lines = e->answerLines;
    lines.clear();
    for (size_t start = 0; start < text.size();) {
        const size_t paragraph = min(text.find(L'\n', start), text.size());
        while (start < paragraph && text[start] == L' ') ++start;
        size_t end = start;
        for (size_t word = start; word < paragraph; end = word) {
            while (word < paragraph && text[word] == L' ') ++word;
            while (word < paragraph && text[word] != L' ') ++word;
            if (width(start, word - start) > kAnswerText) break;
        }
        if (end == start && start < paragraph) {
            // An address longer than a line breaks between two letters.
            for (end = start + 1; end < paragraph && width(start, end + 1 - start) <= kAnswerText;) ++end;
            if (end < paragraph && IS_HIGH_SURROGATE(text[end - 1])) ++end;
        }
        size_t next = end;
        while (next < paragraph && text[next] == L' ') ++next;
        while (end > start && text[end - 1] == L' ') --end;
        lines.push_back({start, end - start, width(start, end - start), next == paragraph});
        start = next == paragraph ? paragraph + 1 : next;
    }
    // Once nothing else comes, a last line with one short word borrows the one before it, while the line above stays the longer.
    if (e->answerComplete && lines.size() > 1) {
        AnswerLine& last = lines.back();
        AnswerLine& above = lines[lines.size() - 2];
        const size_t space = above.length ? text.rfind(L' ', above.start + above.length - 1) : std::wstring::npos;
        if (!above.ended && last.width < kAnswerText * 0.2 && space != std::wstring::npos && space > above.start) {
            const size_t moved = last.start + last.length - space - 1;
            const double kept = width(above.start, space - above.start), below = width(space + 1, moved);
            if (below <= kAnswerText && kept >= below) {
                above = {above.start, space - above.start, kept, false};
                last = {space + 1, moved, below, last.ended};
            }
        }
    }
    double widest = 0;
    for (const AnswerLine& line : lines) widest = max(widest, std::ceil(line.width));
    const double shown = static_cast<double>(min(max(lines.size(), size_t{1}), kAnswerLines));
    e->answerScale = s;
    e->answerScrollLimit = max(0.0, (lines.size() - shown) * kAnswerLine);
    e->answerScroll = min(e->answerScroll, e->answerScrollLimit);
    return SizeF(static_cast<REAL>(max(150.0, kAnswerLeading + widest + kAnswerTrailing)),
                 static_cast<REAL>(shown * kAnswerLine + dobra::kCapsule - kAnswerLine));
}

void setAnswerMark(UiEngine* e, int mark) {
    if (mark == e->answerMark) return;
    e->answerMarkBefore = e->answerMark;
    e->answerMark = mark;
    e->answerMarkChanged = dobra::seconds();
}

void drawAnswerMark(Graphics& g, PointF c, REAL s, int mark, double now) {
    const dobra::Inks inks = dobra::inks();
    switch (mark) {
    case kMarkCopy: dobra::copyIcon(g, c, s, dobra::rgb(inks.accent)); break;
    case kMarkCopied: dobra::copiedIcon(g, c, s, dobra::rgb(inks.accent), dobra::rgb(inks.light ? 0xffffff : dobra::kPrimaryButtonText)); break;
    case kMarkThinking: dobra::thinkingRing(g, c.X - 16 * s, c.Y - 16 * s, s, now); break;
    default: dobra::ribbon(g, c.X - 16 * s, c.Y - 16 * s, 32 * s);
    }
}

void drawAnswerFace(UiEngine* e, Graphics& g, const RectF& card, REAL s, double now) {
    // The small mark: what the pill came from, then the ribbon. The pointer over it offers the copy.
    const double changed = dobra::ease((now - e->answerMarkChanged) / 0.18);
    const auto mark = [&](int which, double shown) {
        const PointF at(card.X + 30 * s, card.Y + 28 * s);
        if (shown <= 0.01) return;
        if (shown >= 0.99) { drawAnswerMark(g, at, s, which, now); return; }
        const int side = static_cast<int>(std::ceil(40 * s));
        Bitmap layer(side, side, PixelFormat32bppPARGB);
        {
            Graphics lg(&layer);
            lg.SetSmoothingMode(SmoothingModeAntiAlias);
            drawAnswerMark(lg, PointF(side / 2.0f, side / 2.0f), s, which, now);
        }
        ImageAttributes attributes;
        setOpacity(attributes, shown);
        const REAL size = side * static_cast<REAL>(0.75 + 0.25 * shown);
        g.DrawImage(&layer, RectF(at.X - size / 2, at.Y - size / 2, size, size), 0, 0, static_cast<REAL>(side), static_cast<REAL>(side), UnitPixel, &attributes);
    };
    mark(e->answerMarkBefore, 1 - changed);
    mark(e->answerMark, changed);

    const int ink = dobra::inks().text;
    const double title = e->answerFadesIn ? 0 : 1 - dobra::ease((now - e->answerBegan) / 0.09);
    if (title > 0.01) {
        PillFonts fonts(s);
        StringFormat line;
        line.SetFormatFlags(StringFormatFlagsNoWrap);
        line.SetLineAlignment(StringAlignmentCenter);
        SolidBrush brush(dobra::rgb(ink, title));
        g.DrawString(e->answerTitle.c_str(), -1, &fonts.title,
                     RectF(card.X + static_cast<REAL>(kAnswerLeading) * s, card.Y, card.Width, dobra::kCapsule * s), &line, &brush);
    }

    const double shownHeight = min(static_cast<double>(max(e->answerLines.size(), size_t{1})), static_cast<double>(kAnswerLines)) * kAnswerLine;
    const int w = static_cast<int>(std::ceil((kAnswerText + 4) * s)), h = static_cast<int>(std::ceil(shownHeight * s));
    Bitmap words(w, h, PixelFormat32bppPARGB);
    {
        Graphics wg(&words);
        wg.SetTextRenderingHint(TextRenderingHintAntiAlias);
        const AnswerFont font(s);
        const REAL above = (static_cast<REAL>(kAnswerLine) * s - font.font.GetHeight(&wg)) / 2;
        // The new words fade in, the ones before stay as they are.
        struct Piece { size_t end; double opacity; };
        std::vector<Piece> pieces;
        for (const auto& [end, at] : e->answerArrivals) {
            const double opacity = dobra::ease((now - at) / 0.2);
            if (opacity >= 1 && !pieces.empty() && pieces.back().opacity >= 1) pieces.back().end = end;
            else pieces.push_back({end, opacity});
        }
        for (size_t i = 0; i < e->answerLines.size(); ++i) {
            const REAL y = static_cast<REAL>((i * kAnswerLine - e->answerScroll) * s);
            if (y + kAnswerLine * s < 0 || y > h) continue;
            const AnswerLine& line = e->answerLines[i];
            const wchar_t* text = e->answerText.c_str();
            size_t from = 0;
            for (const Piece& piece : pieces) {
                const size_t first = max(from, line.start), last = min(piece.end, line.start + line.length);
                from = piece.end;
                if (first >= last || piece.opacity <= 0.01) continue;
                SolidBrush brush(dobra::rgb(ink, piece.opacity));
                wg.DrawString(text + first, static_cast<INT>(last - first), &font.font,
                              PointF(font.width(wg, text + line.start, first - line.start), y + above), &font.format, &brush);
            }
        }
    }
    // More text above or below fades out instead of being cut in the middle of a letter, and so does what the pill, on its way
    // to its size, does not reach yet.
    const bool hiddenAbove = e->answerScroll > 0.5, hiddenBelow = e->answerScroll < e->answerScrollLimit - 0.5;
    const double missing = min(1.0, max(0.0, (e->answerWidth.target - card.Width / s) / 24));
    if (hiddenAbove || hiddenBelow || missing > 0) {
        BitmapData data;
        Rect all(0, 0, w, h);
        if (words.LockBits(&all, ImageLockModeRead | ImageLockModeWrite, PixelFormat32bppPARGB, &data) == Ok) {
            for (int row = 0; row < h; ++row) {
                double kept = 1;
                if (hiddenAbove) kept = min(kept, (row + 0.5) / (16 * s));
                if (hiddenBelow) kept = min(kept, (h - row - 0.5) / (16 * s));
                if (kept >= 1 && missing <= 0) continue;
                BYTE* part = static_cast<BYTE*>(data.Scan0) + row * data.Stride;
                for (int column = 0; column < w; ++column, part += 4) {
                    const double reach = (kAnswerLeading + column / s - card.Width / s + 44) / 34;
                    const double here = kept * (1 - missing * min(1.0, max(0.0, reach)));
                    for (int i = 0; i < 4; ++i) part[i] = static_cast<BYTE>(part[i] * here + 0.5);
                }
            }
            words.UnlockBits(&data);
        }
    }
    g.DrawImage(&words, static_cast<INT>(std::floor(card.X + kAnswerLeading * s + 0.5)),
                static_cast<INT>(std::floor(card.Y + (dobra::kCapsule - kAnswerLine) / 2 * s + 0.5)), w, h);
}

// ---------------------------------------------------------------------------
// The window of the pill and of the answer
// ---------------------------------------------------------------------------

struct PillPlace { int x = 0, y = 0, middle = 0, top = 0; }; // of the window on the screen, and of the pill in it

// One frame of the glass, with what `face` draws in it. `roomW`, `roomH`: the most it takes until it is still, in points.
template <typename Face>
bool drawPill(UiEngine* e, REAL s, const dobra::Motion::Frame& frame, double roomW, double roomH, PillPlace& place, Face face) {
    // From the top edge of the work area: the drop leaves it.
    const int margin = static_cast<int>(30 * s);
    place.top = static_cast<int>(18 * s);
    const int surfW = static_cast<int>(roomW * s) + margin * 2, surfH = place.top + static_cast<int>(roomH * s) + margin;
    LayeredSurface surface;
    if (!surface.create(surfW, surfH)) return false;
    RECT workArea = activeMonitorWorkArea(e->pillHwnd);
    place.x = workArea.left + (workArea.right - workArea.left - surfW) / 2;
    place.y = workArea.top;
    place.middle = surfW / 2;
    Graphics g(surface.memDC);
    g.SetSmoothingMode(SmoothingModeAntiAlias);
    g.SetTextRenderingHint(TextRenderingHintAntiAlias);

    const REAL middle = surfW / 2.0f;
    if (frame.drop >= 0) {
        dobra::glassDrop(g, middle, place.top + dobra::kCapsule / 2 * s, s, frame.drop, (1 - frame.opacity) * dobra::ease(frame.drop / 0.09));
    }
    const REAL width = static_cast<REAL>(frame.width * s), height = static_cast<REAL>(frame.height * s);
    const RectF card(middle - width / 2, place.top + static_cast<REAL>(frame.offset() * s), width, height);
    const REAL radius = min(28 * s, height / 2);
    drawFaded(g, surfW, surfH, frame.opacity, [&](Graphics& g) { e->pillGlass.draw(g, place.x, place.y, surfW, surfH, card, radius, s); });
    drawFaded(g, surfW, surfH, frame.opacity * frame.content, [&](Graphics& g) {
        GraphicsPath inside;
        roundRectPath(inside, card, radius);
        g.SetClip(&inside);
        face(g, card);
    });

    presentLayered(e->pillHwnd, surface, place.x, place.y);
    ShowWindow(e->pillHwnd, SW_SHOWNOACTIVATE);
    e->pillOnScreen = true;
    return true;
}

void renderAnswer(UiEngine* e) {
    const REAL s = dpiForWindow(e->pillHwnd) / 96.0f;
    const double now = dobra::seconds();
    if (s != e->answerScale) {
        const SizeF size = breakAnswer(e, s);
        e->answerWidth.rest(size.Width);
        e->answerHeight.rest(size.Height);
    }
    const dobra::Motion::Frame frame{e->answerWidth.value(now), e->answerHeight.value(now), 1,
                                     e->answerFadesIn ? dobra::ease((now - e->answerBegan) / 0.16) : 1, -1, false};
    PillPlace place;
    if (!drawPill(e, s, frame, max(frame.width, e->answerWidth.target), max(frame.height, e->answerHeight.target), place,
                  [&](Graphics& g, const RectF& card) { drawAnswerFace(e, g, card, s, now); })) return;
    {
        std::lock_guard<std::mutex> lock(e->pillRectMutex);
        const int width = static_cast<int>(e->answerWidth.target * s), left = place.x + place.middle - width / 2, top = place.y + place.top;
        e->pillScreenRect = {left, top, left + width, top + static_cast<int>(e->answerHeight.target * s)};
        e->pillApproveRectLocal = e->pillDenyRectLocal = e->pillStopRectLocal = e->pillRetryRectLocal = RECT{};
    }
    const bool moves = e->answerWidth.moving(now) || e->answerHeight.moving(now) || now - e->answerMarkChanged < 0.18
        || now - e->answerBegan < 0.16 || (!e->answerArrivals.empty() && now - e->answerArrivals.back().second < 0.2);
    // At rest, what is behind the glass still moves.
    SetTimer(e->pillHwnd, IDT_PILL_ANIM, moves ? 15 : 100, nullptr);
}

// Draws the pill as it is now, and again for as long as something in it moves.
void renderPill(UiEngine* e) {
    if (!e->pillHwnd || (!e->pillVisible.load() && !e->pillOnScreen)) return;
    if (e->answerVisible) { renderAnswer(e); return; }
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
        e->pillOnScreen = e->answerLeaving = false;
        return;
    }

    PillPlace place;
    if (!drawPill(e, s, frame, max(180.0, max(motion.fromWidth, motion.toWidth)), max(motion.fromHeight, motion.toHeight), place,
                  [&](Graphics& g, const RectF& card) {
                      if (e->answerLeaving) drawAnswerFace(e, g, card, s, now);
                      else drawPillFace(e, g, card, layout, fonts, s, now);
                  })) return;
    {
        std::lock_guard<std::mutex> lock(e->pillRectMutex);
        const int left = place.middle - layout.width / 2;
        // The visible card where it comes to rest, without its shadow.
        e->pillScreenRect = {place.x + left, place.y + place.top, place.x + left + layout.width, place.y + place.top + layout.height};
        // Nothing can be pressed before it can be read.
        const bool ready = !motion.closing && frame.content >= 0.99 && (e->pillState != 4 || now >= e->confirmReady);
        const auto local = [&](const RECT& rc) {
            return ready ? RECT{left + rc.left, place.top + rc.top, left + rc.right, place.top + rc.bottom} : RECT{};
        };
        e->pillApproveRectLocal = local(layout.approveButton);
        e->pillDenyRectLocal = local(layout.denyButton);
        e->pillStopRectLocal = local(layout.stopButton);
        e->pillRetryRectLocal = local(layout.retryButton);
    }

    const int state = e->pillState;
    const bool fast = !frame.done || (state == 1 && e->liveWords.newest && e->liveWords.animating(now, dobra::reducedMotion()));
    // At rest, what is behind the glass still moves.
    SetTimer(e->pillHwnd, IDT_PILL_ANIM, fast ? 15 : state >= 1 && state <= 5 && state != 4 ? 33 : 100, nullptr);
}

// The words on the pill, as the name of its window: a drawing says nothing to whoever does not see it.
void namePill(UiEngine* e) {
    std::wstring words;
    if (e->answerVisible) {
        words = e->answerText;
    } else if (e->pillState == 1 && e->liveWords.newest && !e->liveWords.text.empty()) {
        words = e->liveWords.text;
    } else if (e->pillState == 4) {
        words = wideFromUtf8(e->confirmSummary);
        const std::string& hint = e->confirmHint.empty() ? e->confirmInvitation : e->confirmHint;
        if (!hint.empty()) words += L"\n" + wideFromUtf8(hint);
    } else {
        words = pillStateTitle(e);
        if (!e->pillDetail.empty()) words += L"\n" + wideFromUtf8(e->pillDetail);
    }
    SetWindowTextW(e->pillHwnd, words.c_str());
}

void showPill(UiEngine* e) {
    e->pillVisible.store(true);
    e->answerLeaving = false;
    namePill(e);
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

// What waits for the pill's words to be read waits no more.
void stopTranscribing(UiEngine* e) {
    e->transcribing = false;
    if (e->transcribingKeys) UnhookWindowsHookEx(e->transcribingKeys);
    e->transcribingKeys = nullptr;
}

void stopWaiting(UiEngine* e) {
    e->pillHolding = false;
    e->actionReadable = 0;
    e->afterAction = nullptr;
    stopTranscribing(e);
    for (UINT_PTR timer : {IDT_PILL_READ, IDT_ACTION_READ}) KillTimer(e->pillHwnd, timer);
}

// An action that is over before its words could be seen keeps them until then, and `next` follows.
bool waitsForTheAction(UiEngine* e, std::function<void()> next) {
    const double left = e->actionReadable - dobra::seconds();
    if (e->pillState != 3 || !e->pillVisible.load() || e->answerVisible || left <= 0) return false;
    clearMarks(e);
    e->afterAction = std::move(next);
    SetTimer(e->pillHwnd, IDT_ACTION_READ, static_cast<UINT>(left * 1000) + 1, nullptr);
    return true;
}

LRESULT CALLBACK answerKeysProc(int code, WPARAM message, LPARAM lParam);

// The answer gives its place: what comes next on the pill, or its way out, starts from the size it has now.
bool closeAnswer(UiEngine* e) {
    if (!e->answerVisible) return false;
    const double now = dobra::seconds();
    e->pillMotion = dobra::Motion::resting(now, e->answerWidth.value(now), e->answerHeight.value(now));
    e->pillDrawnState = -1;
    e->answerVisible = e->answerComplete = e->answerPointed = false;
    if (e->answerKeys) UnhookWindowsHookEx(e->answerKeys);
    e->answerKeys = nullptr;
    return true;
}

void hidePill(UiEngine* e) {
    clearMarks(e);
    stopWaiting(e);
    if (!e->invocationListening) e->liveWords.clear();
    e->pillVisible.store(false);
    e->pillHoverButton = 0;
    if (closeAnswer(e)) e->answerLeaving = true;
    if (!e->pillOnScreen || e->pillMotion.closing) return;
    const dobra::Motion last = e->pillMotion;
    e->pillMotion = dobra::Motion::transition(&last, dobra::seconds(), last.toWidth, last.toHeight, true, false);
    renderPill(e);
}

// It leaves at once: something else comes in its place.
void dropPill(UiEngine* e) {
    stopWaiting(e);
    closeAnswer(e);
    if (!e->invocationListening) e->liveWords.clear();
    KillTimer(e->pillHwnd, IDT_PILL_ANIM);
    ShowWindow(e->pillHwnd, SW_HIDE);
    e->pillVisible.store(false);
    e->pillOnScreen = e->answerLeaving = false;
    e->pillHoverButton = 0;
}

// All of the answer so far, in the pill there is or in a new one.
void writeAnswer(UiEngine* e, const std::string& text, bool complete) {
    // A question on the screen is never covered.
    if (text.empty() || (e->pillState == 4 && e->pillVisible.load())) return;
    const bool reduced = dobra::reducedMotion();
    if (reduced && !complete) return; // it appears once, whole
    const double now = dobra::seconds();
    if (!e->answerVisible) {
        const bool there = e->pillOnScreen && !e->pillMotion.closing;
        const dobra::Motion::Frame pill = e->pillMotion.frame(now);
        e->answerFadesIn = reduced || !there || (e->pillMotion.opening && now - e->pillMotion.start < 0.16);
        e->answerWidth.rest(there ? pill.width : dobra::kCapsule);
        e->answerHeight.rest(there ? pill.height : dobra::kCapsule);
        e->answerTitle = pillStateTitle(e);
        e->answerMark = kMarkRibbon;
        e->answerMarkBefore = there && e->pillState == 2 ? kMarkThinking : kMarkRibbon;
        e->answerBegan = e->answerMarkChanged = now;
        e->answerText.clear();
        e->answerArrivals.clear();
        e->answerScroll = 0;
        GetCursorPos(&e->answerPointer);
        clearMarks(e);
        stopWaiting(e);
        e->pillPressed = e->pillHoverButton = 0;
        // A state that comes again with nothing new to say leaves the answer there.
        e->pillTitle.clear();
        e->pillDetail.clear();
        if (e->pillState == 4) e->pillState = 0;
    }
    const std::wstring words = wideFromUtf8(text);
    if (words != e->answerText) {
        // Words the model did not repeat (taken out on the way) start over; the usual case only adds.
        const size_t kept = words.compare(0, e->answerText.size(), e->answerText) == 0 ? e->answerText.size() : 0;
        auto& arrivals = e->answerArrivals;
        while (!arrivals.empty() && arrivals.back().first > kept) arrivals.pop_back();
        while (arrivals.size() > 1 && now - arrivals[1].second >= 0.2) arrivals.erase(arrivals.begin());
        // The first ones wait until "Pensando" is gone: two texts are never one over the other.
        arrivals.push_back({words.size(), reduced ? now - 1 : arrivals.empty() && !e->answerFadesIn ? max(now, e->answerBegan + 0.072) : now});
        e->answerText = words;
    }
    e->answerComplete = complete;
    const SizeF size = breakAnswer(e, dpiForWindow(e->pillHwnd) / 96.0f);
    if (reduced || (e->answerFadesIn && e->answerArrivals.size() <= 1)) {
        e->answerWidth.rest(size.Width);
        e->answerHeight.rest(size.Height);
    } else {
        e->answerWidth.move(size.Width, now);
        e->answerHeight.move(size.Height, now);
    }
    e->answerVisible = true;
    e->answerLeaving = false;
    e->pillVisible.store(true);
    if (complete) {
        namePill(e); // whole, never word by word
        if (!e->answerKeys) e->answerKeys = SetWindowsHookExW(WH_KEYBOARD_LL, answerKeysProc, GetModuleHandleW(nullptr), 0);
    }
    renderPill(e);
}

// Esc closes an answer that is being read, whatever has the keyboard, and still goes where it was going.
LRESULT CALLBACK answerKeysProc(int code, WPARAM message, LPARAM lParam) {
    if (code == HC_ACTION && message == WM_KEYDOWN) {
        const auto* key = reinterpret_cast<const KBDLLHOOKSTRUCT*>(lParam);
        // The agent's own ("fechar") is not the person's.
        if (key->vkCode == VK_ESCAPE && key->dwExtraInfo != VERSAILLES_WIN_AGENT_TAG) {
            postCommand(g_engine, [e = g_engine] { if (e->answerComplete) hidePill(e); });
        }
    }
    return CallNextHookEx(nullptr, code, message, lParam);
}

// The pointer over a whole answer holds it there and offers the copy; the clock is in Swift (AnswerReadingTime).
void pointAtAnswer(UiEngine* e, bool over) {
    if (over == e->answerPointed) return;
    e->answerPointed = over;
    setAnswerMark(e, over ? kMarkCopy : kMarkRibbon);
    fireAction(e, 18, over ? "over" : "away");
    renderPill(e);
}

bool copyText(HWND owner, const std::wstring& text) {
    std::wstring lines;
    lines.reserve(text.size() + 16);
    for (size_t i = 0; i < text.size(); ++i) {
        if (text[i] == L'\n' && (i == 0 || text[i - 1] != L'\r')) lines += L'\r';
        lines += text[i];
    }
    const size_t size = (lines.size() + 1) * sizeof(wchar_t);
    HGLOBAL memory = GlobalAlloc(GMEM_MOVEABLE, size);
    if (!memory) return false;
    memcpy(GlobalLock(memory), lines.c_str(), size);
    GlobalUnlock(memory);
    bool open = false, copied = false;
    for (int i = 0; i < 5 && !(open = OpenClipboard(owner)); ++i) Sleep(10); // another program has it for a moment
    if (open) {
        copied = EmptyClipboard() && SetClipboardData(CF_UNICODETEXT, memory);
        CloseClipboard();
    }
    if (!copied) GlobalFree(memory);
    return copied;
}

// Esc cancels "Ainda transcrevendo" (A30), without swallowing the key.
LRESULT CALLBACK transcribingKeysProc(int code, WPARAM message, LPARAM lParam) {
    if (code == HC_ACTION && message == WM_KEYDOWN) {
        const auto* key = reinterpret_cast<const KBDLLHOOKSTRUCT*>(lParam);
        if (key->vkCode == VK_ESCAPE && key->dwExtraInfo != VERSAILLES_WIN_AGENT_TAG) {
            postCommand(g_engine, [e = g_engine] {
                if (e && e->transcribing) {
                    hidePill(e);
                    fireAction(e, 1, "");
                }
            });
        }
    }
    return CallNextHookEx(nullptr, code, message, lParam);
}

// ---------------------------------------------------------------------------
// The microphone still open (OpenMicrophonePill), at the top or under an answer
// ---------------------------------------------------------------------------

void renderMicrophone(UiEngine* e) {
    if (!e->microphoneHwnd || !e->microphoneShown) return;
    const REAL s = dpiForWindow(e->microphoneHwnd) / 96.0f;
    const double now = dobra::seconds();
    const bool reduced = dobra::reducedMotion();
    const int remaining = (e->micTotal > 0 && e->micDeadline > 0)
        ? max(0, static_cast<int>(std::ceil(e->micDeadline - now)))
        : 0;
    const bool wide = e->micFace != 0 && !e->micText.empty();
    const int width = static_cast<int>((wide ? 380 : 246) * s), height = static_cast<int>(48 * s), margin = static_cast<int>(30 * s);
    const std::wstring title = e->micTotal > 0 ? std::wstring(say(L"Pode falar", L"Go ahead")) : pillStateTitle(e);
    const std::wstring detail = e->micTotal > 0
        ? (std::wstring(say(L"Microfone aberto \u00b7 ", L"Microphone open \u00b7 ")) + std::to_wstring(remaining) + L" s")
        : wideFromUtf8(e->pillDetail);
    const std::wstring accessible = wide ? e->micText : (detail.empty() ? title : title + L"\n" + detail);
    SetWindowTextW(e->microphoneHwnd, accessible.c_str());

    const FontFamily strong(pickFamily(L"Segoe UI Variable Text Semibold", L"Segoe UI Semibold")), plain(pickFamily(L"Segoe UI Variable Text", L"Segoe UI"));
    const Font titleFont(&strong, 14 * s, FontStyleRegular, UnitPixel), detailFont(&plain, 12 * s, FontStyleRegular, UnitPixel);

    LayeredSurface surface;
    if (!surface.create(width + margin * 2, height + margin * 2)) return;
    RECT workArea = activeMonitorWorkArea(e->microphoneHwnd);
    const int x = workArea.left + (workArea.right - workArea.left - width) / 2;
    int y = workArea.top + static_cast<int>(18 * s);
    if (e->pillOnScreen) {
        std::lock_guard<std::mutex> lock(e->pillRectMutex);
        y = e->pillScreenRect.bottom + static_cast<int>(12 * s);
    }
    if (RECT bar{}; e->invocationShown && GetWindowRect(e->invocationHwnd, &bar)) y = max(y, static_cast<int>(bar.bottom + 12 * s));
    Graphics g(surface.memDC);
    g.SetSmoothingMode(SmoothingModeAntiAlias);
    g.SetTextRenderingHint(TextRenderingHintAntiAlias);
    const RectF card(static_cast<REAL>(margin), static_cast<REAL>(margin), static_cast<REAL>(width), static_cast<REAL>(height));
    const double shown = reduced ? 1 : dobra::ease((now - e->microphoneBegan) / 0.2);
    drawFaded(g, surface.width, surface.height, shown, [&](Graphics& g) {
        e->microphoneGlass.draw(g, x - margin, y - margin, surface.width, surface.height, card, 24 * s, s);
        const dobra::Inks inks = dobra::inks();
        const PointF mark(card.X + 24 * s, card.Y + 24 * s);
        const RectF ringRect(mark.X - 14.75f * s, mark.Y - 14.75f * s, 29.5f * s, 29.5f * s);
        Pen ring(dobra::rgb(inks.text, 0.14), 2.5f * s);
        g.DrawEllipse(&ring, ringRect);
        if (e->micTotal > 0 && remaining > 0) {
            const REAL frac = min(1.0f, max(0.0f, static_cast<REAL>(remaining) / static_cast<REAL>(e->micTotal)));
            if (liquid::highContrast()) {
                Pen arc(dobra::rgb(inks.accent), 2.5f * s);
                arc.SetStartCap(LineCapRound);
                arc.SetEndCap(LineCapRound);
                g.DrawArc(&arc, ringRect, -90.0f, 360.0f * frac);
            } else {
                LinearGradientBrush grad(PointF(ringRect.X, ringRect.Y), PointF(ringRect.X, ringRect.GetBottom()),
                                         dobra::rgb(inks.light ? 0x0e47b0 : 0xffffff),
                                         dobra::rgb(inks.light ? 0x2382eb : 0x7096ff));
                Pen arc(&grad, 2.5f * s);
                arc.SetStartCap(LineCapRound);
                arc.SetEndCap(LineCapRound);
                g.DrawArc(&arc, ringRect, -90.0f, 360.0f * frac);
            }
        }
        const double level = e->audioLevel.load();
        SolidBrush voice(dobra::rgb(inks.accent, 0.42 * level));
        const REAL reach = static_cast<REAL>(16 * (reduced ? 1.0 : (0.62 + 0.38 * level))) * s;
        g.FillEllipse(&voice, mark.X - reach, mark.Y - reach, reach * 2, reach * 2);
        const REAL size = static_cast<REAL>(20 * (reduced ? 1.0 : (1.0 + 0.16 * level))) * s;
        dobra::microphoneMark(g, mark.X - size / 2, mark.Y - size / 2, size);

        StringFormat line;
        line.SetFormatFlags(StringFormatFlagsNoWrap);
        line.SetTrimming(StringTrimmingEllipsisCharacter);
        line.SetLineAlignment(StringAlignmentCenter);
        const SolidBrush primary(dobra::rgb(inks.text)), secondary(dobra::rgb(inks.detail));
        const REAL textX = card.X + 51 * s, textW = card.Width - (51 + 6 + 40) * s;
        if (wide && e->micFace == 1) {
            drawLiveWords(g, e->micWords, RectF(textX, card.Y + (card.Height - 28 * s) / 2, textW, 28 * s), s, now);
        } else if (wide && e->micFace == 2) {
            g.DrawString(e->micText.c_str(), -1, &titleFont, RectF(textX, card.Y, textW, card.Height), &line, &primary);
        } else {
            g.DrawString(title.c_str(), -1, &titleFont, RectF(textX, card.Y + (detail.empty() ? 0 : 7 * s), textW, detail.empty() ? card.Height : 18 * s), &line, &primary);
            g.DrawString(detail.c_str(), -1, &detailFont, RectF(textX, card.Y + 25 * s, textW, 16 * s), &line, &secondary);
        }
        const RectF button(card.GetRight() - 40 * s, card.Y + 8 * s, 32 * s, 32 * s);
        const Color ink = drawGlassButton(g, button, false, e->microphoneHovered);
        SolidBrush brush(ink);
        GraphicsPath square;
        roundRectPath(square, RectF(button.X + 11 * s, button.Y + 11 * s, 10 * s, 10 * s), 3 * s);
        g.FillPath(&brush, &square);
    });
    presentLayered(e->microphoneHwnd, surface, x - margin, y - margin);
    ShowWindow(e->microphoneHwnd, SW_SHOWNOACTIVATE);
    {
        std::lock_guard<std::mutex> lock(e->pillRectMutex);
        e->microphoneScreenRect = {x, y, x + width, y + height};
    }
    const bool busy = shown < 0.99 || e->audioLevel.load() > 0.02 || (wide && e->micFace == 1 && e->micWords.animating(now, reduced));
    SetTimer(e->microphoneHwnd, IDT_MICROPHONE, busy ? 33 : (e->micTotal > 0 ? 500 : 100), nullptr);
}

void showMicrophone(UiEngine* e) {
    if (!e->microphoneShown) e->microphoneBegan = dobra::seconds();
    e->microphoneShown = true;
    renderMicrophone(e);
}

void hideMicrophone(UiEngine* e) {
    if (!e->microphoneShown) return;
    e->microphoneShown = e->microphoneHovered = e->sessionListensToo = false;
    e->micTotal = 0;
    e->micDeadline = 0;
    e->micFace = 0;
    e->micText.clear();
    e->micWords.clear();
    KillTimer(e->microphoneHwnd, IDT_MICROPHONE);
    ShowWindow(e->microphoneHwnd, SW_HIDE);
    std::lock_guard<std::mutex> lock(e->pillRectMutex);
    e->microphoneScreenRect = RECT{};
}

// The window after a request listens with a microphone of its own, that no state of the session opens or closes: its notice leaves
// only with it (`overlay_microphone`), or for the pill of a request that begins, which closes it.
bool isWindowOpen(const UiEngine* e) {
    return e->micTotal > 0 && !e->micIsOfTheSession;
}

// Whether the pill and the microphone let the mouse (and lookups by point) reach what is under them.
void setInputThrough(UiEngine* e, bool through) {
    for (HWND hwnd : {e->pillHwnd, e->microphoneHwnd}) {
        if (!hwnd) continue;
        LONG_PTR style = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
        LONG_PTR wanted = through ? (style | WS_EX_TRANSPARENT) : (style & ~static_cast<LONG_PTR>(WS_EX_TRANSPARENT));
        if (wanted != style) SetWindowLongPtrW(hwnd, GWL_EXSTYLE, wanted);
    }
}

// ---------------------------------------------------------------------------
// What a state puts on the screen
// ---------------------------------------------------------------------------

void hideInvocationBar(UiEngine* e);
void nameInvocationBar(UiEngine* e);
void setInvocationListening(UiEngine* e, bool listening);
void stopInvocationListening(UiEngine* e);
void syncInvocationLayout(UiEngine* e);

void showState(UiEngine* e, int state, const std::string& title, const std::string& detail, int holdMs) {
    const bool isNotice = state == 0 && holdMs > 0;
    if (!isNotice) e->sessionListensToo = false;
    // Only `overlay_confirm` puts a question on the screen, as on the Mac.
    if (state == 4 || (state == 0 && e->pillHolding)) return;
    if (e->invocationShown && e->invocationHears) {
        if (state <= 1 || state >= 6) {
            // The bar has the pill's place: it says what went wrong, or why nothing was done, until it listens again.
            e->pillState = state;
            if (state != 0) {
                e->invocationStatusText = state == 1 ? "" : detail;
                if (state == 1) {
                    e->liveWords.noticedAt = 0;
                } else if (!detail.empty()) {
                    e->liveWords.newest = false;
                    e->liveWords.noticedAt = dobra::seconds();
                }
            }
            setInvocationListening(e, state == 1);
            nameInvocationBar(e);
            syncInvocationLayout(e);
            if (state == 1 && GetWindowTextLengthW(e->invocationEdit) > 0) stopInvocationListening(e); // typed before it opened
            return;
        }
        hideInvocationBar(e);
    }
    // The open microphone already says that it listens, with the time left (OpenMicrophonePill).
    if (state == 1 && e->microphoneShown && e->micTotal > 0) {
        e->sessionListensToo = true;
        return;
    }
    const bool leavesMicrophone = isNotice || (isWindowOpen(e) && (state == 0 || state >= 6));
    if (state != 1) {
        if (!leavesMicrophone) hideMicrophone(e);
        e->liveWords.clear();
    } else if (e->pillState != 1) {
        e->liveWords.clear();
    }
    if (state == 0 && holdMs <= 0 && (e->answerVisible || !e->pillVisible.load())) {
        // A written answer outlives its session, and there is no "Pronto" after the bar was closed.
        if (e->answerVisible && !e->answerComplete) hidePill(e);
        e->pillState = 0;
        return;
    }
    if (state == 0 && waitsForTheAction(e, [=] { showState(e, state, title, detail, holdMs); })) return;
    const bool waits = state == 1 && e->answerComplete;
    const bool same = e->pillVisible.load() && !e->afterAction && e->pillState == state && e->pillTitle == title && e->pillDetail == detail;
    if (state != 7 && !waits && same) return;
    if (state != 3) clearMarks(e);
    stopWaiting(e);
    e->pillState = state;
    e->pillTitle = title;
    e->pillDetail = detail;
    if (waits) {
        // An answer still being read stays while the microphone waits for the next request.
        showMicrophone(e);
        return;
    }
    if (!leavesMicrophone) hideMicrophone(e);
    closeAnswer(e);
    showPill(e);
    renderMicrophone(e);
    // The session ends right after a failure or a notice: its words stay for as long as on the Mac.
    e->pillHolding = holdMs > 0;
    if (holdMs > 0 || state == 0) SetTimer(e->pillHwnd, IDT_PILL_READ, holdMs > 0 ? holdMs : 1500, nullptr);
    if (state == 3 && !detail.empty()) e->actionReadable = max(e->pillMotion.start + e->pillMotion.readable(), dobra::seconds()) + 0.25;
}

// ---------------------------------------------------------------------------
// Highlight window (the Mac's TargetMark)
// ---------------------------------------------------------------------------

// Frontmost visible normal window of another app, for clipping target highlights (TargetClip.frontWindow).
HWND frontAppWindow() {
    auto isUsable = [](HWND w) {
        if (!w || !IsWindowVisible(w) || IsIconic(w)) return false;
        DWORD pid = 0;
        GetWindowThreadProcessId(w, &pid);
        if (pid == GetCurrentProcessId()) return false;
        DWORD cloaked = 0;
        DwmGetWindowAttribute(w, DWMWA_CLOAKED, &cloaked, sizeof(cloaked));
        if (cloaked) return false;
        const LONG_PTR ex = GetWindowLongPtrW(w, GWL_EXSTYLE);
        return (ex & WS_EX_TOOLWINDOW) == 0;
    };
    HWND fg = GetForegroundWindow();
    if (isUsable(fg)) return fg;
    for (HWND w = GetTopWindow(nullptr); w; w = GetWindow(w, GW_HWNDNEXT)) {
        if (isUsable(w)) return w;
    }
    return nullptr;
}

// Clips `target` to the visible region of `winRect` on its monitor, inset by 10 pt (Mac TargetClip.panel).
bool clipHighlightToFrontWindow(const RECT& target, REAL s, RECT& outClipped) {
    HWND fg = frontAppWindow();
    if (!fg) { outClipped = target; return true; }
    RECT winRect{};
    if (FAILED(DwmGetWindowAttribute(fg, DWMWA_EXTENDED_FRAME_BOUNDS, &winRect, sizeof(winRect)))) {
        if (!GetWindowRect(fg, &winRect)) { outClipped = target; return true; }
    }
    HMONITOR mon = MonitorFromWindow(fg, MONITOR_DEFAULTTONEAREST);
    MONITORINFO mi{sizeof(mi)};
    RECT region = winRect;
    if (mon && GetMonitorInfoW(mon, &mi)) {
        if (!IntersectRect(&region, &winRect, &mi.rcMonitor)) return false;
    }
    if (region.right - region.left <= 20 || region.bottom - region.top <= 20) return false;
    RECT overlap{};
    if (!IntersectRect(&overlap, &target, &region)) return false;
    const double targetArea = static_cast<double>(std::max<LONG>(0, target.right - target.left)) * std::max<LONG>(0, target.bottom - target.top);
    const double overlapArea = static_cast<double>(overlap.right - overlap.left) * (overlap.bottom - overlap.top);
    if (targetArea <= 0 || overlapArea < targetArea * 0.1) return false;
    const LONG inset = static_cast<LONG>(std::floor(10 * s + 0.5));
    RECT safe{region.left + inset, region.top + inset, region.right - inset, region.bottom - inset};
    if (safe.right <= safe.left || safe.bottom <= safe.top) return false;
    if (!IntersectRect(&outClipped, &target, &safe)) return false;
    return (outClipped.right - outClipped.left) >= static_cast<LONG>(4 * s) &&
           (outClipped.bottom - outClipped.top) >= static_cast<LONG>(4 * s);
}

void renderHighlight(UiEngine* e) {
    if (!e->highlightHwnd || !e->hlVisible) return;
    const REAL s = dpiForWindow(e->highlightHwnd) / 96.0f;
    const RECT raw{
        static_cast<LONG>(std::floor(e->hlX)),
        static_cast<LONG>(std::floor(e->hlY)),
        static_cast<LONG>(std::ceil(e->hlX + e->hlW)),
        static_cast<LONG>(std::ceil(e->hlY + e->hlH))
    };
    RECT clipped{};
    if (!clipHighlightToFrontWindow(raw, s, clipped)) {
        ShowWindow(e->highlightHwnd, SW_HIDE);
        return;
    }
    const int pad = static_cast<int>(std::ceil(8 * s));
    int w = static_cast<int>(clipped.right - clipped.left) + pad * 2;
    int h = static_cast<int>(clipped.bottom - clipped.top) + pad * 2;
    if (w < 4 || h < 4) return;
    int x = static_cast<int>(clipped.left) - pad;
    int y = static_cast<int>(clipped.top) - pad;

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
    double angle = e->ptrAngle;
    double drop = 0;
    if (e->ptrMode == 2 && t < 0.1) {
        drop = e->ptrLandingFrom * (1 - dobra::ease(t / 0.1));
    }
    if (e->ptrMode == 1 && e->ptrSettled) {
        const double phase = std::fmod(t, 4.0);
        const double floatProgress = phase < 2 ? phase / 2 : (4 - phase) / 2;
        drop = -2 * dobra::ease(floatProgress);
    }
    if (e->ptrMode == 2 && t < 0.2) {
        const double grown = dobra::ease(t / 0.2);
        const REAL radius = static_cast<REAL>(24 * s * (0.2 + 0.8 * grown));
        Pen ring(dobra::rgb(0x29abff, 1 - grown), 2 * s);
        g.DrawEllipse(&ring, at.X - radius, at.Y - radius, radius * 2, radius * 2);
    } else if (e->ptrMode == 2) {
        KillTimer(e->pointerHwnd, IDT_POINTER_PULSE);
    }
    const GraphicsState arrowState = g.Save();
    g.TranslateTransform(0, static_cast<REAL>(drop * s));
    dobra::arrow(g, at, s, static_cast<REAL>(angle * 180 / 3.14159265358979));
    g.Restore(arrowState);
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
    int headerH = 0, ribbonY = 0;
    int editH = 0;
    bool needsScroll = false;
    bool wrappedStatus = false;
    RECT titleRect{}, shortcutRect{};
    RECT field{}, edit{}, talkHint{};
    RECT btnVoice{}, btnClose{}, btnSend{};
};

InvocationLayout computeInvocationLayout(UiEngine* e, HWND hwnd) {
    InvocationLayout L;
    const REAL s = S(hwnd, 1.0f);
    L.w = S(hwnd, 420);

    // Header: default 60 pt, or taller when status/question wraps up to 4 lines (A27).
    const int titleLeft = S(hwnd, 54);
    const int voiceLeft = S(hwnd, 420 - 14 - 28 - 10 - 88);
    const int titleW = voiceLeft - S(hwnd, 60);
    L.headerH = S(hwnd, 60);
    L.titleRect = {titleLeft, S(hwnd, 11), titleLeft + titleW, S(hwnd, 32)};
    L.shortcutRect = {titleLeft, S(hwnd, 31), titleLeft + titleW, S(hwnd, 48)};
    const bool liveHeader = e && e->invocationListening && e->liveWords.newest && !e->liveWords.words.empty();
    if (e && !liveHeader && !e->invocationStatusText.empty()) {
        LayeredSurface scratch;
        if (scratch.create(8, 8)) {
            Graphics g(scratch.memDC);
            PillFonts fonts(s);
            const std::wstring status = wideFromUtf8(e->invocationStatusText);
            StringFormat wrap;
            wrap.SetTrimming(StringTrimmingEllipsisCharacter);
            RectF bounds;
            g.MeasureString(status.c_str(), -1, &fonts.title,
                            RectF(0, 0, static_cast<REAL>(titleW), 10000), &wrap, &bounds);
            const REAL lineH = max(18.0f * s, fonts.title.GetHeight(&g));
            const REAL maxH = lineH * 4.0f + 2.0f * s;
            const REAL wrappedH = min(maxH, max(21.0f * s, std::ceil(bounds.Height)));
            if (wrappedH > 23.0f * s) {
                L.wrappedStatus = true;
                L.titleRect = {titleLeft, S(hwnd, 12), titleLeft + titleW, S(hwnd, 12) + static_cast<int>(std::ceil(wrappedH)) + S(hwnd, 2)};
                L.shortcutRect = {titleLeft, L.titleRect.bottom + S(hwnd, 2), titleLeft + titleW, L.titleRect.bottom + S(hwnd, 19)};
                L.headerH = max(S(hwnd, 60), L.shortcutRect.bottom + S(hwnd, 10));
            }
        }
    }
    const int headerMid = L.headerH / 2;
    L.ribbonY = headerMid - S(hwnd, 16);
    L.btnVoice = {voiceLeft, headerMid - S(hwnd, 16), voiceLeft + S(hwnd, 88), headerMid + S(hwnd, 16)};
    L.btnClose = {S(hwnd, 420 - 14 - 28), headerMid - S(hwnd, 14), S(hwnd, 420 - 14), headerMid + S(hwnd, 14)};

    // Multiline growing field: 26..112 pt (Mac InvocationPanel.swift:254 & 901) (A26).
    int linePx = S(hwnd, 21);
    int lines = 1;
    if (e && e->invocationEdit) {
        lines = max(1, static_cast<int>(SendMessageW(e->invocationEdit, EM_GETLINECOUNT, 0, 0)));
        if (HDC dc = GetDC(e->invocationEdit)) {
            HGDIOBJ old = e->invocationFont ? SelectObject(dc, e->invocationFont) : nullptr;
            TEXTMETRICW tm{};
            if (GetTextMetricsW(dc, &tm) && tm.tmHeight > 0) linePx = tm.tmHeight;
            if (old) SelectObject(dc, old);
            ReleaseDC(e->invocationEdit, dc);
        }
    }
    const int minEditH = S(hwnd, 26), maxEditH = S(hwnd, 112);
    const int rawEditH = lines <= 1 ? minEditH : max(minEditH, lines * linePx + S(hwnd, 4));
    L.needsScroll = rawEditH > maxEditH;
    L.editH = min(maxEditH, rawEditH);

    const int fieldH = L.editH + S(hwnd, 20);
    L.field = {S(hwnd, 14), L.headerH, S(hwnd, 14 + 392), L.headerH + fieldH};
    L.edit = {S(hwnd, 26), L.field.top + S(hwnd, 10), S(hwnd, 26 + 334), L.field.top + S(hwnd, 10) + L.editH};
    L.btnSend = {S(hwnd, 420 - 14 - 8 - 30), L.field.bottom - S(hwnd, 8 + 30), S(hwnd, 420 - 14 - 8), L.field.bottom - S(hwnd, 8)};

    // TalkHint line below field (A29): reserves space even when hidden by typing so the field never jumps. A bar that
    // listens already is being talked to.
    if (e && !e->invocationTalkHint.empty() && !e->invocationListening) {
        L.talkHint = {L.field.left + S(hwnd, 14), L.field.bottom + S(hwnd, 8),
                      L.field.right - S(hwnd, 14), L.field.bottom + S(hwnd, 24)};
        L.h = L.talkHint.bottom + S(hwnd, 12);
    } else {
        L.h = L.field.bottom + S(hwnd, 14);
    }
    return L;
}

LRESULT CALLBACK invocationBarProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam);
void showInvocationBar(UiEngine* e, int focusVoice);
void positionInvocationBar(HWND hwnd);

// Updates bar size and TalkHint visibility when text, status, or hint changes while the bar is visible.
void syncInvocationLayout(UiEngine* e) {
    if (!e || !e->invocationHwnd || !e->invocationShown) return;
    const InvocationLayout L = computeInvocationLayout(e, e->invocationHwnd);
    const bool hasText = e->invocationEdit && GetWindowTextLengthW(e->invocationEdit) > 0;
    const bool textToggled = hasText != e->invocationHadText;
    e->invocationHadText = hasText;
    if (L.h != e->invocationLastH) {
        positionInvocationBar(e->invocationHwnd);
        RedrawWindow(e->invocationHwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
    } else {
        if (e->invocationEdit) ShowScrollBar(e->invocationEdit, SB_VERT, L.needsScroll ? TRUE : FALSE);
        if (textToggled && !e->invocationTalkHint.empty()) {
            InvalidateRect(e->invocationHwnd, &L.talkHint, FALSE);
        }
    }
}

// What the invocation bar says right now, as its window title (for tests and screen readers).
void nameInvocationBar(UiEngine* e) {
    if (!e || !e->invocationHwnd) return;
    std::wstring label = L"Versailles";
    if (e->invocationListening && e->liveWords.newest && !e->liveWords.text.empty()) {
        label = e->liveWords.text;
    } else if (!e->invocationStatusText.empty()) {
        label = wideFromUtf8(e->invocationStatusText);
    }
    SetWindowTextW(e->invocationHwnd, label.c_str());
}

// The bar listens, or no longer does.
void setInvocationListening(UiEngine* e, bool listening) {
    e->invocationListening = listening;
    if (!listening) e->liveWords.clear();
    if (!e->invocationHwnd) return;
    if (listening) SetTimer(e->invocationHwnd, IDT_INVOCATION_VOICE, 33, nullptr);
    else KillTimer(e->invocationHwnd, IDT_INVOCATION_VOICE);
    nameInvocationBar(e);
    syncInvocationLayout(e);
    RedrawWindow(e->invocationHwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
}

// Whether there is something in the field and whether it has the keyboard: how long an empty bar stays depends on both.
void tellField(UiEngine* e, bool hasKeyboard, bool typed) {
    if (!e->invocationShown) return;
    std::wstring words(static_cast<size_t>(GetWindowTextLengthW(e->invocationEdit)) + 1, L'\0');
    words.resize(static_cast<size_t>(GetWindowTextW(e->invocationEdit, words.data(), static_cast<int>(words.size()))));
    const bool written = words.find_first_not_of(L" \t\r\n") != std::wstring::npos;
    fireAction(e, 24, written ? "written" : !hasKeyboard ? "left" : typed && !words.empty() ? "touched" : "blank");
}

// The person types, or is done with the bar: it hears nothing more.
void stopInvocationListening(UiEngine* e) {
    if (!e->invocationListening) return;
    setInvocationListening(e, false);
    fireAction(e, 13, "");
}

// The request was sent: "Pensando" starts from the size of the bar, in its place, before the session has anything to show.
void thinkInPlace(UiEngine* e) {
    if (e->pillOnScreen && !e->pillMotion.closing) return;
    stopWaiting(e);
    hideMicrophone(e);
    e->pillState = 2;
    e->pillTitle.clear();
    e->pillDetail.clear();
    e->pillMotion = dobra::Motion::resting(dobra::seconds(), 420, dobra::kCapsule);
    e->pillOnScreen = true;
    e->pillDrawnState = -1;
    showPill(e);
}

// What was typed goes, whole, only while the bar is visible on screen.
void submitInvocation(UiEngine* e) {
    if (!e || !e->invocationShown || !e->invocationHwnd || !IsWindowVisible(e->invocationHwnd)) return;
    std::wstring raw(static_cast<size_t>(GetWindowTextLengthW(e->invocationEdit)) + 1, L'\0');
    raw.resize(static_cast<size_t>(GetWindowTextW(e->invocationEdit, raw.data(), static_cast<int>(raw.size()))));
    std::wstring words;
    words.reserve(raw.size());
    for (size_t i = 0; i < raw.size(); ++i) {
        if (raw[i] == L'\r' && i + 1 < raw.size() && raw[i + 1] == L'\n') continue;
        words += raw[i];
    }
    stopInvocationListening(e);
    const bool asks = words.find_first_not_of(L" \t\r\n") != std::wstring::npos;
    if (asks) thinkInPlace(e);
    // Hidden first: the request must find the person's app in front, not this bar.
    hideInvocationBar(e);
    if (asks) fireAction(e, 5, utf8FromWide(words).c_str());
}

// Esc, the button and the shortcut that opened it: nothing is asked for.
void closeInvocation(UiEngine* e) {
    stopInvocationListening(e);
    fireAction(e, 12, "");
    hideInvocationBar(e);
}

// Normalizes pasted line breaks to CRLF for the multiline EDIT control.
std::wstring clipboardLines() {
    std::wstring lines;
    if (const HANDLE copied = GetClipboardData(CF_UNICODETEXT)) {
        if (const auto* text = static_cast<const wchar_t*>(GlobalLock(copied))) {
            for (size_t i = 0, end = GlobalSize(copied) / sizeof(wchar_t); i < end && text[i]; ++i) {
                if (text[i] == L'\r') {
                    lines += L"\r\n";
                    if (i + 1 < end && text[i + 1] == L'\n') ++i;
                } else if (text[i] == L'\n') {
                    lines += L"\r\n";
                } else {
                    lines += text[i];
                }
            }
            GlobalUnlock(copied);
        }
    }
    return lines;
}

// DobraPalette.promptText over the field, as one color: GDI has no see-through ink.
COLORREF promptColor(COLORREF field) {
    if (liquid::paper()) return RGB(0x35, 0x48, 0x66);
    if (dobra::inks().light) return RGB(0x1f, 0x2f, 0x49);
    const double ink = liquid::navy() ? 0.76 : 0.9;
    const auto part = [&](int under) { return static_cast<BYTE>(under + (255 - under) * ink + 0.5); };
    return RGB(part(GetRValue(field)), part(GetGValue(field)), part(GetBValue(field)));
}

// ---------------------------------------------------------------------------
// The `@` list under the bar (AppMentionListView): a header and rows of 36 points, as wide as the bar. What it offers
// and what was tagged are decided in Swift; here it is drawn, and the keys and the pointer are told.
// ---------------------------------------------------------------------------

std::wstring fieldText(HWND edit) {
    std::wstring text(static_cast<size_t>(GetWindowTextLengthW(edit)) + 1, L'\0');
    text.resize(static_cast<size_t>(GetWindowTextW(edit, text.data(), static_cast<int>(text.size()))));
    return text;
}

// Only with an `@` in the field, or a list or a tag to take down.
void tellMentionField(UiEngine* e) {
    if (!e->invocationEdit || !e->invocationShown) return;
    const std::wstring text = fieldText(e->invocationEdit);
    if (text.find(L'@') == std::wstring::npos && !e->mentionOpen && e->mentionTags.empty()) return;
    DWORD start = 0, end = 0;
    SendMessageW(e->invocationEdit, EM_GETSEL, reinterpret_cast<WPARAM>(&start), reinterpret_cast<LPARAM>(&end));
    fireAction(e, 25, utf8FromWide(std::to_wstring(end) + L"\t" + text).c_str());
}

// One per line.
std::vector<std::wstring> linesOf(const std::wstring& text) {
    std::vector<std::wstring> lines;
    for (size_t from = 0; from < text.size();) {
        const size_t end = min(text.find(L'\n', from), text.size());
        lines.push_back(text.substr(from, end - from));
        from = end + 1;
    }
    return lines;
}

void hideMentions(UiEngine* e) {
    e->mentionOpen = false;
    e->mentionRows.clear();
    if (e->mentionHwnd) ShowWindow(e->mentionHwnd, SW_HIDE);
}

// The icon the shell shows for a program or for an app of the Store.
std::unique_ptr<Bitmap> appIcon(const std::wstring& path, int size) {
    std::unique_ptr<Bitmap> icon;
    const HRESULT started = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    IShellItemImageFactory* factory = nullptr;
    HBITMAP shown = nullptr;
    if (SUCCEEDED(SHCreateItemFromParsingName(path.c_str(), nullptr, IID_PPV_ARGS(&factory)))) {
        factory->GetImage(SIZE{size, size}, SIIGBF_ICONONLY | SIIGBF_BIGGERSIZEOK, &shown);
        factory->Release();
    }
    BITMAP bitmap{};
    if (shown && GetObjectW(shown, sizeof(bitmap), &bitmap) && bitmap.bmWidth > 0 && bitmap.bmHeight > 0) {
        const int width = bitmap.bmWidth, height = bitmap.bmHeight;
        BITMAPINFO info{};
        info.bmiHeader = {sizeof(BITMAPINFOHEADER), width, -height, 1, 32, BI_RGB, 0, 0, 0, 0, 0};
        std::vector<uint32_t> pixels(static_cast<size_t>(width) * height);
        HDC screen = GetDC(nullptr);
        if (GetDIBits(screen, shown, 0, height, pixels.data(), &info, DIB_RGB_COLORS)) {
            // An icon with no transparency of its own comes with none at all.
            bool transparent = false;
            for (uint32_t pixel : pixels) transparent = transparent || (pixel >> 24) != 0;
            if (!transparent) for (uint32_t& pixel : pixels) pixel |= 0xff000000u;
            icon = std::make_unique<Bitmap>(width, height, PixelFormat32bppPARGB);
            BitmapData data{};
            const Rect all(0, 0, width, height);
            if (icon->LockBits(&all, ImageLockModeWrite, PixelFormat32bppPARGB, &data) == Ok) {
                for (int y = 0; y < height; ++y) {
                    memcpy(static_cast<BYTE*>(data.Scan0) + static_cast<size_t>(y) * data.Stride, pixels.data() + static_cast<size_t>(y) * width,
                           static_cast<size_t>(width) * 4);
                }
                icon->UnlockBits(&data);
            }
        }
        ReleaseDC(nullptr, screen);
    }
    if (shown) DeleteObject(shown);
    if (SUCCEEDED(started)) CoUninitialize();
    return icon;
}

struct MentionLayout { int width, height, header, row, gap, side, margin; };

MentionLayout mentionLayout(UiEngine* e, int width) {
    const REAL s = dpiForWindow(e->invocationHwnd) / 96.0f;
    MentionLayout L{width, 0, static_cast<int>(28 * s), static_cast<int>(36 * s), static_cast<int>(2 * s), static_cast<int>(6 * s),
                    static_cast<int>(30 * s)};
    L.height = L.header + max(1, static_cast<int>(e->mentionRows.size())) * (L.row + L.gap) + L.side;
    return L;
}

// Which row is at a point of the window, shadow included; -1 for none.
int mentionRowAt(UiEngine* e, LPARAM point) {
    RECT area{};
    GetWindowRect(e->mentionHwnd, &area);
    const REAL s = dpiForWindow(e->invocationHwnd) / 96.0f;
    const MentionLayout L = mentionLayout(e, area.right - area.left - 2 * static_cast<int>(30 * s));
    const int x = GET_X_LPARAM(point) - L.margin - L.side, y = GET_Y_LPARAM(point) - L.margin - L.header;
    if (x < 0 || x >= L.width - 2 * L.side || y < 0) return -1;
    const int row = y / (L.row + L.gap);
    return row < static_cast<int>(e->mentionRows.size()) ? row : -1;
}

void renderMentions(UiEngine* e) {
    if (!e->mentionHwnd || !e->mentionOpen || !e->invocationShown) return;
    const REAL s = dpiForWindow(e->invocationHwnd) / 96.0f;
    RECT bar{};
    GetWindowRect(e->invocationHwnd, &bar);
    const MentionLayout L = mentionLayout(e, bar.right - bar.left);
    LayeredSurface surface;
    if (!surface.create(L.width + L.margin * 2, L.height + L.margin * 2)) return;
    const RECT work = activeMonitorWorkArea(e->invocationHwnd);
    const int x = bar.left;
    int y = bar.bottom + static_cast<int>(8 * s);
    if (y + L.height > work.bottom) y = bar.top - static_cast<int>(8 * s) - L.height;

    Graphics g(surface.memDC);
    g.SetSmoothingMode(SmoothingModeAntiAlias);
    g.SetTextRenderingHint(TextRenderingHintAntiAlias);
    g.SetInterpolationMode(InterpolationModeHighQualityBicubic);
    const RectF card(static_cast<REAL>(L.margin), static_cast<REAL>(L.margin), static_cast<REAL>(L.width), static_cast<REAL>(L.height));
    e->mentionGlass.draw(g, x - L.margin, y - L.margin, surface.width, surface.height, card, 20 * s, s);

    const bool contrast = liquid::highContrast();
    const dobra::Inks inks = dobra::inks();
    const COLORREF prompt = contrast ? GetSysColor(COLOR_WINDOWTEXT) : promptColor(e->invocationField);
    const SolidBrush text(dobra::rgb(inks.text)), accent(dobra::rgb(inks.accent)), quiet(colorFromRgb(prompt));
    const FontFamily strong(pickFamily(L"Segoe UI Variable Text Semibold", L"Segoe UI Semibold")),
        plain(pickFamily(L"Segoe UI Variable Text", L"Segoe UI"));
    const Font headerFont(&strong, 11 * s, FontStyleRegular, UnitPixel), nameFont(&plain, 14 * s, FontStyleRegular, UnitPixel),
        markedFont(&strong, 14 * s, FontStyleRegular, UnitPixel);
    StringFormat line;
    line.SetFormatFlags(StringFormatFlagsNoWrap);
    line.SetTrimming(StringTrimmingEllipsisCharacter);
    line.SetLineAlignment(StringAlignmentCenter);

    g.DrawString(L"@", -1, &headerFont, RectF(card.X + 16 * s, card.Y + 6 * s, 16 * s, 20 * s), &line, &accent);
    g.DrawString(say(L"Aplicativos", L"Applications"), -1, &headerFont,
                 RectF(card.X + 31 * s, card.Y + 6 * s, card.Width - 40 * s, 20 * s), &line, &quiet);
    std::wstring named = say(L"Aplicativos sugeridos", L"Suggested applications");
    if (e->mentionRows.empty()) {
        const std::wstring none = say(L"Nenhum aplicativo encontrado", L"No apps found");
        const RectF row(card.X + L.side, card.Y + L.header, card.Width - 2 * L.side, static_cast<REAL>(L.row));
        Pen glass(colorFromRgb(prompt), 1.6f * s);
        glass.SetStartCap(LineCapRound);
        glass.SetEndCap(LineCapRound);
        g.DrawEllipse(&glass, row.X + 11 * s, row.Y + 11 * s, 10 * s, 10 * s);
        g.DrawLine(&glass, row.X + 20 * s, row.Y + 20 * s, row.X + 24 * s, row.Y + 24 * s);
        g.DrawString(none.c_str(), -1, &nameFont, RectF(row.X + 32 * s, row.Y, row.Width - 40 * s, row.Height), &line, &quiet);
        named += L": " + none;
    }
    for (size_t i = 0; i < e->mentionRows.size(); ++i) {
        const auto& [name, path] = e->mentionRows[i];
        const bool marked = static_cast<int>(i) == e->mentionSelected;
        const RectF row(card.X + L.side, card.Y + L.header + static_cast<REAL>(i) * (L.row + L.gap), card.Width - 2 * L.side,
                        static_cast<REAL>(L.row));
        if (marked) {
            GraphicsPath shape;
            roundRectPath(shape, row, 11 * s);
            const SolidBrush fill(contrast ? colorFromRgb(GetSysColor(COLOR_HIGHLIGHT))
                                  : inks.light ? dobra::rgb(0x1355b8, 0.13) : dobra::rgb(dobra::kAction, 0.19));
            g.FillPath(&fill, &shape);
            if (!contrast) {
                const Pen edge(inks.light ? dobra::rgb(0x1355b8, 0.28) : dobra::rgb(dobra::kAction, 0.38), s);
                g.DrawPath(&edge, &shape);
            }
        }
        const SolidBrush ink(contrast && marked ? colorFromRgb(GetSysColor(COLOR_HIGHLIGHTTEXT)) : dobra::rgb(inks.text));
        auto& icon = e->mentionIcons[path];
        if (!icon) icon = appIcon(path, static_cast<int>(22 * s));
        if (icon) g.DrawImage(icon.get(), RectF(row.X + 10 * s, row.Y + 7 * s, 22 * s, 22 * s));
        g.DrawString(name.c_str(), -1, marked ? &markedFont : &nameFont, RectF(row.X + 42 * s, row.Y, row.Width - 72 * s, row.Height), &line, &ink);
        if (marked) {
            g.DrawString(L"\u21b5", -1, &headerFont, RectF(row.GetRight() - 26 * s, row.Y, 20 * s, row.Height), &line,
                         contrast ? &ink : &quiet);
        }
        named += (i == 0 ? L": " : L", ") + name;
    }
    SetWindowTextW(e->mentionHwnd, named.c_str());
    presentLayered(e->mentionHwnd, surface, x - L.margin, y - L.margin);
    SetWindowPos(e->mentionHwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE | SWP_SHOWWINDOW);
}

LRESULT CALLBACK mentionProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    UiEngine* e = g_engine;
    switch (msg) {
    case WM_MOUSEACTIVATE:
        return MA_NOACTIVATE;
    case WM_SETCURSOR:
        SetCursor(LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_HAND)));
        return TRUE;
    case WM_MOUSEMOVE: {
        const int row = e && e->mentionOpen ? mentionRowAt(e, lParam) : -1;
        if (row >= 0 && row != e->mentionSelected) fireAction(e, 26, ("mark\t" + std::to_string(row)).c_str());
        return 0;
    }
    case WM_LBUTTONDOWN: {
        const int row = e && e->mentionOpen ? mentionRowAt(e, lParam) : -1;
        if (row >= 0) fireAction(e, 26, ("take\t" + std::to_string(row)).c_str());
        return 0;
    }
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

// A tag is one thing, as the pill of the Mac's field: erased whole.
bool eraseTag(UiEngine* e, HWND edit, bool backwards) {
    DWORD start = 0, end = 0;
    SendMessageW(edit, EM_GETSEL, reinterpret_cast<WPARAM>(&start), reinterpret_cast<LPARAM>(&end));
    if (start != end) return false;
    const std::wstring text = fieldText(edit);
    for (const std::wstring& tag : e->mentionTags) {
        if (backwards ? (end >= tag.size() && text.compare(end - tag.size(), tag.size(), tag) == 0)
                      : (end + tag.size() <= text.size() && text.compare(end, tag.size(), tag) == 0)) {
            const DWORD from = backwards ? end - static_cast<DWORD>(tag.size()) : end;
            SendMessageW(edit, EM_SETSEL, from, from + tag.size());
            SendMessageW(edit, EM_REPLACESEL, TRUE, reinterpret_cast<LPARAM>(L""));
            return true;
        }
    }
    return false;
}

// The tags marked in the field, over its own text: the pill of the Mac's field, in plain text.
void paintTags(UiEngine* e, HWND edit) {
    const std::wstring text = fieldText(edit);
    HDC hdc = GetDC(edit);
    const HGDIOBJ oldFont = SelectObject(hdc, reinterpret_cast<HFONT>(SendMessageW(edit, WM_GETFONT, 0, 0)));
    {
        Graphics g(hdc);
        g.SetSmoothingMode(SmoothingModeAntiAlias);
        const REAL s = dpiForWindow(edit) / 96.0f;
        const bool light = dobra::inks().light;
        const SolidBrush fill(light ? dobra::rgb(0x1355b8, 0.16) : dobra::rgb(dobra::kAction, 0.24));
        const Pen edge(light ? dobra::rgb(0x1355b8, 0.45) : dobra::rgb(dobra::kAction, 0.55), s);
        size_t from = 0;
        for (const std::wstring& tag : e->mentionTags) {
            const size_t at = text.find(tag, from);
            if (at == std::wstring::npos) continue;
            from = at + tag.size();
            std::map<int, RECT> lines;
            for (size_t i = at; i < from; ++i) {
                const LRESULT point = SendMessageW(edit, EM_POSFROMCHAR, i, 0);
                SIZE size{};
                if (point == -1 || !GetTextExtentPoint32W(hdc, &text[i], 1, &size)) continue;
                const int x = static_cast<short>(LOWORD(point)), y = static_cast<short>(HIWORD(point));
                const RECT box{x, y, x + size.cx, y + size.cy};
                auto [found, fresh] = lines.try_emplace(y, box);
                if (!fresh) UnionRect(&found->second, &found->second, &box);
            }
            for (const auto& [y, box] : lines) {
                GraphicsPath shape;
                roundRectPath(shape, RectF(static_cast<REAL>(box.left) - s, static_cast<REAL>(box.top),
                                           static_cast<REAL>(box.right - box.left) + 2 * s, static_cast<REAL>(box.bottom - box.top) - s), 5 * s);
                g.FillPath(&fill, &shape);
                g.DrawPath(&edge, &shape);
            }
        }
    }
    SelectObject(hdc, oldFont);
    ReleaseDC(edit, hdc);
}

LRESULT CALLBACK invocationEditSubclassProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR refData) {
    UiEngine* e = reinterpret_cast<UiEngine*>(refData);
    // With the `@` list open the keys are its own, as on the Mac.
    if (msg == WM_KEYDOWN && e && e->mentionOpen) {
        const bool none = e->mentionRows.empty();
        const char* key = wParam == VK_UP ? "up" : wParam == VK_DOWN ? "down" : wParam == VK_ESCAPE ? "dismiss"
            : wParam == VK_RETURN ? (none ? "dismiss" : "take") : wParam == VK_TAB ? (none ? "" : "take") : nullptr;
        if (key) {
            if (*key) fireAction(e, 26, key);
            return 0;
        }
    }
    if (msg == WM_CHAR && wParam == VK_TAB && e && e->mentionOpen) return 0;
    if (e && !e->mentionTags.empty()) {
        if (msg == WM_CHAR && wParam == VK_BACK && eraseTag(e, hwnd, true)) return 0;
        if (msg == WM_KEYDOWN && wParam == VK_DELETE && eraseTag(e, hwnd, false)) return 0;
        if (msg == WM_PAINT && GetWindowTextLengthW(hwnd) > 0) {
            const LRESULT result = DefSubclassProc(hwnd, msg, wParam, lParam);
            paintTags(e, hwnd);
            return result;
        }
    }
    // The caret moved by itself: another `@`, or none, may be before it now.
    if (e && (msg == WM_LBUTTONUP || (msg == WM_KEYUP && (wParam == VK_LEFT || wParam == VK_RIGHT || wParam == VK_HOME || wParam == VK_END
                                                          || (!e->mentionOpen && (wParam == VK_UP || wParam == VK_DOWN)))))) {
        const LRESULT result = DefSubclassProc(hwnd, msg, wParam, lParam);
        tellMentionField(e);
        return result;
    }
    if (msg == WM_KEYDOWN && e) {
        if (wParam == VK_RETURN) {
            if ((GetKeyState(VK_SHIFT) & 0x8000) != 0) {
                // Shift+Enter inserts a newline without submitting (Mac InvocationPanel.swift:891).
                SendMessageW(hwnd, EM_REPLACESEL, TRUE, reinterpret_cast<LPARAM>(L"\r\n"));
                return 0;
            }
            if (e->invocationShown && IsWindowVisible(e->invocationHwnd) && GetFocus() == hwnd) submitInvocation(e);
            return 0;
        }
        if (wParam == VK_ESCAPE) {
            if (e->invocationShown && IsWindowVisible(e->invocationHwnd)) closeInvocation(e);
            return 0;
        }
    }
    if (msg == WM_PASTE && OpenClipboard(hwnd)) {
        const std::wstring lines = clipboardLines();
        CloseClipboard();
        SendMessageW(hwnd, EM_REPLACESEL, TRUE, reinterpret_cast<LPARAM>(lines.c_str()));
        return 0;
    }
    if (msg == WM_SETTEXT && e) {
        const LRESULT result = DefSubclassProc(hwnd, msg, wParam, lParam);
        if (e->invocationShown) syncInvocationLayout(e);
        return result;
    }
    if (msg == WM_CHAR && (wParam == VK_RETURN || wParam == L'\n' || wParam == VK_ESCAPE)) return 0; // no beep
    if (msg == WM_PAINT && GetWindowTextLengthW(hwnd) == 0) {
        const LRESULT result = DefSubclassProc(hwnd, msg, wParam, lParam);
        HDC hdc = GetDC(hwnd);
        HGDIOBJ oldFont = SelectObject(hdc, reinterpret_cast<HFONT>(SendMessageW(hwnd, WM_GETFONT, 0, 0)));
        SetBkMode(hdc, TRANSPARENT);
        SetTextColor(hdc, liquid::highContrast() ? GetSysColor(COLOR_GRAYTEXT) : promptColor(e->invocationField));
        const wchar_t* hint = say(L"Digite aqui\u2026", L"Type here\u2026");
        TextOutW(hdc, S(hwnd, 3), S(hwnd, 1), hint, lstrlenW(hint));
        SelectObject(hdc, oldFont);
        ReleaseDC(hwnd, hdc);
        return result;
    }
    return DefSubclassProc(hwnd, msg, wParam, lParam);
}

void positionInvocationBar(HWND hwnd) {
    UiEngine* e = g_engine;
    InvocationLayout L = computeInvocationLayout(e, hwnd);
    RECT workArea = activeMonitorWorkArea(hwnd);
    int x = workArea.left + (workArea.right - workArea.left - L.w) / 2;
    // The pill's place, or under it while it is there.
    int y = workArea.top + S(hwnd, 18);
    if (e && e->pillVisible.load()) {
        std::lock_guard<std::mutex> lock(e->pillRectMutex);
        y = e->pillScreenRect.bottom + S(hwnd, 10);
    }
    // A window with an edit cannot be translucent: this one ends inside the glass drawn behind it, which has the edge and the
    // shadow. Capture a tall backdrop once before showing so vertical growth (A26/A27/A29) never hides the bar or drops focus.
    const bool freshCapture = e && !IsWindowVisible(hwnd);
    const bool heightChanged = e && L.h != e->invocationLastH;
    if (e && (freshCapture || heightChanged)) {
        const REAL s = S(hwnd, 1.0f);
        const int margin = S(hwnd, 30);
        if (freshCapture) {
            const int capH = max(L.h, S(hwnd, 360));
            if (!liquid::highContrast() && liquid::transparency()) {
                e->invocationBackdrop.refresh(x - margin, y - margin, L.w + margin * 2, capH + margin * 2, 0);
            } else {
                e->invocationBackdrop.width = L.w + margin * 2;
                e->invocationBackdrop.height = capH + margin * 2;
                e->invocationBackdrop.pixels.assign(static_cast<size_t>(e->invocationBackdrop.width) * e->invocationBackdrop.height, 0);
            }
        }
        LayeredSurface surface;
        if (e->invocationGlass && surface.create(L.w + margin * 2, L.h + margin * 2)) {
            Graphics g(surface.memDC);
            e->invocationBehind.drawFromBackdrop(g, e->invocationBackdrop, surface.width, surface.height,
                                                 RectF(static_cast<REAL>(margin), static_cast<REAL>(margin), static_cast<REAL>(L.w), static_cast<REAL>(L.h)),
                                                 28 * s, s);
            presentLayered(e->invocationGlass, surface, x - margin, y - margin);
            if (freshCapture) {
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
                    return static_cast<BYTE>((count > 0 ? sum[i] / count : 0) * (1 - fill) + (inks.text >> (16 - 8 * i) & 255) * fill + 0.5);
                };
                e->invocationField = liquid::highContrast() ? GetSysColor(COLOR_WINDOW) : RGB(part(0), part(1), part(2));
            }
        }
        e->invocationLastH = L.h;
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
        if (e->invocationEdit) ShowScrollBar(e->invocationEdit, SB_VERT, L.needsScroll ? TRUE : FALSE);
        place(GetDlgItem(hwnd, ID_INV_VOICE), L.btnVoice);
        place(GetDlgItem(hwnd, ID_INV_CLOSE), L.btnClose);
        place(GetDlgItem(hwnd, ID_INV_SEND), L.btnSend);
        renderMentions(e); // under the bar, wherever it now is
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
        e->invocationHadText = false;
        SetWindowTextW(e->invocationEdit, L"");
        const int state = e->pillState;
        e->invocationHears = focusVoice && (!e->pillVisible.load() || state <= 1 || state >= 6 || e->answerComplete);
        if (e->invocationHears) {
            // It takes the pill's place.
            e->invocationStatusText.clear();
            e->liveWords.clear();
            e->liveWords.noticedAt = 0;
            dropPill(e);
            hideMicrophone(e);
        }
        setInvocationListening(e, e->invocationHears);
        positionInvocationBar(e->invocationHwnd);
        ShowWindow(e->invocationHwnd, SW_SHOW);
        e->invocationShown = true;
        fireAction(e, 14, "");
    }
    ui::activate(e->invocationHwnd);
    SetFocus(e->invocationEdit);
    tellField(e, GetFocus() == e->invocationEdit, false);
}

void hideInvocationBar(UiEngine* e) {
    hideMentions(e);
    e->mentionTags.clear();
    e->mentionIcons.clear();
    if (e->invocationHwnd) {
        giveFocusBack(e);
        ShowWindow(e->invocationHwnd, SW_HIDE);
        if (e->invocationGlass) ShowWindow(e->invocationGlass, SW_HIDE);
    }
    if (e->invocationShown) fireAction(e, 24, "gone");
    e->invocationShown = e->invocationHears = false;
    e->invocationSendPressed = e->invocationSendArmed = e->invocationHadText = false;
    e->invocationLastH = 0;
    setInvocationListening(e, false);
}

// What is behind the bar's children: the glass, the mark, the title, the field and the talk hint.
void drawInvocation(UiEngine* e, HWND hwnd, Graphics& g) {
    const InvocationLayout L = computeInvocationLayout(e, hwnd);
    const REAL s = S(hwnd, 1.0f);
    const int margin = S(hwnd, 30);
    if (!e->invocationBehind.pixels.empty() && e->invocationBehind.behind.width == L.w + margin * 2 && e->invocationBehind.behind.height == L.h + margin * 2) {
        Bitmap glass(L.w + margin * 2, L.h + margin * 2, (L.w + margin * 2) * 4, PixelFormat32bppPARGB,
                     reinterpret_cast<BYTE*>(e->invocationBehind.pixels.data()));
        g.DrawImage(&glass, 0, 0, margin, margin, L.w, L.h, UnitPixel);
    }
    dobra::ribbon(g, 14 * s, static_cast<REAL>(L.ribbonY), 32 * s);

    PillFonts fonts(s);
    const dobra::Inks inks = dobra::inks();
    SolidBrush primary(dobra::rgb(inks.text)), secondary(dobra::rgb(inks.detail));
    StringFormat line;
    line.SetFormatFlags(StringFormatFlagsNoWrap);
    line.SetTrimming(StringTrimmingEllipsisCharacter);
    line.SetLineAlignment(StringAlignmentCenter);
    if (e->invocationListening && e->liveWords.newest && !e->liveWords.words.empty()) {
        drawLiveWords(g, e->liveWords, RectF(58 * s, static_cast<REAL>(L.ribbonY + 2 * s), max(40.0f * s, L.btnVoice.left - 66 * s), 28 * s), s, dobra::seconds());
    } else {
        const std::wstring title = !e->invocationStatusText.empty() ? wideFromUtf8(e->invocationStatusText)
            : e->invocationListening ? say(L"Ouvindo. Fale ou digite.", L"Listening. Speak or type.")
            : say(L"Pronto. Fale ou digite.", L"Ready. Speak or type.");
        const RectF titleBox(static_cast<REAL>(L.titleRect.left), static_cast<REAL>(L.titleRect.top),
                             static_cast<REAL>(L.titleRect.right - L.titleRect.left), static_cast<REAL>(L.titleRect.bottom - L.titleRect.top));
        if (L.wrappedStatus) {
            StringFormat wrap;
            wrap.SetTrimming(StringTrimmingEllipsisCharacter);
            g.DrawString(title.c_str(), -1, &fonts.title, titleBox, &wrap, &primary);
        } else {
            g.DrawString(title.c_str(), -1, &fonts.title, titleBox, &line, &primary);
        }
        const RectF shortcutBox(static_cast<REAL>(L.shortcutRect.left), static_cast<REAL>(L.shortcutRect.top),
                                static_cast<REAL>(L.shortcutRect.right - L.shortcutRect.left), static_cast<REAL>(L.shortcutRect.bottom - L.shortcutRect.top));
        g.DrawString(keys::name().c_str(), -1, &fonts.hint, shortcutBox, &line, &secondary);
    }

    GraphicsPath field;
    roundRectPath(field, RectF(L.field.left + s / 2, L.field.top + s / 2, L.field.right - L.field.left - s, L.field.bottom - L.field.top - s), 14 * s);
    SolidBrush fill(colorFromRgb(e->invocationField));
    g.FillPath(&fill, &field);
    Pen border(liquid::highContrast() ? colorFromRgb(GetSysColor(COLOR_WINDOWTEXT))
                                      : (inks.light ? dobra::rgb(0x1355b8, 0.45) : dobra::rgb(dobra::kAction, 0.65)),
               liquid::highContrast() ? 1.5f * s : s);
    g.DrawPath(&border, &field);

    // TalkHint line below the field (A29): shown only when empty, while keeping layout space constant.
    if (!e->invocationTalkHint.empty() && !e->invocationListening && e->invocationEdit && GetWindowTextLengthW(e->invocationEdit) == 0) {
        const std::wstring hint = wideFromUtf8(e->invocationTalkHint);
        const Color hintColor = liquid::highContrast() ? colorFromRgb(GetSysColor(COLOR_WINDOWTEXT))
            : colorFromRgb(promptColor(e->invocationField));
        SolidBrush hintBrush(hintColor);
        const RectF hintBox(static_cast<REAL>(L.talkHint.left), static_cast<REAL>(L.talkHint.top),
                            static_cast<REAL>(L.talkHint.right - L.talkHint.left), static_cast<REAL>(L.talkHint.bottom - L.talkHint.top));
        g.DrawString(hint.c_str(), -1, &fonts.hint, hintBox, &line, &hintBrush);
    }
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

    InvocationLayout L = computeInvocationLayout(e, nullptr);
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

    // Borderless multiline edit over the painted input area (A26).
    e->invocationEdit = CreateWindowExW(0, L"EDIT", L"",
                                        WS_CHILD | WS_VISIBLE | ES_MULTILINE | ES_AUTOVSCROLL | ES_WANTRETURN | WS_VSCROLL,
                                        L.edit.left, L.edit.top,
                                        L.edit.right - L.edit.left, L.edit.bottom - L.edit.top,
                                        e->invocationHwnd, reinterpret_cast<HMENU>(ID_INV_EDIT), wc.hInstance, nullptr);
    SendMessageW(e->invocationEdit, WM_SETFONT, reinterpret_cast<WPARAM>(editFont), TRUE);
    SendMessageW(e->invocationEdit, EM_SETLIMITTEXT, 0, 0);
    ShowScrollBar(e->invocationEdit, SB_VERT, FALSE);

    const auto button = [&](const wchar_t* name, int id, const RECT& r, int variant) {
        createBarButton(e->invocationHwnd, name, id, r.left, r.top, r.right - r.left, r.bottom - r.top, variant, editFont, wc.hInstance);
    };
    button(say(L"Enviar", L"Send"), ID_INV_SEND, L.btnSend, kBtnGlassSend);
    button(say(L"Falar", L"Speak"), ID_INV_VOICE, L.btnVoice, kBtnGlassMic);
    button(say(L"Fechar", L"Close"), ID_INV_CLOSE, L.btnClose, kBtnGlassClose);
    versailles_win_bar_keys_install(reinterpret_cast<uintptr_t>(e->invocationHwnd));
    // Installed above bar_keys so `@` mention suggestions keep priority on Tab.
    SetWindowSubclass(e->invocationEdit, invocationEditSubclassProc, 1, reinterpret_cast<DWORD_PTR>(e));
}

LRESULT CALLBACK invocationBarProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    UiEngine* eng = reinterpret_cast<UiEngine*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (msg == WM_DPICHANGED && eng) {
        eng->invocationDpi = HIWORD(wParam);
        HFONT nextFont = makeFont(hwnd, 16, FW_NORMAL);
        if (nextFont) {
            SendMessageW(eng->invocationEdit, WM_SETFONT, reinterpret_cast<WPARAM>(nextFont), TRUE);
            for (int id : {ID_INV_SEND, ID_INV_VOICE, ID_INV_CLOSE}) {
                if (HWND btn = GetDlgItem(hwnd, id)) SendMessageW(btn, WM_SETFONT, reinterpret_cast<WPARAM>(nextFont), TRUE);
            }
            if (eng->invocationFont) DeleteObject(eng->invocationFont);
            eng->invocationFont = nextFont;
        }
        if (eng->invocationShown) {
            ShowWindow(hwnd, SW_HIDE);
            positionInvocationBar(hwnd);
            ShowWindow(hwnd, SW_SHOW);
            RedrawWindow(hwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
        }
        return 0;
    }
    if ((msg == WM_DISPLAYCHANGE || msg == WM_SETTINGCHANGE) && eng && eng->invocationShown) {
        ShowWindow(hwnd, SW_HIDE);
        positionInvocationBar(hwnd);
        ShowWindow(hwnd, SW_SHOW);
        RedrawWindow(hwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
        return 0;
    }
    if (msg == WM_TIMER && wParam == IDT_INVOCATION_VOICE) {
        InvalidateRect(GetDlgItem(hwnd, ID_INV_VOICE), nullptr, FALSE);
        if (eng && eng->liveWords.newest && eng->liveWords.animating(dobra::seconds(), dobra::reducedMotion())) {
            const InvocationLayout L = computeInvocationLayout(eng, hwnd);
            RECT header{S(hwnd, 56), S(hwnd, 12), L.btnVoice.left, L.headerH};
            InvalidateRect(hwnd, &header, FALSE);
        }
        return 0;
    }
    if (msg == WM_COMMAND && eng) {
        int id = LOWORD(wParam);
        if (id == ID_INV_EDIT) {
            const int what = HIWORD(wParam);
            if (what == EN_CHANGE) {
                if (GetWindowTextLengthW(eng->invocationEdit) > 0) stopInvocationListening(eng);
                syncInvocationLayout(eng);
                tellMentionField(eng);
                if (!eng->mentionTags.empty()) InvalidateRect(eng->invocationEdit, nullptr, TRUE);
            }
            if (what == EN_CHANGE || what == EN_SETFOCUS || what == EN_KILLFOCUS) {
                tellField(eng, what == EN_SETFOCUS || (what == EN_CHANGE && GetFocus() == eng->invocationEdit), what == EN_CHANGE);
            }
            return 0;
        }
        if (id == ID_INV_SEND) {
            // Only a hardware click or keyboard press on the Send button arms submission; a forged WM_COMMAND 2003 does nothing.
            if (eng->invocationSendArmed) {
                eng->invocationSendArmed = false;
                submitInvocation(eng);
            }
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
// Window procedures
// ---------------------------------------------------------------------------

// The message under way came from a mouse, a finger or a pen of this computer. What a program makes up says that it was
// injected, or says nothing.
bool fromTheHand() {
    INPUT_MESSAGE_SOURCE source{};
    return GetCurrentInputMessageSource(&source) && source.originId == IMO_HARDWARE;
}

// As `pillHoverButton`.
int pillButtonAt(UiEngine* e, LPARAM at) {
    const POINT point{GET_X_LPARAM(at), GET_Y_LPARAM(at)};
    std::lock_guard<std::mutex> lock(e->pillRectMutex);
    return PtInRect(&e->pillApproveRectLocal, point) ? 2 : PtInRect(&e->pillDenyRectLocal, point) ? 3
        : PtInRect(&e->pillStopRectLocal, point) ? 1 : PtInRect(&e->pillRetryRectLocal, point) ? 4 : 0;
}

// On a whole answer, which holds it and copies it.
bool onAnswer(UiEngine* e, LPARAM at) {
    POINT point{GET_X_LPARAM(at), GET_Y_LPARAM(at)};
    ClientToScreen(e->pillHwnd, &point);
    std::lock_guard<std::mutex> lock(e->pillRectMutex);
    return e->answerComplete && PtInRect(&e->pillScreenRect, point);
}

LRESULT CALLBACK pillProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    UiEngine* e = g_engine;
    switch (msg) {
    case WM_MOUSEACTIVATE:
        return MA_NOACTIVATE;
    case WM_MOUSEMOVE: {
        if (!e) break;
        TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd, 0};
        TrackMouseEvent(&tme);
        if (e->answerVisible) {
            // An answer that comes under a pointer nobody moves is not pointed at.
            POINT at{};
            GetCursorPos(&at);
            const bool moved = at.x != e->answerPointer.x || at.y != e->answerPointer.y;
            if (moved || e->answerPointed) pointAtAnswer(e, onAnswer(e, lParam));
            return 0;
        }
        const int hit = pillButtonAt(e, lParam);
        if (hit != e->pillPressed) e->pillPressed = 0;
        if (hit != e->pillHoverButton) {
            e->pillHoverButton = hit;
            renderPill(e);
        }
        return 0;
    }
    case WM_MOUSELEAVE:
        if (e && e->answerVisible) pointAtAnswer(e, false);
        if (e && e->pillHoverButton != 0) {
            e->pillHoverButton = 0;
            renderPill(e);
        }
        return 0;
    case WM_MOUSEWHEEL:
        if (e && e->answerComplete && e->answerScrollLimit > 0) {
            UINT lines = 3;
            SystemParametersInfoW(SPI_GETWHEELSCROLLLINES, 0, &lines, 0);
            const double notches = static_cast<double>(GET_WHEEL_DELTA_WPARAM(wParam)) / WHEEL_DELTA;
            const double by = notches * min(lines, static_cast<UINT>(kAnswerLines)) * kAnswerLine; // "a page at a time" is a huge number
            e->answerScroll = min(max(0.0, e->answerScroll - by), e->answerScrollLimit);
            fireAction(e, 18, "scrolled");
            renderPill(e);
        }
        return 0;
    case WM_SETCURSOR:
        if (e && (e->pillHoverButton != 0 || e->answerPointed)) {
            SetCursor(LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_HAND)));
            return TRUE;
        }
        break;
    case WM_LBUTTONDOWN: {
        if (!e) break;
        if (e->answerVisible) {
            if (onAnswer(e, lParam)) e->pillPressed = 5;
            return 0;
        }
        const int button = pillButtonAt(e, lParam);
        if (button == 4) {
            // As on the Mac, the person asks again.
            hidePill(e);
            fireAction(e, 19, "");
        } else if (button >= 2) {
            // As on the Mac, only the person's hand answers a question: pressed and released on the same button.
            if (fromTheHand()) {
                e->pillPressed = button;
                SetCapture(hwnd);
            }
        } else if (button == 1 && e->pillState < 6) {
            fireAction(e, 1, "");
        } else if (e->pillState >= 6) {
            hidePill(e); // a click takes a failure or a notice away before its time
        }
        return 0;
    }
    case WM_LBUTTONUP: {
        if (!e || !e->pillPressed) return 0;
        const int button = e->pillPressed;
        e->pillPressed = 0;
        if (button == 5) {
            // The check only when the answer is really there to be pasted.
            if (onAnswer(e, lParam) && copyText(hwnd, e->answerText)) {
                setAnswerMark(e, kMarkCopied);
                renderPill(e);
            }
            return 0;
        }
        ReleaseCapture();
        if (!fromTheHand() || pillButtonAt(e, lParam) != button) return 0;
        const std::string answered = e->confirmId;
        fireAction(e, button, answered.c_str());
        // The next question may already be there.
        postCommand(e, [e, answered] {
            if (e->confirmId == answered) hidePill(e);
        });
        return 0;
    }
    case WM_CAPTURECHANGED:
        if (e) e->pillPressed = 0;
        return 0;
    case WM_DISPLAYCHANGE:
    case WM_SETTINGCHANGE:
        if (e) renderPill(e);
        return 0;
    case WM_DPICHANGED:
        if (e) {
            e->pillDpi = HIWORD(wParam);
            renderPill(e);
        }
        return 0;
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
        if (wParam == IDT_ACTION_READ && e) {
            const std::function<void()> next = std::move(e->afterAction);
            stopWaiting(e);
            if (next) next();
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

LRESULT CALLBACK microphoneProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    UiEngine* e = g_engine;
    switch (msg) {
    case WM_MOUSEACTIVATE:
        return MA_NOACTIVATE;
    case WM_MOUSEMOVE: {
        if (e) e->microphoneHovered = true;
        TRACKMOUSEEVENT tme{sizeof(tme), TME_LEAVE, hwnd, 0};
        TrackMouseEvent(&tme);
        return 0;
    }
    case WM_MOUSELEAVE:
        if (e) e->microphoneHovered = false;
        return 0;
    case WM_SETCURSOR:
        SetCursor(LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_HAND)));
        return TRUE;
    case WM_LBUTTONDOWN:
        // A click anywhere on it closes the microphone. In the open window nothing is under way to be stopped.
        if (!e) return 0;
        {
            const int action = e->micTotal > 0 ? 23 : 1;
            hideMicrophone(e);
            fireAction(e, action, "");
        }
        return 0;
    case WM_DISPLAYCHANGE:
    case WM_SETTINGCHANGE:
        if (e) renderMicrophone(e);
        return 0;
    case WM_DPICHANGED:
        if (e) {
            e->pillDpi = HIWORD(wParam);
            renderMicrophone(e);
        }
        return 0;
    case WM_TIMER:
        if (e) renderMicrophone(e);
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
    case WM_TIMECHANGE:
    case WM_SETTINGCHANGE:
        ui::fire(22);
        return 0;
    case WM_DESTROY:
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
    wc.lpfnWndProc = microphoneProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"VersaillesMicrophone";
    RegisterClassExW(&wc);

    wc.lpfnWndProc = pillProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"VersaillesPill";
    RegisterClassExW(&wc);

    wc.lpfnWndProc = overlayProc;
    wc.lpszClassName = L"VersaillesOverlayFx";
    RegisterClassExW(&wc);

    wc.lpfnWndProc = mentionProc;
    wc.lpszClassName = L"VersaillesMentions";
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

    // Receives the command queue.
    e->hostHwnd = ui::hiddenWindow(L"VersaillesUIHost", hostProc);
    keys::start();

    registerOverlayClasses();

    // Pill (created hidden; shown via UpdateLayeredWindow).
    e->pillHwnd = createOverlayWindow(L"VersaillesPill", pillProc, 8, 8);
    if (e->pillHwnd) {
        excludeFromCapture(e->pillHwnd);
        ShowWindow(e->pillHwnd, SW_HIDE);
    }

    e->mentionHwnd = createOverlayWindow(L"VersaillesMentions", mentionProc, 8, 8);
    if (e->mentionHwnd) {
        excludeFromCapture(e->mentionHwnd);
        ShowWindow(e->mentionHwnd, SW_HIDE);
    }

    e->microphoneHwnd = createOverlayWindow(L"VersaillesMicrophone", microphoneProc, 8, 8);
    if (e->microphoneHwnd) {
        excludeFromCapture(e->microphoneHwnd);
        ShowWindow(e->microphoneHwnd, SW_HIDE);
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

    tray::start(e->enableShell);
    createInvocationBar(e);

    SetEvent(e->readyEvent);

    MSG msg{};
    while (!e->stopRequested.load() && GetMessageW(&msg, nullptr, 0, 0) > 0) {
        if (settings::dialogMessage(&msg)) continue;
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }

    // Cleanup (timers die with their windows).
    if (e->answerKeys) UnhookWindowsHookEx(e->answerKeys);
    if (e->transcribingKeys) UnhookWindowsHookEx(e->transcribingKeys);
    settings::close();
    keys::stop();
    tray::stop();
    if (e->invocationEdit) {
        RemoveWindowSubclass(e->invocationEdit, invocationEditSubclassProc, 1);
    }
    if (e->invocationHwnd) DestroyWindow(e->invocationHwnd);
    if (e->invocationGlass) DestroyWindow(e->invocationGlass);
    if (e->mentionHwnd) DestroyWindow(e->mentionHwnd);
    e->mentionIcons.clear(); // before GDI+ ends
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

// ---------------------------------------------------------------------------
// For the other native files (win_ui.h)
// ---------------------------------------------------------------------------

namespace ui {

void post(void* handle, std::function<void()> command) { postCommand(static_cast<UiEngine*>(handle), std::move(command)); }

void fire(int actionId, const char* payload) { fireAction(g_engine, actionId, payload); }

const wchar_t* say(const wchar_t* portuguese, const wchar_t* english) { return ::say(portuguese, english); }

HWND hiddenWindow(const wchar_t* className, WNDPROC procedure) {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = procedure;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = className;
    wc.hCursor = LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_ARROW));
    RegisterClassExW(&wc);
    return CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE, className, className, WS_POPUP,
                           0, 0, 10, 10, nullptr, nullptr, wc.hInstance, nullptr);
}

void activate(HWND window) {
    if (!window) return;
    if (IsIconic(window)) ShowWindowAsync(window, SW_RESTORE);
    DWORD pid = 0;
    GetWindowThreadProcessId(window, &pid);
    AllowSetForegroundWindow(pid);
    for (int attempt = 0; attempt < 2; ++attempt) {
        const HWND popup = GetLastActivePopup(window);
        if (SetForegroundWindow(popup ? popup : window)) {
            for (int wait = 0; wait < 25; ++wait) {
                const HWND front = GetForegroundWindow();
                if (front && GetAncestor(front, GA_ROOTOWNER) == GetAncestor(window, GA_ROOTOWNER)) return;
                Sleep(20);
            }
        }
        if (attempt == 0) {
            // As a click on the taskbar: the next foreground request carries a current input event of this process.
            INPUT input{};
            input.type = INPUT_MOUSE;
            input.mi.dwExtraInfo = VERSAILLES_WIN_AGENT_TAG;
            SendInput(1, &input, sizeof(input));
            AllowSetForegroundWindow(ASFW_ANY);
        }
    }
}

void showBar() {
    if (g_engine) showInvocationBar(g_engine, 0);
}

bool closeBar() {
    if (!g_engine || !g_engine->invocationShown) return false;
    closeInvocation(g_engine);
    return true;
}

void redrawBar() {
    if (g_engine && g_engine->invocationHwnd) InvalidateRect(g_engine->invocationHwnd, nullptr, FALSE);
}

} // namespace ui

extern "C" {

void* versailles_win_ui_start(int enable_shell, int portuguese, versailles_win_ui_action_callback callback, void* context) {
    if (g_taken.exchange(true)) return nullptr;
    UiEngine* e = new UiEngine();
    e->enableShell = enable_shell != 0;
    e->portuguese = portuguese != 0;
    e->callback = callback;
    e->callbackContext = context;
    e->readyEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    e->thread = CreateThread(nullptr, 0, uiThreadProc, e, 0, &e->threadId);
    if (!e->thread) {
        delete e;
        g_taken.store(false);
        return nullptr;
    }
    WaitForSingleObject(e->readyEvent, 8000);
    CloseHandle(e->readyEvent);
    e->readyEvent = nullptr;
    return e;
}

int versailles_win_ui_stop(void* handle, uint32_t wait_ms) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return 1;
    e->stopRequested.store(true);
    if (e->hostHwnd) {
        PostThreadMessageW(e->threadId, WM_QUIT, 0, 0);
    }
    if (WaitForSingleObject(e->thread, wait_ms) != WAIT_OBJECT_0) return 0;
    CloseHandle(e->thread);
    // Never freed: a call from another thread may have taken it just before, and the app ends right after this.
    g_taken.store(false);
    return 1;
}

void versailles_win_ui_overlay_show(void* handle, int state_code, const char* title_utf8, const char* detail_utf8, int hold_ms) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, state_code, title = std::string(title_utf8 ? title_utf8 : ""),
                    detail = std::string(detail_utf8 ? detail_utf8 : ""), hold_ms] {
        if (e->pillHwnd) showState(e, state_code, title, detail, hold_ms);
    });
}

int versailles_win_ui_overlay_notice(void* handle, const char* title_utf8, const char* text_utf8, int hold_ms) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return 0;
    auto shown = std::make_shared<std::promise<int>>();
    std::future<int> answer = shown->get_future();
    postCommand(e, [e, shown, title = std::string(title_utf8 ? title_utf8 : ""), text = std::string(text_utf8 ? text_utf8 : ""), hold_ms] {
        // The mark of a session that listens says so with the words of the pill's state.
        const bool isMarked = e->microphoneShown && e->micTotal == 0;
        const bool free = e->pillHwnd && !e->pillOnScreen && !e->invocationShown && !isMarked;
        if (free) showState(e, 0, title, text, hold_ms);
        shown->set_value(free ? 1 : 0);
    });
    return answer.wait_for(std::chrono::seconds(1)) == std::future_status::ready ? answer.get() : 0;
}

void versailles_win_ui_overlay_confirm_hint(void* handle, const char* hint_utf8) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, hint = std::string(hint_utf8 ? hint_utf8 : "")] {
        if (e->pillState != 4 || !e->pillVisible.load()) return;
        e->confirmHint = hint;
        showPill(e);
    });
}

void versailles_win_ui_overlay_confirm_invitation(void* handle, const char* invitation_utf8) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, invitation = std::string(invitation_utf8 ? invitation_utf8 : "")] {
        if (e->pillState != 4 || !e->pillVisible.load()) return;
        e->confirmInvitation = invitation;
        showPill(e);
    });
}

void versailles_win_ui_overlay_answer(void* handle, const char* text_utf8, int is_complete) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, text = std::string(text_utf8 ? text_utf8 : ""), is_complete] {
        if (e->pillHwnd) writeAnswer(e, text, is_complete != 0);
    });
}

void versailles_win_ui_overlay_answer_read(void* handle) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e] { if (e->answerComplete) hidePill(e); });
}

void versailles_win_ui_overlay_live_words(void* handle, const char* words_utf8) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, words = std::string(words_utf8 ? words_utf8 : "")] {
        const double now = dobra::seconds();
        const std::wstring wide = wideFromUtf8(words);
        const bool inBar = e->invocationShown && e->invocationListening;
        const bool inPill = e->pillVisible.load() && e->pillState == 1 && !e->answerVisible;
        if (!inBar && e->microphoneShown && e->micTotal > 0) {
            e->micFace = wide.empty() ? 0 : 1;
            e->micText = wide;
            if (wide.empty()) {
                e->micWords.clear();
            } else {
                updateLiveWords(e->micWords, wide, 283.0, dpiForWindow(e->microphoneHwnd) / 96.0f, now);
                e->micWords.newest = true;
            }
            renderMicrophone(e);
            return;
        }
        if (wide.empty()) {
            e->liveWords.clear();
            if (inBar) {
                nameInvocationBar(e);
                InvalidateRect(e->invocationHwnd, nullptr, FALSE);
            }
            if (inPill) {
                namePill(e);
                renderPill(e);
            }
            return;
        }
        HWND target = inBar ? e->invocationHwnd : e->pillHwnd;
        const REAL s = target ? dpiForWindow(target) / 96.0f : 1.0f;
        double availablePt = 271.0;
        if (inBar && e->invocationHwnd) {
            const InvocationLayout L = computeInvocationLayout(e, e->invocationHwnd);
            availablePt = max(40.0, static_cast<double>(L.btnVoice.left) / s - 66.0);
        }
        updateLiveWords(e->liveWords, wide, availablePt, s, now);
        if (e->invocationStatusText.empty() || now - e->liveWords.noticedAt >= LiveWordsState::kNoticeHold) {
            e->liveWords.newest = true;
        }
        if (inBar) {
            nameInvocationBar(e);
            const InvocationLayout L = computeInvocationLayout(e, e->invocationHwnd);
            RECT header{S(e->invocationHwnd, 56), S(e->invocationHwnd, 12), L.btnVoice.left, L.headerH};
            InvalidateRect(e->invocationHwnd, &header, FALSE);
        } else if (inPill) {
            namePill(e);
            renderPill(e);
        }
    });
}

void versailles_win_ui_overlay_microphone(void* handle, int remaining_s, int total_s, int face, const char* text_utf8, int is_of_the_session) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, remaining_s, total_s, face, is_of_the_session, text = std::string(text_utf8 ? text_utf8 : "")] {
        if (!e->microphoneHwnd) return;
        if (remaining_s <= 0 && total_s <= 0) {
            const bool goesOn = e->sessionListensToo;
            hideMicrophone(e);
            if (goesOn) showState(e, 1, "", "", 0);
            return;
        }
        const double now = dobra::seconds();
        e->micTotal = max(1, total_s);
        e->micIsOfTheSession = is_of_the_session != 0;
        e->micDeadline = now + max(0, remaining_s);
        e->micFace = face;
        e->micText = wideFromUtf8(text);
        if (face == 1 && !e->micText.empty()) {
            const REAL s = dpiForWindow(e->microphoneHwnd) / 96.0f;
            updateLiveWords(e->micWords, e->micText, 283.0, s, now);
            e->micWords.newest = true;
        } else {
            e->micWords.clear();
        }
        showMicrophone(e);
    });
}

void versailles_win_ui_overlay_transcribing(void* handle) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e] {
        if (!e->pillHwnd) return;
        if (e->invocationShown) hideInvocationBar(e);
        hideMicrophone(e);
        closeAnswer(e);
        stopWaiting(e);
        e->pillState = 2;
        e->pillTitle = utf8FromWide(say(L"Ainda transcrevendo", L"Still transcribing"));
        e->pillDetail = utf8FromWide(say(L"Esc cancela", L"Esc cancels"));
        e->transcribing = true;
        if (!e->transcribingKeys) {
            e->transcribingKeys = SetWindowsHookExW(WH_KEYBOARD_LL, transcribingKeysProc, GetModuleHandleW(nullptr), 0);
        }
        showPill(e);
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

void versailles_win_ui_pointer_update(void* handle, double x, double y, int mode, double angle, int settled) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, x, y, mode, angle, settled] {
        const double now = dobra::seconds();
        const int previousMode = e->ptrMode;
        if (mode == 2 && e->ptrSettled) {
            const double phase = std::fmod(now - e->ptrStart, 4.0);
            const double floatProgress = phase < 2 ? phase / 2 : (4 - phase) / 2;
            e->ptrLandingFrom = -2 * dobra::ease(floatProgress);
        } else if (mode != 2) {
            e->ptrLandingFrom = 0;
        }
        e->ptrX = x; e->ptrY = y; e->ptrMode = mode;
        e->ptrAngle = angle;
        e->ptrSettled = mode == 1 && settled != 0;
        if (mode == 0) {
            if (e->pointerHwnd) ShowWindow(e->pointerHwnd, SW_HIDE);
            KillTimer(e->pointerHwnd, IDT_POINTER_PULSE);
        } else {
            if (mode != previousMode || e->ptrSettled) e->ptrStart = now;
            if (mode == 1 && !e->ptrSettled) KillTimer(e->pointerHwnd, IDT_POINTER_PULSE);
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
        stopWaiting(e);
        hideMicrophone(e);
        closeAnswer(e);
        // A press on what was there before answers nothing, and as on the Mac neither does a click that was on its way.
        e->pillPressed = 0;
        e->confirmReady = dobra::seconds() + 0.85;
        e->confirmDeadline = dobra::seconds() + (timeout_seconds > 0 ? timeout_seconds : 30);
        e->pillState = 4;
        showPill(e);
    });
}

void versailles_win_ui_overlay_hide(void* handle) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e] {
        e->sessionListensToo = false;
        if (!isWindowOpen(e)) hideMicrophone(e);
        // What went wrong and a whole answer stay for as long as they take to read, as on the Mac.
        if (e->pillHolding || e->answerComplete) return;
        if (!waitsForTheAction(e, [e] { hidePill(e); })) hidePill(e);
    });
}

void versailles_win_ui_let_input_through(void) {
    UiEngine* e = g_engine;
    if (!e || !e->pillHwnd) return;
    setInputThrough(e, true);
    postCommand(e, [e] { SetTimer(e->pillHwnd, IDT_INPUT_BACK, 400, nullptr); });
}

int versailles_win_ui_takes_press(double x, double y, int is_main_button) {
    UiEngine* e = g_engine;
    // Windows chose who gets it before this is asked: with the mouse going through, the program below. Taking the mouse back is too late.
    if (!e || !(GetWindowLongPtrW(e->pillHwnd, GWL_EXSTYLE) & WS_EX_TRANSPARENT) || !versailles_win_ui_is_own_point(e, x, y)) return 0;
    postCommand(e, [e, is_main_button, at = POINT{static_cast<LONG>(x), static_cast<LONG>(y)}]() mutable {
        setInputThrough(e, false);
        if (!is_main_button) return;
        HWND pressed = PtInRect(&e->microphoneScreenRect, at) ? e->microphoneHwnd : e->pillHwnd;
        ScreenToClient(pressed, &at);
        // A question still takes no answer from here: this is not the hand itself (`fromTheHand`).
        SendMessageW(pressed, WM_LBUTTONDOWN, MK_LBUTTON, MAKELPARAM(at.x, at.y));
    });
    return 1;
}

int versailles_win_ui_is_own_point(void* handle, double x, double y) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return 0;
    const POINT point{static_cast<LONG>(std::floor(x)), static_cast<LONG>(std::floor(y))};
    std::lock_guard<std::mutex> lock(e->pillRectMutex);
    return PtInRect(&e->microphoneScreenRect, point) || (e->pillVisible.load() && PtInRect(&e->pillScreenRect, point)) ? 1 : 0;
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
            if (heard) thinkInPlace(e);
            hideInvocationBar(e);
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
        if (!status.empty()) {
            e->liveWords.newest = false;
            e->liveWords.noticedAt = dobra::seconds();
        }
        nameInvocationBar(e);
        if (e->invocationHwnd) {
            if (e->invocationShown) syncInvocationLayout(e);
            InvalidateRect(e->invocationHwnd, nullptr, FALSE);
        }
    });
}

void versailles_win_ui_mention_list(void* handle, const char* tags_utf8, const char* rows_utf8, int selected, int open) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, tags = std::string(tags_utf8 ? tags_utf8 : ""), rows = std::string(rows_utf8 ? rows_utf8 : ""), selected, open] {
        e->mentionTags = linesOf(wideFromUtf8(tags));
        if (e->invocationEdit) InvalidateRect(e->invocationEdit, nullptr, TRUE);
        if (!open || !e->invocationShown) {
            hideMentions(e);
            return;
        }
        e->mentionRows.clear();
        for (const std::wstring& row : linesOf(wideFromUtf8(rows))) {
            const size_t tab = row.find(L'\t');
            e->mentionRows.emplace_back(row.substr(0, tab), tab == std::wstring::npos ? L"" : row.substr(tab + 1));
        }
        e->mentionSelected = selected;
        e->mentionOpen = true;
        renderMentions(e);
    });
}

void versailles_win_ui_mention_take(void* handle, const char* text_utf8, int caret, const char* tags_utf8) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, text = std::string(text_utf8 ? text_utf8 : ""), caret, tags = std::string(tags_utf8 ? tags_utf8 : "")] {
        if (!e->invocationEdit || !e->invocationShown) return;
        e->mentionTags = linesOf(wideFromUtf8(tags));
        SetWindowTextW(e->invocationEdit, wideFromUtf8(text).c_str());
        SendMessageW(e->invocationEdit, EM_SETSEL, caret, caret);
        SendMessageW(e->invocationEdit, EM_SCROLLCARET, 0, 0);
        InvalidateRect(e->invocationEdit, nullptr, TRUE);
    });
}

void versailles_win_ui_invocation_set_talk_hint(void* handle, const char* hint_utf8) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, hint = std::string(hint_utf8 ? hint_utf8 : "")] {
        e->invocationTalkHint = hint;
        if (e->invocationHwnd) {
            if (e->invocationShown) syncInvocationLayout(e);
            InvalidateRect(e->invocationHwnd, nullptr, FALSE);
        }
    });
}

void versailles_win_ui_set_theme(void* handle, int theme) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, theme] {
        liquid::barTheme = theme;
        if (e->pillVisible.load() || e->pillOnScreen) renderPill(e);
        if (e->microphoneShown) renderMicrophone(e);
        // The pill and the answer draw themselves again all the time; the bar's glass, only when it comes.
        if (!e->invocationShown) return;
        ShowWindow(e->invocationHwnd, SW_HIDE);
        positionInvocationBar(e->invocationHwnd);
        ShowWindow(e->invocationHwnd, SW_SHOW);
        RedrawWindow(e->invocationHwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
    });
}

void versailles_win_ui_set_high_contrast(void* handle, int mode) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, mode] {
        liquid::highContrastOverride = mode;
        if (e->pillVisible.load() || e->pillOnScreen) renderPill(e);
        if (e->microphoneShown) renderMicrophone(e);
        if (!e->invocationShown) return;
        ShowWindow(e->invocationHwnd, SW_HIDE);
        positionInvocationBar(e->invocationHwnd);
        ShowWindow(e->invocationHwnd, SW_SHOW);
        RedrawWindow(e->invocationHwnd, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN);
    });
}

void versailles_win_ui_open_settings(void* handle, const char* description_utf8, const char* section_utf8, int hidden) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, description = std::string(description_utf8 ? description_utf8 : ""),
                    section = std::string(section_utf8 ? section_utf8 : ""), hidden] {
        settings::open(description, section, hidden != 0, tray::icon(), [e](const std::string& change) { fireAction(e, 16, change.c_str()); });
    });
}

void versailles_win_ui_update_settings(void* handle, const char* description_utf8) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [description = std::string(description_utf8 ? description_utf8 : "")] { settings::update(description); });
}

void versailles_win_ui_close_settings(void* handle) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [] { settings::close(); });
}

} // extern "C"
