// dobra.h - The "Dobra" look of the Mac app's overlay, drawn with GDI+.
//
// Colors, shapes and motion are the ones of Sources/VersaillesMac/Overlay
// (DobraArtwork, DobraTheme, DobraPill, DobraLayout, AzougueCursor), Liquid Glass theme.
// Sizes are in points: callers pass the pixels per point.
#pragma once

#include <windows.h>
#include <gdiplus.h>

#include <algorithm>
#include <cmath>
#include <vector>

#include "liquid.h"

namespace dobra {

using namespace Gdiplus;

constexpr int kAction = 0xa9edff;
constexpr int kReflection = 0x65f3ff;
constexpr int kPrimaryButtonText = 0x061432;
constexpr float kCapsule = 56; // height of a pill with one line

inline Color rgb(int value, double alpha = 1) {
    return Color(static_cast<BYTE>(alpha * 255 + 0.5), (value >> 16) & 255, (value >> 8) & 255, value & 255);
}

inline double seconds() {
    static const double frequency = [] { LARGE_INTEGER f; QueryPerformanceFrequency(&f); return static_cast<double>(f.QuadPart); }();
    LARGE_INTEGER t;
    QueryPerformanceCounter(&t);
    return t.QuadPart / frequency;
}

// ---------------------------------------------------------------------------
// Motion (DobraMotion)
// ---------------------------------------------------------------------------

inline double ease(double value) {
    const double t = (std::min)(1.0, (std::max)(0.0, value));
    return t * t * (3 - 2 * t);
}

inline double spring(double time, double response, double damping) {
    const double t = (std::max)(0.0, time) * 2 * 3.14159265358979 / response;
    const double f = std::sqrt(1 - damping * damping);
    return 1 - std::exp(-damping * t) * (std::cos(f * t) + damping / f * std::sin(f * t));
}

inline bool reducedMotion() {
    BOOL animated = TRUE;
    SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &animated, 0);
    return !animated;
}

struct Motion {
    double start = 0;
    double asked = 0;
    bool opening = false;
    bool closing = false;
    double fromWidth = kCapsule, toWidth = kCapsule;
    double fromHeight = kCapsule, toHeight = kCapsule;
    double fromContent = 0; // 1: the words on screen stay as they are

    struct Frame {
        double width, height, content, opacity;
        double drop; // < 0: no drop on screen
        bool done;
        double offset() const { return drop < 0 ? 0 : 64 * (ease(drop / 0.46) - 1); }
    };

    double duration() const { return closing ? 0.657 : opening ? 0.85 : 0.38; }

    // Seconds from `start` until the words can be read.
    double readable() const { return closing ? 0 : opening ? 0.62 : 0.16; }

    // Still, of this size: where the next motion starts from.
    static Motion resting(double now, double width, double height) {
        Motion m;
        m.start = m.asked = now - 10;
        m.fromWidth = m.toWidth = width;
        m.fromHeight = m.toHeight = height;
        return m;
    }

    Frame frame(double now) const {
        const double t = (std::max)(0.0, now - start);
        const double shrinking = (std::max)(0.0, now - asked - 0.05 * fromContent);
        const double drop = closing ? 0.49 - (std::max)(0.0, t - 0.265) * 1.25 : opening ? t : 0.49;
        const double age = opening ? t - 0.42 : closing ? shrinking : t;
        const double pull = spring(age, opening ? 0.41281 : closing ? 0.28 : 0.32, opening ? 0.96 : closing ? 0.9 : 0.84);
        const double settle = opening ? ease((t - 0.64) / 0.21) : (t >= duration() ? 1.0 : 0.0);
        const double progress = pull + (1 - pull) * settle;
        Frame f;
        f.width = std::max<double>(kCapsule, fromWidth + (toWidth - fromWidth) * progress);
        f.height = std::max<double>(kCapsule, fromHeight + (toHeight - fromHeight) * (std::min)(1.0, progress));
        f.drop = drop < 0.49 ? (std::max)(0.0, drop) : -1;
        f.opacity = ease((drop - 0.305) / 0.185);
        f.content = closing ? fromContent * (1 - ease((now - asked) / 0.1))
                            : fromContent + (1 - fromContent) * ease(age / (opening ? 0.2 : 0.16));
        f.done = t >= duration();
        return f;
    }

    // Goes on from what is on screen when a new state or a dismissal interrupts the last motion.
    static Motion transition(const Motion* previous, double now, double width, double height, bool closing, bool newWords) {
        Motion m;
        const Frame f = previous ? previous->frame(now) : Frame{kCapsule, kCapsule, 0, 0, 0, false};
        const bool dropping = f.drop >= 0;
        m.closing = closing;
        m.opening = !closing && dropping;
        m.start = now - (!dropping ? 0 : closing ? 0.265 + (0.49 - f.drop) / 1.25 : f.drop);
        m.asked = now;
        m.fromWidth = m.opening ? kCapsule : f.width;
        m.fromHeight = m.opening ? kCapsule : f.height;
        m.toWidth = closing ? kCapsule : width;
        m.toHeight = closing ? kCapsule : height;
        m.fromContent = closing || !newWords ? f.content : 0;
        return m;
    }
};

// One length of the pill on its spring (DobraSpring). A new target starts from where the length is and how fast it goes, so an
// answer that grows while the pill is still opening never makes it stop or jump.
struct Spring {
    static constexpr double duration = 0.6;
    double start = 0, target = 0, displacement = 0, velocity = 0;

    void rest(double value) {
        target = value;
        start = displacement = velocity = 0;
    }

    void move(double to, double now) {
        if (to == target) return;
        double speed = 0;
        const double from = at(now, speed);
        start = now;
        target = to;
        displacement = from - to;
        velocity = speed;
    }

    double value(double now) const {
        double speed = 0;
        return at(now, speed);
    }

    bool moving(double now) const { return (displacement != 0 || velocity != 0) && now - start < duration; }

private:
    double at(double now, double& speed) const {
        const double t = (std::max)(0.0, now - start);
        speed = 0;
        if (!moving(now)) return target;
        const double omega = 2 * 3.14159265358979 / 0.34, decay = 0.9 * omega, wave = omega * std::sqrt(1 - 0.9 * 0.9);
        const double b = (velocity + decay * displacement) / wave;
        const double envelope = std::exp(-decay * t), c = std::cos(wave * t), s = std::sin(wave * t);
        const double x = envelope * (displacement * c + b * s);
        const double v = envelope * ((b * wave - decay * displacement) * c - (displacement * wave + decay * b) * s);
        // The last of it is taken to zero before the drawing stops.
        const double rest = 1 - ease((t - 0.4) / (duration - 0.4));
        speed = v * rest;
        return target + x * rest;
    }
};

// ---------------------------------------------------------------------------
// Drawing helpers
// ---------------------------------------------------------------------------

struct Stop { float at; Color color; };

inline void setStops(LinearGradientBrush& brush, const std::vector<Stop>& stops) {
    std::vector<Color> colors;
    std::vector<REAL> places;
    for (const Stop& stop : stops) { colors.push_back(stop.color); places.push_back(stop.at); }
    brush.SetInterpolationColors(colors.data(), places.data(), static_cast<INT>(stops.size()));
    brush.SetWrapMode(WrapModeTileFlipXY);
}

inline std::vector<Stop> evenly(std::initializer_list<Color> colors) {
    std::vector<Stop> stops;
    for (const Color& color : colors) stops.push_back({static_cast<float>(stops.size()) / (colors.size() - 1), color});
    return stops;
}

inline void roundRect(GraphicsPath& path, const RectF& r, REAL radius) {
    const REAL d = (std::min)(radius * 2, (std::min)(r.Width, r.Height));
    path.Reset();
    path.AddArc(r.X, r.Y, d, d, 180, 90);
    path.AddArc(r.GetRight() - d, r.Y, d, d, 270, 90);
    path.AddArc(r.GetRight() - d, r.GetBottom() - d, d, d, 0, 90);
    path.AddArc(r.X, r.GetBottom() - d, d, d, 90, 90);
    path.CloseFigure();
}

// GDI+ has no blur: nested shapes add up to the shadow's soft edge.
inline void shadow(Graphics& g, const RectF& r, REAL radius, REAL blur, REAL down, int color, double opacity) {
    const int layers = (std::max)(4, static_cast<int>(blur));
    const double each = 1 - std::pow(1 - opacity, 1.0 / layers);
    SolidBrush brush(rgb(color, each));
    for (int i = 0; i < layers; ++i) {
        const REAL grow = blur * (1 - 2.0f * i / (layers - 1));
        RectF layer(r.X - grow, r.Y - grow + down, r.Width + 2 * grow, r.Height + 2 * grow);
        if (layer.Width <= 0 || layer.Height <= 0) break;
        GraphicsPath path;
        roundRect(path, layer, std::max<REAL>(1, radius + grow));
        g.FillPath(&brush, &path);
    }
}

// The words and the marks over the surfaces (DobraPalette): the glass follows Windows' light, dark or high-contrast mode, and
// navy and paper are the person's choice.
struct Inks { bool light; int text, detail, error, interrupted, confirmation, accent; };

inline int sysHex(int index) {
    const COLORREF c = GetSysColor(index);
    return (static_cast<int>(GetRValue(c)) << 16) | (static_cast<int>(GetGValue(c)) << 8) | static_cast<int>(GetBValue(c));
}

inline Inks inks() {
    if (liquid::highContrast()) {
        const COLORREF win = GetSysColor(COLOR_WINDOW);
        const bool isLight = (0.299 * GetRValue(win) + 0.587 * GetGValue(win) + 0.114 * GetBValue(win)) > 128;
        const int text = sysHex(COLOR_WINDOWTEXT), hot = sysHex(COLOR_HOTLIGHT);
        return {isLight, text, hot, hot, text, hot, hot};
    }
    if (liquid::navy()) return {false, 0xffffff, kAction, 0xff9caf, 0xb9cbff, kAction, kAction};
    if (liquid::paper()) return {true, 0x101b30, 0x15468c, 0xb51532, 0x33486e, 0x114ea8, 0x1152b5};
    if (liquid::lightTheme()) return {true, 0x101b30, 0x0b3270, 0x9e0f29, 0x33486e, 0x114ea8, 0x1152b5};
    return {false, 0xffffff, 0xc4f2ff, 0xff9caf, 0xb9cbff, kAction, kAction};
}

inline void glassShadow(Graphics& g, const RectF& r, REAL radius, REAL s) {
    const bool light = inks().light, dark = liquid::navy(), page = liquid::paper();
    shadow(g, r, radius, 16 * s, 12 * s, dark ? 0x03153d : page ? 0x0c1a36 : 0, dark ? 0.31 : page ? 0.18 : light ? 0.16 : 0.30);
    shadow(g, r, radius, 4 * s, 4 * s, dark ? 0x04194a : page ? 0x0c1a36 : 0, dark ? 0.21 : page ? 0.10 : light ? 0.08 : 0.18);
}

// The Liquid Glass of a window, made again only when it, the theme or what is behind it changes.
struct Glass {
    liquid::Behind behind;
    std::vector<uint32_t> pixels;
    RectF card;
    bool light = false, opaque = false, contrast = false;
    int theme = 0;

    // `x`, `y`, `w`, `h`: the window's surface, on the screen. `at`: the card in it.
    void draw(Graphics& g, int x, int y, int w, int h, const RectF& at, REAL radius, REAL s) {
        const bool contrastNow = liquid::highContrast();
        const bool lightNow = inks().light, opaqueNow = contrastNow || !liquid::transparency();
        bool changed = false;
        if (opaqueNow) {
            if (behind.width != w || behind.height != h) {
                behind.width = w;
                behind.height = h;
                behind.pixels.assign(static_cast<size_t>(w) * h, 0);
                changed = true;
            }
        } else {
            changed = behind.refresh(x, y, w, h, 100);
        }
        if (changed || pixels.empty() || !at.Equals(card) || lightNow != light || opaqueNow != opaque || contrastNow != contrast
            || liquid::barTheme != theme) {
            card = at;
            light = lightNow;
            opaque = opaqueNow;
            contrast = contrastNow;
            theme = liquid::barTheme;
            pixels.assign(static_cast<size_t>(w) * h, 0);
            {
                Bitmap under(w, h, w * 4, PixelFormat32bppPARGB, reinterpret_cast<BYTE*>(pixels.data()));
                Graphics ug(&under);
                ug.SetSmoothingMode(SmoothingModeAntiAlias);
                glassShadow(ug, at, radius, s);
            }
            liquid::glass(pixels.data(), behind, at.X, at.Y, at.Width, at.Height, radius, s, light, opaque, contrast);
        }
        Bitmap face(w, h, w * 4, PixelFormat32bppPARGB, reinterpret_cast<BYTE*>(pixels.data()));
        g.DrawImage(&face, 0, 0, w, h);
    }

    // Re-renders the glass at `(w, h)` from a pre-captured `backdrop` (width == `w`, height >= `h`) without re-reading the screen.
    void drawFromBackdrop(Graphics& g, const liquid::Behind& backdrop, int w, int h, const RectF& at, REAL radius, REAL s) {
        const bool contrastNow = liquid::highContrast();
        const bool lightNow = inks().light, opaqueNow = contrastNow || !liquid::transparency();
        behind.width = w;
        behind.height = h;
        behind.pixels.assign(static_cast<size_t>(w) * h, 0);
        if (!opaqueNow && backdrop.width == w && backdrop.height > 0 && !backdrop.pixels.empty()) {
            const int copyRows = (std::min)(h, backdrop.height);
            std::copy_n(backdrop.pixels.begin(), static_cast<size_t>(copyRows) * w, behind.pixels.begin());
            for (int row = copyRows; row < h; ++row) {
                std::copy_n(backdrop.pixels.begin() + static_cast<size_t>(copyRows - 1) * w, w,
                            behind.pixels.begin() + static_cast<size_t>(row) * w);
            }
        }
        card = at;
        light = lightNow;
        opaque = opaqueNow;
        contrast = contrastNow;
        pixels.assign(static_cast<size_t>(w) * h, 0);
        {
            Bitmap under(w, h, w * 4, PixelFormat32bppPARGB, reinterpret_cast<BYTE*>(pixels.data()));
            Graphics ug(&under);
            ug.SetSmoothingMode(SmoothingModeAntiAlias);
            glassShadow(ug, at, radius, s);
        }
        liquid::glass(pixels.data(), behind, at.X, at.Y, at.Width, at.Height, radius, s, light, opaque, contrast);
        Bitmap face(w, h, w * 4, PixelFormat32bppPARGB, reinterpret_cast<BYTE*>(pixels.data()));
        g.DrawImage(&face, 0, 0, w, h);
    }
};

// Quadratic curve of SwiftUI's paths.
inline void addQuad(GraphicsPath& p, PointF from, PointF control, PointF to) {
    p.AddBezier(from, PointF(from.X + (control.X - from.X) * 2 / 3, from.Y + (control.Y - from.Y) * 2 / 3),
                PointF(to.X + (control.X - to.X) * 2 / 3, to.Y + (control.Y - to.Y) * 2 / 3), to);
}

// The folded ribbon: the app's mark (DobraRibbon), inside a square of `size` pixels.
inline void ribbon(Graphics& g, REAL x, REAL y, REAL size) {
    const GraphicsState saved = g.Save();
    g.TranslateTransform(x, y);
    g.ScaleTransform(size / 400, size / 400);

    const auto diagonal = [](GraphicsPath& path, LinearGradientBrush*& brush, const std::vector<Stop>& stops) {
        RectF b;
        path.GetBounds(&b);
        brush = new LinearGradientBrush(PointF(b.X - 6, b.Y - 6), PointF(b.GetRight() + 6, b.GetBottom() + 6), Color(), Color());
        setStops(*brush, stops);
    };
    const auto rim = evenly({rgb(0xffffff), rgb(kReflection), rgb(0x669cff), rgb(0xffffff)});

    GraphicsPath tail;
    tail.AddBezier(144, 305, 179, 246, 237, 121, 266, 70);
    tail.AddBezier(266, 70, 284, 38, 317, 30, 346, 44);
    tail.AddBezier(346, 44, 378, 60, 382, 91, 367, 124);
    tail.AddLine(367, 124, 265, 324);
    tail.AddBezier(265, 324, 238, 378, 164, 373, 144, 305);
    LinearGradientBrush* brush = nullptr;
    diagonal(tail, brush, evenly({rgb(0xffffff), rgb(0x9eeaff), rgb(0x3abfff), rgb(0x1162ff), rgb(0x1925c4), rgb(0xa185ff), rgb(0xffffff)}));
    g.FillPath(brush, &tail);
    delete brush;
    diagonal(tail, brush, rim);
    { Pen pen(brush, 10); g.DrawPath(&pen, &tail); }
    delete brush;
    Pen light(rgb(0xffffff, 0.92), 9);
    g.DrawBezier(&light, 240, 237, 283, 134, 314, 25, 357, 56);

    GraphicsPath tip;
    tip.AddBezier(27, 89, 19, 57, 40, 39, 70, 51);
    tip.AddLine(70, 51, 200, 111);
    addQuad(tip, {200, 111}, {237, 128}, {203, 149});
    tip.AddLine(203, 149, 179, 163);
    addQuad(tip, {179, 163}, {166, 171}, {176, 193});
    tip.AddLine(176, 193, 229, 290);
    addQuad(tip, {229, 290}, {247, 326}, {265, 324});
    tip.AddBezier(265, 324, 243, 376, 168, 376, 140, 325);
    tip.AddLine(140, 325, 109, 263);
    addQuad(tip, {109, 263}, {102, 249}, {90, 259});
    addQuad(tip, {90, 259}, {73, 274}, {66, 247});
    tip.CloseFigure();
    RectF b;
    tip.GetBounds(&b);
    LinearGradientBrush fold(PointF(0, b.Y - 1), PointF(0, b.GetBottom() + 1), Color(), Color());
    setStops(fold, evenly({rgb(0xffffff), rgb(kReflection), rgb(0x309fff), rgb(0x305bff), rgb(kAction)}));
    g.FillPath(&fold, &tip);
    GraphicsPath circle;
    const PointF sun(b.X + b.Width * 0.2f, b.Y + b.Height * 0.1f);
    circle.AddEllipse(sun.X - 158, sun.Y - 158, 316.0f, 316.0f);
    PathGradientBrush sheen(&circle);
    sheen.SetCenterPoint(sun);
    const Color tones[] = {rgb(0xffffff, 0), rgb(0xffffff, 0.55), rgb(0xffffff)};
    const REAL places[] = {0, 0.5f, 1};
    sheen.SetInterpolationColors(tones, places, 3);
    g.FillPath(&sheen, &tip);
    diagonal(tip, brush, rim);
    { Pen pen(brush, 10); g.DrawPath(&pen, &tip); }
    delete brush;
    g.Restore(saved);
}

// The microphone of the open window, folded from the same glass (DobraMicrophone), inside a square of `size` pixels.
inline void microphoneMark(Graphics& g, REAL x, REAL y, REAL size) {
    const GraphicsState saved = g.Save();
    g.TranslateTransform(x, y);
    g.ScaleTransform(size / 400, size / 400);
    GraphicsPath cradle, stem, head;
    cradle.AddBezier(88, 178, 88, 254, 134, 300, 200, 300);
    cradle.AddBezier(200, 300, 266, 300, 312, 254, 312, 178);
    stem.AddBezier(200, 300, 200, 340, 214, 364, 246, 368);
    LinearGradientBrush prism(PointF(80, 170), PointF(320, 376), Color(), Color());
    setStops(prism, evenly({rgb(0xffffff), rgb(0x9eeaff), rgb(0x3abfff), rgb(0x1162ff), rgb(0x1925c4), rgb(0xa185ff), rgb(0xffffff)}));
    Pen thick(&prism, 38);
    thick.SetStartCap(LineCapRound);
    thick.SetEndCap(LineCapRound);
    g.DrawPath(&thick, &cradle);
    g.DrawPath(&thick, &stem);
    head.AddArc(138, 24, 124, 124, 180, 180);
    head.AddArc(138, 118, 124, 124, 0, 180);
    head.CloseFigure();
    LinearGradientBrush body(PointF(136, 22), PointF(264, 244), Color(), Color());
    setStops(body, evenly({rgb(0xffffff), rgb(kReflection), rgb(0x309fff), rgb(0x305bff), rgb(kAction)}));
    g.FillPath(&body, &head);
    LinearGradientBrush edge(PointF(136, 22), PointF(264, 244), Color(), Color());
    setStops(edge, evenly({rgb(0xffffff), rgb(kReflection), rgb(0x669cff), rgb(0xffffff)}));
    Pen rim(&edge, 12);
    g.DrawPath(&rim, &head);
    Pen fold(rgb(0xffffff, 0.92), 13);
    fold.SetStartCap(LineCapRound);
    fold.SetEndCap(LineCapRound);
    g.DrawBezier(&fold, 172, 190, 158, 116, 184, 62, 226, 58);
    g.Restore(saved);
}

// "Pensando": the ring turns by the clock, so nothing makes it jump. GDI+ has no angular gradient: pixel by pixel.
inline void thinkingRing(Graphics& g, REAL x, REAL y, REAL s, double now) {
    static const double overDark[7][4] = {{169, 237, 255, 1}, {34, 139, 255, 1}, {34, 139, 255, 0}, {183, 182, 255, 1},
                                          {103, 96, 255, 1}, {103, 96, 255, 0}, {169, 237, 255, 1}};
    static const double overLight[7][4] = {{15, 78, 196, 1}, {36, 120, 240, 1}, {36, 120, 240, 0}, {93, 98, 230, 1},
                                           {53, 64, 184, 1}, {53, 64, 184, 0}, {15, 78, 196, 1}};
    const auto& tones = inks().light ? overLight : overDark;
    constexpr double turn = 2 * 3.14159265358979;
    const int size = static_cast<int>(std::ceil(32 * s));
    Bitmap bitmap(size, size, PixelFormat32bppPARGB);
    BitmapData data;
    Rect all(0, 0, size, size);
    if (bitmap.LockBits(&all, ImageLockModeWrite, PixelFormat32bppPARGB, &data) != Ok) return;
    for (int row = 0; row < size; ++row) {
        auto* line = reinterpret_cast<DWORD*>(static_cast<BYTE*>(data.Scan0) + row * data.Stride);
        for (int column = 0; column < size; ++column) {
            const double dx = column + 0.5 - size / 2.0, dy = row + 0.5 - size / 2.0;
            const double cover = (std::min)(1.0, (std::max)(0.0, 2.5 * s + 0.5 - std::fabs(std::hypot(dx, dy) - 11.5 * s)));
            double place = std::fmod(std::atan2(dy, dx) / turn - now / 1.45, 1);
            if (place < 0) place += 1;
            const int k = (std::min)(5, static_cast<int>(place * 6));
            const double f = place * 6 - k;
            const auto mix = [&](int channel) { return tones[k][channel] + (tones[k + 1][channel] - tones[k][channel]) * f; };
            const double alpha = cover * mix(3);
            const auto part = [&](double value) { return static_cast<DWORD>(value * alpha + 0.5); };
            line[column] = part(255) << 24 | part(mix(0)) << 16 | part(mix(1)) << 8 | part(mix(2));
        }
    }
    bitmap.UnlockBits(&data);
    g.DrawImage(&bitmap, static_cast<INT>(x + 0.5f), static_cast<INT>(y + 0.5f), size, size);
}

// The seven bars of the voice (VoiceMeter).
inline void voiceBars(Graphics& g, REAL x, REAL middle, REAL s, double level, double now) {
    LinearGradientBrush brush(PointF(0, middle - 15 * s), PointF(0, middle + 15 * s), Color(), Color());
    setStops(brush, inks().light ? evenly({rgb(0x0e47b0), rgb(0x176ae0), rgb(0x2382eb)}) : evenly({rgb(0xffffff), rgb(kReflection), rgb(0x7096ff)}));
    const double t = std::fmod(now, 1000) * 10;
    for (int i = 0; i < 7; ++i) {
        const double gain = 0.55 + 0.26 * std::sin(i * 0.85 + t) + 0.19 * std::cos(i * 2.2 - t * 1.54);
        const REAL h = static_cast<REAL>((std::max)(3.0, 28 * (0.12 + 0.88 * level * gain))) * s;
        GraphicsPath bar;
        roundRect(bar, RectF(x + i * 6 * s, middle - h / 2, 3 * s, h), 1.5f * s);
        g.FillPath(&brush, &bar);
    }
}

// ---------------------------------------------------------------------------
// Icons, in a square of 24 points around `c`
// ---------------------------------------------------------------------------

inline void roundPen(Pen& pen) {
    pen.SetStartCap(LineCapRound);
    pen.SetEndCap(LineCapRound);
    pen.SetLineJoin(LineJoinRound);
}

inline void shieldIcon(Graphics& g, PointF c, REAL s, const Color& color) {
    Pen pen(color, 2.1f * s);
    roundPen(pen);
    const auto at = [&](REAL x, REAL y) { return PointF(c.X + x * s, c.Y + y * s); };
    GraphicsPath shield;
    shield.AddBezier(at(0, -11), at(3, -8.6f), at(6, -7.6f), at(9, -7.4f));
    shield.AddLine(at(9, -7.4f), at(9, 0));
    shield.AddBezier(at(9, 0), at(9, 5.6f), at(5, 9.4f), at(0, 11.5f));
    shield.AddBezier(at(0, 11.5f), at(-5, 9.4f), at(-9, 5.6f), at(-9, 0));
    shield.AddLine(at(-9, 0), at(-9, -7.4f));
    shield.AddBezier(at(-9, -7.4f), at(-6, -7.6f), at(-3, -8.6f), at(0, -11));
    shield.CloseFigure();
    g.DrawPath(&pen, &shield);
    const PointF check[] = {at(-4, 0.4f), at(-1.2f, 3.4f), at(4.2f, -3)};
    g.DrawLines(&pen, check, 3);
}

inline void errorIcon(Graphics& g, PointF c, REAL s, const Color& color) {
    Pen pen(color, 2.1f * s);
    roundPen(pen);
    g.DrawEllipse(&pen, c.X - 10.5f * s, c.Y - 10.5f * s, 21 * s, 21 * s);
    g.DrawLine(&pen, c.X, c.Y - 5 * s, c.X, c.Y + 1 * s);
    SolidBrush dot(color);
    g.FillEllipse(&dot, c.X - 1.4f * s, c.Y + 4 * s, 2.8f * s, 2.8f * s);
}

inline void pauseIcon(Graphics& g, PointF c, REAL s, const Color& color) {
    SolidBrush brush(color);
    for (REAL x : {-7.5f, 2.0f}) {
        GraphicsPath bar;
        roundRect(bar, RectF(c.X + x * s, c.Y - 9 * s, 5.5f * s, 18 * s), 1.5f * s);
        g.FillPath(&brush, &bar);
    }
}

inline void closeIcon(Graphics& g, PointF c, REAL s, const Color& color) {
    Pen pen(color, 1.8f * s);
    roundPen(pen);
    g.DrawLine(&pen, c.X - 4.5f * s, c.Y - 4.5f * s, c.X + 4.5f * s, c.Y + 4.5f * s);
    g.DrawLine(&pen, c.X - 4.5f * s, c.Y + 4.5f * s, c.X + 4.5f * s, c.Y - 4.5f * s);
}

inline void sendIcon(Graphics& g, PointF c, REAL s, const Color& color) {
    Pen pen(color, 2 * s);
    roundPen(pen);
    g.DrawLine(&pen, c.X, c.Y + 5.5f * s, c.X, c.Y - 5 * s);
    const PointF head[] = {{c.X - 4.8f * s, c.Y - 0.6f * s}, {c.X, c.Y - 5.4f * s}, {c.X + 4.8f * s, c.Y - 0.6f * s}};
    g.DrawLines(&pen, head, 3);
}

inline void microphoneIcon(Graphics& g, PointF c, REAL s, const Color& color) {
    Pen pen(color, 1.5f * s);
    roundPen(pen);
    GraphicsPath head;
    roundRect(head, RectF(c.X - 2.6f * s, c.Y - 7.5f * s, 5.2f * s, 9.5f * s), 2.6f * s);
    SolidBrush brush(color);
    g.FillPath(&brush, &head);
    g.DrawArc(&pen, c.X - 5 * s, c.Y - 5.5f * s, 10 * s, 10 * s, 10, 160);
    g.DrawLine(&pen, c.X, c.Y + 4.5f * s, c.X, c.Y + 7.3f * s);
}

inline void stopIcon(Graphics& g, PointF c, REAL s, const Color& color) {
    SolidBrush brush(color);
    GraphicsPath square;
    roundRect(square, RectF(c.X - 6 * s, c.Y - 6 * s, 12 * s, 12 * s), 3 * s);
    g.FillPath(&brush, &square);
}

// Two sheets, one in front of the other: the answer can be copied.
inline void copyIcon(Graphics& g, PointF c, REAL s, const Color& color) {
    Pen pen(color, 1.8f * s);
    roundPen(pen);
    GraphicsPath front;
    roundRect(front, RectF(c.X - 3.5f * s, c.Y - 4.5f * s, 11 * s, 14 * s), 2.5f * s);
    g.DrawPath(&pen, &front);
    // Of the one behind, only what the front one leaves out.
    GraphicsPath behind;
    const REAL left = c.X - 7.5f * s, top = c.Y - 9.5f * s, right = c.X + 3.5f * s, d = 5 * s;
    behind.AddLine(right, c.Y - 7.8f * s, right, top + d / 2);
    behind.AddArc(right - d, top, d, d, 0, -90);
    behind.AddLine(right - d / 2, top, left + d / 2, top);
    behind.AddArc(left, top, d, d, 270, -90);
    behind.AddLine(left, top + d / 2, left, c.Y + 2 * s);
    behind.AddArc(left, c.Y - 0.5f * s, d, d, 180, -90);
    g.DrawPath(&pen, &behind);
}

// The answer was copied.
inline void copiedIcon(Graphics& g, PointF c, REAL s, const Color& color, const Color& check) {
    SolidBrush brush(color);
    g.FillEllipse(&brush, c.X - 9.5f * s, c.Y - 9.5f * s, 19 * s, 19 * s);
    Pen pen(check, 2 * s);
    roundPen(pen);
    const PointF stroke[] = {{c.X - 4.2f * s, c.Y + 0.4f * s}, {c.X - 1.2f * s, c.Y + 3.6f * s}, {c.X + 4.4f * s, c.Y - 3.6f * s}};
    g.DrawLines(&pen, stroke, 3);
}

// ---------------------------------------------------------------------------
// The drop that leaves the top of the screen (GlassDrop)
// ---------------------------------------------------------------------------

// `middle`: center of the pill, `rest`: where the drop's center ends, both from the surface's top left.
inline void glassDrop(Graphics& g, REAL middle, REAL rest, REAL s, double time, double opacity) {
    if (opacity <= 0.01) return;
    const double y = rest / s - 64 - 23 + 75 * ease(time / 0.47) + 12 * spring(time - 0.34, 0.46, 0.81);
    const double radius = 18 + 10 * ease(time / 0.325);
    const double neck = 35 * (1 - ease((time - 0.285) / 0.145));
    const double release = (std::min)(1.0, (std::max)(0.0, (time - 0.31) / 0.18));
    GraphicsPath path;
    std::vector<PointF> edge;
    const auto closeLobe = [&] {
        if (edge.size() > 1) {
            const size_t count = edge.size();
            for (size_t i = count; i-- > 0;) edge.push_back(PointF(2 * middle - edge[i].X, edge[i].Y));
            path.AddPolygon(edge.data(), static_cast<INT>(edge.size()));
        }
        edge.clear();
    };
    for (double row = 0; row < 112; row += 0.5) {
        const double r = radius + (row < neck ? std::pow(std::sqrt(neck) - std::sqrt(row), 2) : 0);
        const double squared = r * r - (row - y) * (row - y);
        if (squared > 0) edge.push_back(PointF(static_cast<REAL>(middle - std::sqrt(squared) * s), static_cast<REAL>(row * s)));
        else closeLobe();
    }
    closeLobe();
    if (path.GetPointCount() == 0) return;
    RectF b;
    path.GetBounds(&b);
    const double lit = ease((b.GetBottom() / s - 16) / 32);
    const REAL top = static_cast<REAL>((std::max)(0.0, (y - radius) * s));
    const REAL base = (std::max)(top + 1, b.GetBottom());
    LinearGradientBrush body(PointF(0, top - 1), PointF(0, base + 1), Color(), Color());
    LinearGradientBrush line(PointF(0, -1), PointF(0, base + 1), Color(), Color());
    if (inks().light) {
        const double glass = 0.68 * opacity;
        setStops(body, {{0, rgb(0xf7f9fc, glass)}, {0.55f, rgb(0xc7eaff, glass)}, {0.88f, rgb(0x8ac6ff, glass)}, {1, rgb(0xffffff, glass)}});
        g.FillPath(&body, &path);
        setStops(line, evenly({rgb(0xffffff, 0.92 * opacity), rgb(0x162a4d, 0.28 * opacity), rgb(0xffffff, 0.8 * opacity)}));
    } else {
        const double glass = 0.65 * opacity;
        setStops(body, {{0, rgb(0x06070c, glass)}, {0.4f, rgb(0x12265e, 0.9 * glass)}, {0.72f, rgb(0x2559b1, 0.68 * glass)},
                        {0.91f, rgb(0x84eeff, (0.4 + 0.48 * lit) * glass)}, {1, rgb(0xffffff, (0.4 + 0.6 * lit) * glass)}});
        g.FillPath(&body, &path);
        LinearGradientBrush over(PointF(0, top - 1), PointF(0, base + 1), Color(), Color());
        setStops(over, evenly({rgb(0x233866, release * glass), rgb(0x070e25, release * glass), rgb(0x171d43, release * glass)}));
        g.FillPath(&over, &path);
        setStops(line, evenly({rgb(kAction, 0), rgb(kAction, opacity), rgb(0x85acff, opacity), rgb(0xffffff, (0.6 + 0.4 * lit) * opacity)}));
    }
    Pen pen(&line, 1.35f * s);
    g.DrawPath(&pen, &path);
}

// ---------------------------------------------------------------------------
// The agent's cursor (AzougueArt)
// ---------------------------------------------------------------------------

// Its tip lands exactly on `tip`.
inline void arrow(Graphics& g, PointF tip, REAL s, REAL rotationDegrees = 0) {
    const GraphicsState saved = g.Save();
    g.TranslateTransform(tip.X, tip.Y);
    g.ScaleTransform(s, s);
    g.RotateTransform(rotationDegrees);
    GraphicsPath p;
    addQuad(p, {0, 0}, {1, -2}, {4, 0});
    p.AddLine(4, 0, 26, 17);
    p.AddBezier(26, 17, 30, 20, 29, 23, 24, 23);
    p.AddLine(24, 23, 17, 23);
    addQuad(p, {17, 23}, {15, 23}, {14, 25});
    p.AddLine(14, 25, 10, 32);
    p.AddBezier(10, 32, 8, 36, 5, 36, 4, 31);
    p.AddLine(4.0f, 31.0f, -0.6f, 4.0f);
    addQuad(p, {-0.6f, 4}, {-1, 1}, {0, 0});
    p.CloseFigure();
    for (int i = 5; i > 0; --i) {
        Pen halo(rgb(0x29abff, 0.13), 2.5f + i * 2);
        halo.SetLineJoin(LineJoinRound);
        g.DrawPath(&halo, &p);
    }
    LinearGradientBrush body(PointF(-2, -2), PointF(28, 35), Color(), Color());
    setStops(body, evenly({rgb(0xffffff), rgb(0x63f2ff), rgb(0x0f52f7), rgb(0x1926c4), rgb(0x29abff)}));
    g.FillPath(&body, &p);
    Pen outline(rgb(0xffffff), 2.5f);
    outline.SetLineJoin(LineJoinRound);
    g.DrawPath(&outline, &p);
    g.Restore(saved);
}

} // namespace dobra
