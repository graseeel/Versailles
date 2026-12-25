// liquid.h - The Mac app's Liquid Glass, which Windows has not: what is behind the glass, read from the screen,
// blurred in the middle and bent at the edge as by a lens. The glass's own windows are left out of screen
// captures (WDA_EXCLUDEFROMCAPTURE), so it never sees itself.
//
// Colors are those of DobraTheme's Liquid Glass; nothing read here leaves the memory of this process.
#pragma once

#include <windows.h>

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <vector>

namespace liquid {

// The person's choice in Windows' own settings (Personalization > Colors).
inline bool personalize(const wchar_t* name, DWORD otherwise) {
    DWORD value = otherwise, size = sizeof(value);
    RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", name, RRF_RT_REG_DWORD, nullptr, &value, &size);
    return value != 0;
}
inline bool windowsIsLight() { return personalize(L"AppsUseLightTheme", 0); }
// The person's choice for the bar, the pill and the answer: 0 as Windows, 1 dark, 2 light. Of the UI thread.
inline int barTheme = 0;
inline bool lightTheme() { return barTheme == 0 ? windowsIsLight() : barTheme == 2; }
inline bool transparency() { return personalize(L"EnableTransparency", 1); }
// -1 follows Windows (SPI_GETHIGHCONTRAST), 0 off, 1 on. Of the UI thread.
inline int highContrastOverride = -1;
inline bool highContrast() {
    if (highContrastOverride >= 0) return highContrastOverride != 0;
    HIGHCONTRASTW hc{sizeof(hc)};
    return SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(hc), &hc, 0) && (hc.dwFlags & HCF_HIGHCONTRASTON) != 0;
}
// The two surfaces of the Mac that are not the system's glass (PillTheme): navy, the person's "Dark", and paper, their
// "Light". "Same as Windows" stays glass. High contrast takes all three.
inline bool navy() { return barTheme == 1 && !highContrast(); }
inline bool paper() { return barTheme == 2 && !highContrast(); }

// What is on the screen in a rectangle.
struct Behind {
    int left = 0, top = 0, width = 0, height = 0;
    ULONGLONG readAt = 0;
    std::vector<uint32_t> pixels;

    // Reads it again when what there is belongs to another place or is older than `age` ms. False: nothing changed (or it
    // cannot be read, and what was there stays: black, the first time).
    bool refresh(int x, int y, int w, int h, ULONGLONG age) {
        const bool moved = x != left || y != top || w != width || h != height;
        if (!moved && GetTickCount64() - readAt < age) return false;
        if (w != width || h != height) {
            width = w;
            height = h;
            pixels.assign(static_cast<size_t>(w) * h, 0);
        }
        const bool changed = grab(x, y, w, h);
        readAt = GetTickCount64();
        left = x;
        top = y;
        return changed || moved;
    }

private:
    bool grab(int x, int y, int w, int h) {
        BITMAPINFO info{};
        info.bmiHeader = {sizeof(BITMAPINFOHEADER), w, -h, 1, 32, BI_RGB, 0, 0, 0, 0, 0};
        void* bits = nullptr;
        HDC screen = GetDC(nullptr), memory = CreateCompatibleDC(screen);
        HBITMAP bitmap = CreateDIBSection(screen, &info, DIB_RGB_COLORS, &bits, nullptr, 0);
        bool changed = false;
        if (bitmap) {
            HGDIOBJ old = SelectObject(memory, bitmap);
            if (BitBlt(memory, 0, 0, w, h, screen, x, y, SRCCOPY)) {
                GdiFlush();
                const uint32_t* from = static_cast<const uint32_t*>(bits);
                const size_t count = static_cast<size_t>(w) * h;
                changed = !std::equal(from, from + count, pixels.begin());
                if (changed) pixels.assign(from, from + count);
            }
            SelectObject(memory, old);
            DeleteObject(bitmap);
        }
        DeleteDC(memory);
        ReleaseDC(nullptr, screen);
        return changed;
    }
};

struct Light { float r, g, b; };
inline Light operator+(Light a, Light b) { return {a.r + b.r, a.g + b.g, a.b + b.b}; }
inline Light operator-(Light a, Light b) { return {a.r - b.r, a.g - b.g, a.b - b.b}; }
inline Light operator*(Light a, float k) { return {a.r * k, a.g * k, a.b * k}; }
inline Light mix(Light a, Light b, float k) { return a + (b - a) * k; }

// Half the size, which is a first small blur.
struct Picture {
    int width = 0, height = 0;
    std::vector<Light> pixels;

    explicit Picture(const Behind& from) : width((std::max)(1, from.width / 2)), height((std::max)(1, from.height / 2)) {
        pixels.resize(static_cast<size_t>(width) * height);
        for (int y = 0; y < height; ++y) {
            for (int x = 0; x < width; ++x) {
                int r = 0, g = 0, b = 0;
                for (int i = 0; i < 4; ++i) {
                    const uint32_t p = from.pixels[static_cast<size_t>((std::min)(from.height - 1, y * 2 + i / 2)) * from.width + (std::min)(from.width - 1, x * 2 + i % 2)];
                    r += p >> 16 & 255, g += p >> 8 & 255, b += p & 255;
                }
                pixels[static_cast<size_t>(y) * width + x] = {r / 4.0f, g / 4.0f, b / 4.0f};
            }
        }
    }

    // Three running averages are close to a Gaussian.
    void blur(int radius) {
        std::vector<Light> line;
        const auto pass = [&](size_t start, size_t step, int count) {
            line.resize(count);
            for (int i = 0; i < count; ++i) line[i] = pixels[start + i * step];
            const auto at = [&](int i) { return line[(std::min)(count - 1, (std::max)(0, i))]; };
            Light sum{};
            for (int i = -radius; i <= radius; ++i) sum = sum + at(i);
            for (int i = 0; i < count; ++i) {
                pixels[start + i * step] = sum * (1.0f / (2 * radius + 1));
                sum = sum + at(i + radius + 1) - at(i - radius);
            }
        };
        for (int time = 0; time < 3; ++time) {
            for (int y = 0; y < height; ++y) pass(static_cast<size_t>(y) * width, 1, width);
            for (int x = 0; x < width; ++x) pass(x, width, height);
        }
    }

    // At a point of the full-size picture.
    Light at(float x, float y) const {
        x = (std::min)(width - 1.001f, (std::max)(0.0f, x / 2 - 0.25f));
        y = (std::min)(height - 1.001f, (std::max)(0.0f, y / 2 - 0.25f));
        const int left = static_cast<int>(x), top = static_cast<int>(y);
        const int right = (std::min)(width - 1, left + 1), bottom = (std::min)(height - 1, top + 1);
        const auto row = [&](int line) {
            const Light* p = pixels.data() + static_cast<size_t>(line) * width;
            return mix(p[left], p[right], x - left);
        };
        return mix(row(top), row(bottom), y - top);
    }
};

inline Light sysLight(int index) {
    const COLORREF c = GetSysColor(index);
    return {static_cast<float>(GetRValue(c)), static_cast<float>(GetGValue(c)), static_cast<float>(GetBValue(c))};
}

// DobraPalette's `.dark` and `.light` surfaces over what is behind them: a wash from top to bottom, lit from the top left.
// `down`: 0 at the top of the card, 1 at its foot. `away`: points from (7% of the width, top).
inline Light wash(Light behind, bool dark, bool opaque, float down, float away) {
    const Light top = dark ? Light{0x14, 0x24, 0x49} : Light{0xf4, 0xf7, 0xfb};
    const Light middle = dark ? Light{0x06, 0x0b, 0x1c} : Light{0xeb, 0xef, 0xf6};
    const Light foot = dark ? Light{0x14, 0x13, 0x35} : Light{0xe3, 0xe9, 0xf3};
    const float first = dark ? 0.90f : 0.84f, second = dark ? 0.96f : 0.88f, third = dark ? 0.91f : 0.85f;
    const float half = (std::min)(1.0f, (std::max)(0.0f, down)) * 2;
    const Light tone = half < 1 ? mix(top, middle, half) : mix(middle, foot, half - 1);
    const float covers = opaque ? 1.0f : half < 1 ? first + (second - first) * half : second + (third - second) * (half - 1);
    const float glow = (dark ? (opaque ? 0.28f : 0.35f) : (opaque ? 0.38f : 0.40f)) * (std::max)(0.0f, 1 - away / 115);
    return mix(mix(behind, tone, covers), dark ? Light{0x63, 0x9e, 0xff} : Light{255, 255, 255}, glow);
}

// The edge of those two: three colors from the top to the foot, one point wide.
inline void washEdge(Light& c, bool dark, float down, float cover) {
    const float half = (std::min)(1.0f, (std::max)(0.0f, down)) * 2;
    const Light white{255, 255, 255}, action{0xa9, 0xed, 0xff}, ink{0x16, 0x2a, 0x4d};
    Light stroke;
    float alpha;
    if (half < 1) {
        stroke = dark ? white : mix(white, ink, half);
        alpha = dark ? 0.6f * (1 - half) : 0.92f + (0.18f - 0.92f) * half;
    } else {
        stroke = dark ? action : ink;
        alpha = dark ? 0.6f * (half - 1) : 0.18f + 0.06f * (half - 1);
    }
    c = mix(c, stroke, cover * alpha);
}

// Draws the glass over what `out` has (premultiplied, the size of `behind`). `x`, `y`, `w`, `h`: where it is in it; `s`: pixels per point.
inline void glass(uint32_t* out, const Behind& behind, float x, float y, float w, float h, float radius, float s, bool light, bool opaque, bool contrast = false) {
    if (contrast) opaque = true;
    const Picture sharp(behind);
    Picture soft = sharp;
    if (!opaque) soft.blur((std::max)(1, static_cast<int>(3 * s + 0.5f)));

    const float bezel = (std::min)(18 * s, h / 2), bend = 20 * s, line = (contrast ? 2.0f : 1.2f) * s;
    const Light white{255, 255, 255}, black{0, 0, 0};
    // How far the system's glass goes on the Mac, over black and over white (DobraPalette.glassVeil), and the veil over it.
    const float low = light ? 116.0f : 60.0f, high = light ? 222.0f : 189.0f;
    const Light veil = light ? white : Light{0x0b, 0x13, 0x26};
    const float veiled = light ? 0.36f : 0.57f;
    const Light flat = contrast ? sysLight(COLOR_WINDOW) : (light ? Light{0xf0, 0xf2, 0xf7} : Light{0x1b, 0x20, 0x2b});
    const Light contrastBorder = contrast ? sysLight(COLOR_WINDOWTEXT) : white;
    const bool dark = navy(), washed = !contrast && (dark || paper());
    const float thin = 1.0f * s; // the edge of navy and paper is one point; the glass's, a little more

    const int fromX = (std::max)(0, static_cast<int>(x) - 1), toX = (std::min)(behind.width, static_cast<int>(x + w) + 2);
    const int fromY = (std::max)(0, static_cast<int>(y) - 1), toY = (std::min)(behind.height, static_cast<int>(y + h) + 2);
    for (int row = fromY; row < toY; ++row) {
        for (int column = fromX; column < toX; ++column) {
            const float px = column + 0.5f, py = row + 0.5f, cx = px - x - w / 2, cy = py - y - h / 2;
            // How deep in the glass the point is, and which way the nearest edge is.
            const float qx = std::fabs(cx) - w / 2 + radius, qy = std::fabs(cy) - h / 2 + radius;
            float nx = 0, ny = 0, depth;
            if (qx > 0 && qy > 0) {
                const float away = std::sqrt(qx * qx + qy * qy);
                nx = qx / away, ny = qy / away, depth = radius - away;
            } else if (qx > qy) {
                nx = 1, depth = radius - qx;
            } else {
                ny = 1, depth = radius - qy;
            }
            const float cover = (std::min)(1.0f, (std::max)(0.0f, depth + 0.5f));
            if (cover <= 0) continue;
            nx = std::copysign(nx, cx), ny = std::copysign(ny, cy);

            const float down = (py - y) / h;
            Light c = flat;
            if (washed) {
                const float fromLight = std::hypot(px - x - 0.07f * w, py - y) / s;
                c = wash(opaque ? (dark ? Light{0x06, 0x0b, 0x1c} : Light{0xed, 0xf1, 0xf7}) : soft.at(px, py), dark, opaque, down, fromLight);
                if (depth < thin + 0.5f) washEdge(c, dark, down, (std::min)(1.0f, thin + 0.5f - depth));
            } else if (!opaque) {
                const float slope = 1 - (std::min)(1.0f, (std::max)(0.0f, depth / bezel));
                if (slope > 0) {
                    // A round edge: the closer to it, the more it shows of what is further in, and each color a little more.
                    const float pull = bend * (1 - std::sqrt((std::max)(0.0f, 1 - slope * slope)));
                    const auto bent = [&](float more) {
                        const float sx = px - nx * pull * more, sy = py - ny * pull * more;
                        return mix(soft.at(sx, sy), sharp.at(sx, sy), slope * 0.75f);
                    };
                    c = {bent(1).r, bent(1.09f).g, bent(1.18f).b};
                } else {
                    c = soft.at(px, py);
                }
                const float grey = 0.299f * c.r + 0.587f * c.g + 0.114f * c.b;
                c = mix({grey, grey, grey}, c, 1.6f);
                c = Light{low, low, low} + c * ((high - low) / 255);
                c = mix(c, veil, veiled * (1 - 0.5f * slope)); // no words reach the edge
                const float along = (std::min)(1.0f, (std::max)(0.0f, ((px - x) / w + (py - y) / h) / 2));
                c = along < 0.5f ? mix(c, white, 0.13f * (1 - along * 2)) : mix(c, black, 0.045f * (along * 2 - 1));
                // Light from the top left, caught by the edge there and, through the glass, by the opposite one.
                const float facing = std::fabs(nx * 0.55f + ny * 0.835f);
                c = mix(c, white, 0.34f * facing * facing * std::exp(-(std::max)(0.0f, depth - line) / (2.6f * s)));
            }
            if (!washed && depth < line + 0.5f) {
                const float edge = (std::min)(1.0f, line + 0.5f - depth);
                if (contrast) {
                    c = mix(c, contrastBorder, edge);
                } else {
                    const float along = (std::min)(1.0f, (std::max)(0.0f, ((px - x) / w + (py - y) / h) / 2)) * 3;
                    const Light primary = light ? black : white;
                    Light stroke = white;
                    float alpha = 0.16f;
                    if (along < 1) {
                        alpha = 0.83f - 0.67f * along;
                    } else if (along < 2) {
                        stroke = mix(white, primary, along - 1);
                    } else {
                        const float t = along - 2;
                        alpha = 0.16f + 0.41f * t;
                        const Light premul = mix(primary * 0.16f, white * 0.57f, t);
                        stroke = premul * (1.0f / alpha);
                    }
                    c = mix(c, stroke, edge * alpha);
                    // One point of the inks all round, on the outside: the white of the rim is lost against a white page, and
                    // the outline then seemed to jump inwards half way along, where the rim turns color.
                    c = mix(c, primary, 0.12f * (std::min)(1.0f, (std::max)(0.0f, s + 0.5f - depth)));
                }
            }
            uint32_t& under = out[static_cast<size_t>(row) * behind.width + column];
            const auto channel = [&](float value, int shift) {
                return static_cast<uint32_t>((std::min)(255.0f, (std::max)(0.0f, value * cover + (under >> shift & 255) * (1 - cover) + 0.5f))) << shift;
            };
            under = channel(255, 24) | channel(c.r, 16) | channel(c.g, 8) | channel(c.b, 0);
        }
    }
}

} // namespace liquid
