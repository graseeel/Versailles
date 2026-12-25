// win_setup.h - Visuals and layout helpers for the seven-step setup mode of win_settings.cpp.
//
// Draws the static illustrations (last frame of the Mac scenes, matching reduced motion) and the setup header/progress
// capsules. Included only by win_settings.cpp inside namespace settings.
#pragma once

#include "dobra.h"

#include <algorithm>
#include <cmath>
#include <string>

namespace settings_setup {

using Gdiplus::Color;
using Gdiplus::Font;
using Gdiplus::FontFamily;
using Gdiplus::FontStyleBold;
using Gdiplus::FontStyleRegular;
using Gdiplus::Graphics;
using Gdiplus::GraphicsPath;
using Gdiplus::GraphicsState;
using Gdiplus::LinearGradientBrush;
using Gdiplus::LinearGradientModeVertical;
using Gdiplus::Pen;
using Gdiplus::PointF;
using Gdiplus::REAL;
using Gdiplus::RectF;
using Gdiplus::SolidBrush;
using Gdiplus::StringAlignmentCenter;
using Gdiplus::StringAlignmentFar;
using Gdiplus::StringAlignmentNear;
using Gdiplus::StringFormat;
using Gdiplus::UnitPixel;

constexpr int kSetupWidth = 864, kSetupHeight = 554;
constexpr int kSetupWideCutoff = 805;
constexpr int kSetupHeader = 66;
constexpr int kSetupSideWide = 48, kSetupSideNarrow = 24;
constexpr int kSetupColumnGap = 28;
constexpr int kSetupMinStageHeight = 368;
constexpr int kSetupFooterMarginWide = 42, kSetupFooterMarginNarrow = 24;

inline REAL px(double pt, UINT dpi) { return static_cast<REAL>(pt * dpi / 96.0); }

inline void drawRoundBox(Graphics& g, const RectF& r, REAL radius, const Color& fill,
                         const Color& border = Color(0, 0, 0, 0), REAL thick = 1) {
    RectF area = r;
    if (border.GetA()) area.Inflate(-thick / 2, -thick / 2);
    GraphicsPath path;
    dobra::roundRect(path, area, radius);
    if (fill.GetA()) {
        SolidBrush brush(fill);
        g.FillPath(&brush, &path);
    }
    if (border.GetA()) {
        Pen pen(border, thick);
        g.DrawPath(&pen, &path);
    }
}

inline void drawString(Graphics& g, const std::wstring& text, const RectF& r, REAL sizePx, bool bold,
                       const Color& color, Gdiplus::StringAlignment align = StringAlignmentCenter,
                       Gdiplus::StringAlignment lineAlign = StringAlignmentCenter) {
    FontFamily family(L"Segoe UI Variable Display");
    FontFamily fallback(L"Segoe UI");
    const FontFamily& used = family.IsAvailable() ? family : fallback;
    Font font(&used, sizePx, bold ? FontStyleBold : FontStyleRegular, UnitPixel);
    StringFormat format;
    format.SetAlignment(align);
    format.SetLineAlignment(lineAlign);
    format.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
    SolidBrush brush(color);
    g.DrawString(text.c_str(), static_cast<INT>(text.size()), &font, r, &format, &brush);
}

// The seven progress pills on the right of the setup header.
inline void drawProgressPills(Graphics& g, const RECT& r, int step, int total, const Color& accent,
                              const Color& inactive, UINT dpi) {
    const int count = (std::max)(1, total);
    const int active = (std::max)(0, (std::min)(count - 1, step - 1));
    const REAL dot = px(7, dpi), wide = px(29, dpi), gap = px(6, dpi);
    const REAL totalW = wide + dot * (count - 1) + gap * (count - 1);
    REAL x = r.right - totalW;
    const REAL y = r.top + (r.bottom - r.top - dot) / 2.0f;
    for (int i = 0; i < count; ++i) {
        const REAL w = i == active ? wide : dot;
        drawRoundBox(g, RectF(x, y, w, dot), dot / 2.0f, i <= active ? accent : inactive);
        x += w + gap;
    }
}

// The setup header: Versailles ribbon + wordmark on the left. Progress pills live in their own accessible control.
inline void drawHeader(Graphics& g, const RECT& client, const Color& windowBg, const Color& textColor, UINT dpi) {
    g.Clear(windowBg);
    const REAL x = px(34, dpi);
    const REAL ribbonSize = px(22, dpi);
    const REAL headerH = px(kSetupHeader, dpi);
    const REAL y = (headerH - ribbonSize) / 2.0f;
    dobra::ribbon(g, x, y, ribbonSize);
    drawString(g, L"Versailles", RectF(x + ribbonSize + px(8, dpi), 0, px(160, dpi), headerH),
               px(17, dpi), true, textColor, StringAlignmentNear, StringAlignmentCenter);
}

// Static last frame of the Mac's CalendarDemo (Friday 19, clock at 10:00, dark pill with ribbon, pointer).
inline void drawCalendarScene(Graphics& g, const RECT& r, const std::wstring& extra, bool light, UINT dpi) {
    std::wstring day = L"SEX", prompt = L"Mude para sexta, \x00E0s 10h";
    if (const size_t sep = extra.find(L'\x1F'); sep != std::wstring::npos) {
        day = extra.substr(0, sep);
        prompt = extra.substr(sep + 1);
    } else if (!extra.empty()) {
        prompt = extra;
    }

    const REAL rw = static_cast<REAL>(r.right - r.left);
    const REAL rh = static_cast<REAL>(r.bottom - r.top);
    const REAL scale = (std::min)(rw / 360.0f, rh / 316.0f);
    const REAL cx = r.left + rw / 2.0f;
    const REAL cy = r.top + rh / 2.0f;

    const GraphicsState saved = g.Save();
    g.TranslateTransform(cx, cy);
    g.ScaleTransform(scale, scale);

    // Calendar card slightly tilted.
    {
        const GraphicsState calState = g.Save();
        g.TranslateTransform(-10.0f, -24.0f);
        g.RotateTransform(5.5f);

        const RectF sheet(-96.0f, -104.0f, 192.0f, 208.0f);
        dobra::shadow(g, sheet, 26.0f, 12.0f, 10.0f, 0x000000, light ? 0.16 : 0.34);
        // Stacked back pages.
        for (int i = 2; i >= 1; --i) {
            RectF back = sheet;
            back.Offset(static_cast<REAL>(i * 3), static_cast<REAL>(i * 4));
            drawRoundBox(g, back, 26.0f, dobra::rgb(0xffffff), dobra::rgb(0x8899aa, 0.35), 1.0f);
        }
        // Main sheet clipped to rounded rectangle.
        GraphicsPath clipPath;
        dobra::roundRect(clipPath, sheet, 26.0f);
        g.SetClip(&clipPath);
        SolidBrush pageFill(dobra::rgb(0xf7fafc));
        g.FillRectangle(&pageFill, sheet);
        RectF header(sheet.X, sheet.Y, sheet.Width, 54.0f);
        LinearGradientBrush headBrush(header, dobra::rgb(0x1b3469), dobra::rgb(0x142449), LinearGradientModeVertical);
        g.FillRectangle(&headBrush, header);
        g.ResetClip();
        Pen cardBorder(dobra::rgb(0x142449, 0.18), 1.0f);
        g.DrawPath(&cardBorder, &clipPath);

        drawString(g, day, header, 19.0f, true, dobra::rgb(0xffffff));
        drawString(g, L"19", RectF(sheet.X, sheet.Y + 46.0f, sheet.Width, sheet.Height - 46.0f),
                   112.0f, true, dobra::rgb(0x141b23));

        // Two binder rings at top.
        for (REAL rx : {-48.0f, 36.0f}) {
            RectF ring(rx, sheet.Y - 14.0f, 12.0f, 30.0f);
            LinearGradientBrush metal(ring, dobra::rgb(0xffffff), dobra::rgb(0x9fb0ba), LinearGradientModeVertical);
            GraphicsPath rp;
            dobra::roundRect(rp, ring, 6.0f);
            g.FillPath(&metal, &rp);
            Pen rpen(dobra::rgb(0x556470, 0.6), 1.0f);
            g.DrawPath(&rpen, &rp);
        }
        g.Restore(calState);
    }

    // Analog clock at bottom-right, showing 10:00.
    {
        const GraphicsState clkState = g.Save();
        g.TranslateTransform(86.0f, 44.0f);
        g.RotateTransform(8.0f);
        const REAL radius = 56.0f;
        const RectF face(-radius, -radius, radius * 2, radius * 2);
        dobra::shadow(g, face, radius, 8.0f, 8.0f, 0x000000, light ? 0.16 : 0.34);
        LinearGradientBrush dial(face, dobra::rgb(0xffffff), dobra::rgb(0xd6e8ea), LinearGradientModeVertical);
        g.FillEllipse(&dial, face);
        Pen rim(dobra::rgb(0xffffff), 2.0f);
        g.DrawEllipse(&rim, face);

        for (int i = 0; i < 12; ++i) {
            const double angle = i * 3.14159265358979 / 6.0;
            const REAL s1 = std::sin(static_cast<REAL>(angle)), c1 = std::cos(static_cast<REAL>(angle));
            Pen tick(dobra::rgb(0x151d26, i % 3 == 0 ? 0.9 : 0.45), i % 3 == 0 ? 2.0f : 1.2f);
            g.DrawLine(&tick, s1 * 42.0f, -c1 * 42.0f, s1 * 49.0f, -c1 * 49.0f);
        }
        // Hour hand at 10 (-60 deg), minute hand at 12 (0 deg).
        Pen hourHand(dobra::rgb(0x151d26), 4.0f);
        hourHand.SetStartCap(Gdiplus::LineCapRound);
        hourHand.SetEndCap(Gdiplus::LineCapRound);
        g.DrawLine(&hourHand, 0.0f, 0.0f, -24.0f, -14.0f);
        Pen minHand(dobra::rgb(0x151d26), 3.0f);
        minHand.SetStartCap(Gdiplus::LineCapRound);
        minHand.SetEndCap(Gdiplus::LineCapRound);
        g.DrawLine(&minHand, 0.0f, 0.0f, 0.0f, -38.0f);
        SolidBrush hub(dobra::rgb(0xdc2626));
        g.FillEllipse(&hub, -4.5f, -4.5f, 9.0f, 9.0f);
        g.Restore(clkState);
    }

    // Floating dark prompt pill at bottom-left.
    {
        const RectF pill(-156.0f, 96.0f, 246.0f, 40.0f);
        dobra::shadow(g, pill, 20.0f, 7.0f, 6.0f, 0x000000, 0.24);
        GraphicsPath pp;
        dobra::roundRect(pp, pill, 20.0f);
        LinearGradientBrush pbg(pill, dobra::rgb(0x303640), dobra::rgb(0x111720), LinearGradientModeVertical);
        g.FillPath(&pbg, &pp);
        Pen pborder(dobra::rgb(0xffffff, 0.22), 1.0f);
        g.DrawPath(&pborder, &pp);
        dobra::ribbon(g, pill.X + 10.0f, pill.Y + 9.0f, 22.0f);
        drawString(g, prompt, RectF(pill.X + 36.0f, pill.Y, pill.Width - 46.0f, pill.Height),
                   13.5f, false, dobra::rgb(0xffffff), StringAlignmentNear, StringAlignmentCenter);
    }

    // Small pointer arrow near bottom-left of the calendar.
    {
        const GraphicsState ptrState = g.Save();
        g.TranslateTransform(-112.0f, 42.0f);
        PointF arrow[] = {{0, 0}, {0, 28}, {7, 22}, {13, 32}, {17, 29}, {11, 19}, {20, 19}};
        SolidBrush body(dobra::rgb(0x111720));
        Pen edge(dobra::rgb(0xffffff), 2.0f);
        g.FillPolygon(&body, arrow, 7);
        g.DrawPolygon(&edge, arrow, 7);
        g.Restore(ptrState);
    }

    g.Restore(saved);
    (void)dpi;
}

// Static last frame of CalculatorDemo: "42" lit up when success, "0" muted before.
inline void drawCalculatorScene(Graphics& g, const RECT& r, bool success, bool light, UINT dpi) {
    const REAL rw = static_cast<REAL>(r.right - r.left);
    const REAL rh = static_cast<REAL>(r.bottom - r.top);
    const REAL scale = (std::min)(rw / 270.0f, rh / 300.0f);
    const REAL cx = r.left + rw / 2.0f;
    const REAL cy = r.top + rh / 2.0f;

    const GraphicsState saved = g.Save();
    g.TranslateTransform(cx, cy);
    g.ScaleTransform(scale, scale);
    g.RotateTransform(-4.0f);

    const double alpha = success ? 1.0 : 0.62;
    const RectF body(-112.0f, -138.0f, 224.0f, 276.0f);
    dobra::shadow(g, body, 26.0f, 10.0f, 10.0f, 0x000000, (light ? 0.18 : 0.35) * alpha);
    GraphicsPath bp;
    dobra::roundRect(bp, body, 26.0f);
    LinearGradientBrush bg(body, dobra::rgb(0x2c3846, alpha), dobra::rgb(0x19212a, alpha), LinearGradientModeVertical);
    g.FillPath(&bg, &bp);
    Pen edge(dobra::rgb(0xffffff, 0.22 * alpha), 1.2f);
    g.DrawPath(&edge, &bp);

    drawString(g, success ? L"42" : L"0", RectF(body.X + 16.0f, body.Y + 14.0f, body.Width - 36.0f, 52.0f),
               42.0f, false, dobra::rgb(0xffffff, alpha), StringAlignmentFar, StringAlignmentCenter);

    const wchar_t* keys[16] = {L"7", L"8", L"9", L"\x00F7", L"4", L"5", L"6", L"\x00D7",
                               L"1", L"2", L"3", L"\x2212", L"0", L",", L"=", L"+"};
    const REAL startX = body.X + 18.0f, startY = body.Y + 74.0f, btn = 40.0f, gap = 8.0f;
    for (int row = 0; row < 4; ++row) {
        for (int col = 0; col < 4; ++col) {
            const RectF cell(startX + col * (btn + gap), startY + row * (btn + gap), btn, btn);
            SolidBrush fill(col == 3 ? dobra::rgb(0xf59e0b, alpha) : dobra::rgb(0xffffff, 0.16 * alpha));
            g.FillEllipse(&fill, cell);
            drawString(g, keys[row * 4 + col], cell, 18.0f, true, dobra::rgb(0xffffff, alpha));
        }
    }

    g.Restore(saved);
    (void)dpi;
}

// Static last frame of CompletionDemo: large DobraRibbon inside a dark rounded tile.
inline void drawCompletionScene(Graphics& g, const RECT& r, const Color& accent, bool light, UINT dpi) {
    const REAL rw = static_cast<REAL>(r.right - r.left);
    const REAL rh = static_cast<REAL>(r.bottom - r.top);
    const REAL tile = (std::min)(px(164, dpi), (std::min)(rw - px(16, dpi), rh - px(16, dpi)));
    const RectF box(r.left + (rw - tile) / 2.0f, r.top + (rh - tile) / 2.0f, tile, tile);
    const REAL radius = tile * 0.24f;
    dobra::shadow(g, box, radius, px(10, dpi), px(8, dpi), 0x000000, light ? 0.18 : 0.36);
    GraphicsPath path;
    dobra::roundRect(path, box, radius);
    LinearGradientBrush bg(box, dobra::rgb(0x222630), dobra::rgb(0x111318), LinearGradientModeVertical);
    g.FillPath(&bg, &path);
    Pen rim(accent, px(1.5, dpi));
    g.DrawPath(&rim, &path);
    const REAL ribbon = tile * 0.68f;
    dobra::ribbon(g, box.X + (tile - ribbon) / 2.0f, box.Y + (tile - ribbon) / 2.0f, ribbon);
}

} // namespace settings_setup
