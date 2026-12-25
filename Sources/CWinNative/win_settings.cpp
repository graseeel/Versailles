// win_settings.cpp - The Settings window: native controls that we paint, laid out from a description.
//
// Swift says what each page has, one line per item (SettingsPage.swift). This file knows those kinds of line and no
// setting. The controls are the native ones, so Tab, the arrows and screen readers work as in any Windows dialog.
// Sizes are in points of 96 per inch.

#include "win_settings.h"

#include "dobra.h"
#include "win_setup.h"
#include "win_ui.h"
#include "include/versailles_win_settings.h"
#include "utf8.h"

#include <windowsx.h>
#include <commctrl.h>
#include <dwmapi.h>
#include <initguid.h>
#include <oleacc.h>
#include <shobjidl.h>
#include <uiautomation.h>
#include <uxtheme.h>

#include <algorithm>
#include <atomic>
#include <cwctype>
#include <utility>
#include <vector>

#pragma comment(lib, "oleacc.lib")
#pragma comment(lib, "uxtheme.lib")

namespace settings {
namespace {

using Gdiplus::Color;
using Gdiplus::Graphics;
using Gdiplus::REAL;
using Gdiplus::RectF;
using Fields = std::vector<std::wstring>;

constexpr int kWidth = 860, kHeight = 680, kMinWidth = 760, kMinHeight = 520;
constexpr int kSide = 28;      // from the window's edge to the panels
constexpr int kPad = 16;       // inside a panel, and between two controls
constexpr int kRing = 4;       // around a control, for the mark of the keyboard focus
constexpr int kBar = 14;       // where the scroll bar is, inside the window's edge
constexpr int kTabsTop = 10, kTabsHeight = 40, kPageTop = 56;
constexpr UINT kLevel = WM_APP + 1; // posted from any thread
constexpr UINT kHeld = WM_APP + 2;

// ---------------------------------------------------------------------------
// The description
// ---------------------------------------------------------------------------

// From Switch to Status, but for Option, they are beside the words of their row; from Paragraph to Found, below them.
enum class Kind {
    Subtitle, Group, Title, Detail, Progress, Level, Switch, Option, List, Text, Secret, Button, Recorder, Status, Paragraph, Preview, Search, Found, Keys, Note,
    StoryTitle, StoryBody, StoryDetail, Scene, FooterHint
};

struct SetupInfo {
    bool active = false;
    int step = 0, total = 0;
    int storyWidth = 316;
    std::wstring progressLabel;
};

struct Item {
    Kind kind;
    std::wstring id;
    std::wstring text;   // what it says, or its name for who cannot see it
    std::wstring value;  // the last one both sides know
    std::wstring detail; // the line below, or the hint of an empty field
    std::wstring look;   // button: plain, main, link, icon; status: plain, ok, bad; option: its sample; scene: calendar/calculator/completion
    std::wstring badge, word; // an icon is the badge of its button; of the list that is searched, the "of" in "3 of 40" and what says that there is none
    std::wstring help;   // what a screen reader says after the name
    std::vector<std::pair<std::wstring, std::wstring>> choices;
    std::vector<size_t> found; // the choices that are in sight, when there is a search
    int width = 0;             // of a field; how much, of a progress; how many lines, of what is tall
    bool on = false, enabled = true;
    bool story = false, footer = false, leftSide = false;

    HWND window = nullptr;
    RECT at{}; // on the page, before it scrolls (or on main when footer)
    ULONGLONG since = 0; // when it came to where it is, with the page already in front of the person
    std::wstring opener; // the button that brought it to the page
    bool empty = true;
};

struct Page {
    std::wstring id, title;
    SetupInfo setup;
    std::vector<Item> items;
};

std::vector<Fields> linesOf(const std::string& description) {
    std::vector<Fields> lines(1, Fields(1));
    for (wchar_t c : wideFromUtf8(description)) {
        if (c == L'\n') lines.emplace_back(1);
        else if (c == L'\t') lines.back().emplace_back();
        else lines.back().back() += c;
    }
    return lines;
}

// The lines of a text, which come in one: an edit control wants them apart its own way.
std::wstring linesBack(const std::wstring& text) {
    std::wstring lines;
    for (wchar_t c : text) lines += c == L'\x1F' ? std::wstring(L"\r\n") : std::wstring(1, c);
    return lines;
}

std::wstring sentences(const std::wstring& one, const std::wstring& other) {
    return one + (one.empty() || other.empty() ? L"" : one.back() == L'.' ? L" " : L". ") + other;
}

std::vector<Page> pagesOf(const std::vector<Fields>& lines) {
    std::vector<Page> pages;
    std::wstring rowTitle, rowDetail;
    for (const Fields& line : lines) {
        const auto field = [&](size_t i) { return i < line.size() ? line[i] : std::wstring(); };
        const std::wstring& kind = line[0];
        if (kind == L"setup") {
            Page page{L"setup", field(5), {true, _wtoi(field(1).c_str()), _wtoi(field(2).c_str()), (std::max)(180, _wtoi(field(4).c_str())), field(3)}, {}};
            rowTitle.clear();
            rowDetail.clear();
            if (!field(5).empty()) {
                Item title{Kind::StoryTitle, L"", field(5)};
                title.story = true;
                page.items.push_back(std::move(title));
            }
            if (!field(6).empty()) {
                Item body{Kind::StoryBody, L"", field(6)};
                body.story = true;
                page.items.push_back(std::move(body));
            }
            if (!field(7).empty()) {
                Item detail{Kind::StoryDetail, L"", field(7)};
                detail.story = true;
                page.items.push_back(std::move(detail));
            }
            pages.push_back(std::move(page));
            continue;
        }
        if (kind == L"page") {
            pages.push_back({field(1), field(2), {}, {}});
            rowTitle.clear();
            rowDetail.clear();
            if (!field(3).empty()) pages.back().items.push_back({Kind::Subtitle, L"", field(3)});
            continue;
        }
        if (pages.empty()) continue;
        std::vector<Item>& items = pages.back().items;
        if (kind == L"row") {
            rowTitle = field(1);
            rowDetail = field(2);
            items.push_back({Kind::Title, L"", rowTitle});
            items.push_back({Kind::Detail, L"", rowDetail});
            continue;
        }
        if (kind == L"item") {
            if (!items.empty()) items.back().choices.emplace_back(field(1), field(2));
            continue;
        }
        Item item{Kind::Note, field(1)};
        if (kind == L"group") { item = {Kind::Group, L"", field(1)}; rowTitle.clear(); rowDetail.clear(); }
        else if (kind == L"note") item = {Kind::Note, L"", field(1)};
        else if (kind == L"switch") {
            item.kind = Kind::Switch;
            item.text = rowTitle;
            item.help = rowDetail;
            item.on = field(2) == L"1";
            item.enabled = field(3).empty();
        }
        else if (kind == L"option") {
            item.kind = Kind::Option;
            item.value = field(2);
            item.on = field(3) == L"1";
            item.text = field(4);
            item.detail = field(5);
            item.badge = field(6);
            item.help = sentences(item.badge, item.detail);
            item.look = field(7);
            item.word = field(8);
        } else if (kind == L"list" || kind == L"text") {
            item.kind = kind == L"list" ? Kind::List : Kind::Text;
            item.text = rowTitle;
            item.value = field(2);
            item.width = _wtoi(field(3).c_str());
            item.detail = field(4);
            item.help = sentences(rowDetail, item.detail);
        } else if (kind == L"secret") {
            item.kind = Kind::Secret;
            item.text = rowTitle;
            item.on = field(2) == L"1";
            item.width = 318;
            item.detail = field(3);
            item.help = sentences(rowDetail, item.detail);
        } else if (kind == L"button" || kind == L"recorder") {
            item.kind = kind == L"button" ? Kind::Button : Kind::Recorder;
            item.text = field(2);
            item.look = kind == L"button" ? field(3) : L"main";
            item.value = kind == L"button" ? L"" : field(3);
            item.enabled = kind != L"button" || field(4).empty();
            item.badge = field(5);
            item.help = rowTitle;
        } else if (kind == L"status") {
            item = {Kind::Status, L"", field(2)};
            item.look = field(1);
        } else if (kind == L"progress") {
            item = {Kind::Progress, L""};
            item.width = _wtoi(field(1).c_str());
        } else if (kind == L"level") {
            item = {Kind::Level, L""};
        } else if (kind == L"paragraph") {
            item.kind = Kind::Paragraph;
            item.text = rowTitle;
            item.value = linesBack(field(2));
            item.width = _wtoi(field(3).c_str());
            item.detail = field(4);
            item.help = sentences(rowDetail, item.detail);
        } else if (kind == L"preview") {
            item = {Kind::Preview, L"", rowTitle, linesBack(field(1))};
            item.width = _wtoi(field(2).c_str());
            item.help = rowDetail;
        } else if (kind == L"search") { // how many there are, the field, and the list
            items.push_back({Kind::Status, L""});
            items.back().look = L"plain";
            items.push_back({Kind::Search, field(1), field(3)});
            items.back().detail = field(3);
            items.back().help = rowTitle;
            item = {Kind::Found, field(1), rowTitle, field(2)};
            item.badge = field(4);
            item.word = field(5);
            item.width = _wtoi(field(6).c_str());
        } else if (kind == L"keys") {
            item = {Kind::Keys, L""};
            for (size_t i = 1; i < line.size(); ++i) {
                item.choices.emplace_back(L"", line[i]);
                item.text += (i > 1 ? L" + " : L"") + line[i];
            }
        } else if (kind == L"scene") {
            item = {Kind::Scene, L"", field(2), field(3)};
            item.look = field(1);
        } else if (kind == L"footer_button") {
            item = {Kind::Button, field(1), field(2)};
            item.look = field(3);
            item.enabled = field(4).empty();
            item.footer = true;
            item.leftSide = field(5) == L"left";
        } else if (kind == L"footer_status") {
            item = {Kind::Status, L"", field(2)};
            item.look = field(1);
            item.footer = true;
        } else if (kind == L"footer_hint") {
            item = {Kind::FooterHint, L"", field(1)};
            item.footer = true;
            item.leftSide = true;
            for (size_t i = 2; i < line.size(); ++i) item.choices.emplace_back(L"", line[i]);
        } else continue;
        items.push_back(std::move(item));
    }
    return pages;
}

// One control, in a description and in the next.
bool isSame(const Item& x, const Item& y) {
    return x.kind == y.kind && x.id == y.id && x.footer == y.footer && x.story == y.story
        && (x.kind != Kind::Option || x.value == y.value) && (x.kind != Kind::Scene || x.look == y.look);
}

// The same controls in the same order: only what they show can be different.
bool sameControls(const std::vector<Item>& a, const std::vector<Item>& b) { return std::equal(a.begin(), a.end(), b.begin(), b.end(), isSame); }

// ---------------------------------------------------------------------------
// The look
// ---------------------------------------------------------------------------

struct Theme {
    bool light;
    Color window, bar, tab, tabText, panel, line, hover, field, border, text, text2, accent, onAccent, chosen, key, ok, bad, off;
    bool highContrast = false;
};

Theme themeNow(bool light) {
    HIGHCONTRASTW contrast{sizeof(contrast)};
    SystemParametersInfoW(SPI_GETHIGHCONTRAST, sizeof(contrast), &contrast, 0);
    if (contrast.dwFlags & HCF_HIGHCONTRASTON) {
        const auto system = [](int index) { Color c; c.SetFromCOLORREF(GetSysColor(index)); return c; };
        const Color window = system(COLOR_WINDOW), text = system(COLOR_WINDOWTEXT);
        const Color mark = system(COLOR_HIGHLIGHT), onMark = system(COLOR_HIGHLIGHTTEXT);
        Theme t{window.GetR() + window.GetG() + window.GetB() > 382, window, window, mark, onMark, window, text, window, window, text,
                text, text, mark, onMark, window, window, text, text, system(COLOR_GRAYTEXT)};
        t.highContrast = true;
        return t;
    }
    const auto c = [](int rgb, double alpha = 1) { return dobra::rgb(rgb, alpha); };
    if (light) {
        return {true, c(0xf5f8fc), c(0xe8eef6), c(0xffffff), c(0x0e1833), c(0xffffff), c(0x0a1026, 0.10), c(0x0a1026, 0.06), c(0xffffff), c(0x0a1026, 0.48),
                c(0x0e1833), c(0x4d5b78), c(0x14458c), c(0xffffff), c(0x14458c, 0.11), c(0xf1f5fa), c(0x146c3f), c(0x9e0f29), c(0x98a2b5)};
    }
    return {false, c(0x0a1026), c(0x070b1b), c(0x1b2547), c(0xebf2fc), c(0x121a36), c(0xcee4ff, 0.10), c(0xcee4ff, 0.06), c(0x0b122a), c(0xcee4ff, 0.40),
            c(0xebf2fc), c(0xaab8d2), c(0xa9edff), c(0x0a1026), c(0xa9edff, 0.13), c(0x1b2547), c(0x86e4b6), c(0xff9caf), c(0x59668a)};
}

enum Face { Body, Strong, Small, Badge, Big, Icon, SmallIcon, Hero, StepTitle, StoryBody, Faces };
constexpr struct { int size, weight; const wchar_t *name, *older; } kFaces[Faces] = {
    {14, FW_NORMAL, L"Segoe UI Variable Text", L"Segoe UI"},
    {14, FW_SEMIBOLD, L"Segoe UI Variable Text Semibold", L"Segoe UI Semibold"},
    {12, FW_NORMAL, L"Segoe UI Variable Small", L"Segoe UI"},
    {11, FW_SEMIBOLD, L"Segoe UI Variable Small Semibold", L"Segoe UI Semibold"},
    {17, FW_SEMIBOLD, L"Segoe UI Variable Display Semibold", L"Segoe UI Semibold"},
    {14, FW_NORMAL, L"Segoe Fluent Icons", L"Segoe MDL2 Assets"},
    {10, FW_NORMAL, L"Segoe Fluent Icons", L"Segoe MDL2 Assets"},
    {36, FW_BOLD, L"Segoe UI Variable Display Bold", L"Segoe UI Bold"},
    {28, FW_BOLD, L"Segoe UI Variable Display Bold", L"Segoe UI Bold"},
    {15, FW_NORMAL, L"Segoe UI Variable Text", L"Segoe UI"},
};

// ---------------------------------------------------------------------------
// The window
// ---------------------------------------------------------------------------

struct Window {
    HWND main = nullptr, page = nullptr, setupProgress = nullptr;
    bool setupMode = false;
    int footerHeight = 0;
    std::vector<HWND> tabs;
    std::vector<Page> pages; // as described; the one shown has the controls
    size_t shown = 0;
    std::vector<RECT> panels, rules; // what the page draws behind its controls
    int scroll = 0, height = 0;
    UINT dpi = 96;
    Theme theme;
    HFONT fonts[Faces]{};
    HBRUSH fieldBrush = nullptr, keyBrush = nullptr;
    IAccPropServices* names = nullptr;
    Changed changed;
    std::string waiting; // an update that came in the middle of a click or of a choice
    HWND focused = nullptr, hovered = nullptr;
    bool ours = false;         // it is this file that changes the controls, not the person
    bool userKeyFocus = false;
    HWND tips = nullptr;       // the names of the buttons without words, for the mouse
    HWND recorder = nullptr;   // while it records
    UINT held = 0, pressed = 0; // the modifiers down now, and all since it began
    UINT physicalHeld = 0, physicalPressed = 0; // the same, with left and right apart
    bool ordinaryKeySeen = false; // a non-modifier went down: this is not a modifier-only chord

    std::vector<Item>& items() {
        static std::vector<Item> none; // before the first description
        return shown >= pages.size() ? none : pages[shown].items;
    }

    const SetupInfo& setup() const {
        static const SetupInfo none{};
        return shown >= pages.size() ? none : pages[shown].setup;
    }
};
Window* g = nullptr;
std::atomic<HWND> levels{nullptr}; // the window, for who tells the level from another thread

int s(int points) { return MulDiv(points, static_cast<int>(g->dpi), 96); }
REAL f(double points) { return static_cast<REAL>(points * g->dpi / 96); }
RECT inset(RECT r, int by) { InflateRect(&r, -by, -by); return r; }
RectF exact(const RECT& r) {
    return RectF(static_cast<REAL>(r.left), static_cast<REAL>(r.top), static_cast<REAL>(r.right - r.left), static_cast<REAL>(r.bottom - r.top));
}

void tell(const std::wstring& id, const std::wstring& value = L"") {
    if (g->changed) g->changed(utf8FromWide(id + L"\t" + value));
}

std::wstring textOf(HWND window) {
    std::wstring text(static_cast<size_t>(GetWindowTextLengthW(window)) + 1, L'\0');
    text.resize(static_cast<size_t>(GetWindowTextW(window, text.data(), static_cast<int>(text.size()))));
    return text;
}

Item* itemOf(HWND window) {
    for (Item& item : g->items()) if (window && item.window == window) return &item;
    return nullptr;
}

bool isTall(Kind kind) { return kind == Kind::Paragraph || kind == Kind::Preview; }
bool isBelow(Kind kind) { return kind >= Kind::Paragraph && kind <= Kind::Found; }
bool isField(const Item& item) { return item.kind == Kind::Text || item.kind == Kind::Secret || item.kind == Kind::Search || isTall(item.kind); }
bool isButton(const Item& item) { return item.kind == Kind::Button || item.kind == Kind::Recorder; }
bool isIcon(const Item& item) { return item.kind == Kind::Button && item.look == L"icon"; }

// ---------------------------------------------------------------------------
// Drawing
// ---------------------------------------------------------------------------

SIZE measure(const std::wstring& text, Face face, int width = 0) {
    if (text.empty()) return {0, 0};
    HDC dc = GetDC(g->main);
    HGDIOBJ old = SelectObject(dc, g->fonts[face]);
    RECT r{0, 0, width, 0};
    DrawTextW(dc, text.c_str(), static_cast<int>(text.size()), &r,
              DT_CALCRECT | DT_NOPREFIX | (width ? DT_WORDBREAK | DT_EDITCONTROL : DT_SINGLELINE));
    SelectObject(dc, old);
    ReleaseDC(g->main, dc);
    return {r.right, r.bottom};
}

void write(HDC dc, const std::wstring& text, RECT r, Face face, const Color& color, UINT how = DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS) {
    HGDIOBJ old = SelectObject(dc, g->fonts[face]);
    SetBkMode(dc, TRANSPARENT);
    SetTextColor(dc, color.ToCOLORREF());
    DrawTextW(dc, text.c_str(), static_cast<int>(text.size()), &r, how | DT_NOPREFIX);
    SelectObject(dc, old);
}
constexpr UINT kWrapped = DT_WORDBREAK | DT_EDITCONTROL, kCentered = DT_SINGLELINE | DT_VCENTER | DT_CENTER | DT_END_ELLIPSIS;

void box(Graphics& canvas, const RECT& r, double radius, const Color& fill, const Color& border = Color(0, 0, 0, 0), double thick = 1) {
    const REAL pen = border.GetA() ? std::max<REAL>(1, f(thick)) : 0;
    RectF area = exact(r);
    area.Inflate(-pen / 2, -pen / 2);
    Gdiplus::GraphicsPath path;
    dobra::roundRect(path, area, f(radius));
    Gdiplus::SolidBrush brush(fill);
    canvas.FillPath(&brush, &path);
    if (!pen) return;
    Gdiplus::Pen edge(border, pen);
    canvas.DrawPath(&edge, &path);
}

void smooth(Graphics& canvas) {
    canvas.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
    canvas.SetPixelOffsetMode(Gdiplus::PixelOffsetModeHalf);
}

// The system draws its scroll bar in colors that are not ours, so the page has it just past the window's edge, where it
// still answers to the mouse, to touch and to programs. This is its thumb, as we draw it inside the window.
RECT thumbOf(HWND page) {
    SCROLLBARINFO bar{sizeof(bar)};
    RECT c;
    GetClientRect(page, &c);
    if (g->height <= c.bottom || !GetScrollBarInfo(page, OBJID_VSCROLL, &bar)) return {};
    return {c.right - s(8), bar.xyThumbTop, c.right - s(4), bar.xyThumbBottom};
}

// What is behind the controls of the page, from the point `left`, `top` of it.
void drawPage(HDC dc, int left, int top) {
    const Theme& t = g->theme;
    Graphics canvas(dc);
    smooth(canvas);
    canvas.Clear(t.window);
    canvas.TranslateTransform(static_cast<REAL>(-left), static_cast<REAL>(-top));
    RECT seen; // each control draws what is behind it: only the panel it is in
    GetClipBox(dc, &seen);
    OffsetRect(&seen, left, top);
    for (const RECT& panel : g->panels) if (RECT both; IntersectRect(&both, &panel, &seen)) box(canvas, panel, 10, t.panel, t.line);
    Gdiplus::SolidBrush rule(t.line);
    for (const RECT& r : g->rules) canvas.FillRectangle(&rule, exact(r));
    const HWND focus = GetFocus();
    for (const Item& item : g->items()) {
        if (isField(item) || item.kind == Kind::Found) {
            const bool typing = focus && item.window == focus;
            box(canvas, item.at, 12, item.kind == Kind::Preview ? t.key : t.field,
                typing ? t.accent : t.highContrast ? t.border : dobra::rgb(t.light ? 0x000000 : 0xffffff, 0.14), typing ? 2 : 1);
        } else if (item.kind == Kind::Progress || item.kind == Kind::Level) {
            box(canvas, item.at, 2, t.line);
            RECT done = item.at;
            done.right = done.left + MulDiv(done.right - done.left, (std::min)(100, (std::max)(0, item.width)), 100);
            if (done.right - done.left >= s(4)) box(canvas, done, 2, t.accent);
        }
    }
    const RECT thumb = thumbOf(g->page);
    canvas.ResetTransform();
    if (!left && thumb.bottom > thumb.top) box(canvas, thumb, 2, t.border);
}

// The window behind the tabs, or the setup header and footer.
void drawBar(HDC dc, int left, int top) {
    Graphics canvas(dc);
    smooth(canvas);
    RECT c;
    GetClientRect(g->main, &c);
    if (g->setupMode) {
        canvas.TranslateTransform(static_cast<REAL>(-left), static_cast<REAL>(-top));
        settings_setup::drawHeader(canvas, c, g->theme.window, g->theme.text, g->dpi);
        if (g->footerHeight > 0) {
            const int margin = s((c.right * 96 / static_cast<int>(g->dpi)) >= settings_setup::kSetupWideCutoff
                ? settings_setup::kSetupFooterMarginWide : settings_setup::kSetupFooterMarginNarrow);
            Gdiplus::SolidBrush line(g->theme.line);
            canvas.FillRectangle(&line, RectF(static_cast<REAL>(margin), static_cast<REAL>(c.bottom - g->footerHeight),
                                              static_cast<REAL>(c.right - 2 * margin), 1.0f));
        }
        return;
    }
    canvas.Clear(g->theme.window);
    canvas.TranslateTransform(static_cast<REAL>(-left), static_cast<REAL>(-top));
    box(canvas, {s(kSide), s(kTabsTop), c.right - s(kSide), s(kTabsTop + kTabsHeight)}, kTabsHeight / 2.0, g->theme.bar);
}

// The mark of the keyboard focus, which Windows only asks for when the person uses the keyboard.
void drawFocus(HWND window, Graphics& canvas, const RECT& r, double radius) {
    if (GetFocus() != window || SendMessageW(window, WM_QUERYUISTATE, 0, 0) & UISF_HIDEFOCUS) return;
    box(canvas, r, radius, Color(0, 0, 0, 0), g->theme.accent, 2);
}

void drawTab(HWND window, HDC dc, const RECT& r) {
    const Theme& t = g->theme;
    RECT place;
    GetWindowRect(window, &place);
    MapWindowPoints(nullptr, g->main, reinterpret_cast<POINT*>(&place), 2);
    drawBar(dc, place.left, place.top);
    const bool here = g->shown < g->tabs.size() && g->tabs[g->shown] == window;
    {
        Graphics canvas(dc);
        smooth(canvas);
        if (here) box(canvas, r, r.bottom / 2.0 * 96 / g->dpi, t.tab, t.line);
        drawFocus(window, canvas, r, r.bottom / 2.0 * 96 / g->dpi);
    }
    write(dc, textOf(window), r, here ? Strong : Body, here ? t.tabText : g->hovered == window ? t.text : t.text2, kCentered);
}

// The bar as it looks with each theme, beside its option.
void drawSample(HDC dc, const Item& item, const RECT& r) {
    const auto c = [](int rgb, double alpha = 1) { return dobra::rgb(rgb, alpha); };
    const bool light = item.look == L"light", both = item.look == L"both";
    {
        Graphics canvas(dc);
        smooth(canvas);
        RectF area = exact(r);
        area.Inflate(-0.5f, -0.5f);
        Gdiplus::GraphicsPath shape;
        dobra::roundRect(shape, area, area.Height / 2);
        Gdiplus::LinearGradientBrush glass(area, light ? c(0xffffff) : c(0x26325c), light ? c(0xdfe9f6) : c(0x111a38), Gdiplus::LinearGradientModeVertical);
        canvas.FillPath(&glass, &shape);
        if (both) {
            const Gdiplus::PointF half[] = {{area.X + area.Width * 0.74f, area.Y}, {area.GetRight() + 1, area.Y},
                                            {area.GetRight() + 1, area.GetBottom() + 1}, {area.X + area.Width * 0.66f, area.GetBottom() + 1}};
            Gdiplus::SolidBrush day(c(0xe9f0f9));
            canvas.SetClip(&shape);
            canvas.FillPolygon(&day, half, 4);
            canvas.ResetClip();
        }
        Gdiplus::Pen edge(both ? c(0x7f95b8) : light ? c(0x14458c, 0.35) : c(0xcee4ff, 0.35));
        canvas.DrawPath(&edge, &shape);
        dobra::ribbon(canvas, area.X + f(13), area.Y + (area.Height - f(18)) / 2, f(18));
    }
    RECT word = r;
    word.left += s(39);
    write(dc, item.word, word, Small, light ? c(0x101b30) : c(0xffffff));
}

Face storyTitleFace() {
    if (!g->setupMode) return StepTitle;
    RECT c;
    GetClientRect(g->main, &c);
    const bool wide = (c.right * 96 / static_cast<int>(g->dpi)) >= settings_setup::kSetupWideCutoff;
    return g->setup().step == 1 && wide ? Hero : StepTitle;
}

void drawItem(const Item& item, HDC dc, const RECT& r) {
    const Theme& t = g->theme;
    if (item.footer) {
        Graphics canvas(dc);
        canvas.Clear(t.window);
    } else {
        drawPage(dc, item.at.left, item.at.top);
    }
    const bool hover = g->hovered == item.window;
    switch (item.kind) {
    case Kind::Subtitle: write(dc, item.text, r, Body, t.text2, kWrapped); return;
    case Kind::StoryTitle: write(dc, item.text, r, storyTitleFace(), t.text, kWrapped); return;
    case Kind::StoryBody: write(dc, item.text, r, StoryBody, t.text2, kWrapped); return;
    case Kind::StoryDetail: write(dc, item.text, r, Small, t.text2, kWrapped); return;
    case Kind::Scene: {
        Graphics canvas(dc);
        smooth(canvas);
        if (item.look == L"calendar") settings_setup::drawCalendarScene(canvas, r, item.value, t.light, g->dpi);
        else if (item.look == L"calculator") settings_setup::drawCalculatorScene(canvas, r, item.value == L"1", t.light, g->dpi);
        else if (item.look == L"completion") settings_setup::drawCompletionScene(canvas, r, t.accent, t.light, g->dpi);
        return;
    }
    case Kind::FooterHint: {
        int x = r.left;
        const int mid = (r.top + r.bottom) / 2;
        for (const auto& key : item.choices) {
            const SIZE ks = measure(key.second, Small);
            const int w = ks.cx + s(12), h = ks.cy + s(6);
            const RECT cap{x, mid - h / 2, x + w, mid - h / 2 + h};
            {
                Graphics canvas(dc);
                smooth(canvas);
                box(canvas, cap, 5, t.key, t.line);
            }
            write(dc, key.second, cap, Small, t.text2, kCentered);
            x += w + s(5);
        }
        write(dc, item.text, {x + s(4), r.top, r.right, r.bottom}, Small, t.text2);
        return;
    }
    case Kind::Group: write(dc, item.text, r, Strong, t.text); return;
    case Kind::Title: write(dc, item.text, r, Body, t.text, kWrapped); return;
    case Kind::Detail: case Kind::Note: write(dc, item.text, r, Small, t.text2, kWrapped); return;
    case Kind::Status: {
        const Color& color = item.look == L"ok" ? t.ok : item.look == L"bad" ? t.bad : t.text2;
        RECT words = r;
        if (item.look != L"plain") {
            write(dc, item.look == L"ok" ? L"\uE930" : L"\uE7BA", {r.left, r.top, r.left + s(14), r.top + s(19)}, Icon, color);
            words.left += s(22);
        }
        write(dc, item.text, words, Body, color, kWrapped);
        return;
    }
    case Kind::Switch: {
        Graphics canvas(dc);
        smooth(canvas);
        const RECT track = inset(r, s(kRing));
        const REAL middle = (track.top + track.bottom) / 2.0f, thumb = f(item.on ? 6 : 5);
        const REAL x = item.on ? track.right - f(12) : track.left + f(10);
        const Color& full = item.enabled ? t.accent : t.off;
        const bool trackOff = !item.on && item.enabled && !t.highContrast;
        box(canvas, track, 10,
            item.on ? full : trackOff && !hover ? dobra::rgb(t.light ? 0x000000 : 0xffffff, 0.055) : hover ? t.hover : Color(0, 0, 0, 0),
            item.on ? full : !item.enabled ? t.off : trackOff ? dobra::rgb(t.light ? 0x000000 : 0xffffff, 0.09) : t.border);
        Gdiplus::SolidBrush knob(item.on ? t.onAccent : item.enabled ? t.text2 : t.off);
        canvas.FillEllipse(&knob, x - thumb, middle - thumb, thumb * 2, thumb * 2);
        drawFocus(item.window, canvas, r, 14);
        return;
    }
    case Kind::Option: {
        const int mark = s(18), left = r.left + s(kPad), middle = (r.top + r.bottom) / 2;
        const RECT circle{left, middle - mark / 2, left + mark, middle - mark / 2 + mark};
        {
            Graphics canvas(dc);
            smooth(canvas);
            // The color of the chosen one ends where the panel does, round corners included.
            for (const RECT& panel : g->panels) {
                if (!item.on && !hover) break;
                if (item.at.top < panel.top || item.at.bottom > panel.bottom) continue;
                RECT inside = inset(panel, 1);
                OffsetRect(&inside, -item.at.left, -item.at.top);
                Gdiplus::GraphicsPath shape;
                dobra::roundRect(shape, exact(inside), f(9.5));
                canvas.SetClip(&shape);
                Gdiplus::SolidBrush wash(item.on ? t.chosen : t.hover);
                canvas.FillRectangle(&wash, exact(r));
                canvas.ResetClip();
            }
            if (item.on) box(canvas, circle, 9, t.onAccent, t.accent, 5);
            else box(canvas, circle, 9, t.field, t.border);
            drawFocus(item.window, canvas, inset(r, s(3)), 8);
        }
        RECT words{circle.right + s(kPad), r.top, r.right - s(kPad), r.bottom};
        if (!item.look.empty()) {
            drawSample(dc, item, {words.right - s(150), middle - s(17), words.right, middle + s(17)});
            words.right -= s(150 + kPad);
        }
        const SIZE title = measure(item.text, Body);
        const SIZE detail = measure(item.detail, Small, words.right - words.left);
        words.top = middle - (title.cy + detail.cy) / 2;
        write(dc, item.text, {words.left, words.top, words.right, words.top + title.cy}, Body, t.text);
        if (!item.badge.empty()) {
            const SIZE badge = measure(item.badge, Badge);
            const int x = words.left + title.cx + s(8), y = words.top + (title.cy - s(16)) / 2 + 1;
            const RECT around{x, y, x + badge.cx + s(14), y + s(16)};
            {
                Graphics canvas(dc);
                smooth(canvas);
                box(canvas, around, 8, t.chosen);
            }
            write(dc, item.badge, around, Badge, t.accent, kCentered);
        }
        write(dc, item.detail, {words.left, words.top + title.cy, words.right, r.bottom}, Small, t.text2, kWrapped);
        return;
    }
    case Kind::Button: case Kind::Recorder: {
        const RECT face = inset(r, s(kRing));
        const bool main = item.look == L"main" && item.enabled, link = item.look == L"link";
        const bool down = SendMessageW(item.window, BM_GETSTATE, 0, 0) & BST_PUSHED;
        {
            Graphics canvas(dc);
            smooth(canvas);
            const double capsule = (face.bottom - face.top) / 2.0 * 96 / g->dpi;
            if (main) box(canvas, face, capsule, t.accent);
            if (!main && !link) box(canvas, face, capsule, hover || down ? t.hover : Color(0, 0, 0, 0), item.enabled ? t.border : t.line);
            if (main && (hover || down)) box(canvas, face, capsule, dobra::rgb(t.light ? 0xffffff : 0x000000, down ? 0.18 : 0.09));
            drawFocus(item.window, canvas, r, link ? 9 : (r.bottom - r.top) / 2.0 * 96 / g->dpi);
        }
        const Color& ink = !item.enabled ? t.off : main ? t.onAccent : link ? t.accent : t.text;
        if (isIcon(item)) write(dc, item.badge, face, Icon, ink, kCentered);
        else write(dc, textOf(item.window), face, item.look == L"main" ? Strong : Body, ink, kCentered);
        return;
    }
    case Kind::Keys: {
        std::vector<int> widths;
        int total = s(12) * (static_cast<int>(item.choices.size()) - 1);
        for (const auto& key : item.choices) {
            widths.push_back((std::max)(s(84), static_cast<int>(measure(key.second, Big).cx) + s(40)));
            if (&key == &item.choices.back() && key.second.size() > 3) widths.back() = (std::max)(widths.back(), s(190));
            total += widths.back();
        }
        int x = (r.right - total) / 2;
        for (size_t i = 0; i < widths.size(); ++i) {
            const RECT key{x, r.top + s(34), x + widths[i], r.top + s(96)};
            {
                Graphics canvas(dc);
                smooth(canvas);
                box(canvas, key, 10, t.border); // the side of the key, seen below it
                box(canvas, {key.left, key.top, key.right, key.bottom - s(3)}, 10, t.panel);
                box(canvas, {key.left, key.top, key.right, key.bottom - s(3)}, 10, t.key, t.border);
            }
            write(dc, item.choices[i].second, {key.left, key.top, key.right, key.bottom - s(3)}, Big, t.text, kCentered);
            x += widths[i] + s(12);
        }
        return;
    }
    case Kind::List: {
        const bool open = SendMessageW(item.window, CB_GETDROPPEDSTATE, 0, 0), here = GetFocus() == item.window;
        {
            Graphics canvas(dc);
            smooth(canvas);
            box(canvas, r, 6, t.field, here || open ? t.accent : t.border, here || open ? 2 : 1);
        }
        RECT words{r.left + s(11), r.top, r.right - s(30), r.bottom};
        for (const auto& choice : item.choices) if (choice.first == item.value) write(dc, choice.second, words, Body, t.text);
        write(dc, L"\uE70D", {r.right - s(22), r.top + s(1), r.right - s(10), r.bottom}, SmallIcon, t.text2);
        return;
    }
    default: return;
    }
}

template <class Draw> void paint(HWND window, HDC given, Draw draw) {
    PAINTSTRUCT ps;
    HDC dc = given ? given : BeginPaint(window, &ps);
    RECT r;
    GetClientRect(window, &r);
    if (r.right > 0 && r.bottom > 0) {
        HDC copy = CreateCompatibleDC(dc);
        HBITMAP bitmap = CreateCompatibleBitmap(dc, r.right, r.bottom);
        HGDIOBJ old = SelectObject(copy, bitmap);
        draw(copy, r);
        BitBlt(dc, 0, 0, r.right, r.bottom, copy, 0, 0, SRCCOPY);
        SelectObject(copy, old);
        DeleteObject(bitmap);
        DeleteDC(copy);
    }
    if (!given) EndPaint(window, &ps);
}

// ---------------------------------------------------------------------------
// Places
// ---------------------------------------------------------------------------

void scrollTo(int wanted) {
    RECT c;
    GetClientRect(g->page, &c);
    const int next = (std::max)(0, (std::min)(wanted, g->height - static_cast<int>(c.bottom)));
    const int by = g->scroll - next;
    g->scroll = next;
    SCROLLINFO info{sizeof(info), SIF_RANGE | SIF_PAGE | SIF_POS | SIF_DISABLENOSCROLL, 0, (std::max)(0, g->height - 1), static_cast<UINT>(c.bottom), next};
    SetScrollInfo(g->page, SB_VERT, &info, TRUE);
    const RECT content{0, 0, c.right - s(kBar), c.bottom}, bar{content.right, 0, c.right, c.bottom};
    if (by) ScrollWindowEx(g->page, 0, by, nullptr, &content, nullptr, nullptr, SW_SCROLLCHILDREN | SW_INVALIDATE | SW_ERASE);
    if (by) InvalidateRect(g->page, &bar, FALSE);
}

// The width a control asks for in its row.
int widthOf(const Item& item, int room) {
    switch (item.kind) {
    case Kind::Switch: return s(40);
    case Kind::Button: case Kind::Recorder: {
        if (isIcon(item)) return s(32);
        const int wider = item.kind == Kind::Recorder ? static_cast<int>(measure(item.value, Strong).cx) : 0; // it does not move while it records
        return (std::max)(wider, static_cast<int>(measure(item.text, item.look == L"main" ? Strong : Body).cx)) + s(30);
    }
    case Kind::Status: return measure(item.text, Body).cx + (item.look == L"plain" ? 0 : s(22)) + 1;
    default: return (std::max)(s(120), (std::min)(s(item.width), room - s(176))); // the words beside a field keep some room
    }
}

// Lays out the regular page items (neither story nor footer) between `left` and `right`, starting at `startY`.
int placeFlow(std::vector<Item>& items, int left, int right, int startY, bool twoColumn = true) {
    const int wide = (std::max)(s(180), right - left);
    int y = startY, panel = -1;
    const auto endPanel = [&] {
        if (panel >= 0) { y += 1; g->panels.push_back({left, panel, right, y}); }
        panel = -1;
    };
    const auto beginRow = [&] {
        if (panel < 0) { panel = y; y += 1; }
        else { g->rules.push_back({left + 1, y, right - 1, y + 1}); y += 1; }
    };
    const auto words = [&](Item& item, Face face, int x, int width) {
        const SIZE size = measure(item.text, face, width);
        item.at = {x, y, x + width, y + size.cy};
        y += size.cy;
    };
    bool hasAny = false;
    for (size_t i = 0; i < items.size(); ++i) {
        Item& item = items[i];
        if (item.story || item.footer) continue;
        switch (item.kind) {
        case Kind::Subtitle: y += s(12); words(item, Body, left + s(2), wide - s(4)); break;
        case Kind::Note: {
            endPanel();
            const bool underGroupOnly = i > 0 && items[i - 1].kind == Kind::Group;
            const bool underGroupButton = i > 1 && items[i - 1].kind == Kind::Button && items[i - 2].kind == Kind::Group;
            y += underGroupOnly ? -s(6) : underGroupButton ? -s(2) : s(hasAny ? 8 : 12);
            words(item, Small, left + s(2), wide - s(4));
            if (i + 1 < items.size() && (items[i + 1].kind == Kind::Title || items[i + 1].kind == Kind::Option || items[i + 1].kind == Kind::Keys)) y += s(10);
            break;
        }
        case Kind::Scene: {
            endPanel();
            const int h = item.look == L"completion"
                ? (twoColumn ? s(220) : s(180))
                : item.look == L"calculator"
                    ? (twoColumn ? s(204) : s(188))
                    : (twoColumn ? s(300) : s(224));
            item.at = {left, y, right, y + h};
            y += h;
            break;
        }
        case Kind::Group: {
            endPanel();
            y += s(hasAny ? (g->setupMode ? 18 : kSide) : (g->setupMode ? 4 : 18));
            item.at = {left + s(2), y, right, y + s(20)};
            if (i + 1 < items.size() && !items[i + 1].footer && items[i + 1].kind == Kind::Button) {
                Item& link = items[++i];
                const int width = measure(link.text, Body).cx;
                item.at.right = right - width - s(kPad);
                link.at = {right - s(2) - width - s(8), y - s(kRing), right - s(2) + s(8), y + s(20 + kRing)};
            }
            y += s(28);
            break;
        }
        case Kind::Option: {
            beginRow();
            const int room = wide - 2 - s(kPad * 3 + 18) - (item.look.empty() ? 0 : s(150 + kPad));
            const int height = (std::max)(s(52), static_cast<int>(measure(item.text, Body).cy + measure(item.detail, Small, room).cy) + s(20));
            item.at = {left + 1, y, right - 1, y + height};
            y += height;
            break;
        }
        case Kind::Keys: beginRow(); item.at = {left + 1, y, right - 1, y + s(126)}; y += s(126); break;
        case Kind::Title: {
            beginRow();
            Item& detail = items[i + 1];
            size_t first = i + 2, end = first;
            const auto isBar = [](const Item& item) { return item.kind == Kind::Progress || item.kind == Kind::Level; };
            Item* progress = first < items.size() && isBar(items[first]) ? &items[first] : nullptr;
            if (progress) end = ++first;
            while (end < items.size() && !items[end].footer && !items[end].story
                   && items[end].kind >= Kind::Switch && items[end].kind <= Kind::Status && items[end].kind != Kind::Option) ++end;
            const int x = left + s(kPad);
            int edge = right - s(kPad), tallest = 0;
            for (size_t k = end; k-- > first;) {
                Item& control = items[k];
                const bool fills = control.kind == Kind::Status && item.text.empty();
                const int width = fills ? edge - x : (std::max)(0, (std::min)(widthOf(control, wide - s(2 * kPad)), edge - x));
                const int height = control.kind == Kind::Switch ? s(20) : control.kind == Kind::Status
                    ? static_cast<int>(measure(control.text, Body, width - (control.look == L"plain" ? 0 : s(22))).cy) : s(32);
                control.at = {edge - width, 0, edge, height};
                edge -= width + s(k > first && isIcon(control) && isIcon(items[k - 1]) ? kPad / 2 : kPad); // of the same family
                tallest = (std::max)(tallest, height);
            }
            const int room = (std::max)(1, edge - x); // the words keep the same margin on the right as on the left
            const SIZE title = measure(item.text, Body, room), below = measure(detail.text, Small, room);
            const int text = title.cy + below.cy + (progress ? s(11) : 0);
            const int height = (std::max)(s(52), (std::max)(text, tallest) + s(20));
            const int top = y + (height - text) / 2;
            item.at = {x, top, x + room, top + title.cy};
            detail.at = {x, top + title.cy, x + room, top + title.cy + below.cy};
            if (progress) progress->at = {x, detail.at.bottom + s(7), x + room, detail.at.bottom + s(11)};
            for (size_t k = first; k < end; ++k) {
                Item& control = items[k];
                OffsetRect(&control.at, 0, y + (height - control.at.bottom) / 2);
                if (control.kind == Kind::Switch || isButton(control)) InflateRect(&control.at, s(kRing), s(kRing));
            }
            y += height;
            for (; end < items.size() && !items[end].footer && !items[end].story && isBelow(items[end].kind); ++end) {
                Item& wideItem = items[end];
                const int high = wideItem.kind == Kind::Search ? s(32) : wideItem.kind == Kind::Found ? s(32) * (std::max)(1, wideItem.width) + s(8)
                    : (std::max)(1, wideItem.width) * static_cast<int>(measure(L"Ág", Body).cy) + s(16);
                wideItem.at = {x, y, right - s(kPad), y + high};
                y += high + s(wideItem.kind == Kind::Search ? 8 : kPad);
            }
            i = end - 1;
            break;
        }
        default: break;
        }
        hasAny = true;
    }
    endPanel();
    return y;
}

void place() {
    std::vector<Item>& items = g->items();
    g->panels.clear();
    g->rules.clear();
    if (g->setupMode) {
        RECT mainRect;
        GetClientRect(g->main, &mainRect);
        const bool wide = (mainRect.right * 96 / static_cast<int>(g->dpi)) >= settings_setup::kSetupWideCutoff;
        const int footMargin = s(wide ? settings_setup::kSetupFooterMarginWide : settings_setup::kSetupFooterMarginNarrow);
        const int footWide = (std::max)(s(200), static_cast<int>(mainRect.right) - 2 * footMargin);

        // Compute footer height and lay out footer items on g->main.
        int noticeH = 0;
        for (const Item& item : items) {
            if (item.footer && item.kind == Kind::Status && !item.text.empty()) {
                const int textW = footWide - (item.look == L"plain" ? 0 : s(22));
                noticeH = measure(item.text, Body, textW).cy + s(10);
            }
        }
        const int btnRowH = s(40);
        g->footerHeight = s(14) + noticeH + btnRowH + s(18);
        int fy = mainRect.bottom - g->footerHeight + s(12);
        for (Item& item : items) {
            if (!item.footer || item.kind != Kind::Status) continue;
            if (item.text.empty()) { item.at = {footMargin, fy, footMargin, fy}; continue; }
            const int h = measure(item.text, Body, footWide - (item.look == L"plain" ? 0 : s(22))).cy;
            item.at = {footMargin, fy, mainRect.right - footMargin, fy + h};
            fy += h + s(10);
        }
        const int rowTop = mainRect.bottom - s(18) - btnRowH;
        const int rowMid = rowTop + btnRowH / 2;
        int leftX = footMargin;
        std::vector<Item*> rightButtons;
        for (Item& item : items) {
            if (!item.footer || item.kind == Kind::Status) continue;
            if (item.leftSide) {
                if (item.kind == Kind::FooterHint) {
                    int w = 0;
                    for (const auto& k : item.choices) w += measure(k.second, Small).cx + s(17);
                    w += s(6) + measure(item.text, Small).cx + s(4);
                    const int h = s(28);
                    item.at = {leftX, rowMid - h / 2, leftX + w, rowMid - h / 2 + h};
                    leftX += w + s(12);
                } else {
                    const int w = widthOf(item, footWide), h = s(32);
                    item.at = {leftX, rowMid - h / 2, leftX + w, rowMid - h / 2 + h};
                    InflateRect(&item.at, s(kRing), s(kRing));
                    leftX = item.at.right + s(12);
                }
            } else {
                rightButtons.push_back(&item);
            }
        }
        int rightTotal = 0;
        std::vector<int> rightWidths;
        for (const Item* btn : rightButtons) {
            const int w = widthOf(*btn, footWide);
            rightWidths.push_back(w);
            rightTotal += w + s(2 * kRing);
        }
        if (rightButtons.size() > 1) rightTotal += s(10) * static_cast<int>(rightButtons.size() - 1);
        int rx = mainRect.right - footMargin - rightTotal;
        for (size_t idx = 0; idx < rightButtons.size(); ++idx) {
            Item& btn = *rightButtons[idx];
            const int w = rightWidths[idx], h = s(32);
            btn.at = {rx + s(kRing), rowMid - h / 2, rx + s(kRing) + w, rowMid - h / 2 + h};
            InflateRect(&btn.at, s(kRing), s(kRing));
            rx = btn.at.right + s(10);
        }

        // Position header progress control and page container.
        const int headerH = s(settings_setup::kSetupHeader);
        if (g->setupProgress) {
            const int count = (std::max)(1, g->setup().total);
            const int progW = s(29 + (count - 1) * 13 + 8);
            SetWindowPos(g->setupProgress, nullptr, mainRect.right - s(34) - progW, (headerH - s(20)) / 2, progW, s(20),
                         SWP_NOZORDER | SWP_NOACTIVATE | SWP_SHOWWINDOW);
        }
        const int pageH = (std::max)(0, static_cast<int>(mainRect.bottom) - headerH - g->footerHeight);
        SetWindowPos(g->page, nullptr, 0, headerH, mainRect.right + GetSystemMetricsForDpi(SM_CXVSCROLL, GetDpiForWindow(g->page)),
                     pageH, SWP_NOZORDER | SWP_NOACTIVATE);

        // Lay out story + controls inside g->page.
        const int side = s(wide ? settings_setup::kSetupSideWide : settings_setup::kSetupSideNarrow);
        const int pageW = static_cast<int>(mainRect.right);
        const auto layoutStory = [&](int sx, int sw, int sy) -> int {
            int y = sy;
            const Face titleFace = storyTitleFace();
            for (Item& item : items) {
                if (!item.story) continue;
                const Face face = item.kind == Kind::StoryTitle ? titleFace : item.kind == Kind::StoryBody ? StoryBody : Small;
                const SIZE sz = measure(item.text, face, sw);
                item.at = {sx, y, sx + sw, y + sz.cy};
                y += sz.cy + s(item.kind == Kind::StoryTitle ? 14 : 10);
            }
            return y > sy ? y - s(10) : sy;
        };

        if (wide) {
            const int storyW = s(g->setup().storyWidth);
            const int storyEnd = layoutStory(side, storyW, s(8));
            const int ctrlLeft = side + storyW + s(settings_setup::kSetupColumnGap);
            const int ctrlRight = pageW - side;
            const int ctrlEnd = placeFlow(items, ctrlLeft, ctrlRight, s(8), true);
            const int storyH = storyEnd - s(8), ctrlH = ctrlEnd - s(8);
            const int visibleH = (std::max)(s(settings_setup::kSetupMinStageHeight), pageH - s(24));
            // Center the story inside the visible viewport so long scrollable stages (like Providers) never push the story off screen.
            const int storyShift = (std::max)(0, (visibleH - storyH) / 2);
            const int ctrlShift = ctrlH < visibleH ? (visibleH - ctrlH) / 2 : 0;
            if (storyShift > 0) {
                for (Item& item : items) if (item.story) OffsetRect(&item.at, 0, storyShift);
            }
            if (ctrlShift > 0) {
                for (Item& item : items) if (!item.story && !item.footer) OffsetRect(&item.at, 0, ctrlShift);
                for (RECT& panel : g->panels) OffsetRect(&panel, 0, ctrlShift);
                for (RECT& rule : g->rules) OffsetRect(&rule, 0, ctrlShift);
            }
            g->height = (std::max)(storyEnd + storyShift, ctrlEnd + ctrlShift) + s(16);
        } else {
            const int storyEnd = layoutStory(side, pageW - 2 * side, s(8));
            const int ctrlEnd = placeFlow(items, side, pageW - side, storyEnd + s(18), false);
            g->height = ctrlEnd + s(20);
        }
    } else {
        g->footerHeight = 0;
        RECT c;
        GetClientRect(g->page, &c);
        g->height = placeFlow(items, s(kSide), c.right - s(kSide), 0) + s(kSide);
    }

    RECT c;
    GetClientRect(g->page, &c);
    // Before the controls move, so that they move once.
    g->scroll = (std::max)(0, (std::min)(g->scroll, g->height - static_cast<int>(c.bottom)));
    HDWP pageMoves = BeginDeferWindowPos(static_cast<int>(items.size()));
    HDWP mainMoves = BeginDeferWindowPos(static_cast<int>(items.size()));
    for (const Item& item : items) {
        if (!item.window) continue;
        RECT r = item.at;
        if (item.kind == Kind::Found) r = inset(r, s(4)); // the box is the page's, round corners included
        else if (isTall(item.kind)) r = {r.left + s(11), r.top + s(8), r.right - s(5), r.bottom - s(8)};
        else if (isField(item)) { // and here only the line of text is the control
            const int line = measure(L"Ág", Body).cy;
            r = {r.left + s(11), (r.top + r.bottom - line) / 2, r.right - s(11), (r.top + r.bottom - line) / 2 + line};
        }
        const bool says = item.kind == Kind::Scene
            || !(item.text.empty() && (item.kind == Kind::Title || item.kind == Kind::Detail || item.kind == Kind::Status));
        const int height = item.kind == Kind::List ? s(34) * (static_cast<int>(item.choices.size()) + 1) : r.bottom - r.top;
        const int top = item.footer ? r.top : r.top - g->scroll;
        HDWP& batch = item.footer ? mainMoves : pageMoves;
        batch = DeferWindowPos(batch, item.window, nullptr, r.left, top, r.right - r.left, height,
                               SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOCOPYBITS | (says ? SWP_SHOWWINDOW : SWP_HIDEWINDOW));
    }
    EndDeferWindowPos(pageMoves);
    EndDeferWindowPos(mainMoves);
    scrollTo(g->scroll);
    InvalidateRect(g->page, nullptr, FALSE);
    if (g->setupMode) InvalidateRect(g->main, nullptr, FALSE);
}

void placeTabs() {
    if (g->setupMode) {
        if (!g->pages.empty()) place();
        return;
    }
    RECT c;
    GetClientRect(g->main, &c);
    std::vector<int> widths;
    int spare = c.right - s(2 * kSide + 8);
    for (HWND tab : g->tabs) { widths.push_back(measure(textOf(tab), Strong).cx); spare -= widths.back(); }
    int x = s(kSide + 4);
    for (size_t i = 0; i < g->tabs.size(); ++i) {
        const int share = spare / static_cast<int>(g->tabs.size() - i);
        SetWindowPos(g->tabs[i], nullptr, x, s(kTabsTop + 4), widths[i] + share, s(kTabsHeight - 8), SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOCOPYBITS);
        x += widths[i] + share;
        spare -= share;
    }
    SetWindowPos(g->page, nullptr, 0, s(kPageTop), c.right + GetSystemMetricsForDpi(SM_CXVSCROLL, GetDpiForWindow(g->page)),
                 (std::max)(0, static_cast<int>(c.bottom) - s(kPageTop)), SWP_NOZORDER | SWP_NOACTIVATE);
    InvalidateRect(g->main, nullptr, FALSE);
}

void bringIntoView(HWND window) {
    const Item* item = itemOf(window);
    if (!item || item->footer) return;
    RECT c;
    GetClientRect(g->page, &c);
    const int margin = s(kPad);
    if (item->at.top - margin < g->scroll) scrollTo(item->at.top - margin);
    else if (item->at.bottom + margin > g->scroll + c.bottom) scrollTo(item->at.bottom + margin - c.bottom);
}

// ---------------------------------------------------------------------------
// The controls
// ---------------------------------------------------------------------------

void setText(HWND window, const std::wstring& text) {
    if (textOf(window) != text) SetWindowTextW(window, text.c_str());
}

// The bar only while there is something to scroll to.
void fitBar(HWND window) {
    RECT r;
    GetClientRect(window, &r);
    const bool has = GetWindowLongPtrW(window, GWL_STYLE) & WS_VSCROLL;
    const bool needs = SendMessageW(window, EM_GETLINECOUNT, 0, 0) * measure(L"Ág", Body).cy > r.bottom;
    if (has != needs) ShowScrollBar(window, SB_VERT, needs);
}

// Of a field with many lines, Windows does not say that the text changed when it is the program that changes it.
void setField(Item& item, const std::wstring& text) {
    setText(item.window, text);
    if (!isTall(item.kind)) return;
    item.empty = text.empty();
    fitBar(item.window);
    InvalidateRect(item.window, nullptr, TRUE);
}

void setCheck(HWND window, bool on) {
    SendMessageW(window, BM_SETCHECK, on ? BST_CHECKED : BST_UNCHECKED, 0);
}

// What a screen reader says, when the control does not say it by itself.
void setName(HWND window, const GUID& what, const std::wstring& text) {
    if (!g->names) return;
    if (text.empty()) g->names->ClearHwndProps(window, static_cast<DWORD>(OBJID_CLIENT), CHILDID_SELF, &what, 1);
    else g->names->SetHwndPropStr(window, static_cast<DWORD>(OBJID_CLIENT), CHILDID_SELF, what, text.c_str());
}

// What the person typed is a change once they leave the field, press Enter, or close the window.
void commit(Item& item) {
    if (!isField(item) || item.kind == Kind::Search || item.kind == Kind::Preview) return;
    std::wstring typed = textOf(item.window);
    if (typed == item.value) return;
    item.value = typed;
    typed.erase(std::remove(typed.begin(), typed.end(), L'\r'), typed.end());
    tell(item.id, typed);
}

void commitAll() {
    for (Item& item : g->items()) if (item.window) commit(item);
}

// Small letters without accents: who looks for "voz rapida" finds "Voz Rápida".
std::wstring folded(const std::wstring& text) {
    const int size = static_cast<int>(text.size());
    std::wstring apart(static_cast<size_t>((std::max)(0, FoldStringW(MAP_COMPOSITE, text.c_str(), size, nullptr, 0))), L'\0'), plain;
    FoldStringW(MAP_COMPOSITE, text.c_str(), size, apart.data(), static_cast<int>(apart.size()));
    std::vector<WORD> kinds(apart.size());
    if (!apart.empty()) GetStringTypeW(CT_CTYPE3, apart.c_str(), static_cast<int>(apart.size()), kinds.data());
    for (size_t i = 0; i < apart.size(); ++i) if (!(kinds[i] & C3_NONSPACING)) plain += apart[i];
    CharLowerBuffW(plain.data(), static_cast<DWORD>(plain.size()));
    return plain;
}

// The choices of the list at `at` that have what was typed in the field before it, and before that how many they are.
void sift(std::vector<Item>& items, size_t at, const std::wstring& typed) {
    Item &list = items[at], &count = items[at - 2];
    std::wstring wanted = folded(typed);
    wanted.erase(0, (std::min)(wanted.find_first_not_of(L" \t"), wanted.size()));
    while (!wanted.empty() && std::iswspace(wanted.back())) wanted.pop_back();
    list.found.clear();
    for (size_t i = 0; i < list.choices.size(); ++i) if (folded(list.choices[i].second).find(wanted) != std::wstring::npos) list.found.push_back(i);
    const std::wstring all = std::to_wstring(list.choices.size()), now = std::to_wstring(list.found.size());
    count.text = list.found.empty() ? list.word : now == all ? all : now + L" " + list.badge + L" " + all;
}

// The list as it is now, from its first line: at the one that is chosen, if it is there.
void fillFound(const Item& list) {
    SendMessageW(list.window, WM_SETREDRAW, FALSE, 0);
    SendMessageW(list.window, LB_RESETCONTENT, 0, 0);
    int chosen = -1;
    for (const size_t i : list.found) {
        const auto at = static_cast<int>(SendMessageW(list.window, LB_ADDSTRING, 0, reinterpret_cast<LPARAM>(list.choices[i].second.c_str())));
        if (list.choices[i].first == list.value) chosen = at;
    }
    SendMessageW(list.window, LB_SETCURSEL, static_cast<WPARAM>(chosen), 0);
    SendMessageW(list.window, WM_SETREDRAW, TRUE, 0);
    InvalidateRect(list.window, nullptr, TRUE);
}

// Other words were typed in the field at `field`. The mark goes to the first of what was found, which is what Enter chooses.
void searchAgain(size_t field) {
    std::vector<Item>& items = g->items();
    const std::wstring before = items[field - 1].text;
    const std::vector<size_t> found = items[field + 1].found;
    sift(items, field + 1, textOf(items[field].window));
    if (items[field + 1].found != found) {
        fillFound(items[field + 1]);
        if (GetWindowTextLengthW(items[field].window)) SendMessageW(items[field + 1].window, LB_SETCURSEL, 0, 0);
    }
    if (items[field - 1].text == before) return;
    setText(items[field - 1].window, items[field - 1].text);
    place();
    if (!g->ours) NotifyWinEvent(EVENT_OBJECT_LIVEREGIONCHANGED, items[field - 1].window, OBJID_CLIENT, CHILDID_SELF);
}

// The line under the mark, or the first: what Enter and a click choose.
void chooseFound(const Item& list) {
    const auto at = static_cast<size_t>((std::max)(static_cast<LRESULT>(0), SendMessageW(list.window, LB_GETCURSEL, 0, 0)));
    if (at < list.found.size()) tell(list.id, list.choices[list.found[at]].first);
}

void stopRecording() {
    if (!g->recorder) return;
    if (const Item* item = itemOf(g->recorder)) setText(item->window, item->text);
    g->recorder = nullptr;
    g->held = g->pressed = g->physicalHeld = g->physicalPressed = 0;
    g->ordinaryKeySeen = false;
}

bool ordinaryKeyCurrentlyDown();

void recorded(UINT modifiers, UINT key) {
    const Item* item = itemOf(g->recorder);
    const std::wstring id = item ? item->id : L"";
    const UINT physical = g->physicalPressed;
    const bool isChord = key == 0 && physical && !g->ordinaryKeySeen
        && (physical & (physical - 1)) != 0 // at least two physical modifiers
        && !ordinaryKeyCurrentlyDown();
    stopRecording();
    auto value = std::to_wstring(modifiers) + L"," + std::to_wstring(key);
    if (isChord) value += L"," + std::to_wstring(physical);
    tell(id, value);
}

UINT physicalModifierVk(UINT vk) {
    switch (vk) {
    case VK_LCONTROL: return 1 << 0;
    case VK_RCONTROL: return 1 << 1;
    case VK_LMENU: return 1 << 2;
    case VK_RMENU: return 1 << 3;
    case VK_LSHIFT: return 1 << 4;
    case VK_RSHIFT: return 1 << 5;
    case VK_LWIN: return 1 << 6;
    case VK_RWIN: return 1 << 7;
    default: return 0;
    }
}

UINT physicalModifierOf(WPARAM key, LPARAM how) {
    UINT scan = ((how >> 16) & 0xFF) | ((how & (1 << 24)) ? 0xE000 : 0);
    UINT vk = static_cast<UINT>(key);
    if (vk == VK_SHIFT || vk == VK_CONTROL || vk == VK_MENU) {
        const UINT distinct = MapVirtualKeyW(scan, MAPVK_VSC_TO_VK_EX);
        if (distinct) vk = distinct;
    }
    return physicalModifierVk(vk);
}

UINT modifierOf(WPARAM key) {
    switch (key) {
    case VK_MENU: return MOD_ALT;
    case VK_CONTROL: return MOD_CONTROL;
    case VK_SHIFT: return MOD_SHIFT;
    case VK_LWIN: case VK_RWIN: return MOD_WIN;
    default: return 0;
    }
}

bool ordinaryKeyCurrentlyDown() {
    for (int vk = 0x08; vk <= 0xFE; ++vk) {
        if (modifierOf(static_cast<WPARAM>(vk)) || physicalModifierVk(static_cast<UINT>(vk))) continue;
        if (GetAsyncKeyState(vk) < 0) return true;
    }
    return false;
}

// What an update waits for has ended. Posted, because the control is still in the middle of it.
void resume() {
    if (!g->waiting.empty()) PostMessageW(g->main, WM_APP, 0, 0);
}

// The keys pressed while a shortcut is recorded. They reach nothing else.
bool recording(HWND window, UINT message, WPARAM key, LPARAM how, LRESULT& answer) {
    answer = 0;
    if (message == WM_SYSCHAR) { // comes after the key that ended it: Alt+Space would open the window's menu
        const Item* item = itemOf(window);
        return item && item->kind == Kind::Recorder;
    }
    if (g->recorder != window) return false;
    switch (message) {
    case WM_GETDLGCODE: answer = DLGC_WANTALLKEYS; return true;
    case WM_KEYDOWN: case WM_SYSKEYDOWN: {
        if (how & (1 << 30)) return true; // still held from before
        const UINT physical = physicalModifierOf(key, how);
        if (physical) {
            g->physicalHeld |= physical;
            g->physicalPressed |= physical;
        }
        if (const UINT modifier = modifierOf(key)) { g->held |= modifier; g->pressed |= modifier; }
        else if (key == VK_ESCAPE && !g->held) stopRecording();
        else {
            g->ordinaryKeySeen = true;
            recorded(g->held, static_cast<UINT>(key));
        }
        return true;
    }
    case WM_KEYUP: case WM_SYSKEYUP: {
        const UINT physical = physicalModifierOf(key, how);
        if (physical) g->physicalHeld &= ~physical;
        else if (!modifierOf(key) && g->pressed) g->ordinaryKeySeen = true; // a common key came up after modifiers without its down: another program has the combination
        g->held &= ~modifierOf(key);
        // A combination another program has never gets here: only its modifiers do.
        if (modifierOf(key) && !g->held && g->pressed) recorded(g->pressed, 0);
        return true;
    }
    case WM_CHAR: case WM_DEADCHAR: case WM_SYSDEADCHAR: return true;
    case WM_KILLFOCUS: stopRecording(); return false;
    default: return false;
    }
}

LRESULT CALLBACK controlProc(HWND window, UINT message, WPARAM w, LPARAM l, UINT_PTR, DWORD_PTR isTab) {
    if (!g) return DefSubclassProc(window, message, w, l);
    if (message == WM_CAPTURECHANGED) resume();
    LRESULT answer;
    if (recording(window, message, w, l, answer)) return answer;
    const auto isList = [&] { const Item* item = itemOf(window); return item && item->kind == Kind::List; };
    switch (message) {
    case WM_PAINT: case WM_PRINTCLIENT:
        paint(window, message == WM_PAINT ? nullptr : reinterpret_cast<HDC>(w), [&](HDC dc, const RECT& r) {
            if (isTab) drawTab(window, dc, r);
            else if (window == g->setupProgress) {
                Graphics canvas(dc);
                smooth(canvas);
                canvas.Clear(g->theme.window);
                settings_setup::drawProgressPills(canvas, r, g->setup().step, g->setup().total, g->theme.accent, g->theme.line, g->dpi);
            }
            else if (const Item* item = itemOf(window)) drawItem(*item, dc, r);
        });
        return 0;
    case WM_ERASEBKGND: return 1;
    case WM_MOUSEMOVE:
        if (g->hovered != window) {
            g->hovered = window;
            TRACKMOUSEEVENT leave{sizeof(leave), TME_LEAVE, window, 0};
            TrackMouseEvent(&leave);
            InvalidateRect(window, nullptr, FALSE);
        }
        break;
    case WM_MOUSELEAVE:
        if (g->hovered == window) g->hovered = nullptr;
        InvalidateRect(window, nullptr, FALSE);
        break;
    case WM_MOUSEWHEEL: // over a closed list, the wheel moves the page, not the choice
        if (isList() && !SendMessageW(window, CB_GETDROPPEDSTATE, 0, 0)) return SendMessageW(g->page, message, w, l);
        break;
    case WM_CTLCOLORLISTBOX:
        SetBkColor(reinterpret_cast<HDC>(w), g->theme.field.ToCOLORREF());
        return reinterpret_cast<LRESULT>(g->fieldBrush);
    case WM_SETFOCUS: bringIntoView(window); [[fallthrough]];
    case WM_KILLFOCUS: case WM_ENABLE: case WM_SETTEXT: case WM_UPDATEUISTATE: case BM_SETCHECK: case BM_SETSTATE: case BM_SETSTYLE: case CB_SETCURSEL: {
        // The system draws these at once, its own way: it does it out of sight, and then we draw. Not so with the clicks:
        // an option looks for the others of its group among the controls in sight, and would never get back to itself.
        const LONG_PTR style = GetWindowLongPtrW(window, GWL_STYLE);
        if (!(style & WS_VISIBLE)) break;
        SetWindowLongPtrW(window, GWL_STYLE, style & ~WS_VISIBLE);
        answer = DefSubclassProc(window, message, w, l);
        if (!IsWindow(window)) return answer;
        SetWindowLongPtrW(window, GWL_STYLE, GetWindowLongPtrW(window, GWL_STYLE) | WS_VISIBLE);
        InvalidateRect(window, nullptr, FALSE);
        return answer;
    }
    default: break;
    }
    answer = DefSubclassProc(window, message, w, l);
    if (g && isList() && (message == WM_LBUTTONDOWN || message == WM_LBUTTONUP)) InvalidateRect(window, nullptr, FALSE);
    return answer;
}

// The keyboard came to what is in a box of the page, or left it.
void boxChanged(const Item& item, bool here) {
    if (here) bringIntoView(item.window);
    RECT edge = item.at;
    OffsetRect(&edge, 0, -g->scroll);
    InvalidateRect(g->page, &edge, FALSE);
}

LRESULT CALLBACK fieldProc(HWND window, UINT message, WPARAM w, LPARAM l, UINT_PTR, DWORD_PTR) {
    const Item* item = g ? itemOf(window) : nullptr;
    if (!item) return DefSubclassProc(window, message, w, l);
    const bool isTallOne = isTall(item->kind);
    switch (message) {
    // Windows also asks when only a strip, or nothing, changed. The hint goes over the whole field, so all of it has to be clean.
    case WM_PAINT: if (item->empty) InvalidateRect(window, nullptr, TRUE); break;
    // By itself, one with many lines keeps Tab, and with Esc closes the window it is in.
    case WM_GETDLGCODE:
        if (!isTallOne) break;
        return DLGC_WANTCHARS | DLGC_WANTARROWS | (w == VK_RETURN && item->kind == Kind::Paragraph ? DLGC_WANTMESSAGE : 0);
    case WM_MOUSEWHEEL: // what has nothing to scroll moves the page
        if (!isTallOne || !(GetWindowLongPtrW(window, GWL_STYLE) & WS_VSCROLL)) return SendMessageW(g->page, message, w, l);
        break;
    case WM_KEYDOWN: // from the field to its list
        if (item->kind != Kind::Search || (w != VK_DOWN && w != VK_UP)) break;
        if (const Item& list = item[1]; !list.found.empty()) {
            const LRESULT at = SendMessageW(list.window, LB_GETCURSEL, 0, 0), last = static_cast<LRESULT>(list.found.size()) - 1;
            const LRESULT next = w == VK_DOWN ? at + 1 : at < 0 ? last : at - 1;
            SendMessageW(list.window, LB_SETCURSEL, static_cast<WPARAM>((std::max)(static_cast<LRESULT>(0), (std::min)(next, last))), 0);
            SetFocus(list.window);
        }
        return 0;
    default: break;
    }
    const LRESULT answer = DefSubclassProc(window, message, w, l);
    if (!g || !(item = itemOf(window))) return answer;
    if (message == WM_CAPTURECHANGED) resume();
    if (message == WM_SETFOCUS || message == WM_KILLFOCUS) boxChanged(*item, message == WM_SETFOCUS);
    if (message == WM_SIZE && isTallOne) fitBar(window);
    if ((message == WM_PAINT || message == WM_PRINTCLIENT) && item->empty) {
        HDC dc = message == WM_PAINT ? GetDC(window) : reinterpret_cast<HDC>(w);
        RECT r;
        GetClientRect(window, &r);
        write(dc, item->detail, r, Body, g->theme.text2, isTallOne ? kWrapped : DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS);
        if (message == WM_PAINT) ReleaseDC(window, dc);
    }
    return answer;
}

// The list of a search. Letters go on being typed in the field, so the person never has to go back to it.
LRESULT CALLBACK foundProc(HWND window, UINT message, WPARAM w, LPARAM l, UINT_PTR, DWORD_PTR) {
    const Item* item = g ? itemOf(window) : nullptr;
    if (!item) return DefSubclassProc(window, message, w, l);
    const HWND field = item[-1].window;
    switch (message) {
    case WM_CHAR:
        if (w < L' ' && w != VK_BACK) break;
        SetFocus(field);
        return SendMessageW(field, message, w, l);
    case WM_KEYDOWN:
        if (w != VK_UP || SendMessageW(window, LB_GETCURSEL, 0, 0) > 0) break;
        SetFocus(field);
        return 0;
    case WM_MOUSEWHEEL:
        if (!(GetWindowLongPtrW(window, GWL_STYLE) & WS_VSCROLL)) return SendMessageW(g->page, message, w, l);
        break;
    default: break;
    }
    const LRESULT answer = DefSubclassProc(window, message, w, l);
    if (!g || !(item = itemOf(window))) return answer;
    if (message == WM_CAPTURECHANGED) resume();
    if (message == WM_SETFOCUS || message == WM_KILLFOCUS) boxChanged(*item, message == WM_SETFOCUS);
    if (message == WM_LBUTTONUP) { // on a line, and not on what is left below the last one
        RECT line;
        const POINT mouse{GET_X_LPARAM(l), GET_Y_LPARAM(l)};
        const LRESULT at = SendMessageW(window, LB_GETCURSEL, 0, 0);
        if (at >= 0 && SendMessageW(window, LB_GETITEMRECT, static_cast<WPARAM>(at), reinterpret_cast<LPARAM>(&line)) != LB_ERR && PtInRect(&line, mouse)) chooseFound(*item);
    }
    return answer;
}

// The font of now, and what each kind of control works out again when the font changes.
void dress(HWND window, Kind kind = Kind::Note) {
    SendMessageW(window, WM_SETFONT, reinterpret_cast<WPARAM>(g->fonts[Body]), FALSE);
    if (kind == Kind::Text || kind == Kind::Secret || kind == Kind::Search || isTall(kind)) SendMessageW(window, EM_SETMARGINS, EC_LEFTMARGIN | EC_RIGHTMARGIN, 0);
    if (kind == Kind::Found) SendMessageW(window, LB_SETITEMHEIGHT, 0, s(32));
    if (kind == Kind::Found || isTall(kind)) SetWindowTheme(window, g->theme.light ? L"Explorer" : L"DarkMode_Explorer", nullptr); // its scroll bar
    if (kind != Kind::List) return;
    SendMessageW(window, CB_SETITEMHEIGHT, 0, s(32));
    SendMessageW(window, CB_SETITEMHEIGHT, static_cast<WPARAM>(-1), s(26));
    RECT r;
    GetWindowRect(window, &r); // closed, it is that high plus its own borders
    SendMessageW(window, CB_SETITEMHEIGHT, static_cast<WPARAM>(-1), s(26) + s(32) - (r.bottom - r.top));
}

HWND make(const wchar_t* kind, const std::wstring& text, DWORD style, HWND parent, SUBCLASSPROC proc, bool isTab = false) {
    HWND window = CreateWindowExW(0, kind, text.c_str(), WS_CHILD | style, 0, 0, 8, 8, parent, nullptr, GetModuleHandleW(nullptr), nullptr);
    SetWindowSubclass(window, proc, 1, isTab);
    return window;
}

void choose(const Item& item) {
    const auto at = std::find_if(item.choices.begin(), item.choices.end(), [&](const auto& choice) { return choice.first == item.value; });
    SendMessageW(item.window, CB_SETCURSEL, at == item.choices.end() ? static_cast<WPARAM>(-1) : static_cast<WPARAM>(at - item.choices.begin()), 0);
}

void fill(const Item& item) {
    SendMessageW(item.window, CB_RESETCONTENT, 0, 0);
    for (const auto& choice : item.choices) SendMessageW(item.window, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(choice.second.c_str()));
    choose(item);
}

// What the mouse is told over a button without words.
void tip(const Item& item) {
    if (!g->tips) {
        g->tips = CreateWindowExW(WS_EX_TOPMOST | WS_EX_TRANSPARENT, TOOLTIPS_CLASSW, nullptr, WS_POPUP | TTS_ALWAYSTIP | TTS_NOPREFIX, 0, 0, 0, 0,
                                  g->main, nullptr, GetModuleHandleW(nullptr), nullptr);
        SetWindowTheme(g->tips, g->theme.light ? L"Explorer" : L"DarkMode_Explorer", nullptr);
    }
    TTTOOLINFOW tool{static_cast<UINT>(TTTOOLINFOW_V2_SIZE), TTF_IDISHWND | TTF_SUBCLASS, g->page, reinterpret_cast<UINT_PTR>(item.window)};
    std::wstring words = item.text;
    tool.lpszText = words.data();
    SendMessageW(g->tips, TTM_ADDTOOLW, 0, reinterpret_cast<LPARAM>(&tool));
}

void create(Item& item, bool startsOptions) {
    constexpr DWORD stop = WS_TABSTOP | WS_GROUP;
    HWND parent = item.footer ? g->main : g->page;
    switch (item.kind) {
    case Kind::Progress: case Kind::Level: return; // the words beside it say how much
    case Kind::Switch: item.window = make(L"BUTTON", item.text, BS_AUTOCHECKBOX | stop, parent, controlProc); setCheck(item.window, item.on); break;
    case Kind::Option:
        item.window = make(L"BUTTON", item.text, BS_AUTORADIOBUTTON | (startsOptions ? stop : 0), parent, controlProc);
        setCheck(item.window, item.on);
        break;
    case Kind::Button: case Kind::Recorder:
        item.window = make(L"BUTTON", item.text, BS_PUSHBUTTON | stop, parent, controlProc);
        if (isIcon(item)) tip(item);
        break;
    case Kind::List:
        item.window = make(L"COMBOBOX", L"", CBS_DROPDOWNLIST | CBS_OWNERDRAWFIXED | CBS_HASSTRINGS | WS_VSCROLL | stop, parent, controlProc);
        fill(item);
        break;
    case Kind::Text: case Kind::Secret:
        item.window = make(L"EDIT", item.value, ES_AUTOHSCROLL | (item.kind == Kind::Secret ? ES_PASSWORD : 0) | stop, parent, fieldProc);
        item.empty = item.value.empty();
        break;
    case Kind::Search: item.window = make(L"EDIT", L"", ES_AUTOHSCROLL | stop, parent, fieldProc); break;
    case Kind::Found:
        item.window = make(L"LISTBOX", L"", LBS_NOTIFY | LBS_OWNERDRAWFIXED | LBS_HASSTRINGS | LBS_NOINTEGRALHEIGHT | WS_VSCROLL | stop, parent, foundProc);
        break;
    case Kind::Paragraph: case Kind::Preview:
        item.window = make(L"EDIT", item.value, ES_MULTILINE | ES_AUTOVSCROLL | (item.kind == Kind::Preview ? ES_READONLY : 0) | stop, parent, fieldProc);
        SendMessageW(item.window, EM_SETLIMITTEXT, 0, 0); // what is shown may be longer than what somebody types
        item.empty = item.value.empty();
        break;
    case Kind::FooterHint: {
        std::wstring spoken;
        for (const auto& k : item.choices) spoken += k.second + L" ";
        spoken += item.text;
        item.window = make(L"STATIC", spoken, SS_LEFT | SS_NOPREFIX | WS_GROUP, parent, controlProc);
        break;
    }
    default: item.window = make(L"STATIC", item.text, SS_LEFT | SS_NOPREFIX | WS_GROUP, parent, controlProc); break;
    }
    if (!item.enabled) EnableWindow(item.window, FALSE);
    dress(item.window, item.kind);
    if (item.kind == Kind::Found) fillFound(item);
    if (item.kind == Kind::List || item.kind == Kind::Found || isField(item)) setName(item.window, Name_Property_GUID, item.text);
    setName(item.window, HelpText_Property_GUID, item.help);
    if (item.kind == Kind::Status && g->names) {
        VARIANT polite;
        polite.vt = VT_I4;
        polite.lVal = Polite;
        g->names->SetHwndProp(item.window, static_cast<DWORD>(OBJID_CLIENT), CHILDID_SELF, LiveSetting_Property_GUID, polite);
    }
}

void removeControls() {
    static const GUID said[] = {Name_Property_GUID, HelpText_Property_GUID, LiveSetting_Property_GUID};
    stopRecording();
    if (g->tips) DestroyWindow(std::exchange(g->tips, nullptr));
    for (Item& item : g->items()) {
        if (!item.window) continue;
        if (g->names) g->names->ClearHwndProps(item.window, static_cast<DWORD>(OBJID_CLIENT), CHILDID_SELF, said, 3);
        DestroyWindow(item.window);
        item.window = nullptr;
    }
}

void createControls() {
    std::vector<Item>& items = g->items();
    for (size_t i = 0; i < items.size(); ++i) if (items[i].kind == Kind::Found) sift(items, i, L"");
    for (size_t i = 0; i < items.size(); ++i) create(items[i], !i || items[i - 1].kind != Kind::Option);
    place();
}

// Tells a screen reader the states that were not on the page before.
void announce(const std::vector<Item>& before) {
    for (const Item& item : g->items()) {
        if (item.kind != Kind::Status || item.text.empty()) continue;
        const auto same = [&](const Item& old) { return old.kind == Kind::Status && old.text == item.text; };
        if (std::none_of(before.begin(), before.end(), same)) NotifyWinEvent(EVENT_OBJECT_LIVEREGIONCHANGED, item.window, OBJID_CLIENT, CHILDID_SELF);
    }
}

HWND fallbackFocus() {
    if (g->setupMode) return GetNextDlgTabItem(g->main, nullptr, FALSE);
    return g->shown < g->tabs.size() ? g->tabs[g->shown] : nullptr;
}

// A control that was turned off has no keys to give: the keyboard goes on from a button of its row, or from what comes next.
void keepFocus(const Item* item) {
    if (!item || !item->window || IsWindowEnabled(item->window)) return;
    for (const Item& other : g->items()) {
        if (isButton(other) && isButton(*item) && other.enabled && !other.help.empty() && other.help == item->help) { SetFocus(other.window); return; }
    }
    const HWND next = GetNextDlgTabItem(g->main, item->window, FALSE);
    SetFocus(next ? next : fallbackFocus());
}

// After the page changed in front of the person: what is where it was, and what came to its place only now (`isLate`), by which button.
void markArrivals(const std::vector<Item>& before, int scrolled, const std::wstring& opener = L"") {
    for (Item& item : g->items()) {
        item.since = GetTickCount64();
        item.opener = opener;
        if (!item.window) continue;
        for (const Item& old : before) {
            if (!isSame(old, item)) continue;
            RECT there = old.at;
            OffsetRect(&there, 0, g->scroll - scrolled);
            if (EqualRect(&there, &item.at)) item.since = old.since;
            item.opener = old.opener;
        }
    }
}

// Where the keyboard goes on from when the control it was at is gone, or off. A button may have become another, at the same end of its row. When
// the whole row left, the button that had brought it, or else what comes before.
HWND successor(const Item& gone, const std::vector<Item>& before) {
    const auto usable = [](const Item& old) -> HWND {
        for (const Item& item : g->items()) if (item.window && item.enabled && isSame(old, item)) return item.window;
        return nullptr;
    };
    if (const HWND same = usable(gone)) return same;
    HWND next = nullptr;
    if (isButton(gone) && !gone.help.empty()) {
        const auto last = std::find_if(before.rbegin(), before.rend(), [&](const Item& old) { return isButton(old) && old.help == gone.help; });
        const bool wasLast = last != before.rend() && isSame(*last, gone);
        for (const Item& item : g->items()) if (isButton(item) && item.enabled && item.help == gone.help && (wasLast || !next)) next = item.window;
        if (next) return next;
    }
    for (const Item& item : g->items()) if (!gone.opener.empty() && isButton(item) && item.enabled && item.id == gone.opener) return item.window;
    for (const Item& old : before) {
        if (isSame(old, gone)) break;
        if (const HWND window = usable(old); window && GetWindowLongPtrW(window, GWL_STYLE) & WS_TABSTOP) next = window;
    }
    return next ? next : fallbackFocus();
}

// The new description of the page that is shown, over the controls that already are there.
void refresh(std::vector<Item>& items, std::vector<Item>& next) {
    const HWND focus = GetFocus(); // Windows takes it from a control that is turned off
    for (size_t i = 0; i < items.size(); ++i) {
        if (next[i].kind == Kind::Found) sift(next, i, textOf(items[i - 1].window));
        if (next[i].kind == Kind::Level) next[i].width = items[i].width; // nobody says it here
    }
    for (size_t i = 0; i < items.size(); ++i) {
        Item &item = items[i], &now = next[i];
        now.window = item.window;
        now.at = item.at;
        if (!item.window) continue;
        const bool sameText = now.text == item.text;
        switch (item.kind) {
        case Kind::Text: case Kind::Paragraph: case Kind::Preview:
            if (textOf(item.window) == item.value) setField(item, now.value); // else: still being typed
            break;
        case Kind::Search: break; // what is looked for is of the window alone
        case Kind::Found:
            if (now.choices != item.choices || now.found != item.found || now.value != item.value) fillFound(now);
            break;
        case Kind::Secret: // it never comes back, so what is there stays until it is saved or given up
            now.value = item.value;
            if (!now.on && textOf(item.window) == item.value) { now.value.clear(); setText(item.window, L""); }
            break;
        case Kind::Switch: case Kind::Option:
            if (now.on != item.on) setCheck(item.window, now.on);
            if (!sameText) setText(item.window, now.text);
            break;
        case Kind::List:
            if (now.choices != item.choices || now.value != item.value) fill(now);
            break;
        case Kind::Recorder: if (g->recorder == item.window) break; [[fallthrough]];
        case Kind::Scene:
            if (!sameText) setText(item.window, now.text);
            if (now.value != item.value) InvalidateRect(item.window, nullptr, FALSE);
            break;
        default:
            if (!sameText) setText(item.window, now.text);
            if (item.kind == Kind::Status && now.look != item.look) InvalidateRect(item.window, nullptr, FALSE);
            break;
        }
        now.empty = item.empty; // of the text it has by now
        if (now.enabled != item.enabled) EnableWindow(item.window, now.enabled);
        if (now.help != item.help) setName(item.window, HelpText_Property_GUID, now.help);
        if (now.detail != item.detail && isField(item)) InvalidateRect(item.window, nullptr, TRUE);
    }
    const int scrolled = g->scroll;
    items.swap(next);
    place();
    markArrivals(next, scrolled);
    keepFocus(itemOf(focus));
    announce(next);
}

void show(size_t page) {
    if (page != g->shown) { commitAll(); }
    g->ours = true;
    if (IsChild(g->page, GetFocus())) SetFocus(g->tabs[page]);
    SendMessageW(g->page, WM_SETREDRAW, FALSE, 0);
    removeControls();
    g->shown = page;
    g->scroll = 0;
    SetWindowTextW(g->page, g->pages[page].title.c_str()); // how a screen reader calls it
    createControls();
    for (size_t i = 0; i < g->tabs.size(); ++i) setCheck(g->tabs[i], i == page);
    SendMessageW(g->page, WM_SETREDRAW, TRUE, 0);
    RedrawWindow(g->page, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW);
    g->ours = false;
}

// Other controls on the page that is shown: what was being typed, the focus and the scroll go on.
void rebuild(std::vector<Page>& pages) {
    struct Typed { Kind kind; std::wstring id, text, told; };
    struct Seen { std::wstring id; LRESULT top, at; };
    std::vector<Seen> seen; // of the lists that are searched
    std::vector<Typed> typed;
    Item focus{Kind::Note};
    DWORD from = 0, to = 0; // what is selected there
    const HWND focused = GetFocus();
    for (const Item& item : g->items()) {
        if (item.window && item.window == focused) focus = item;
        if (item.kind == Kind::Found) seen.push_back({item.id, SendMessageW(item.window, LB_GETTOPINDEX, 0, 0), SendMessageW(item.window, LB_GETCURSEL, 0, 0)});
        if (isField(item) && (item.kind == Kind::Secret || textOf(item.window) != item.value)) typed.push_back({item.kind, item.id, textOf(item.window), item.value});
    }
    if (isField(focus)) SendMessageW(focused, EM_GETSEL, reinterpret_cast<WPARAM>(&from), reinterpret_cast<LPARAM>(&to));
    g->ours = true;
    g->userKeyFocus = false;
    SendMessageW(g->page, WM_SETREDRAW, FALSE, 0);
    removeControls();
    const int scroll = g->scroll;
    g->pages.swap(pages);
    createControls();
    for (Item& item : g->items()) {
        for (const Typed& old : typed) {
            if (old.kind != item.kind || old.id != item.id || (item.kind == Kind::Secret && !item.on && old.text == old.told)) continue;
            if (item.kind == Kind::Secret) item.value = old.told;
            setField(item, old.text);
        }
    }
    for (size_t i = 0; i < g->items().size(); ++i) {
        const Item& list = g->items()[i];
        if (list.kind != Kind::Found) continue;
        searchAgain(i - 1);
        for (const Seen& old : seen) {
            if (old.id != list.id) continue;
            SendMessageW(list.window, LB_SETCURSEL, static_cast<WPARAM>(old.at), 0);
            SendMessageW(list.window, LB_SETTOPINDEX, static_cast<WPARAM>(old.top), 0);
        }
    }
    scrollTo(scroll);
    const std::vector<Item>& before = pages[g->shown].items;
    markArrivals(before, scroll, isButton(focus) ? focus.id : L"");
    if (focus.window) {
        const HWND next = successor(focus, before);
        SetFocus(next);
        if (const Item* item = itemOf(next); item && isField(*item) && isSame(*item, focus)) SendMessageW(next, EM_SETSEL, from, to);
    }
    SendMessageW(g->page, WM_SETREDRAW, TRUE, 0);
    RedrawWindow(g->page, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW);
    g->ours = false;
    announce(pages[g->shown].items);
}

// To one control of the page that is shown, near the top of the window: what it is about comes with it.
void goTo(const std::wstring& id) {
    for (const Item& item : g->items()) {
        if (!item.window || item.id != id) continue;
        scrollTo(item.at.top - s(3 * kSide));
        g->focused = item.window; // for when the window comes to the front
        SetFocus(item.window);
        return;
    }
}

void updateSetupProgress(bool announceChange) {
    if (!g->setupMode) return;
    if (!g->setupProgress) {
        g->setupProgress = make(L"STATIC", g->setup().progressLabel, SS_LEFT | SS_NOPREFIX | WS_VISIBLE, g->main, controlProc);
        if (g->names) {
            VARIANT polite;
            polite.vt = VT_I4;
            polite.lVal = Polite;
            g->names->SetHwndProp(g->setupProgress, static_cast<DWORD>(OBJID_CLIENT), CHILDID_SELF, LiveSetting_Property_GUID, polite);
        }
    }
    const std::wstring before = textOf(g->setupProgress);
    setText(g->setupProgress, g->setup().progressLabel);
    InvalidateRect(g->setupProgress, nullptr, FALSE);
    if (announceChange && before != g->setup().progressLabel) {
        NotifyWinEvent(EVENT_OBJECT_LIVEREGIONCHANGED, g->setupProgress, OBJID_CLIENT, CHILDID_SELF);
    }
}

void syncMode(bool nextSetup, std::vector<Page>& pages) {
    const bool modeChanged = nextSetup != g->setupMode;
    const bool firstLoad = g->pages.empty();
    if (!modeChanged && !firstLoad) return;

    g->ours = true;
    g->userKeyFocus = false;
    removeControls();
    g->setupMode = nextSetup;
    g->shown = 0;
    g->scroll = 0;

    if (nextSetup) {
        for (HWND tab : g->tabs) {
            ShowWindow(tab, SW_HIDE);
            SetWindowLongPtrW(tab, GWL_STYLE, GetWindowLongPtrW(tab, GWL_STYLE) & ~WS_TABSTOP);
        }
        g->pages.swap(pages);
        updateSetupProgress(false);
        SetWindowPos(g->page, HWND_TOP, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE); // Tab visits page controls before footer buttons
        SetWindowTextW(g->page, g->pages[0].title.c_str());
        createControls();
        if (firstLoad) {
            // Size new setup window to the Mac's 864x554 proportions, keeping its center on the monitor.
            RECT current{};
            GetWindowRect(g->main, &current);
            const DWORD style = static_cast<DWORD>(GetWindowLongPtrW(g->main, GWL_STYLE));
            const DWORD extra = static_cast<DWORD>(GetWindowLongPtrW(g->main, GWL_EXSTYLE));
            RECT wanted{0, 0, s(settings_setup::kSetupWidth), s(settings_setup::kSetupHeight)};
            AdjustWindowRectExForDpi(&wanted, style, FALSE, extra, g->dpi);
            const int w = wanted.right - wanted.left, h = wanted.bottom - wanted.top;
            const int cx = (current.left + current.right) / 2, cy = (current.top + current.bottom) / 2;
            const bool hidden = current.left <= -8000;
            SetWindowPos(g->main, nullptr, hidden ? -9000 : cx - w / 2, hidden ? -9000 : cy - h / 2, w, h, SWP_NOZORDER | SWP_NOACTIVATE);
            place();
        }
    } else {
        if (g->setupProgress) {
            static const GUID said[] = {LiveSetting_Property_GUID};
            if (g->names) g->names->ClearHwndProps(g->setupProgress, static_cast<DWORD>(OBJID_CLIENT), CHILDID_SELF, said, 1);
            DestroyWindow(std::exchange(g->setupProgress, nullptr));
        }
        for (HWND tab : g->tabs) DestroyWindow(tab);
        g->tabs.clear();
        g->pages.swap(pages);
        for (const Page& page : g->pages) {
            g->tabs.push_back(make(L"BUTTON", page.title, WS_VISIBLE | BS_AUTORADIOBUTTON | (g->tabs.empty() ? WS_TABSTOP | WS_GROUP : 0), g->main, controlProc, true));
            dress(g->tabs.back());
        }
        SetWindowPos(g->page, HWND_BOTTOM, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        placeTabs();
        show(0);
    }
    g->ours = false;
    RedrawWindow(g->main, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW);
}

void receive(const std::string& description, const std::wstring& section) {
    g->waiting.clear(); // this one is newer
    const std::vector<Fields> lines = linesOf(description);
    std::vector<Page> pages = pagesOf(lines);
    if (pages.empty()) return;
    const Fields window = lines[0][0] == L"window" ? lines[0] : Fields(); // its title, and where to go
    if (window.size() > 1) setText(g->main, window[1]);
    const bool nextSetup = pages[0].setup.active;
    if (g->pages.empty() || nextSetup != g->setupMode) {
        syncMode(nextSetup, pages);
    } else if (nextSetup) {
        const bool sameStep = g->pages[0].setup.step == pages[0].setup.step && g->pages[0].setup.storyWidth == pages[0].setup.storyWidth;
        if (sameStep && sameControls(g->items(), pages[0].items)) {
            g->ours = true;
            g->pages[0].setup = pages[0].setup;
            refresh(g->items(), pages[0].items);
            pages[0].items = std::move(g->items());
            g->pages.swap(pages);
            updateSetupProgress(true);
            g->ours = false;
        } else {
            if (!sameStep) g->scroll = 0;
            rebuild(pages);
            SetWindowTextW(g->page, g->pages[0].title.c_str());
            updateSetupProgress(true);
            if (!sameStep) {
                if (HWND first = fallbackFocus()) SetFocus(first);
            }
        }
    } else if (pages.size() != g->pages.size()) {
        // The settings as a whole, or the one page of "Report a problem" over them: another bar, and the page of the same name.
        const std::wstring before = g->shown < g->pages.size() ? g->pages[g->shown].id : std::wstring();
        const HWND focused = GetFocus();
        const bool hadFocus = focused && (focused == g->main || IsChild(g->main, focused));
        size_t wanted = 0;
        for (size_t i = 0; i < pages.size(); ++i)
            if (pages[i].id == section || (section.empty() && pages[i].id == before)) { wanted = i; break; }
        commitAll();
        g->ours = true;
        removeControls();
        g->pages.swap(pages);
        g->shown = wanted;
        for (HWND tab : g->tabs) DestroyWindow(tab);
        g->tabs.clear();
        for (const Page& page : g->pages) {
            g->tabs.push_back(make(L"BUTTON", page.title, WS_VISIBLE | BS_AUTORADIOBUTTON | (g->tabs.empty() ? WS_TABSTOP | WS_GROUP : 0), g->main, controlProc, true));
            dress(g->tabs.back());
        }
        SetWindowPos(g->page, HWND_BOTTOM, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
        placeTabs();
        show(wanted);
        if (hadFocus && wanted < g->tabs.size()) SetFocus(g->tabs[wanted]);
        RedrawWindow(g->main, nullptr, nullptr, RDW_INVALIDATE | RDW_ALLCHILDREN | RDW_UPDATENOW);
    } else if (sameControls(g->items(), pages[g->shown].items)) {
        g->ours = true;
        refresh(g->items(), pages[g->shown].items);
        pages[g->shown].items = std::move(g->items());
        g->pages.swap(pages);
        g->ours = false;
    } else {
        rebuild(pages);
    }
    if (!g->setupMode) {
        for (size_t i = 0; i < g->pages.size(); ++i) if (g->pages[i].id == section && i != g->shown) { show(i); break; }
    }
    if (window.size() > 2 && !window[2].empty()) goTo(window[2]);
}

// ---------------------------------------------------------------------------
// What the person does
// ---------------------------------------------------------------------------

void pick(Item& item) {
    const auto at = static_cast<size_t>(SendMessageW(item.window, CB_GETCURSEL, 0, 0));
    if (at >= item.choices.size() || item.choices[at].first == item.value) return;
    item.value = item.choices[at].first;
    InvalidateRect(item.window, nullptr, FALSE);
    tell(item.id, item.value);
}

void heard(HWND control, UINT code) {
    Item* item = itemOf(control);
    if (!item) return;
    if (code == EN_CHANGE && isField(*item) && item->empty != !GetWindowTextLengthW(control)) { // also when it is us who change it
        item->empty = !item->empty;
        InvalidateRect(control, nullptr, TRUE);
    }
    if (code == EN_CHANGE && isTall(item->kind)) fitBar(control);
    if (g->ours) return;
    switch (item->kind) {
    case Kind::Switch:
        if (code != BN_CLICKED) return;
        item->on = SendMessageW(control, BM_GETCHECK, 0, 0) == BST_CHECKED;
        InvalidateRect(control, nullptr, FALSE);
        tell(item->id, item->on ? L"1" : L"0");
        return;
    case Kind::Option:
        if (code != BN_CLICKED || item->on) return;
        for (Item& other : g->items()) {
            if (other.kind != Kind::Option || other.id != item->id) continue;
            other.on = &other == item;
            InvalidateRect(other.window, nullptr, FALSE);
        }
        tell(item->id, item->value);
        return;
    case Kind::Button: if (code == BN_CLICKED) tell(item->id); return;
    case Kind::Recorder:
        if (code != BN_CLICKED) return;
        if (g->recorder) return stopRecording();
        SetFocus(control);
        g->recorder = control;
        g->held = (GetKeyState(VK_MENU) < 0 ? MOD_ALT : 0) | (GetKeyState(VK_CONTROL) < 0 ? MOD_CONTROL : 0) | (GetKeyState(VK_SHIFT) < 0 ? MOD_SHIFT : 0);
        g->physicalHeld = g->physicalPressed = 0;
        g->ordinaryKeySeen = false;
        for (const UINT vk : {VK_LCONTROL, VK_RCONTROL, VK_LMENU, VK_RMENU, VK_LSHIFT, VK_RSHIFT, VK_LWIN, VK_RWIN}) {
            if (GetAsyncKeyState(static_cast<int>(vk)) < 0) {
                const UINT bit = physicalModifierVk(vk);
                g->physicalHeld |= bit;
                g->physicalPressed |= bit;
            }
        }
        setText(control, item->value);
        tell(item->id);
        return;
    case Kind::List:
        if (code == CBN_SELENDCANCEL) choose(*item); // Esc, or a click elsewhere
        if (code == CBN_CLOSEUP || (code == CBN_SELCHANGE && !SendMessageW(control, CB_GETDROPPEDSTATE, 0, 0))) pick(*item);
        if (code == CBN_CLOSEUP) resume();
        return;
    case Kind::Text: case Kind::Secret: case Kind::Paragraph: if (code == EN_KILLFOCUS) commit(*item); return;
    case Kind::Search: if (code == EN_CHANGE) searchAgain(static_cast<size_t>(item - g->items().data())); return;
    case Kind::Found: if (code == LBN_DBLCLK) chooseFound(*item); return; // from a screen reader: a click of the mouse chose already
    default: return;
    }
}

// Enter: the button that has the focus. In a field, after what was typed, the main button of its row, or else of the page.
void enter() {
    const HWND focus = GetFocus();
    Item* item = itemOf(focus);
    if (!item) return;
    if (isButton(*item)) { SendMessageW(focus, BM_CLICK, 0, 0); return; }
    if (item->kind == Kind::Search || item->kind == Kind::Found) return chooseFound(item->kind == Kind::Found ? *item : item[1]);
    if (!isField(*item)) return;
    commit(*item);
    const Item* main = nullptr;
    for (const Item& button : g->items()) {
        if (button.kind != Kind::Button || button.look != L"main") continue;
        if (!main || (button.help == item->text && main->help != item->text)) main = &button;
    }
    if (main && main->enabled) tell(main->id);
}

// The second click of two, or one that was already on its way, is for what was at that place: "Remover" once came where "Cancelar" had been.
// And Enter, still held down, was for the button before. A screen reader says which control it wants, and is always heard.
bool isLate(const MSG& message) {
    const Item* item = itemOf(message.hwnd);
    if (!item || item->kind == Kind::Paragraph) return false;
    if (message.message == WM_KEYDOWN) return message.wParam == VK_RETURN && message.lParam & (1 << 30);
    if (message.message != WM_LBUTTONDOWN && message.message != WM_LBUTTONDBLCLK) return false;
    return !isField(*item) && item->since && GetTickCount64() - item->since < GetDoubleClickTime();
}

// Esc: gives up a search, and nothing else. The window would close with what was typed.
void escape() {
    const Item* item = itemOf(GetFocus());
    if (item && (item->kind == Kind::Search || item->kind == Kind::Found)) tell(item->id + L".close");
}

void wheel(WPARAM w) {
    UINT lines = 3;
    SystemParametersInfoW(SPI_GETWHEELSCROLLLINES, 0, &lines, 0);
    RECT c;
    GetClientRect(g->page, &c);
    const int step = lines == WHEEL_PAGESCROLL ? static_cast<int>(c.bottom) : static_cast<int>(lines) * s(20);
    scrollTo(g->scroll - MulDiv(GET_WHEEL_DELTA_WPARAM(w), step, WHEEL_DELTA));
}

// One line of a list that is searched: the chosen one has a mark, and where Enter chooses, another color.
void drawFound(const Item& list, const DRAWITEMSTRUCT& draw) {
    const Theme& t = g->theme;
    FillRect(draw.hDC, &draw.rcItem, g->fieldBrush);
    if (draw.itemID >= list.found.size()) return;
    const auto& choice = list.choices[list.found[draw.itemID]];
    const bool chosen = choice.first == list.value;
    if (draw.itemState & ODS_SELECTED) {
        Graphics canvas(draw.hDC);
        smooth(canvas);
        const bool here = draw.itemState & ODS_FOCUS && !(draw.itemState & ODS_NOFOCUSRECT);
        box(canvas, inset(draw.rcItem, s(1)), 4, t.chosen, here ? t.accent : Color(0, 0, 0, 0), 2);
    }
    RECT words = draw.rcItem;
    words.left += s(9);
    words.right -= s(34);
    write(draw.hDC, choice.second, words, chosen ? Strong : Body, t.text, DT_SINGLELINE | DT_VCENTER | DT_PATH_ELLIPSIS);
    if (chosen) write(draw.hDC, L"\uE73E", {words.right, draw.rcItem.top, draw.rcItem.right - s(6), draw.rcItem.bottom}, Icon, t.accent, kCentered);
}

void drawChoice(const DRAWITEMSTRUCT& draw) {
    const Item* item = itemOf(draw.hwndItem);
    if (item && item->kind == Kind::Found) return drawFound(*item, draw);
    if (!item || draw.itemState & ODS_COMBOBOXEDIT || draw.itemID >= item->choices.size()) {
        InvalidateRect(draw.hwndItem, nullptr, FALSE); // the closed list is ours to draw
        return;
    }
    const Theme& t = g->theme;
    FillRect(draw.hDC, &draw.rcItem, g->fieldBrush);
    if (draw.itemState & ODS_SELECTED) {
        Graphics canvas(draw.hDC);
        smooth(canvas);
        box(canvas, inset(draw.rcItem, s(2)), 4, t.chosen);
    }
    RECT words = draw.rcItem;
    words.left += s(11);
    write(draw.hDC, item->choices[draw.itemID].second, words, Body, t.text);
}

LRESULT CALLBACK pageProc(HWND window, UINT message, WPARAM w, LPARAM l) {
    if (!g) return DefWindowProcW(window, message, w, l);
    switch (message) {
    case WM_PAINT: case WM_PRINTCLIENT:
        paint(window, message == WM_PAINT ? nullptr : reinterpret_cast<HDC>(w), [](HDC dc, const RECT&) { drawPage(dc, 0, g->scroll); });
        return 0;
    case WM_ERASEBKGND: return 1;
    case WM_SIZE: if (!g->ours && !g->pages.empty()) { g->ours = true; place(); g->ours = false; } return 0;
    case WM_COMMAND: heard(reinterpret_cast<HWND>(l), HIWORD(w)); return 0;
    case WM_CTLCOLOREDIT: case WM_CTLCOLORLISTBOX:
        SetTextColor(reinterpret_cast<HDC>(w), g->theme.text.ToCOLORREF());
        SetBkColor(reinterpret_cast<HDC>(w), g->theme.field.ToCOLORREF());
        return reinterpret_cast<LRESULT>(g->fieldBrush);
    case WM_CTLCOLORSTATIC: // text that is only to read: the words of the page are drawn by us and do not ask
        SetTextColor(reinterpret_cast<HDC>(w), g->theme.text.ToCOLORREF());
        SetBkColor(reinterpret_cast<HDC>(w), g->theme.key.ToCOLORREF());
        return reinterpret_cast<LRESULT>(g->keyBrush);
    case WM_MEASUREITEM: reinterpret_cast<MEASUREITEMSTRUCT*>(l)->itemHeight = static_cast<UINT>(s(32)); return TRUE;
    case WM_DRAWITEM: drawChoice(*reinterpret_cast<DRAWITEMSTRUCT*>(l)); return TRUE;
    case WM_MOUSEWHEEL: wheel(w); return 0;
    case WM_NCHITTEST: { // over the bar we draw, the mouse is over the system's
        RECT r;
        POINT at{GET_X_LPARAM(l), GET_Y_LPARAM(l)};
        ScreenToClient(window, &at);
        GetClientRect(window, &r);
        if (at.x >= r.right - s(kBar) && at.x < r.right && g->height > r.bottom) return HTVSCROLL;
        return DefWindowProcW(window, message, w, l);
    }
    case WM_VSCROLL: {
        SCROLLINFO info{sizeof(info), SIF_ALL};
        GetScrollInfo(window, SB_VERT, &info);
        const int page = static_cast<int>(info.nPage);
        switch (LOWORD(w)) {
        case SB_LINEUP: scrollTo(g->scroll - s(40)); break;
        case SB_LINEDOWN: scrollTo(g->scroll + s(40)); break;
        case SB_PAGEUP: scrollTo(g->scroll - page); break;
        case SB_PAGEDOWN: scrollTo(g->scroll + page); break;
        case SB_THUMBTRACK: case SB_THUMBPOSITION: scrollTo(info.nTrackPos); break;
        default: break;
        }
        return 0;
    }
    default: return DefWindowProcW(window, message, w, l);
    }
}

// ---------------------------------------------------------------------------
// The window's life
// ---------------------------------------------------------------------------

void freeLook() {
    for (HFONT& font : g->fonts) { if (font) DeleteObject(font); font = nullptr; }
    for (HBRUSH* brush : {&g->fieldBrush, &g->keyBrush}) { if (*brush) DeleteObject(*brush); *brush = nullptr; }
}

// Fonts, colors and the window's frame, for the scale and the theme of now.
void look() {
    HFONT before[Faces];
    std::copy(std::begin(g->fonts), std::end(g->fonts), before);
    for (int i = 0; i < Faces; ++i) {
        const Gdiplus::FontFamily there(kFaces[i].name);
        g->fonts[i] = CreateFontW(-s(kFaces[i].size), 0, 0, 0, kFaces[i].weight, 0, 0, 0, DEFAULT_CHARSET, OUT_DEFAULT_PRECIS,
                                  CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY, DEFAULT_PITCH, there.IsAvailable() ? kFaces[i].name : kFaces[i].older);
    }
    g->theme = themeNow(liquid::windowsIsLight());
    for (HBRUSH brush : {g->fieldBrush, g->keyBrush}) if (brush) DeleteObject(brush);
    g->fieldBrush = CreateSolidBrush(g->theme.field.ToCOLORREF());
    g->keyBrush = CreateSolidBrush(g->theme.key.ToCOLORREF());

    const BOOL dark = !g->theme.light;
    const COLORREF caption = g->theme.window.ToCOLORREF(), text = g->theme.text2.ToCOLORREF();
    DwmSetWindowAttribute(g->main, 20 /*DWMWA_USE_IMMERSIVE_DARK_MODE*/, &dark, sizeof(dark));
    DwmSetWindowAttribute(g->main, 35 /*DWMWA_CAPTION_COLOR*/, &caption, sizeof(caption));
    DwmSetWindowAttribute(g->main, 36 /*DWMWA_TEXT_COLOR*/, &text, sizeof(text));

    for (HWND tab : g->tabs) dress(tab);
    if (!g->pages.empty()) {
        g->ours = true;
        for (const Item& item : g->items()) if (item.window) dress(item.window, item.kind);
        placeTabs();
        place();
        g->ours = false;
        RedrawWindow(g->main, nullptr, nullptr, RDW_INVALIDATE | RDW_ERASE | RDW_FRAME | RDW_ALLCHILDREN);
    }
    for (HFONT font : before) if (font) DeleteObject(font);
}

LRESULT CALLBACK mainProc(HWND window, UINT message, WPARAM w, LPARAM l) {
    if (!g || g->main != window) return DefWindowProcW(window, message, w, l);
    switch (message) {
    case WM_PAINT: case WM_PRINTCLIENT:
        paint(window, message == WM_PAINT ? nullptr : reinterpret_cast<HDC>(w), [](HDC dc, const RECT&) { drawBar(dc, 0, 0); });
        return 0;
    case WM_ERASEBKGND: return 1;
    case WM_SIZE: if (w != SIZE_MINIMIZED && (!g->tabs.empty() || g->setupMode)) placeTabs(); return 0;
    case WM_GETMINMAXINFO: {
        RECT least{0, 0, s(kMinWidth), s(kMinHeight)};
        AdjustWindowRectExForDpi(&least, WS_OVERLAPPEDWINDOW, FALSE, 0, g->dpi);
        reinterpret_cast<MINMAXINFO*>(l)->ptMinTrackSize = {least.right - least.left, least.bottom - least.top};
        return 0;
    }
    case WM_COMMAND: {
        if (LOWORD(w) == IDOK && !l) { enter(); return 0; }
        if (LOWORD(w) == IDCANCEL && !l) { escape(); return 0; }
        if (l) {
            if (Item* item = itemOf(reinterpret_cast<HWND>(l)); item && item->footer) {
                heard(reinterpret_cast<HWND>(l), HIWORD(w));
                return 0;
            }
        }
        const auto tab = std::find(g->tabs.begin(), g->tabs.end(), reinterpret_cast<HWND>(l));
        const auto at = static_cast<size_t>(tab - g->tabs.begin());
        if (l && tab != g->tabs.end() && HIWORD(w) == BN_CLICKED && at != g->shown && !g->ours) {
            bool hadLevel = false;
            for (const Item& item : g->items()) if (item.kind == Kind::Level) { hadLevel = true; break; }
            show(at);
            for (HWND each : g->tabs) InvalidateRect(each, nullptr, FALSE);
            if (hadLevel) tell(L"window.section", g->pages[at].id);
        }
        return 0;
    }
    case WM_MOUSEWHEEL: wheel(w); return 0;
    case WM_ACTIVATE:
        if (LOWORD(w) == WA_INACTIVE) { if (GetFocus()) g->focused = GetFocus(); }
        else tell(L"window.activated");
        break;
    case WM_SETFOCUS:
        SetFocus(IsChild(window, g->focused) && IsWindowEnabled(g->focused) ? g->focused : fallbackFocus());
        return 0;
    case WM_SETTINGCHANGE: case WM_SYSCOLORCHANGE: case WM_THEMECHANGED:
        look();
        return 0;
    case WM_DPICHANGED: {
        g->dpi = HIWORD(w);
        const RECT& there = *reinterpret_cast<RECT*>(l);
        SetWindowPos(window, nullptr, there.left, there.top, there.right - there.left, there.bottom - there.top, SWP_NOZORDER | SWP_NOACTIVATE);
        look();
        return 0;
    }
    case WM_APP: update(std::exchange(g->waiting, {})); return 0;
    case kLevel:
        for (Item& item : g->items()) {
            if (item.kind != Kind::Level || item.width == static_cast<int>(w)) continue;
            item.width = static_cast<int>(w);
            RECT bar = item.at;
            OffsetRect(&bar, 0, -g->scroll);
            InvalidateRect(g->page, &bar, FALSE);
        }
        return 0;
    case kHeld: {
        POINT pt;
        const HWND under = GetCursorPos(&pt) ? WindowFromPoint(pt) : nullptr;
        if (under && (under == window || IsChild(window, under))) return 1;
        const Item* item = g->userKeyFocus ? itemOf(GetFocus()) : nullptr;
        return item && isButton(*item) ? 1 : 0;
    }
    case WM_CLOSE: close(); return 0;
    case WM_DESTROY:
        levels = nullptr;
        g->ours = true;
        if (g->setupProgress) {
            static const GUID said[] = {LiveSetting_Property_GUID};
            if (g->names) g->names->ClearHwndProps(g->setupProgress, static_cast<DWORD>(OBJID_CLIENT), CHILDID_SELF, said, 1);
            g->setupProgress = nullptr;
        }
        removeControls();
        tell(L"window.closed");
        return 0;
    case WM_NCDESTROY:
        freeLook();
        if (g->names) g->names->Release();
        delete g;
        g = nullptr;
        CoUninitialize();
        return 0;
    default: break;
    }
    return DefWindowProcW(window, message, w, l);
}

void createWindow(bool hidden, HICON icon) {
    static const bool registered = [] {
        WNDCLASSW kind{};
        kind.hInstance = GetModuleHandleW(nullptr);
        kind.hCursor = LoadCursorW(nullptr, reinterpret_cast<LPCWSTR>(IDC_ARROW));
        kind.lpfnWndProc = mainProc;
        kind.lpszClassName = L"VersaillesSettingsWindow";
        RegisterClassW(&kind);
        kind.lpfnWndProc = pageProc;
        kind.lpszClassName = L"VersaillesSettingsPage";
        return RegisterClassW(&kind) != 0;
    }();
    if (!registered) return;
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    g = new Window();
    CoCreateInstance(CLSID_AccPropServices, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&g->names));

    POINT cursor;
    GetCursorPos(&cursor);
    MONITORINFO monitor{sizeof(monitor)};
    GetMonitorInfoW(MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST), &monitor);
    const RECT& work = monitor.rcWork;
    const DWORD style = (hidden ? WS_POPUP : WS_OVERLAPPEDWINDOW) | WS_CLIPCHILDREN;
    const DWORD extra = hidden ? WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW : WS_EX_APPWINDOW;
    g->main = CreateWindowExW(extra, L"VersaillesSettingsWindow", L"", style, hidden ? -9000 : work.left, hidden ? -9000 : work.top, 8, 8,
                              nullptr, nullptr, GetModuleHandleW(nullptr), nullptr);
    for (const WPARAM size : {ICON_SMALL, ICON_BIG}) SendMessageW(g->main, WM_SETICON, size, reinterpret_cast<LPARAM>(icon));
    g->page = CreateWindowExW(WS_EX_CONTROLPARENT, L"VersaillesSettingsPage", L"", WS_CHILD | WS_VISIBLE | WS_CLIPCHILDREN | WS_VSCROLL,
                              0, 0, 8, 8, g->main, nullptr, GetModuleHandleW(nullptr), nullptr);
    if (const UINT dpi = GetDpiForWindow(g->main)) g->dpi = dpi;
    levels = g->main;
    look();
    RECT size{0, 0, s(kWidth), s(kHeight - 34)};
    AdjustWindowRectExForDpi(&size, style, FALSE, extra, g->dpi);
    const int wide = (std::min)(size.right - size.left, work.right - work.left), high = (std::min)(size.bottom - size.top, work.bottom - work.top);
    SetWindowPos(g->main, nullptr, hidden ? -9000 : work.left + (work.right - work.left - wide) / 2,
                 hidden ? -9000 : work.top + (work.bottom - work.top - high) / 2, wide, high, SWP_NOZORDER | SWP_NOACTIVATE);
    SendMessageW(g->main, WM_CHANGEUISTATE, MAKEWPARAM(UIS_INITIALIZE, 0), 0);
}

} // namespace

void open(const std::string& description, const std::string& section, bool hidden, HICON icon, Changed changed) {
    if (!g) createWindow(hidden, icon);
    if (!g) return;
    g->changed = std::move(changed);
    receive(description, wideFromUtf8(section));
    if (hidden) ShowWindow(g->main, SW_SHOWNOACTIVATE);
    else {
        // For the first window of a program, Windows does what its shortcut or launcher asked, minimized or hidden, instead of
        // what the call says. That was for the start; whoever asks for Settings wants to see it.
        ShowWindow(g->main, SW_SHOW);
        ui::activate(g->main);
    }
}

void update(const std::string& description) {
    if (!g || description.empty()) return;
    // Until a click ends, or a list closes, the control has to be the same one, or what is being done with it is lost.
    const HWND held = GetCapture();
    const auto isOpen = [](const Item& item) { return item.kind == Kind::List && SendMessageW(item.window, CB_GETDROPPEDSTATE, 0, 0); };
    if ((held && (IsChild(g->page, held) || itemOf(held))) || std::any_of(g->items().begin(), g->items().end(), isOpen)) g->waiting = description;
    else receive(description, L"");
}

void close() {
    if (!g) return;
    commitAll();
    DestroyWindow(g->main);
}

bool dialogMessage(MSG* message) {
    if (!g) return false;
    if (message->message == WM_KEYDOWN && (message->hwnd == g->main || IsChild(g->main, message->hwnd))
        && (message->wParam == VK_TAB || message->wParam == VK_LEFT || message->wParam == VK_RIGHT || message->wParam == VK_UP || message->wParam == VK_DOWN)) {
        g->userKeyFocus = true;
    }
    return isLate(*message) || IsDialogMessageW(g->main, message);
}

bool tookHotkey(UINT modifiers, UINT key) {
    if (!g || !g->recorder) return false;
    recorded(modifiers, key);
    return true;
}

} // namespace settings

extern "C" void versailles_win_settings_level(int32_t percent) {
    if (const HWND window = settings::levels) PostMessageW(window, settings::kLevel, static_cast<WPARAM>((std::min)(100, (std::max)(0, static_cast<int>(percent)))), 0);
}

extern "C" int32_t versailles_win_screen_reader_active(void) {
    BOOL active = FALSE;
    return SystemParametersInfoW(SPI_GETSCREENREADER, 0, &active, 0) && active ? 1 : 0;
}

extern "C" int32_t versailles_win_settings_held_by_person(void) {
    const HWND window = settings::levels;
    DWORD_PTR held = 0;
    return window && SendMessageTimeoutW(window, settings::kHeld, 0, 0, SMTO_ABORTIFHUNG | SMTO_NORMAL, 250, &held) && held ? 1 : 0;
}

extern "C" char* versailles_win_save_file(const char* default_name, const char* filter_name, const char* filter_spec, const char* default_ext) {
    const HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    const bool ownsCom = SUCCEEDED(com);
    char* result = nullptr;
    IFileSaveDialog* dialog = nullptr;
    if (SUCCEEDED(CoCreateInstance(CLSID_FileSaveDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dialog))) && dialog) {
        const std::wstring wName = wideFromUtf8(default_name ? default_name : "");
        const std::wstring wFilterName = wideFromUtf8(filter_name ? filter_name : "All files");
        const std::wstring wFilterSpec = wideFromUtf8(filter_spec ? filter_spec : "*.*");
        const std::wstring wExt = wideFromUtf8(default_ext ? default_ext : "");
        COMDLG_FILTERSPEC spec[] = {{wFilterName.c_str(), wFilterSpec.c_str()}};
        dialog->SetFileTypes(1, spec);
        if (!wExt.empty()) dialog->SetDefaultExtension(wExt.c_str());
        if (!wName.empty()) dialog->SetFileName(wName.c_str());
        if (SUCCEEDED(dialog->Show(nullptr))) {
            IShellItem* item = nullptr;
            if (SUCCEEDED(dialog->GetResult(&item)) && item) {
                PWSTR path = nullptr;
                if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &path)) && path) {
                    const std::string utf8 = utf8FromWide(path);
                    result = static_cast<char*>(malloc(utf8.size() + 1));
                    if (result) memcpy(result, utf8.c_str(), utf8.size() + 1);
                    CoTaskMemFree(path);
                }
                item->Release();
            }
        }
        dialog->Release();
    }
    if (ownsCom) CoUninitialize();
    return result;
}
