// win_ui.cpp - Native Win32 overlay pill, highlight, pointer guide, system
// tray, global hotkey, invocation bar and settings window for Versailles.
//
// Everything runs on a dedicated UI thread. Public entry points marshal
// work through a mutex-protected command queue woken by WM_APP_DRAIN, so
// callers never touch HWNDs directly. All overlay/pointer windows are
// layered, topmost, tool-window, no-activate and excluded from capture
// (WDA_EXCLUDEFROMCAPTURE) so they never appear in screenshots.

#include "versailles_win_native.h"

#include <windows.h>
#include <windowsx.h>
#include <commctrl.h>
#include <dwmapi.h>
#include <gdiplus.h>
#include <shellapi.h>

#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <functional>
#include <mutex>
#include <string>
#include <vector>

#pragma comment(lib, "gdiplus.lib")
#pragma comment(lib, "dwmapi.lib")
#pragma comment(lib, "comctl32.lib")
#pragma comment(lib, "shell32.lib")

namespace {

constexpr UINT WM_APP_DRAIN = WM_APP + 1;
constexpr UINT_PTR IDT_PILL_ANIM = 1;
constexpr UINT_PTR IDT_HIGHLIGHT_PULSE = 2;
constexpr UINT_PTR IDT_POINTER_PULSE = 3;
constexpr int HOTKEY_ID = 0x565349; // "VSI"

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
    int confirmRemaining = 0;
    std::atomic<float> audioLevel{0.0f};
    std::mutex pillRectMutex;
    RECT pillScreenRect{};
    /// Pill button hit rects in window client coords, set by renderPill.
    RECT pillApproveRectLocal{};
    RECT pillDenyRectLocal{};
    RECT pillStopRectLocal{};
    std::atomic<bool> pillVisible{false};
    int pillAnimPhase = 0;

    // Highlight + pointer state
    HWND highlightHwnd = nullptr;
    double hlX = 0, hlY = 0, hlW = 0, hlH = 0;
    int hlStyle = 0;
    int hlPhase = 0;
    bool hlVisible = false;

    HWND pointerHwnd = nullptr;
    double ptrX = 0, ptrY = 0;
    int ptrMode = 0;
    int ptrPhase = 0;

    // Shell state
    HICON trayIconHandle = nullptr;
    bool trayAdded = false;
    UINT registeredHotkeyVk = 0;
    UINT registeredHotkeyMods = 0;

    // Invocation bar
    HWND invocationHwnd = nullptr;
    HWND invocationEdit = nullptr;
    HWND invocationStatus = nullptr;
    HWND invocationVoiceBtn = nullptr;
    std::string invocationStatusText;
    bool invocationShown = false;

    // Settings window
    HWND settingsHwnd = nullptr;
    HWND settingsProvider = nullptr;
    HWND settingsBaseURL = nullptr;
    HWND settingsModel = nullptr;
    HWND settingsApiKey = nullptr;
    HWND settingsSttEnabled = nullptr;
    HWND settingsSttModel = nullptr;
    HWND settingsSilent = nullptr;
    HWND settingsStatus = nullptr;
    std::string settingsStatusText;
    int settingsStatusOk = -1;
    bool settingsOnboarding = false;

    // GDI+
    ULONG_PTR gdiplusToken = 0;
};

UiEngine* g_engine = nullptr;

// ---------------------------------------------------------------------------
// Small helpers
// ---------------------------------------------------------------------------

std::wstring wideFromUtf8(const char* text) {
    if (!text || !*text) return {};
    int needed = MultiByteToWideChar(CP_UTF8, 0, text, -1, nullptr, 0);
    if (needed <= 0) return {};
    std::wstring out(static_cast<size_t>(needed), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, text, -1, out.data(), needed);
    out.resize(static_cast<size_t>(needed - 1));
    return out;
}

std::string utf8FromWide(const std::wstring& text) {
    if (text.empty()) return {};
    int needed = WideCharToMultiByte(CP_UTF8, 0, text.c_str(), -1, nullptr, 0, nullptr, nullptr);
    if (needed <= 0) return {};
    std::string out(static_cast<size_t>(needed), '\0');
    WideCharToMultiByte(CP_UTF8, 0, text.c_str(), -1, out.data(), needed, nullptr, nullptr);
    out.resize(static_cast<size_t>(needed - 1));
    return out;
}

std::wstring wideFromUtf8(const std::string& text) {
    return wideFromUtf8(text.c_str());
}

const wchar_t* stateLabel(int state);

// Title shown on the pill when the caller did not supply one.
std::wstring pillStateTitle(UiEngine* e) {
    return e->pillTitle.empty() ? std::wstring(stateLabel(e->pillState)) : wideFromUtf8(e->pillTitle);
}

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
        if (dib) { DeleteObject(dib); dib = nullptr; }
        bits = nullptr;
        if (memDC) { DeleteDC(memDC); memDC = nullptr; }
        releaseDC();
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

COLORREF stateDotColor(int state) {
    switch (state) {
    case 1: return RGB(10, 132, 255);    // listening - blue
    case 2: return RGB(255, 159, 10);    // thinking - amber
    case 3: return RGB(48, 209, 88);     // acting - green
    case 4: return RGB(255, 69, 58);     // awaiting confirmation - red
    case 5: return RGB(191, 90, 242);    // speaking - purple
    case 6: return RGB(255, 159, 10);    // interrupted - amber
    case 7: return RGB(255, 69, 58);     // error - red
    default: return RGB(142, 142, 147);  // idle - gray
    }
}

const wchar_t* stateLabel(int state) {
    switch (state) {
    case 1: return L"Ouvindo";
    case 2: return L"Pensando";
    case 3: return L"Agindo";
    case 4: return L"Confirmacao";
    case 5: return L"Falando";
    case 6: return L"Interrompido";
    case 7: return L"Erro";
    default: return L"Pronto";
    }
}

// ---------------------------------------------------------------------------
// Pill (status overlay) rendering
// ---------------------------------------------------------------------------

struct PillLayout {
    int width = 0;
    int height = 0;
    RECT stopButton{};
    RECT approveButton{};
    RECT denyButton{};
};

PillLayout computePillLayout(UiEngine* e, Graphics& measureG) {
    PillLayout layout;
    FontFamily family(L"Segoe UI");
    Font titleFont(&family, 13, FontStyleBold, UnitPixel);
    Font detailFont(&family, 11, FontStyleRegular, UnitPixel);
    Font smallFont(&family, 10, FontStyleRegular, UnitPixel);

    bool confirming = (e->pillState == 4);
    std::wstring title = pillStateTitle(e);
    std::wstring detail = wideFromUtf8(e->pillDetail);
    std::wstring summary = wideFromUtf8(e->confirmSummary.c_str());
    std::wstring risk = wideFromUtf8(e->confirmRisk.empty() ? "medio" : e->confirmRisk.c_str());

    const REAL padX = 16, padY = 12;
    const REAL dotSize = 10;
    const REAL textX = padX + dotSize + 10;

    if (confirming) {
        layout.width = 420;
        // risk tag + countdown on top, summary, buttons row.
        SizeF riskSize = measureText(measureG, risk, smallFont, 200);
        SizeF countdown = measureText(measureG, std::to_wstring(e->confirmRemaining) + L"s", smallFont, 60);
        SizeF summarySize = measureText(measureG, summary, detailFont, layout.width - padX * 2 - 8);
        REAL contentH = 8 + riskSize.Height + 6 + summarySize.Height + 14 + 30 + padY;
        layout.height = static_cast<int>(contentH);
        layout.approveButton = {static_cast<LONG>(layout.width - padX - 190), layout.height - 38,
                                static_cast<LONG>(layout.width - padX - 96), layout.height - 12};
        layout.denyButton = {static_cast<LONG>(layout.width - padX - 88), layout.height - 38,
                             static_cast<LONG>(layout.width - padX - 14), layout.height - 12};
        (void)countdown;
        return layout;
    }

    // Normal pill: title + optional detail line.
    SizeF titleSize = measureText(measureG, title, titleFont, 1000);
    SizeF detailSize = detail.empty() ? SizeF(0, 0) : measureText(measureG, detail, detailFont, 1000);
    REAL contentW = textX + max(titleSize.Width, detailSize.Width);
    bool canStop = (e->pillState == 1 || e->pillState == 2 || e->pillState == 3 || e->pillState == 5);
    REAL stopW = canStop ? 64 : 0;
    layout.width = static_cast<int>(min(560.0, contentW + padX + stopW + 12));
    layout.width = max(layout.width, 240);
    layout.height = static_cast<int>(padY * 2 + (detail.empty() ? titleSize.Height : titleSize.Height + 4 + detailSize.Height));
    if (canStop) {
        layout.stopButton = {static_cast<LONG>(layout.width - padX - 58), static_cast<LONG>((layout.height - 26) / 2),
                             static_cast<LONG>(layout.width - padX - 8), static_cast<LONG>((layout.height + 26) / 2)};
    }
    return layout;
}

void renderPill(UiEngine* e) {
    if (!e->pillHwnd) return;

    // Measure with a scratch surface first.
    LayeredSurface scratch;
    if (!scratch.create(8, 8)) return;
    Graphics measureG(scratch.memDC);
    measureG.SetSmoothingMode(SmoothingModeAntiAlias);
    PillLayout layout = computePillLayout(e, measureG);
    scratch.destroy();

    LayeredSurface surface;
    if (!surface.create(layout.width, layout.height)) return;
    Graphics g(surface.memDC);
    g.SetSmoothingMode(SmoothingModeAntiAlias);
    g.SetTextRenderingHint(TextRenderingHintAntiAliasGridFit);
    g.SetCompositingQuality(CompositingQualityHighQuality);

    RectF whole(0, 0, layout.width, layout.height);
    GraphicsPath bgPath;
    roundRectPath(bgPath, whole, 14);

    // Dark glass pill.
    SolidBrush bgBrush(Color(235, 18, 20, 26));
    g.FillPath(&bgBrush, &bgPath);
    Pen borderPen(Color(60, 255, 255, 255), 1.0f);
    g.DrawPath(&borderPen, &bgPath);

    FontFamily family(L"Segoe UI");
    Font titleFont(&family, 13, FontStyleBold, UnitPixel);
    Font detailFont(&family, 11, FontStyleRegular, UnitPixel);
    Font smallFont(&family, 10, FontStyleRegular, UnitPixel);
    Font buttonFont(&family, 10, FontStyleBold, UnitPixel);

    // State color dot.
    SolidBrush dotBrush(Color(255, GetRValue(stateDotColor(e->pillState)), GetGValue(stateDotColor(e->pillState)), GetBValue(stateDotColor(e->pillState))));
    REAL dotPulse = 1.0f;
    if (e->pillState == 1) {
        dotPulse = 0.75f + 0.25f * std::sin(e->pillAnimPhase * 0.35f);
    }
    g.FillEllipse(&dotBrush, 16.0f, static_cast<REAL>(layout.height - 10) / 2.0f,
                  10.0f * dotPulse + 2.0f, 10.0f * dotPulse + 2.0f);

    if (e->pillState == 4) {
        // Confirmation card.
        SolidBrush titleBrush(Color(255, 240, 240, 245));
        StringFormat tf;
        tf.SetFormatFlags(StringFormatFlagsNoWrap);
        g.DrawString(L"Confirmacao necessaria", -1, &titleFont, PointF(16, 10), &tf, &titleBrush);

        // Risk tag.
        COLORREF riskColor = RGB(255, 159, 10);
        std::wstring riskText = wideFromUtf8(e->confirmRisk.empty() ? "medio" : e->confirmRisk.c_str());
        std::wstring riskUpper = riskText;
        for (auto& c : riskUpper) c = static_cast<wchar_t>(towupper(c));
        if (riskUpper.find(L"ALTO") != std::wstring::npos || riskUpper.find(L"HIGH") != std::wstring::npos) riskColor = RGB(255, 69, 58);
        else if (riskUpper.find(L"BAIXO") != std::wstring::npos || riskUpper.find(L"LOW") != std::wstring::npos) riskColor = RGB(48, 209, 88);
        SolidBrush riskBrush(Color(255, GetRValue(riskColor), GetGValue(riskColor), GetBValue(riskColor)));
        SizeF riskSize = measureText(g, riskUpper, smallFont, 200);
        RectF riskRect(16, 34, riskSize.Width + 14, 20);
        GraphicsPath riskPath;
        roundRectPath(riskPath, riskRect, 6);
        g.FillPath(&riskBrush, &riskPath);
        SolidBrush riskTextBrush(Color(255, 255, 255, 255));
        StringFormat rf;
        rf.SetAlignment(StringAlignmentCenter);
        rf.SetLineAlignment(StringAlignmentCenter);
        g.DrawString(riskUpper.c_str(), -1, &smallFont, riskRect, &rf, &riskTextBrush);

        // Countdown.
        std::wstring countdown = std::to_wstring(e->confirmRemaining) + L"s";
        StringFormat cf;
        cf.SetAlignment(StringAlignmentFar);
        SolidBrush countBrush(Color(255, 160, 160, 170));
        RectF countRect(layout.width - 70, 36, 54, 18);
        g.DrawString(countdown.c_str(), -1, &smallFont, countRect, &cf, &countBrush);

        // Summary.
        SolidBrush summaryBrush(Color(255, 210, 210, 218));
        drawWrappedText(g, wideFromUtf8(e->confirmSummary.c_str()), detailFont, summaryBrush,
                        RectF(16, 62, layout.width - 32, layout.height - 62 - 44));

        // Buttons.
        auto drawButton = [&](const RECT& rc, const wchar_t* label, COLORREF color) {
            RectF br(static_cast<REAL>(rc.left), static_cast<REAL>(rc.top),
                     static_cast<REAL>(rc.right - rc.left), static_cast<REAL>(rc.bottom - rc.top));
            GraphicsPath bp;
            roundRectPath(bp, br, 8);
            SolidBrush bb(Color(255, GetRValue(color), GetGValue(color), GetBValue(color)));
            g.FillPath(&bb, &bp);
            SolidBrush bt(Color(255, 255, 255, 255));
            StringFormat bf;
            bf.SetAlignment(StringAlignmentCenter);
            bf.SetLineAlignment(StringAlignmentCenter);
            g.DrawString(label, -1, &buttonFont, br, &bf, &bt);
        };
        drawButton(layout.approveButton, L"Aprovar", RGB(48, 209, 88));
        drawButton(layout.denyButton, L"Recusar", RGB(255, 69, 58));
    } else {
        // Normal pill: dot + title + detail + optional Parar button.
        SolidBrush titleBrush(Color(255, 240, 240, 245));
        SolidBrush detailBrush(Color(255, 170, 170, 178));
        std::wstring title = pillStateTitle(e);
        std::wstring detail = wideFromUtf8(e->pillDetail);
        StringFormat tf;
        tf.SetFormatFlags(StringFormatFlagsNoWrap);
        g.DrawString(title.c_str(), -1, &titleFont, PointF(32, 12), &tf, &titleBrush);
        if (!detail.empty()) {
            StringFormat df;
            df.SetFormatFlags(StringFormatFlagsNoWrap);
            g.DrawString(detail.c_str(), -1, &detailFont, PointF(32, 30), &df, &detailBrush);
        }

        // Audio level bars when listening.
        if (e->pillState == 1) {
            float level = e->audioLevel.load();
            int barCount = 5;
            int barX = layout.width - 16 - barCount * 5;
            int baseY = layout.height - 14;
            for (int i = 0; i < barCount; ++i) {
                float wave = 0.5f + 0.5f * std::sin(e->pillAnimPhase * 0.3f + i * 0.9f);
                int barH = static_cast<int>(3 + (level * 0.7f + wave * 0.3f) * 14);
                SolidBrush barBrush(Color(255, 10, 132, 255));
                g.FillRectangle(&barBrush, barX + i * 5, baseY - barH, 3, barH);
            }
        }

        // Parar button.
        if (layout.stopButton.right > layout.stopButton.left) {
            RectF br(static_cast<REAL>(layout.stopButton.left), static_cast<REAL>(layout.stopButton.top),
                     static_cast<REAL>(layout.stopButton.right - layout.stopButton.left),
                     static_cast<REAL>(layout.stopButton.bottom - layout.stopButton.top));
            GraphicsPath bp;
            roundRectPath(bp, inflateRect(br, 1), 8);
            Pen stopPen(Color(90, 255, 255, 255), 1.0f);
            g.DrawPath(&stopPen, &bp);
            SolidBrush stopText(Color(255, 235, 235, 240));
            StringFormat bf;
            bf.SetAlignment(StringAlignmentCenter);
            bf.SetLineAlignment(StringAlignmentCenter);
            g.DrawString(L"Parar", -1, &buttonFont, br, &bf, &stopText);
        }
    }

    // Position: top-center of the primary work area.
    RECT workArea{};
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &workArea, 0);
    int x = workArea.left + (workArea.right - workArea.left - layout.width) / 2;
    int y = workArea.top + 18;
    presentLayered(e->pillHwnd, surface, x, y);

    {
        std::lock_guard<std::mutex> lock(e->pillRectMutex);
        e->pillScreenRect = {x, y, x + layout.width, y + layout.height};
        e->pillApproveRectLocal = layout.approveButton;
        e->pillDenyRectLocal = layout.denyButton;
        e->pillStopRectLocal = layout.stopButton;
    }
    e->pillVisible.store(true);
}

void hidePill(UiEngine* e) {
    if (e->pillHwnd) {
        ShowWindow(e->pillHwnd, SW_HIDE);
    }
    e->pillVisible.store(false);
    e->confirmRemaining = 0;
}

// ---------------------------------------------------------------------------
// Highlight window
// ---------------------------------------------------------------------------

void renderHighlight(UiEngine* e) {
    if (!e->highlightHwnd || !e->hlVisible) return;
    const int pad = 8;
    int w = static_cast<int>(e->hlW) + pad * 2;
    int h = static_cast<int>(e->hlH) + pad * 2;
    if (w < 4 || h < 4) return;
    int x = static_cast<int>(e->hlX) - pad;
    int y = static_cast<int>(e->hlY) - pad;

    LayeredSurface surface;
    if (!surface.create(w, h)) return;
    Graphics g(surface.memDC);
    g.SetSmoothingMode(SmoothingModeAntiAlias);

    RectF inner(static_cast<REAL>(pad), static_cast<REAL>(pad), static_cast<REAL>(w - pad * 2), static_cast<REAL>(h - pad * 2));
    GraphicsPath path;
    roundRectPath(path, inner, 8);

    if (e->hlStyle == 1) {
        // Fill.
        SolidBrush fill(Color(70, 255, 214, 10));
        g.FillPath(&fill, &path);
    } else {
        // Outline (0) or pulse (2).
        int alpha = 200;
        if (e->hlStyle == 2) {
            alpha = 120 + static_cast<int>(80 * (0.5f + 0.5f * std::sin(e->hlPhase * 0.4f)));
        }
        Pen pen(Color(alpha, 255, 214, 10), e->hlStyle == 2 ? 3.0f : 2.0f);
        g.DrawPath(&pen, &path);
        if (e->hlStyle == 2) {
            Pen glow(Color(60, 255, 214, 10), 6.0f);
            g.DrawPath(&glow, &path);
        }
    }
    presentLayered(e->highlightHwnd, surface, x, y);
}

// ---------------------------------------------------------------------------
// Pointer guide window
// ---------------------------------------------------------------------------

void renderPointer(UiEngine* e) {
    if (!e->pointerHwnd || e->ptrMode == 0) {
        if (e->pointerHwnd) ShowWindow(e->pointerHwnd, SW_HIDE);
        return;
    }
    const int size = 44;
    LayeredSurface surface;
    if (!surface.create(size, size)) return;
    Graphics g(surface.memDC);
    g.SetSmoothingMode(SmoothingModeAntiAlias);

    float cx = size / 2.0f, cy = size / 2.0f;
    if (e->ptrMode == 1) {
        // Moving: ring + small arrow.
        Pen ring(Color(220, 255, 255, 255), 2.0f);
        g.DrawEllipse(&ring, cx - 14.0f, cy - 14.0f, 28.0f, 28.0f);
        SolidBrush dot(Color(255, 10, 132, 255));
        g.FillEllipse(&dot, cx - 3.0f, cy - 3.0f, 6.0f, 6.0f);
    } else if (e->ptrMode == 2) {
        // Clicking: expanding pulse ring.
        float phase = 0.5f + 0.5f * std::sin(e->ptrPhase * 0.5f);
        float radius = 8.0f + phase * 12.0f;
        int alpha = static_cast<int>(220 * (1.0f - phase * 0.6f));
        Pen ring(Color(alpha, 255, 69, 58), 3.0f);
        g.DrawEllipse(&ring, cx - radius, cy - radius, radius * 2.0f, radius * 2.0f);
        SolidBrush dot(Color(255, 255, 255, 255));
        g.FillEllipse(&dot, cx - 4.0f, cy - 4.0f, 8.0f, 8.0f);
    } else {
        // Typing: three bouncing dots.
        SolidBrush dot(Color(255, 255, 255, 255));
        for (int i = 0; i < 3; ++i) {
            float off = std::sin(e->ptrPhase * 0.4f - i * 0.8f) * 4.0f;
            g.FillEllipse(&dot, static_cast<REAL>(8 + i * 12), cy - 3.0f + off, 6.0f, 6.0f);
        }
    }
    int x = static_cast<int>(e->ptrX) - size / 2;
    int y = static_cast<int>(e->ptrY) - size / 2;
    presentLayered(e->pointerHwnd, surface, x, y);
    ShowWindow(e->pointerHwnd, SW_SHOWNOACTIVATE);
}

// ---------------------------------------------------------------------------
// Invocation bar
// ---------------------------------------------------------------------------

constexpr int ID_INV_EDIT = 2001;
constexpr int ID_INV_STATUS = 2002;
constexpr int ID_INV_SEND = 2003;
constexpr int ID_INV_VOICE = 2004;
constexpr int ID_INV_TITLE = 2005;

LRESULT CALLBACK invocationBarProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam);
void hideInvocationBar(UiEngine* e);
void showInvocationBar(UiEngine* e, int focusVoice);

LRESULT CALLBACK invocationEditSubclassProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam, UINT_PTR, DWORD_PTR refData) {
    UiEngine* e = reinterpret_cast<UiEngine*>(refData);
    if (msg == WM_KEYDOWN && e) {
        if (wParam == VK_RETURN) {
            wchar_t buffer[2048]{};
            GetWindowTextW(hwnd, buffer, 2047);
            std::string text = utf8FromWide(buffer);
            if (!text.empty()) {
                fireAction(e, 5, text.c_str());
            }
            postCommand(e, [e] { hideInvocationBar(e); });
            return 0;
        }
        if (wParam == VK_ESCAPE) {
            fireAction(e, 12, "");
            postCommand(e, [e] { hideInvocationBar(e); });
            return 0;
        }
    }
    return DefSubclassProc(hwnd, msg, wParam, lParam);
}

void positionInvocationBar(HWND hwnd) {
    RECT workArea{};
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &workArea, 0);
    const int w = 520, h = 120;
    int x = workArea.left + (workArea.right - workArea.left - w) / 2;
    int y = workArea.bottom - h - 24;
    SetWindowPos(hwnd, HWND_TOPMOST, x, y, w, h, SWP_NOACTIVATE | SWP_SHOWWINDOW);
}

void showInvocationBar(UiEngine* e, int focusVoice) {
    if (!e->invocationHwnd) return;
    SetWindowTextW(e->invocationEdit, L"");
    SetWindowTextW(e->invocationStatus, wideFromUtf8(e->invocationStatusText.c_str()).c_str());
    positionInvocationBar(e->invocationHwnd);
    ShowWindow(e->invocationHwnd, SW_SHOWNOACTIVATE);
    e->invocationShown = true;
    if (focusVoice) {
        SetFocus(e->invocationEdit); // voice path focuses the field; mic starts via callback 6
    } else {
        SetFocus(e->invocationEdit);
    }
}

void hideInvocationBar(UiEngine* e) {
    if (e->invocationHwnd) {
        ShowWindow(e->invocationHwnd, SW_HIDE);
    }
    e->invocationShown = false;
}

void createInvocationBar(UiEngine* e) {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = DefWindowProcW;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"VersaillesInvocationBar";
    wc.hbrBackground = nullptr;
    RegisterClassExW(&wc);

    e->invocationHwnd = CreateWindowExW(
        WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
        L"VersaillesInvocationBar", L"Versailles",
        WS_POPUP | WS_BORDER,
        0, 0, 520, 120,
        nullptr, nullptr, wc.hInstance, nullptr
    );
    if (!e->invocationHwnd) return;

    // Dark mode + rounded corners.
    BOOL dark = TRUE;
    DwmSetWindowAttribute(e->invocationHwnd, 20 /*DWMWA_USE_IMMERSIVE_DARK_MODE*/, &dark, sizeof(dark));
    int corner = 2; // DWMWCP_ROUND
    DwmSetWindowAttribute(e->invocationHwnd, 33 /*DWMWA_WINDOW_CORNER_PREFERENCE*/, &corner, sizeof(corner));

    // Store engine for the dedicated window proc, then swap it in before
    // any child traffic arrives.
    SetWindowLongPtrW(e->invocationHwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(e));
    SetWindowLongPtrW(e->invocationHwnd, GWLP_WNDPROC, reinterpret_cast<LONG_PTR>(invocationBarProc));

    // Children.
    HWND title = CreateWindowExW(0, L"STATIC", L"Versailles", WS_CHILD | WS_VISIBLE,
                                 14, 10, 200, 20, e->invocationHwnd, reinterpret_cast<HMENU>(ID_INV_TITLE), wc.hInstance, nullptr);
    (void)title;
    e->invocationEdit = CreateWindowExW(WS_EX_CLIENTEDGE, L"EDIT", L"",
                                        WS_CHILD | WS_VISIBLE | ES_AUTOHSCROLL,
                                        14, 36, 380, 24, e->invocationHwnd, reinterpret_cast<HMENU>(ID_INV_EDIT), wc.hInstance, nullptr);
    e->invocationVoiceBtn = CreateWindowExW(0, L"BUTTON", L"Falar",
                                            WS_CHILD | WS_VISIBLE | BS_PUSHBUTTON,
                                            400, 34, 50, 28, e->invocationHwnd, reinterpret_cast<HMENU>(ID_INV_VOICE), wc.hInstance, nullptr);
    CreateWindowExW(0, L"BUTTON", L"Enviar",
                    WS_CHILD | WS_VISIBLE | BS_DEFPUSHBUTTON,
                    456, 34, 50, 28, e->invocationHwnd, reinterpret_cast<HMENU>(ID_INV_SEND), wc.hInstance, nullptr);
    e->invocationStatus = CreateWindowExW(0, L"STATIC", L"",
                                          WS_CHILD | WS_VISIBLE | SS_LEFT,
                                          14, 68, 492, 18, e->invocationHwnd, reinterpret_cast<HMENU>(ID_INV_STATUS), wc.hInstance, nullptr);
    HFONT uiFont = CreateFontW(-13, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
                               OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                               DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
    for (HWND child : {e->invocationEdit, e->invocationVoiceBtn, e->invocationStatus}) {
        SendMessageW(child, WM_SETFONT, reinterpret_cast<WPARAM>(uiFont), TRUE);
    }
#ifdef EM_SETCUEBANNER
    SendMessageW(e->invocationEdit, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(L"Descreva a tarefa ou fale..."));
#endif
    SetWindowSubclass(e->invocationEdit, invocationEditSubclassProc, 1, reinterpret_cast<DWORD_PTR>(e));
}

LRESULT CALLBACK invocationBarProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    UiEngine* eng = reinterpret_cast<UiEngine*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (msg == WM_COMMAND && eng) {
        int id = LOWORD(wParam);
        if (id == ID_INV_SEND) {
            wchar_t buffer[2048]{};
            GetWindowTextW(eng->invocationEdit, buffer, 2047);
            std::string text = utf8FromWide(buffer);
            if (!text.empty()) fireAction(eng, 5, text.c_str());
            hideInvocationBar(eng);
            return 0;
        }
        if (id == ID_INV_VOICE) {
            fireAction(eng, 6, "toggle");
            return 0;
        }
    }
    if (msg == WM_CTLCOLORSTATIC || msg == WM_CTLCOLOREDIT || msg == WM_CTLCOLORBTN) {
        HDC hdc = reinterpret_cast<HDC>(wParam);
        SetTextColor(hdc, RGB(230, 230, 235));
        SetBkColor(hdc, RGB(24, 26, 32));
        static HBRUSH darkBrush = CreateSolidBrush(RGB(24, 26, 32));
        return reinterpret_cast<LRESULT>(darkBrush);
    }
    if (msg == WM_ERASEBKGND) {
        return 1;
    }
    if (msg == WM_DESTROY) {
        if (eng) {
            eng->invocationHwnd = nullptr;
            eng->invocationEdit = nullptr;
            eng->invocationStatus = nullptr;
            eng->invocationVoiceBtn = nullptr;
        }
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

// ---------------------------------------------------------------------------
// Settings & onboarding window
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

std::string settingsFormJSON(UiEngine* e) {
    auto textOf = [](HWND hwnd) -> std::string {
        if (!hwnd) return {};
        int len = GetWindowTextLengthW(hwnd);
        if (len <= 0) return {};
        std::wstring buf(static_cast<size_t>(len + 1), L'\0');
        GetWindowTextW(hwnd, buf.data(), len + 1);
        buf.resize(static_cast<size_t>(len));
        return utf8FromWide(buf);
    };
    auto checkedOf = [](HWND hwnd) -> bool {
        return hwnd && SendMessageW(hwnd, BM_GETCHECK, 0, 0) == BST_CHECKED;
    };
    std::string provider;
    if (e->settingsProvider) {
        int sel = static_cast<int>(SendMessageW(e->settingsProvider, CB_GETCURSEL, 0, 0));
        if (sel >= 0) {
            wchar_t buf[64]{};
            SendMessageW(e->settingsProvider, CB_GETLBTEXT, sel, reinterpret_cast<LPARAM>(buf));
            provider = utf8FromWide(buf);
        }
    }
    std::string json = "{";
    json += "\"providerType\":\"" + jsonEscape(provider) + "\",";
    json += "\"baseURL\":\"" + jsonEscape(textOf(e->settingsBaseURL)) + "\",";
    json += "\"model\":\"" + jsonEscape(textOf(e->settingsModel)) + "\",";
    json += "\"apiKey\":\"" + jsonEscape(textOf(e->settingsApiKey)) + "\",";
    json += "\"sttEnabled\":" + std::string(checkedOf(e->settingsSttEnabled) ? "true" : "false") + ",";
    json += "\"sttModel\":\"" + jsonEscape(textOf(e->settingsSttModel)) + "\",";
    json += "\"silentMode\":" + std::string(checkedOf(e->settingsSilent) ? "true" : "false");
    json += "}";
    return json;
}

void populateSettingsForm(UiEngine* e, const std::string& json) {
    auto setText = [](HWND hwnd, const std::string& value) {
        if (hwnd) SetWindowTextW(hwnd, wideFromUtf8(value).c_str());
    };
    setText(e->settingsBaseURL, jsonGetString(json, "baseURL", ""));
    setText(e->settingsModel, jsonGetString(json, "model", ""));
    setText(e->settingsSttModel, jsonGetString(json, "sttModel", ""));
    // API key: the field is always cleared on open; a cue banner tells the
    // user an existing key is preserved when the field is left empty.
    bool hasKey = jsonGetBool(json, "hasApiKey", false);
    setText(e->settingsApiKey, "");
    if (e->settingsApiKey && hasKey) {
#ifdef EM_SETCUEBANNER
        SendMessageW(e->settingsApiKey, EM_SETCUEBANNER, TRUE, reinterpret_cast<LPARAM>(L"Chave ja salva (vazio mantem a atual)"));
#endif
    }
    if (e->settingsProvider) {
        std::string provider = jsonGetString(json, "providerType", "openAICompatible");
        std::wstring wanted = wideFromUtf8(provider);
        int count = static_cast<int>(SendMessageW(e->settingsProvider, CB_GETCOUNT, 0, 0));
        for (int i = 0; i < count; ++i) {
            wchar_t buf[64]{};
            SendMessageW(e->settingsProvider, CB_GETLBTEXT, i, reinterpret_cast<LPARAM>(buf));
            if (_wcsicmp(buf, wanted.c_str()) == 0) {
                SendMessageW(e->settingsProvider, CB_SETCURSEL, i, 0);
                break;
            }
        }
    }
    auto setCheck = [](HWND hwnd, bool on) {
        if (hwnd) SendMessageW(hwnd, BM_SETCHECK, on ? BST_CHECKED : BST_UNCHECKED, 0);
    };
    setCheck(e->settingsSttEnabled, jsonGetBool(json, "sttEnabled", false));
    setCheck(e->settingsSilent, jsonGetBool(json, "silentMode", false));
}

LRESULT CALLBACK settingsProc(HWND hwnd, UINT msg, WPARAM wParam, LPARAM lParam) {
    UiEngine* e = reinterpret_cast<UiEngine*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (msg == WM_COMMAND && e) {
        int id = LOWORD(wParam);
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
            ShowWindow(hwnd, SW_HIDE);
            return 0;
        }
    }
    if (msg == WM_CTLCOLORSTATIC || msg == WM_CTLCOLOREDIT || msg == WM_CTLCOLORBTN || msg == WM_CTLCOLORLISTBOX) {
        HDC hdc = reinterpret_cast<HDC>(wParam);
        SetTextColor(hdc, RGB(225, 225, 230));
        SetBkColor(hdc, RGB(24, 26, 32));
        static HBRUSH darkBrush = CreateSolidBrush(RGB(24, 26, 32));
        return reinterpret_cast<LRESULT>(darkBrush);
    }
    if (msg == WM_ERASEBKGND) {
        RECT rc{};
        GetClientRect(hwnd, &rc);
        HBRUSH bg = CreateSolidBrush(RGB(24, 26, 32));
        FillRect(reinterpret_cast<HDC>(wParam), &rc, bg);
        DeleteObject(bg);
        return 1;
    }
    if (msg == WM_DESTROY) {
        if (e) {
            e->settingsHwnd = nullptr;
            e->settingsProvider = nullptr;
            e->settingsBaseURL = nullptr;
            e->settingsModel = nullptr;
            e->settingsApiKey = nullptr;
            e->settingsSttEnabled = nullptr;
            e->settingsSttModel = nullptr;
            e->settingsSilent = nullptr;
            e->settingsStatus = nullptr;
        }
        return 0;
    }
    return DefWindowProcW(hwnd, msg, wParam, lParam);
}

HWND addLabel(HWND parent, const wchar_t* text, int x, int y, int w, int h, HFONT font) {
    HWND label = CreateWindowExW(0, L"STATIC", text, WS_CHILD | WS_VISIBLE,
                                 x, y, w, h, parent, nullptr, GetModuleHandleW(nullptr), nullptr);
    if (font) SendMessageW(label, WM_SETFONT, reinterpret_cast<WPARAM>(font), TRUE);
    return label;
}

HWND addEdit(HWND parent, int id, int x, int y, int w, int h, bool password, HFONT font) {
    DWORD style = WS_CHILD | WS_VISIBLE | ES_AUTOHSCROLL | WS_TABSTOP;
    if (password) style |= ES_PASSWORD;
    HWND edit = CreateWindowExW(WS_EX_CLIENTEDGE, L"EDIT", L"", style,
                                x, y, w, h, parent, reinterpret_cast<HMENU>(id), GetModuleHandleW(nullptr), nullptr);
    if (font) SendMessageW(edit, WM_SETFONT, reinterpret_cast<WPARAM>(font), TRUE);
    return edit;
}

HWND addButton(HWND parent, const wchar_t* text, int id, int x, int y, int w, int h, HFONT font) {
    HWND button = CreateWindowExW(0, L"BUTTON", text, WS_CHILD | WS_VISIBLE | BS_PUSHBUTTON | WS_TABSTOP,
                                  x, y, w, h, parent, reinterpret_cast<HMENU>(id), GetModuleHandleW(nullptr), nullptr);
    if (font) SendMessageW(button, WM_SETFONT, reinterpret_cast<WPARAM>(font), TRUE);
    return button;
}

void createSettingsWindow(UiEngine* e) {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = settingsProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.lpszClassName = L"VersaillesSettings";
    wc.hbrBackground = CreateSolidBrush(RGB(24, 26, 32));
    wc.hCursor = LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_ARROW));
    RegisterClassExW(&wc);

    e->settingsHwnd = CreateWindowExW(
        WS_EX_APPWINDOW,
        L"VersaillesSettings", L"Versailles - Configuracoes",
        WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX,
        CW_USEDEFAULT, CW_USEDEFAULT, 560, 640,
        nullptr, nullptr, wc.hInstance, nullptr
    );
    if (!e->settingsHwnd) return;
    SetWindowLongPtrW(e->settingsHwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(e));
    BOOL dark = TRUE;
    DwmSetWindowAttribute(e->settingsHwnd, 20, &dark, sizeof(dark));

    HFONT uiFont = CreateFontW(-14, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
                               OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                               DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
    HFONT boldFont = CreateFontW(-14, 0, 0, 0, FW_SEMIBOLD, 0, 0, 0, DEFAULT_CHARSET,
                                 OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                                 DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
    HFONT smallFont = CreateFontW(-12, 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
                                  OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                                  DEFAULT_PITCH | FF_SWISS, L"Segoe UI");

    int y = 16;
    addLabel(e->settingsHwnd, L"Provedor", 20, y, 200, 20, boldFont); y += 22;
    e->settingsProvider = CreateWindowExW(0, L"COMBOBOX", L"",
                                          WS_CHILD | WS_VISIBLE | CBS_DROPDOWNLIST | WS_VSCROLL | WS_TABSTOP,
                                          20, y, 500, 200, e->settingsHwnd, reinterpret_cast<HMENU>(ID_SET_PROVIDER), wc.hInstance, nullptr);
    SendMessageW(e->settingsProvider, WM_SETFONT, reinterpret_cast<WPARAM>(uiFont), TRUE);
    const wchar_t* providers[] = {L"openAICompatible", L"anthropic", L"gemini", L"jev"};
    for (auto* p : providers) SendMessageW(e->settingsProvider, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(p));
    SendMessageW(e->settingsProvider, CB_SETCURSEL, 0, 0);
    y += 34;

    addLabel(e->settingsHwnd, L"Base URL", 20, y, 200, 20, boldFont); y += 22;
    e->settingsBaseURL = addEdit(e->settingsHwnd, ID_SET_BASEURL, 20, y, 500, 24, false, uiFont); y += 34;

    addLabel(e->settingsHwnd, L"Modelo", 20, y, 200, 20, boldFont); y += 22;
    e->settingsModel = addEdit(e->settingsHwnd, ID_SET_MODEL, 20, y, 500, 24, false, uiFont); y += 34;

    addLabel(e->settingsHwnd, L"API Key", 20, y, 200, 20, boldFont); y += 22;
    e->settingsApiKey = addEdit(e->settingsHwnd, ID_SET_APIKEY, 20, y, 500, 24, true, uiFont); y += 34;

    e->settingsSttEnabled = CreateWindowExW(0, L"BUTTON", L"Reconhecimento de voz habilitado",
                                            WS_CHILD | WS_VISIBLE | BS_AUTOCHECKBOX | WS_TABSTOP,
                                            20, y, 260, 22, e->settingsHwnd, reinterpret_cast<HMENU>(ID_SET_STT_ENABLED), wc.hInstance, nullptr);
    SendMessageW(e->settingsSttEnabled, WM_SETFONT, reinterpret_cast<WPARAM>(uiFont), TRUE);
    e->settingsSilent = CreateWindowExW(0, L"BUTTON", L"Modo silencioso",
                                        WS_CHILD | WS_VISIBLE | BS_AUTOCHECKBOX | WS_TABSTOP,
                                        300, y, 160, 22, e->settingsHwnd, reinterpret_cast<HMENU>(ID_SET_SILENT), wc.hInstance, nullptr);
    SendMessageW(e->settingsSilent, WM_SETFONT, reinterpret_cast<WPARAM>(uiFont), TRUE);
    y += 30;

    addLabel(e->settingsHwnd, L"Modelo STT", 20, y, 200, 20, boldFont); y += 22;
    e->settingsSttModel = addEdit(e->settingsHwnd, ID_SET_STT_MODEL, 20, y, 500, 24, false, uiFont); y += 36;

    // Hardware & permissions summary (filled by Swift via initial JSON).
    addLabel(e->settingsHwnd, L"Hardware", 20, y, 200, 20, boldFont); y += 20;
    HWND hwLabel = CreateWindowExW(0, L"STATIC", L"",
                                   WS_CHILD | WS_VISIBLE | SS_LEFT,
                                   20, y, 500, 40, e->settingsHwnd, nullptr, wc.hInstance, nullptr);
    SendMessageW(hwLabel, WM_SETFONT, reinterpret_cast<WPARAM>(smallFont), TRUE);
    y += 44;
    addLabel(e->settingsHwnd, L"Permissoes", 20, y, 200, 20, boldFont); y += 20;
    HWND permLabel = CreateWindowExW(0, L"STATIC", L"",
                                     WS_CHILD | WS_VISIBLE | SS_LEFT,
                                     20, y, 500, 40, e->settingsHwnd, nullptr, wc.hInstance, nullptr);
    SendMessageW(permLabel, WM_SETFONT, reinterpret_cast<WPARAM>(smallFont), TRUE);
    y += 48;

    e->settingsStatus = CreateWindowExW(0, L"STATIC", L"",
                                        WS_CHILD | WS_VISIBLE | SS_LEFT,
                                        20, y, 500, 20, e->settingsHwnd, reinterpret_cast<HMENU>(ID_SET_STATUS), wc.hInstance, nullptr);
    SendMessageW(e->settingsStatus, WM_SETFONT, reinterpret_cast<WPARAM>(smallFont), TRUE);
    y += 30;

    addButton(e->settingsHwnd, L"Testar conexao", ID_SET_TEST, 20, y, 140, 30, uiFont);
    addButton(e->settingsHwnd, L"Salvar", ID_SET_SAVE, 180, y, 90, 30, uiFont);
    addButton(e->settingsHwnd, L"Fechar", ID_SET_CLOSE, 450, y, 90, 30, uiFont);

    // Store summary strings inside the window via window text on labels is
    // awkward; keep them in engine fields set by show_settings command.
    e->settingsOnboarding = false;
}

// ---------------------------------------------------------------------------
// Tray icon + menu
// ---------------------------------------------------------------------------

HICON createTrayIcon() {
    const int size = 32;
    HDC screen = GetDC(nullptr);
    HDC mem = CreateCompatibleDC(screen);
    HBITMAP bmp = CreateCompatibleBitmap(screen, size, size);
    HGDIOBJ oldBmp = SelectObject(mem, bmp);

    HBRUSH bg = CreateSolidBrush(RGB(18, 20, 26));
    HPEN border = CreatePen(PS_SOLID, 1, RGB(80, 84, 96));
    HGDIOBJ oldBrush = SelectObject(mem, bg);
    HGDIOBJ oldPen = SelectObject(mem, border);
    RoundRect(mem, 0, 0, size - 1, size - 1, 8, 8);

    SetBkMode(mem, TRANSPARENT);
    SetTextColor(mem, RGB(255, 255, 255));
    HFONT font = CreateFontW(19, 0, 0, 0, FW_BOLD, 0, 0, 0, DEFAULT_CHARSET,
                             OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
                             DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
    HGDIOBJ oldFont = SelectObject(mem, font);
    RECT tr{0, 1, size, size};
    DrawTextW(mem, L"V", -1, &tr, DT_CENTER | DT_VCENTER | DT_SINGLELINE);

    SelectObject(mem, oldFont);
    DeleteObject(font);
    SelectObject(mem, oldBrush);
    SelectObject(mem, oldPen);
    DeleteObject(bg);
    DeleteObject(border);
    SelectObject(mem, oldBmp);

    // Mask: 1 bits are transparent. Start all-transparent, draw the opaque
    // rounded square in black.
    HBITMAP mask = CreateBitmap(size, size, 1, 1, nullptr);
    HDC mdc = CreateCompatibleDC(screen);
    HGDIOBJ oldMask = SelectObject(mdc, mask);
    HBRUSH white = static_cast<HBRUSH>(GetStockObject(WHITE_BRUSH));
    RECT full{0, 0, size, size};
    FillRect(mdc, &full, white);
    HBRUSH black = static_cast<HBRUSH>(GetStockObject(BLACK_BRUSH));
    SelectObject(mdc, black);
    RoundRect(mdc, 0, 0, size - 1, size - 1, 8, 8);
    SelectObject(mdc, oldMask);
    DeleteDC(mdc);

    ICONINFO ii{};
    ii.fIcon = TRUE;
    ii.hbmColor = bmp;
    ii.hbmMask = mask;
    HICON icon = CreateIconIndirect(&ii);

    DeleteObject(bmp);
    DeleteObject(mask);
    SelectObject(mem, oldBmp);
    DeleteDC(mem);
    ReleaseDC(nullptr, screen);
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
    AppendMenuW(menu, MF_STRING, ID_TRAY_CONFIG, L"Configuracoes...");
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
    case WM_LBUTTONDOWN: {
        if (!e) break;
        int x = GET_X_LPARAM(lParam), y = GET_Y_LPARAM(lParam);
        // Hit rects are stored in window coords; pillScreenRect gives origin.
        std::lock_guard<std::mutex> lock(e->pillRectMutex);
        int ox = e->pillScreenRect.left, oy = e->pillScreenRect.top;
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
        if (inside(e->pillStopRectLocal)) {
            fireAction(e, 1, "");
            return 0;
        }
        (void)ox; (void)oy;
        return 0;
    }
    case WM_TIMER:
        if (wParam == IDT_PILL_ANIM && e) {
            e->pillAnimPhase++;
            if (e->pillState == 4) {
                // 100ms tick -> decrement the seconds countdown once/sec.
                if (e->pillAnimPhase % 10 == 0) {
                    e->confirmRemaining--;
                    if (e->confirmRemaining <= 0) {
                        fireAction(e, 3, e->confirmId.c_str());
                        postCommand(e, [e] { hidePill(e); });
                        return 0;
                    }
                }
            }
            if (e->pillVisible.load()) renderPill(e);
            return 0;
        }
        break;
    case WM_DESTROY:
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
            e->hlPhase++;
            renderHighlight(e);
            return 0;
        }
        if (wParam == IDT_POINTER_PULSE) {
            e->ptrPhase++;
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
        if (e && wParam == HOTKEY_ID) {
            fireAction(e, 4, "");
        }
        return 0;
    case WM_COMMAND:
        // Invocation/settings children report here only if parented to host;
        // they are parented to their own windows, handled there.
        break;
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

    registerOverlayClasses();

    // Pill (created hidden; shown via UpdateLayeredWindow).
    e->pillHwnd = createOverlayWindow(L"VersaillesPill", pillProc, 8, 8);
    if (e->pillHwnd) {
        excludeFromCapture(e->pillHwnd);
        ShowWindow(e->pillHwnd, SW_HIDE);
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
        // Default hotkey Ctrl+Alt+Space.
        RegisterHotKey(e->hostHwnd, HOTKEY_ID, MOD_CONTROL | MOD_ALT, VK_SPACE);
        e->registeredHotkeyMods = MOD_CONTROL | MOD_ALT;
        e->registeredHotkeyVk = VK_SPACE;
        createInvocationBar(e);
        createSettingsWindow(e);
    }

    SetEvent(e->readyEvent);

    MSG msg{};
    while (!e->stopRequested.load() && GetMessageW(&msg, nullptr, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }

    // Cleanup (timers die with their windows).
    if (e->registeredHotkeyVk) {
        UnregisterHotKey(e->hostHwnd, HOTKEY_ID);
    }
    removeTrayIcon(e);
    if (e->trayIconHandle) {
        DestroyIcon(e->trayIconHandle);
        e->trayIconHandle = nullptr;
    }
    if (e->invocationEdit) {
        RemoveWindowSubclass(e->invocationEdit, invocationEditSubclassProc, 1);
    }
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

// ---------------------------------------------------------------------------
// Local hit-rect storage for the pill (window coords)
// ---------------------------------------------------------------------------
// (Declared on UiEngine via pillApproveRectLocal etc.; assigned in renderPill.)

} // namespace

// UiEngine needs the local rect fields; add them via a small extension struct
// trick is not possible in C++, so they live in the anonymous namespace above.
// We declare them here by patching the struct through a derived layout is NOT
// viable; instead the fields were omitted — see note at bottom of file.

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
        e->pillState = state_code;
        e->pillTitle = title;
        e->pillDetail = detail;
        if (e->pillHwnd) {
            renderPill(e);
            // Ensure animation timer runs (confirmation countdown is
            // driven by the same 100ms tick in pillProc).
            SetTimer(e->pillHwnd, IDT_PILL_ANIM, 100, nullptr);
        }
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
        if (e->hlVisible) {
            renderHighlight(e);
            SetTimer(e->highlightHwnd, IDT_HIGHLIGHT_PULSE, style == 2 ? 50 : 500, nullptr);
        } else {
            if (e->highlightHwnd) ShowWindow(e->highlightHwnd, SW_HIDE);
            KillTimer(e->highlightHwnd, IDT_HIGHLIGHT_PULSE);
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
            renderPointer(e);
            SetTimer(e->pointerHwnd, IDT_POINTER_PULSE, 50, nullptr);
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
        e->confirmRemaining = timeout_seconds > 0 ? timeout_seconds : 30;
        e->pillState = 4;
        renderPill(e);
        SetTimer(e->pillHwnd, IDT_PILL_ANIM, 100, nullptr);
    });
}

void versailles_win_ui_overlay_hide(void* handle) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e] {
        hidePill(e);
        KillTimer(e->pillHwnd, IDT_PILL_ANIM);
    });
}

int versailles_win_ui_is_own_point(void* handle, double x, double y) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return 0;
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
        if (e->invocationStatus) {
            SetWindowTextW(e->invocationStatus, wideFromUtf8(status).c_str());
        }
    });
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
        // Hardware/permissions summaries live in the JSON too; append them
        // to the status area is not possible without dedicated labels, so
        // they are shown via the status line when present.
        std::string hw = jsonGetString(json, "hardwareSummary", "");
        std::string perm = jsonGetString(json, "permissionsSummary", "");
        std::string combined = hw;
        if (!perm.empty()) combined += (combined.empty() ? "" : "\n") + perm;
        if (e->settingsStatus && !combined.empty()) {
            SetWindowTextW(e->settingsStatus, wideFromUtf8(combined).c_str());
        }
        ShowWindow(e->settingsHwnd, SW_SHOW);
        SetForegroundWindow(e->settingsHwnd);
    });
}

void versailles_win_ui_settings_set_test_result(void* handle, const char* message_utf8, int ok) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e) return;
    postCommand(e, [e, message = std::string(message_utf8 ? message_utf8 : ""), ok] {
        e->settingsStatusText = message;
        e->settingsStatusOk = ok;
        if (e->settingsStatus) {
            SetWindowTextW(e->settingsStatus, wideFromUtf8(message).c_str());
        }
    });
}

int versailles_win_ui_set_hotkey(void* handle, unsigned int modifiers, unsigned int vk) {
    UiEngine* e = static_cast<UiEngine*>(handle);
    if (!e || !e->hostHwnd) return 0;
    // Must run on the UI thread; marshal synchronously via SendMessage.
    struct HotkeyResult { int ok = 0; };
    // Simple approach: post a command and report via a posted result is
    // racy; instead use SendMessage to the host for synchronous handling.
    // We implement it by queuing and waiting on an event.
    HANDLE done = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    int result = 0;
    postCommand(e, [e, modifiers, vk, done, &result] {
        if (e->registeredHotkeyVk) {
            UnregisterHotKey(e->hostHwnd, HOTKEY_ID);
            e->registeredHotkeyVk = 0;
        }
        if (vk != 0 && RegisterHotKey(e->hostHwnd, HOTKEY_ID, modifiers, vk)) {
            e->registeredHotkeyMods = modifiers;
            e->registeredHotkeyVk = vk;
            result = 1;
        }
        SetEvent(done);
    });
    WaitForSingleObject(done, 3000);
    CloseHandle(done);
    return result;
}

} // extern "C"
