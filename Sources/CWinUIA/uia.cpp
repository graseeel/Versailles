// UI Automation bridge: COM implementation behind the plain C ABI in
// versailles_uia.h. Swift cannot import UIAutomation.h (C++ COM interfaces),
// so every UIA call lives here and Swift sees only JSON and integer codes.

#include "versailles_uia.h"

#include <windows.h>
#include <UIAutomation.h>

#include <cctype>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <climits>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <list>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <utility>
#include <vector>

namespace {

template <typename T>
struct ComPtr {
    T* ptr = nullptr;
    ComPtr() = default;
    explicit ComPtr(T* raw) : ptr(raw) {}
    ComPtr(const ComPtr&) = delete;
    ComPtr& operator=(const ComPtr&) = delete;
    ComPtr(ComPtr&& other) noexcept : ptr(other.ptr) { other.ptr = nullptr; }
    ComPtr& operator=(ComPtr&& other) noexcept {
        if (this != &other) {
            reset();
            ptr = other.ptr;
            other.ptr = nullptr;
        }
        return *this;
    }
    ~ComPtr() { reset(); }
    void reset() {
        if (ptr) {
            ptr->Release();
            ptr = nullptr;
        }
    }
    T* get() const { return ptr; }
    T** out() {
        reset();
        return &ptr;
    }
    T* operator->() const { return ptr; }
    explicit operator bool() const { return ptr != nullptr; }
};

IUIAutomation* sharedUIA() {
    static ComPtr<IUIAutomation> uia;
    static std::once_flag once;
    std::call_once(once, [] {
        // Swift calls in from any of its threads: all of them are in the multithreaded apartment, which this keeps for as
        // long as the process lives. A thread that is in none reads elements but cannot act on them.
        CO_MTA_USAGE_COOKIE forGood;
        CoIncrementMTAUsage(&forGood);
        IUIAutomation* raw = nullptr;
        if (SUCCEEDED(CoCreateInstance(__uuidof(CUIAutomation8), nullptr, CLSCTX_INPROC_SERVER, IID_IUIAutomation, reinterpret_cast<void**>(&raw)))
            || SUCCEEDED(CoCreateInstance(CLSID_CUIAutomation, nullptr, CLSCTX_INPROC_SERVER, IID_IUIAutomation, reinterpret_cast<void**>(&raw)))) {
            uia.ptr = raw;
            // Windows waits twenty seconds for a program that stopped answering, for each question.
            ComPtr<IUIAutomation2> timed;
            if (SUCCEEDED(raw->QueryInterface(__uuidof(IUIAutomation2), reinterpret_cast<void**>(timed.out()))) && timed) {
                timed->put_ConnectionTimeout(1000);
                timed->put_TransactionTimeout(2000);
            }
            // Two threads that make the first question at the same time: one of them gets an error, and for the walker a null
            // pointer that Windows then follows, which ends the process. These are the first.
            ComPtr<IUIAutomationElement> first;
            raw->GetRootElement(first.out());
            ComPtr<IUIAutomationTreeWalker> walker;
            raw->get_ControlViewWalker(walker.out());
        }
    });
    return uia.get();
}

// Whether `unit` only goes with the one before it: half of a character, an accent apart, a mark of an emoji.
bool continuesLetter(wchar_t unit) {
    return IS_LOW_SURROGATE(unit) || (unit >= 0x0300 && unit <= 0x036F) || (unit >= 0xFE00 && unit <= 0xFE0F) || unit == 0x200D;
}

// `longest`: how much of it is kept, in UTF-16 units, always up to the end of a letter.
std::string utf8FromBSTR(BSTR bstr, int longest = INT_MAX) {
    if (!bstr) return "";
    int length = static_cast<int>(wcslen(bstr));
    if (length > longest) {
        length = longest;
        while (length > 0 && (continuesLetter(bstr[length]) || bstr[length - 1] == 0x200D)) --length;
    }
    if (length == 0) return "";
    const int needed = WideCharToMultiByte(CP_UTF8, 0, bstr, length, nullptr, 0, nullptr, nullptr);
    if (needed <= 0) return "";
    std::string out(static_cast<size_t>(needed), '\0');
    WideCharToMultiByte(CP_UTF8, 0, bstr, length, out.data(), needed, nullptr, nullptr);
    return out;
}

BSTR bstrFromUtf8(const char* text) {
    if (!text) return SysAllocString(L"");
    int needed = MultiByteToWideChar(CP_UTF8, 0, text, -1, nullptr, 0);
    if (needed <= 0) return SysAllocString(L"");
    std::wstring wide(static_cast<size_t>(needed - 1), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, text, -1, wide.data(), needed);
    return SysAllocStringLen(wide.data(), static_cast<UINT>(wide.size()));
}

std::string jsonEscape(const std::string& input) {
    std::string out;
    out.reserve(input.size() + 2);
    for (unsigned char c : input) {
        switch (c) {
            case '"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buffer[8];
                    snprintf(buffer, sizeof(buffer), "\\u%04x", c);
                    out += buffer;
                } else {
                    out += static_cast<char>(c);
                }
        }
    }
    return out;
}

std::string runtimeIdString(IUIAutomationElement* element, bool cached = false) {
    // RuntimeId has no Current* getter on IUIAutomationElement; read it as a property.
    VARIANT value;
    VariantInit(&value);
    const HRESULT read = cached ? element->GetCachedPropertyValue(UIA_RuntimeIdPropertyId, &value)
                                : element->GetCurrentPropertyValue(UIA_RuntimeIdPropertyId, &value);
    if (FAILED(read) || value.vt != (VT_ARRAY | VT_I4) || !value.parray) {
        VariantClear(&value);
        return "";
    }
    SAFEARRAY* array = value.parray;
    value.parray = nullptr;
    VariantClear(&value);
    // The identifier comes from another program: one dimension, a sane count, read from the first element.
    long lower = 0;
    long upper = -1;
    std::string out;
    if (SafeArrayGetDim(array) == 1 && SUCCEEDED(SafeArrayGetLBound(array, 1, &lower))
        && SUCCEEDED(SafeArrayGetUBound(array, 1, &upper)) && upper >= lower && upper - lower < 4096) {
        LONG* data = nullptr;
        if (SUCCEEDED(SafeArrayAccessData(array, reinterpret_cast<void**>(&data))) && data) {
            for (long i = 0; i <= upper - lower; ++i) {
                if (!out.empty()) out += ",";
                out += std::to_string(data[i]);
            }
            SafeArrayUnaccessData(array);
        }
    }
    SafeArrayDestroy(array);
    return out;
}

// The rows of the lists, menus and bars of older programs have no runtime id. What has none is known by its place among
// what holds it: "<id of the holder>/<place>".
//
// A Windows Forms program tells its rows one after the other from a single cursor, which every reader moves: two readings at
// the same time each get some of the rows. So in this process only one goes at a time, and what starts at the desktop goes
// through every window.
std::recursive_mutex& rowsCursor() {
    static std::recursive_mutex mutex;
    return mutex;
}

std::unique_lock<std::recursive_mutex> rowsTurn(IUIAutomationElement* window) {
    BSTR framework = nullptr;
    window->get_CurrentFrameworkId(&framework);
    UIA_HWND handle = nullptr;
    window->get_CurrentNativeWindowHandle(&handle);
    const bool one = (framework && wcscmp(framework, L"WinForm") == 0) || handle == GetDesktopWindow();
    SysFreeString(framework);
    return one ? std::unique_lock<std::recursive_mutex>(rowsCursor()) : std::unique_lock<std::recursive_mutex>();
}

// A browser, and a program made with one, has its page in the tree only some time after it is first asked (0.8 s for a long
// page), and takes it out again when nobody asks for a while. Not waited for, the first reading finds a window with no page,
// and the first picture shows the password fields. When it was asked a short while ago there is nothing to wait for.
//
// False: its page may still come, and what the window shows is not known. The wait is made once, however long the page takes:
// with `isLooked`, who has to know looks once more each time. A program that has gone on for PAGE_PATIENCE_MS with no page
// has none to show: some are made with a browser and never tell of it.
constexpr ULONGLONG PAGE_WAIT_MS = 2000, PAGE_ASKED_MS = 20000, PAGE_PATIENCE_MS = 10000;

struct AskedPage {
    ULONGLONG asked = 0; // last time
    ULONGLONG since = 0; // first time, with no page yet
    bool isHere = false;
    bool isNone = false;
};
std::mutex pagesMutex;
std::unordered_map<DWORD, AskedPage> pages; // by process
ULONGLONG pagePatience = PAGE_PATIENCE_MS;

bool awaitPage(IUIAutomation* uia, IUIAutomationElement* root, HWND window, bool isLooked) {
    DWORD pid = 0;
    const auto look = [](HWND window, LPARAM pid) -> BOOL {
        wchar_t name[20] = L"";
        GetClassNameW(window, name, ARRAYSIZE(name));
        if (!IsWindowVisible(window) || (wcsncmp(name, L"Chrome_WidgetWin_", 17) != 0 && wcscmp(name, L"MozillaWindowClass") != 0)) return TRUE;
        GetWindowThreadProcessId(window, reinterpret_cast<DWORD*>(pid));
        return FALSE;
    };
    if (look(window, reinterpret_cast<LPARAM>(&pid))) EnumChildWindows(window, look, reinterpret_cast<LPARAM>(&pid));
    if (pid == 0) return true;
    const ULONGLONG start = GetTickCount64();
    ULONGLONG wait = PAGE_WAIT_MS;
    {
        std::lock_guard<std::mutex> lock(pagesMutex);
        AskedPage& page = pages[pid];
        if (page.asked != 0 && start - page.asked < PAGE_ASKED_MS) {
            page.asked = start;
            if (page.isHere || !isLooked) return page.isHere || page.isNone;
            wait = 0;
        } else {
            page.isHere = false;
            page.since = start;
        }
    }
    VARIANT document;
    document.vt = VT_I4;
    document.lVal = UIA_DocumentControlTypeId;
    ComPtr<IUIAutomationCondition> isDocument;
    ComPtr<IUIAutomationTreeWalker> walker;
    if (FAILED(uia->CreatePropertyCondition(UIA_ControlTypePropertyId, document, isDocument.out()))
        || FAILED(uia->get_ControlViewWalker(walker.out())) || !walker) return false;
    bool isHere = false;
    while (true) {
        ComPtr<IUIAutomationElement> page, inside;
        isHere = SUCCEEDED(root->FindFirst(TreeScope_Descendants, isDocument.get(), page.out())) && page
            && SUCCEEDED(walker->GetFirstChildElement(page.get(), inside.out())) && inside;
        if (isHere || GetTickCount64() - start >= wait) break;
        Sleep(20);
    }
    std::lock_guard<std::mutex> lock(pagesMutex);
    AskedPage& page = pages[pid];
    page.asked = GetTickCount64();
    // Another window of the same program may have shown its own meanwhile.
    page.isHere = page.isHere || isHere;
    page.isNone = !page.isHere && (page.isNone || page.asked - page.since >= pagePatience);
    return page.isHere || page.isNone;
}

// A window, with the page it shows unless only the window matters. `isKnown`: whether that page came (`awaitPage`).
bool windowElement(IUIAutomation* uia, uintptr_t hwnd, ComPtr<IUIAutomationElement>& root, bool withPage = true, bool* isKnown = nullptr) {
    const HWND window = reinterpret_cast<HWND>(hwnd);
    if (!uia || !window || FAILED(uia->ElementFromHandle(window, root.out())) || !root) return false;
    if (withPage) {
        const bool came = awaitPage(uia, root.get(), window, isKnown != nullptr);
        if (isKnown) *isKnown = came;
    }
    return true;
}

// Whether a window hangs from the desktop. One that Windows ties to another is told among what that one holds, or inside the
// menu that opened it, and would be read twice.
bool isApart(IUIAutomationTreeWalker* walker, IUIAutomationElement* window) {
    ComPtr<IUIAutomationElement> holder;
    UIA_HWND handle = nullptr;
    return SUCCEEDED(walker->GetParentElement(window, holder.out())) && holder
        && SUCCEEDED(holder->get_CurrentNativeWindowHandle(&handle)) && handle == GetDesktopWindow();
}

std::string placeId(const std::string& holder, int place) { return holder.empty() ? "" : holder + "/" + std::to_string(place); }

std::string elementId(IUIAutomationTreeWalker* walker, IUIAutomationElement* element, int depth = 0) {
    std::string id = runtimeIdString(element);
    if (!id.empty() || depth > 8) return id;
    std::lock_guard<std::recursive_mutex> turn(rowsCursor());
    ComPtr<IUIAutomationElement> holder;
    if (FAILED(walker->GetParentElement(element, holder.out())) || !holder) return "";
    const std::string holderId = elementId(walker, holder.get(), depth + 1);
    int place = 0;
    element->AddRef();
    ComPtr<IUIAutomationElement> cursor(element);
    while (!holderId.empty()) {
        ComPtr<IUIAutomationElement> before;
        if (FAILED(walker->GetPreviousSiblingElement(cursor.get(), before.out())) || !before) return placeId(holderId, place);
        // One call to the other program each, 2 ms: past this it is better not known than waited for.
        if (++place > 300) break;
        cursor = std::move(before);
    }
    return "";
}

// Bounded runtime-id -> element handle cache. Snapshots visit hundreds of
// nodes per call; resolveElement would otherwise re-walk the desktop tree
// for every pinned/actioned element. Entries hold their own AddRef and the one
// seen longest ago is evicted once the bound is hit; resolveElement re-verifies the
// runtime id before trusting a hit, so a recycled runtime id can never
// alias a different element.
class ElementHandleCache {
public:
    static constexpr size_t kMaxEntries = 2048;

    void put(const std::string& id, IUIAutomationElement* element) {
        if (id.empty() || !element) return;
        std::lock_guard<std::mutex> lock(mutex_);
        // Seen again: the one a program tells now is the one that answers, and the last to be forgotten.
        if (const auto known = entries_.find(id); known != entries_.end()) {
            element->AddRef();
            known->second.element->Release();
            known->second.element = element;
            order_.splice(order_.end(), order_, known->second.orderIt);
            return;
        }
        if (entries_.size() >= kMaxEntries && !order_.empty()) {
            const std::string& oldest = order_.front();
            auto it = entries_.find(oldest);
            if (it != entries_.end()) {
                it->second.element->Release();
                entries_.erase(it);
            }
            order_.pop_front();
        }
        element->AddRef();
        auto orderIt = order_.insert(order_.end(), id);
        entries_.emplace(id, Entry{element, orderIt});
    }

    // Returns an AddRef'd element (caller owns the reference) or nullptr.
    IUIAutomationElement* get(const std::string& id) {
        std::lock_guard<std::mutex> lock(mutex_);
        auto it = entries_.find(id);
        if (it == entries_.end()) return nullptr;
        it->second.element->AddRef();
        return it->second.element;
    }

    void remove(const std::string& id) {
        std::lock_guard<std::mutex> lock(mutex_);
        auto it = entries_.find(id);
        if (it == entries_.end()) return;
        it->second.element->Release();
        order_.erase(it->second.orderIt);
        entries_.erase(it);
    }

private:
    struct Entry {
        IUIAutomationElement* element;
        std::list<std::string>::iterator orderIt;
    };
    std::mutex mutex_;
    std::unordered_map<std::string, Entry> entries_;
    std::list<std::string> order_;
};

ElementHandleCache& elementHandleCache() {
    static ElementHandleCache cache;
    return cache;
}

// Names must match the SDK constants, not hand-copied numbers: several
// ids sit one slot away from a different control type (50020 is Text,
// 50027 is Thumb, 50033 is Pane), and a shifted table silently feeds the
// gate wrong roles.
std::string controlTypeName(int id) {
    switch (id) {
        case UIA_ButtonControlTypeId: return "Button";
        case UIA_CalendarControlTypeId: return "Calendar";
        case UIA_CheckBoxControlTypeId: return "CheckBox";
        case UIA_ComboBoxControlTypeId: return "ComboBox";
        case UIA_EditControlTypeId: return "Edit";
        case UIA_HyperlinkControlTypeId: return "Hyperlink";
        case UIA_ImageControlTypeId: return "Image";
        case UIA_ListItemControlTypeId: return "ListItem";
        case UIA_ListControlTypeId: return "List";
        case UIA_MenuControlTypeId: return "Menu";
        case UIA_MenuBarControlTypeId: return "MenuBar";
        case UIA_MenuItemControlTypeId: return "MenuItem";
        case UIA_ProgressBarControlTypeId: return "ProgressBar";
        case UIA_RadioButtonControlTypeId: return "RadioButton";
        case UIA_ScrollBarControlTypeId: return "ScrollBar";
        case UIA_SliderControlTypeId: return "Slider";
        case UIA_SpinnerControlTypeId: return "Spinner";
        case UIA_StatusBarControlTypeId: return "StatusBar";
        case UIA_TabControlTypeId: return "Tab";
        case UIA_TabItemControlTypeId: return "TabItem";
        case UIA_TextControlTypeId: return "Text";
        case UIA_ToolBarControlTypeId: return "ToolBar";
        case UIA_ToolTipControlTypeId: return "ToolTip";
        case UIA_TreeControlTypeId: return "Tree";
        case UIA_TreeItemControlTypeId: return "TreeItem";
        case UIA_CustomControlTypeId: return "Custom";
        case UIA_GroupControlTypeId: return "Group";
        case UIA_ThumbControlTypeId: return "Thumb";
        case UIA_DataGridControlTypeId: return "DataGrid";
        case UIA_DataItemControlTypeId: return "DataItem";
        case UIA_DocumentControlTypeId: return "Document";
        case UIA_SplitButtonControlTypeId: return "SplitButton";
        case UIA_WindowControlTypeId: return "Window";
        case UIA_PaneControlTypeId: return "Pane";
        case UIA_HeaderControlTypeId: return "Header";
        case UIA_HeaderItemControlTypeId: return "HeaderItem";
        case UIA_TableControlTypeId: return "Table";
        case UIA_TitleBarControlTypeId: return "TitleBar";
        case UIA_SeparatorControlTypeId: return "Separator";
        default: return "ControlType" + std::to_string(id);
    }
}

struct NodeInfo {
    bool answered = true;
    std::string runtimeId;
    std::string name;
    std::string roleName;
    std::string value;
    std::string className;
    std::string help;
    std::string label;
    std::string description;
    std::string framework;
    std::string automationId;
    std::string aria;
    int toggleState = -1;  // ToggleState, -1 without the pattern
    bool dialog = false;
    bool modal = false;
    bool scrollAvailable = false;
    bool textAvailable = false;
    bool rangeAvailable = false;
    bool hasRange = false;
    double rangeValue = 0, rangeMin = 0, rangeMax = 0;
    int controlType = 0;
    int pid = 0;
    int depth = 0;
    int parentIndex = -1;
    bool hasValue = false;
    bool enabled = true;
    bool focusable = false;
    bool focused = false;
    bool offscreen = false;
    bool password = false;
    bool selected = false;
    bool hasRect = false;
    bool invokeAvailable = false;
    bool toggleAvailable = false;
    bool expandCollapseAvailable = false;
    bool selectionItemAvailable = false;
    bool valueAvailable = false;
    bool readOnly = false;
    bool multiline = false;
    // Someone writes in it, whatever it is called.
    bool takesText = false;
    bool scrollItemAvailable = false;
    RECT rect{};
};

// Whether the program was asked and said something, be it that there is nothing.
bool isAnswered(IUIAutomationElement* element, PROPERTYID id) {
    VARIANT value;
    VariantInit(&value);
    const bool answered = SUCCEEDED(element->GetCachedPropertyValue(id, &value));
    VariantClear(&value);
    return answered;
}

bool cachedString(IUIAutomationElement* element, PROPERTYID id, std::string& out, int longest = INT_MAX) {
    VARIANT value;
    VariantInit(&value);
    HRESULT hr = element->GetCachedPropertyValue(id, &value);
    bool ok = SUCCEEDED(hr) && value.vt == VT_BSTR && value.bstrVal != nullptr;
    if (ok) out = utf8FromBSTR(value.bstrVal, longest);
    VariantClear(&value);
    return ok;
}

bool cachedBool(IUIAutomationElement* element, PROPERTYID id, bool& out) {
    VARIANT value;
    VariantInit(&value);
    HRESULT hr = element->GetCachedPropertyValue(id, &value);
    bool ok = SUCCEEDED(hr) && value.vt == VT_BOOL;
    if (ok) out = value.boolVal != VARIANT_FALSE;
    VariantClear(&value);
    return ok;
}

bool cachedInt(IUIAutomationElement* element, PROPERTYID id, int& out) {
    VARIANT value;
    VariantInit(&value);
    HRESULT hr = element->GetCachedPropertyValue(id, &value);
    bool ok = SUCCEEDED(hr) && value.vt == VT_I4;
    if (ok) out = static_cast<int>(value.lVal);
    VariantClear(&value);
    return ok;
}

bool cachedDouble(IUIAutomationElement* element, PROPERTYID id, double& out) {
    VARIANT value;
    VariantInit(&value);
    bool ok = SUCCEEDED(element->GetCachedPropertyValue(id, &value)) && value.vt == VT_R8 && std::isfinite(value.dblVal);
    if (ok) out = value.dblVal;
    VariantClear(&value);
    return ok;
}

bool cachedRect(IUIAutomationElement* element, RECT& out) {
    // Cached BoundingRectangle arrives as VT_ARRAY|VT_R8 with four doubles:
    // left, top, width, height. readNode falls back to
    // get_CurrentBoundingRectangle when the array is absent.
    VARIANT value;
    VariantInit(&value);
    HRESULT hr = element->GetCachedPropertyValue(UIA_BoundingRectanglePropertyId, &value);
    if (FAILED(hr) || value.vt != (VT_ARRAY | VT_R8) || !value.parray) {
        VariantClear(&value);
        return false;
    }
    SAFEARRAY* array = value.parray;
    value.parray = nullptr;
    VariantClear(&value);
    // The measures come from another program: exactly four, finite, and inside the range a RECT can hold.
    bool ok = false;
    long lower = 0, upper = -1;
    if (SafeArrayGetDim(array) == 1 && SUCCEEDED(SafeArrayGetLBound(array, 1, &lower))
        && SUCCEEDED(SafeArrayGetUBound(array, 1, &upper)) && upper - lower == 3) {
        DOUBLE* data = nullptr;
        if (SUCCEEDED(SafeArrayAccessData(array, reinterpret_cast<void**>(&data))) && data) {
            const double left = data[0], top = data[1], width = data[2], height = data[3];
            const double limit = 1000000.0;
            if (std::isfinite(left) && std::isfinite(top) && std::isfinite(width) && std::isfinite(height)
                && width >= 0 && height >= 0 && std::abs(left) <= limit && std::abs(top) <= limit
                && width <= 2 * limit && height <= 2 * limit) {
                out.left = static_cast<LONG>(std::floor(left));
                out.top = static_cast<LONG>(std::floor(top));
                out.right = static_cast<LONG>(std::floor(left + width));
                out.bottom = static_cast<LONG>(std::floor(top + height));
                ok = true;
            }
            SafeArrayUnaccessData(array);
        }
    }
    SafeArrayDestroy(array);
    return ok;
}

// What is read of a text: some fifty pages. The same for every element, in focus or not, because one that is read again is
// compared with what was read of it before.
constexpr int kLongestText = 100000;

// UI Automation of a plain Edit stops after a few thousand letters. The control itself still has the rest, unless it is a
// password.
std::string textOfWindow(HWND window) {
    if (!window || (GetWindowLongW(window, GWL_STYLE) & ES_PASSWORD)) return "";
    const int length = GetWindowTextLengthW(window);
    if (length <= 0) return "";
    std::wstring wide(static_cast<size_t>(length) + 1, L'\0');
    const int copied = GetWindowTextW(window, wide.data(), length + 1);
    if (copied <= 0) return "";
    BSTR bstr = SysAllocStringLen(wide.data(), static_cast<UINT>(copied));
    const std::string out = utf8FromBSTR(bstr, kLongestText);
    SysFreeString(bstr);
    return out;
}

// The page of a browser (or of an app made of one), not a text document: browsers expose the page root as Document.
bool isWebDocument(const NodeInfo& node) {
    return node.controlType == UIA_DocumentControlTypeId
        && (node.framework == "Chrome" || node.framework == "Gecko" || node.framework == "InternetExplorer" || node.framework == "MicrosoftEdge");
}

// A window someone works in: not a menu, a hint, a palette or the taskbar.
bool isWorkedIn(HWND window) {
    return IsWindowVisible(window) && GetAncestor(window, GA_ROOT) == window
        && (GetWindowLongW(window, GWL_EXSTYLE) & (WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE)) == 0;
}

// What someone writes in, chooses from or sets.
bool isField(int controlType) {
    switch (controlType) {
        case UIA_EditControlTypeId: case UIA_ComboBoxControlTypeId: case UIA_DocumentControlTypeId: case UIA_CheckBoxControlTypeId:
        case UIA_SliderControlTypeId: case UIA_SpinnerControlTypeId: return true;
        default: return false;
    }
}

// `prefetched`: the walker already brought the cached properties with the element, in the same call.
// `ownId`: what it is known by when it has no runtime id. `isKept`: a step may point at it.
NodeInfo readNode(IUIAutomationElement* element, IUIAutomationCacheRequest* cache, int depth, const std::string& focusedId,
                  const std::string& ownId, bool prefetched = false, bool isKept = true) {
    NodeInfo node;
    node.depth = depth;
    if (prefetched) node.runtimeId = runtimeIdString(element, true);
    if (node.runtimeId.empty()) node.runtimeId = runtimeIdString(element);
    if (isKept) elementHandleCache().put(node.runtimeId, element);
    if (node.runtimeId.empty()) node.runtimeId = ownId;
    node.focused = !focusedId.empty() && node.runtimeId == focusedId;
    ComPtr<IUIAutomationElement> updated;
    IUIAutomationElement* cachedSource = element;
    if (cache && !prefetched) {
        if (SUCCEEDED(element->BuildUpdatedCache(cache, updated.out())) && updated) {
            cachedSource = updated.get();
        } else {
            // Gone, or busy: each of the questions below would wait as long. What nothing is known of may be secret.
            node.answered = false;
            node.password = true;
            node.roleName = controlTypeName(0);
            return node;
        }
    }
    const bool nameAnswered = isAnswered(cachedSource, UIA_NamePropertyId);
    cachedString(cachedSource, UIA_NamePropertyId, node.name);
    cachedString(cachedSource, UIA_ClassNamePropertyId, node.className);
    cachedString(cachedSource, UIA_HelpTextPropertyId, node.help);
    cachedString(cachedSource, UIA_FullDescriptionPropertyId, node.description);
    cachedString(cachedSource, UIA_FrameworkIdPropertyId, node.framework);
    cachedString(cachedSource, UIA_AutomationIdPropertyId, node.automationId);
    cachedString(cachedSource, UIA_AriaPropertiesPropertyId, node.aria);
    cachedBool(cachedSource, UIA_IsDialogPropertyId, node.dialog);
    cachedBool(cachedSource, UIA_WindowIsModalPropertyId, node.modal);
    cachedBool(cachedSource, UIA_IsScrollPatternAvailablePropertyId, node.scrollAvailable);
    cachedBool(cachedSource, UIA_IsTextPatternAvailablePropertyId, node.textAvailable);
    cachedBool(cachedSource, UIA_IsRangeValuePatternAvailablePropertyId, node.rangeAvailable);
    node.hasRange = node.rangeAvailable && cachedDouble(cachedSource, UIA_RangeValueValuePropertyId, node.rangeValue)
        && cachedDouble(cachedSource, UIA_RangeValueMinimumPropertyId, node.rangeMin)
        && cachedDouble(cachedSource, UIA_RangeValueMaximumPropertyId, node.rangeMax);
    cachedInt(cachedSource, UIA_ControlTypePropertyId, node.controlType);
    // The newer UI Automation tells the same field as a document when it has lines, and one name for it is enough.
    if (node.controlType == UIA_DocumentControlTypeId && _stricmp(node.className.c_str(), "Edit") == 0) {
        node.controlType = UIA_EditControlTypeId;
        node.multiline = true;
    }
    cachedInt(cachedSource, UIA_ProcessIdPropertyId, node.pid);
    cachedBool(cachedSource, UIA_IsEnabledPropertyId, node.enabled);
    cachedBool(cachedSource, UIA_IsKeyboardFocusablePropertyId, node.focusable);
    cachedBool(cachedSource, UIA_IsOffscreenPropertyId, node.offscreen);
    cachedBool(cachedSource, UIA_SelectionItemIsSelectedPropertyId, node.selected);
    cachedBool(cachedSource, UIA_IsInvokePatternAvailablePropertyId, node.invokeAvailable);
    cachedBool(cachedSource, UIA_IsTogglePatternAvailablePropertyId, node.toggleAvailable);
    if (node.toggleAvailable) cachedInt(cachedSource, UIA_ToggleToggleStatePropertyId, node.toggleState);
    cachedBool(cachedSource, UIA_IsExpandCollapsePatternAvailablePropertyId, node.expandCollapseAvailable);
    cachedBool(cachedSource, UIA_IsSelectionItemPatternAvailablePropertyId, node.selectionItemAvailable);
    cachedBool(cachedSource, UIA_IsValuePatternAvailablePropertyId, node.valueAvailable);
    if (node.valueAvailable) cachedBool(cachedSource, UIA_ValueIsReadOnlyPropertyId, node.readOnly);
    cachedBool(cachedSource, UIA_IsTextEditPatternAvailablePropertyId, node.takesText);
    node.takesText = node.focusable && (node.takesText || (node.valueAvailable && !node.readOnly));
    cachedBool(cachedSource, UIA_IsScrollItemPatternAvailablePropertyId, node.scrollItemAvailable);
    {
        bool passwordRead = cachedBool(cachedSource, UIA_IsPasswordPropertyId, node.password);
        if (!passwordRead) {
            // Fail closed: without a live fallback a cache miss would leave
            // password=false and the gate would treat a secret field as plain.
            BOOL isPassword = FALSE;
            if (SUCCEEDED(element->get_CurrentIsPassword(&isPassword))) {
                node.password = isPassword != FALSE;
                passwordRead = true;
            }
        }
        if (!passwordRead && (node.controlType == UIA_EditControlTypeId || node.controlType == UIA_DocumentControlTypeId || node.focusable)) {
            // Both reads failed on an editable-looking element: assume secret.
            node.password = true;
        }
    }
    node.hasRect = cachedRect(cachedSource, node.rect);
    if (!nameAnswered) {
        BSTR bstr = nullptr;
        if (SUCCEEDED(element->get_CurrentName(&bstr)) && bstr) {
            node.name = utf8FromBSTR(bstr);
            SysFreeString(bstr);
        }
    }
    if (node.name.empty() && isField(node.controlType)) {
        // The text beside it, when only that says what goes in it.
        ComPtr<IUIAutomationElement> label;
        BSTR bstr = nullptr;
        if (SUCCEEDED(element->get_CurrentLabeledBy(label.out())) && label && SUCCEEDED(label->get_CurrentName(&bstr))) {
            node.label = utf8FromBSTR(bstr);
            SysFreeString(bstr);
        }
    }
    if (node.controlType == 0) {
        CONTROLTYPEID typeId = 0;
        if (SUCCEEDED(element->get_CurrentControlType(&typeId))) node.controlType = static_cast<int>(typeId);
    }
    if (!node.hasRect) {
        node.hasRect = SUCCEEDED(element->get_CurrentBoundingRectangle(&node.rect));
    }
    if (node.controlType == UIA_PaneControlTypeId) {
        // What many programs call their own window.
        int handle = 0;
        const bool known = cachedInt(cachedSource, UIA_NativeWindowHandlePropertyId, handle) && handle != 0;
        if (known && isWorkedIn(reinterpret_cast<HWND>(static_cast<intptr_t>(handle)))) node.controlType = UIA_WindowControlTypeId;
    }
    node.roleName = controlTypeName(node.controlType);
    if (!node.password) {
        // ValuePattern where offered (Edit, Document, and rich editors that
        // expose it despite a Custom control type, like modern Notepad).
        if (node.valueAvailable && cachedString(cachedSource, UIA_ValueValuePropertyId, node.value, kLongestText)) node.hasValue = true;
        if (node.focusable && node.textAvailable && !isWebDocument(node)) {
            // TextPattern fallback for focusable rich-text surfaces, and for a value the cache cut short.
            ComPtr<IUIAutomationTextPattern> textPattern;
            if (SUCCEEDED(element->GetCurrentPatternAs(UIA_TextPatternId, __uuidof(IUIAutomationTextPattern), reinterpret_cast<void**>(textPattern.out()))) && textPattern) {
                ComPtr<IUIAutomationTextRange> range;
                if (SUCCEEDED(textPattern->get_DocumentRange(range.out())) && range) {
                    BSTR bstr = nullptr;
                    // One more than is kept: what comes after tells whether a letter ends there.
                    if (SUCCEEDED(range->GetText(kLongestText + 1, &bstr)) && bstr) {
                        const std::string live = utf8FromBSTR(bstr, kLongestText);
                        SysFreeString(bstr);
                        if (!node.hasValue || live.size() > node.value.size()) {
                            node.value = live;
                            node.hasValue = true;
                        }
                    }
                }
            }
        }
        // A plain Edit tells UI Automation only a few thousand letters of what it holds.
        if (node.controlType == UIA_EditControlTypeId || node.controlType == UIA_DocumentControlTypeId) {
            UIA_HWND native = nullptr;
            if (FAILED(element->get_CurrentNativeWindowHandle(&native)) || !native) {
                int handle = 0;
                if (cachedInt(cachedSource, UIA_NativeWindowHandlePropertyId, handle)) native = reinterpret_cast<UIA_HWND>(static_cast<intptr_t>(handle));
            }
            const std::string live = textOfWindow(static_cast<HWND>(native));
            if (!live.empty() && (!node.hasValue || live.size() > node.value.size())) {
                node.value = live;
                node.hasValue = true;
            }
        }
    }
    return node;
}

bool isInteractive(const NodeInfo& node) {
    if (node.focusable) return true;
    switch (node.controlType) {
        case UIA_ButtonControlTypeId: case UIA_CheckBoxControlTypeId: case UIA_ComboBoxControlTypeId:
        case UIA_EditControlTypeId: case UIA_HyperlinkControlTypeId: case UIA_ListItemControlTypeId:
        case UIA_MenuItemControlTypeId: case UIA_RadioButtonControlTypeId: case UIA_SliderControlTypeId:
        case UIA_SplitButtonControlTypeId: case UIA_TabItemControlTypeId: case UIA_DataGridControlTypeId:
        case UIA_DataItemControlTypeId: case UIA_TreeItemControlTypeId: case UIA_ThumbControlTypeId:
            return true;
        default:
            return false;
    }
}

std::string elementJson(const NodeInfo& node) {
    std::string out = "{";
    out += "\"id\":\"" + jsonEscape(node.runtimeId) + "\"";
    out += ",\"name\":\"" + jsonEscape(node.name) + "\"";
    out += ",\"role\":\"" + jsonEscape(node.roleName) + "\"";
    out += ",\"rect\":";
    if (node.hasRect) {
        out += "[" + std::to_string(node.rect.left) + "," + std::to_string(node.rect.top) + "," +
               std::to_string(node.rect.right - node.rect.left) + "," + std::to_string(node.rect.bottom - node.rect.top) + "]";
    } else {
        out += "null";
    }
    out += ",\"enabled\":" + std::string(node.enabled ? "true" : "false");
    out += ",\"focusable\":" + std::string(node.focusable ? "true" : "false");
    out += ",\"focused\":" + std::string(node.focused ? "true" : "false");
    out += ",\"offscreen\":" + std::string(node.offscreen ? "true" : "false");
    out += ",\"password\":" + std::string(node.password ? "true" : "false");
    out += ",\"value\":";
    if (node.hasValue && !node.password) {
        out += "\"" + jsonEscape(node.value) + "\"";
    } else {
        out += "null";
    }
    out += ",\"depth\":" + std::to_string(node.depth);
    out += ",\"parent\":" + (node.parentIndex >= 0 ? std::to_string(node.parentIndex) : std::string("null"));
    out += ",\"pid\":" + std::to_string(node.pid);
    out += ",\"class_name\":\"" + jsonEscape(node.className) + "\"";
    out += ",\"help\":\"" + jsonEscape(node.help) + "\"";
    if (!node.label.empty()) out += ",\"label\":\"" + jsonEscape(node.label) + "\"";
    if (!node.description.empty()) out += ",\"description\":\"" + jsonEscape(node.description) + "\"";
    out += ",\"selected\":" + std::string(node.selected ? "true" : "false");
    out += ",\"framework\":\"" + jsonEscape(node.framework) + "\"";
    out += ",\"automation_id\":\"" + jsonEscape(node.automationId) + "\"";
    out += ",\"web\":" + std::string(isWebDocument(node) ? "true" : "false");
    out += ",\"dialog\":" + std::string(node.dialog || node.modal || node.className == "#32770" ? "true" : "false");
    out += ",\"scrolls\":" + std::string(node.scrollAvailable ? "true" : "false");
    out += ",\"multiline\":" + std::string(node.multiline || node.aria.find("multiline=true") != std::string::npos ? "true" : "false");
    if (node.readOnly) out += ",\"read_only\":true";
    if (node.takesText) out += ",\"takes_text\":true";
    if (node.toggleState >= 0) out += ",\"toggle\":" + std::to_string(node.toggleState);
    if (node.hasRange) {
        out += ",\"range\":[" + std::to_string(node.rangeValue) + "," + std::to_string(node.rangeMin) + "," + std::to_string(node.rangeMax) + "]";
    }
    std::vector<std::string> actions;
    // A list item is pressed by selecting it: its Invoke opens it, which a click on the row must not do.
    if (node.controlType != UIA_ListItemControlTypeId
        && (node.invokeAvailable || node.toggleAvailable || node.selectionItemAvailable)) {
        actions.emplace_back("AXPress");
    }
    if (node.toggleAvailable) actions.emplace_back("AXToggle");
    if (node.selectionItemAvailable) actions.emplace_back("AXSelect");
    if (node.expandCollapseAvailable) {
        actions.emplace_back("AXExpand");
        actions.emplace_back("AXCollapse");
    }
    if (node.rangeAvailable && node.controlType == UIA_SliderControlTypeId) {
        actions.emplace_back("AXIncrement");
        actions.emplace_back("AXDecrement");
    }
    if (node.focusable) actions.emplace_back("AXFocus");
    if (node.scrollItemAvailable) actions.emplace_back("AXScrollToVisible");
    out += ",\"actions\":[";
    for (size_t i = 0; i < actions.size(); ++i) {
        if (i > 0) out += ",";
        out += "\"" + actions[i] + "\"";
    }
    out += "]";
    out += "}";
    return out;
}

char* dupJson(const std::string& json) {
    size_t length = json.size() + 1;
    char* copy = static_cast<char*>(std::malloc(length));
    if (copy) {
        std::memcpy(copy, json.c_str(), length);
    }
    return copy;
}

std::string focusedRuntimeId(IUIAutomation* uia, IUIAutomationTreeWalker* walker, ComPtr<IUIAutomationElement>& focused) {
    if (SUCCEEDED(uia->GetFocusedElement(focused.out())) && focused) {
        return elementId(walker, focused.get());
    }
    return "";
}

ComPtr<IUIAutomationCacheRequest> makeCacheRequest(IUIAutomation* uia) {
    ComPtr<IUIAutomationCacheRequest> cache;
    if (FAILED(uia->CreateCacheRequest(cache.out())) || !cache) return cache;
    const PROPERTYID properties[] = {
        UIA_NamePropertyId, UIA_ControlTypePropertyId, UIA_BoundingRectanglePropertyId,
        UIA_IsKeyboardFocusablePropertyId, UIA_IsEnabledPropertyId, UIA_IsOffscreenPropertyId,
        UIA_HasKeyboardFocusPropertyId, UIA_ProcessIdPropertyId, UIA_ClassNamePropertyId,
        UIA_IsPasswordPropertyId, UIA_RuntimeIdPropertyId, UIA_NativeWindowHandlePropertyId,
        UIA_HelpTextPropertyId, UIA_FullDescriptionPropertyId, UIA_SelectionItemIsSelectedPropertyId,
        UIA_IsInvokePatternAvailablePropertyId, UIA_IsTogglePatternAvailablePropertyId,
        UIA_IsExpandCollapsePatternAvailablePropertyId, UIA_IsSelectionItemPatternAvailablePropertyId,
        UIA_IsValuePatternAvailablePropertyId, UIA_IsScrollItemPatternAvailablePropertyId,
        UIA_ValueValuePropertyId, UIA_IsTextPatternAvailablePropertyId, UIA_IsScrollPatternAvailablePropertyId,
        UIA_ToggleToggleStatePropertyId, UIA_FrameworkIdPropertyId, UIA_AutomationIdPropertyId, UIA_AriaPropertiesPropertyId,
        UIA_IsDialogPropertyId, UIA_WindowIsModalPropertyId, UIA_IsRangeValuePatternAvailablePropertyId,
        UIA_RangeValueValuePropertyId, UIA_RangeValueMinimumPropertyId, UIA_RangeValueMaximumPropertyId, UIA_ValueIsReadOnlyPropertyId,
        UIA_IsTextEditPatternAvailablePropertyId,
    };
    for (PROPERTYID id : properties) {
        cache->AddProperty(id);
    }
    // Element scope: BuildUpdatedCache is called per visited node, so a
    // Subtree cache would re-fetch the whole subtree per node (O(n·depth)
    // cross-process calls, uncapped by maxElements).
    cache->put_TreeScope(TreeScope_Element);
    return cache;
}

struct WalkState {
    IUIAutomationTreeWalker* walker = nullptr;
    IUIAutomationCondition* inView = nullptr;
    IUIAutomationCacheRequest* cache = nullptr;
    std::string focusedId;
    int maxElements = 200;
    int maxDepth = 8;
    int maxVisited = 0;
    int visited = 0;
    bool interactiveOnly = false;
    bool truncated = false;
    std::vector<NodeInfo> nodes;
    // Pages are read after the window around them: a long page must not leave the tabs and the address bar out.
    struct Page { ComPtr<IUIAutomationElement> element; int depth; int index; std::string id; };
    std::vector<Page> pages;
    // What the program shows over the window in windows apart, such as an open menu.
    std::vector<ComPtr<IUIAutomationElement>> over;
    bool readingPage = false;
    // Of a page, what is pressed, dragged or written in, and nothing else.
    bool controlsOnly = false;
    bool stopsAtPage = false;
    bool isKept = true;
    bool includeOffscreen = true;
    bool leftOut = false;
    // The first window read: what is out of sight but partly in it still shows.
    RECT windowRect{};
    bool hasWindowRect = false;
    std::chrono::steady_clock::time_point deadline = (std::chrono::steady_clock::time_point::max)();
};

bool intersectsWindow(const RECT& rect, const RECT& window) {
    return rect.right > window.left && rect.left < window.right && rect.bottom > window.top && rect.top < window.bottom;
}

// Whether what holds it may hold thousands, most of them out of sight: a list, a page.
bool mayHoldThousands(int controlType) {
    switch (controlType) {
        case UIA_ListControlTypeId: case UIA_TreeControlTypeId: case UIA_TreeItemControlTypeId: case UIA_DataGridControlTypeId:
        case UIA_TableControlTypeId: case UIA_ComboBoxControlTypeId: case UIA_DocumentControlTypeId: return true;
        default: return false;
    }
}

void walkChildren(WalkState& state, IUIAutomationElement* element, int depth, int index, const std::string& id, bool isShort = false);

void walkNode(WalkState& state, IUIAutomationElement* element, int depth, int parentIndex, const std::string& ownId, bool prefetched = false) {
    // Bound total work, not just emitted nodes: with interactiveOnly most
    // visited nodes are skipped, so emitted count alone does not cap cost.
    if (++state.visited > state.maxVisited || std::chrono::steady_clock::now() > state.deadline) {
        state.truncated = true;
        return;
    }
    if (static_cast<int>(state.nodes.size()) >= state.maxElements) {
        state.truncated = true;
        return;
    }
    NodeInfo node = readNode(element, state.cache, depth, state.focusedId, ownId, prefetched, state.isKept);
    if (!node.answered) {
        state.truncated = true;
        return;
    }
    if (depth == 0 && node.hasRect && !state.hasWindowRect) {
        state.windowRect = node.rect;
        state.hasWindowRect = true;
    }
    // What is out of sight takes its content with it. One without a size may still hold something that shows, and
    // one only partly out of sight still shows its edge: the first result of a page, cut by the bottom of the window.
    if (!state.includeOffscreen && depth > 0 && node.offscreen) {
        state.leftOut = true;
        if (node.hasRect && node.rect.right > node.rect.left && node.rect.bottom > node.rect.top
            && !(state.hasWindowRect && intersectsWindow(node.rect, state.windowRect))) return;
    }
    int myIndex = -1;
    if (!state.interactiveOnly || depth == 0 || isInteractive(node)) {
        node.parentIndex = parentIndex;
        myIndex = static_cast<int>(state.nodes.size());
        state.nodes.push_back(node);
    }
    if (depth >= state.maxDepth) return;
    const int index = myIndex >= 0 ? myIndex : parentIndex;
    if (depth == 0 && !state.over.empty()) {
        // Before the rest of the window, which may use up all there is to read; and never all of it, or a long list would.
        const int most = state.maxElements;
        state.maxElements = most / 2;
        for (const auto& window : state.over) walkNode(state, window.get(), 1, index, "");
        state.maxElements = most;
    }
    if (!state.readingPage && depth > 0 && isWebDocument(node)) {
        if (state.stopsAtPage) {
            // The walk ends here: there is no room for another element.
            state.truncated = true;
            state.maxElements = 0;
            return;
        }
        element->AddRef();
        state.pages.push_back({ComPtr<IUIAutomationElement>(element), depth, index, node.runtimeId});
        return;
    }
    walkChildren(state, element, depth, index, node.runtimeId, !state.readingPage && !mayHoldThousands(node.controlType));
}

// `isShort`: it holds a few things, asked for all at once. Each question to the other program costs a millisecond or two.
void walkChildren(WalkState& state, IUIAutomationElement* element, int depth, int index, const std::string& id, bool isShort) {
    if (static_cast<int>(state.nodes.size()) >= state.maxElements) {
        state.truncated = true;
        return;
    }
    ComPtr<IUIAutomationElementArray> all;
    int count = 0;
    if (isShort && state.inView && SUCCEEDED(element->FindAllBuildCache(TreeScope_Children, state.inView, state.cache, all.out()))) {
        if (!all || FAILED(all->get_Length(&count))) return;
        for (int place = 0; place < count; ++place) {
            ComPtr<IUIAutomationElement> child;
            if (FAILED(all->GetElement(place, child.out())) || !child) continue;
            walkNode(state, child.get(), depth + 1, index, placeId(id, place), true);
            if (static_cast<int>(state.nodes.size()) >= state.maxElements) {
                state.truncated = state.truncated || place + 1 < count;
                return;
            }
        }
        return;
    }
    ComPtr<IUIAutomationElement> child;
    const HRESULT first = state.walker->GetFirstChildElementBuildCache(element, state.cache, child.out());
    if (first == static_cast<HRESULT>(UIA_E_TIMEOUT)) state.truncated = true;
    if (FAILED(first) || !child) return;
    // Past the bottom of a long list: this many in a row out of sight, after one that shows, and the rest is too.
    constexpr int kOutOfSightInARow = 40;
    bool anyShown = false;
    int outOfSight = 0;
    for (int place = 0; child; ++place) {
        bool hidden = false;
        if (!state.includeOffscreen && cachedBool(child.get(), UIA_IsOffscreenPropertyId, hidden) && hidden) {
            if (anyShown && ++outOfSight > kOutOfSightInARow) {
                state.leftOut = true;
                break;
            }
        } else {
            anyShown = true;
            outOfSight = 0;
        }
        walkNode(state, child.get(), depth + 1, index, placeId(id, place), true);
        if (static_cast<int>(state.nodes.size()) >= state.maxElements) {
            state.truncated = true;
            break;
        }
        ComPtr<IUIAutomationElement> next;
        const HRESULT then = state.walker->GetNextSiblingElementBuildCache(child.get(), state.cache, next.out());
        if (then == static_cast<HRESULT>(UIA_E_TIMEOUT)) state.truncated = true;
        if (FAILED(then) || !next) break;
        child = std::move(next);
    }
}

ComPtr<IUIAutomationCondition> isEqual(IUIAutomation* uia, PROPERTYID property, VARTYPE type, long value) {
    VARIANT wanted;
    wanted.vt = type;
    if (type == VT_BOOL) wanted.boolVal = value ? VARIANT_TRUE : VARIANT_FALSE;
    else wanted.lVal = value;
    ComPtr<IUIAutomationCondition> condition;
    uia->CreatePropertyCondition(property, wanted, condition.out());
    return condition;
}

ComPtr<IUIAutomationCondition> both(IUIAutomation* uia, const ComPtr<IUIAutomationCondition>& one, const ComPtr<IUIAutomationCondition>& other) {
    ComPtr<IUIAutomationCondition> condition;
    if (one && other) uia->CreateAndCondition(one.get(), other.get(), condition.out());
    return condition;
}

ComPtr<IUIAutomationCondition> either(IUIAutomation* uia, const ComPtr<IUIAutomationCondition>& one, const ComPtr<IUIAutomationCondition>& other) {
    ComPtr<IUIAutomationCondition> condition;
    if (one && other) uia->CreateOrCondition(one.get(), other.get(), condition.out());
    return condition;
}

// The controls a page shows, all asked for at once: the browser looks for them itself. False when it does not, or not in time.
bool readControls(WalkState& state, IUIAutomation* uia, const WalkState::Page& page) {
    ComPtr<IUIAutomationCondition> kinds;
    for (const long kind : {UIA_ButtonControlTypeId, UIA_HyperlinkControlTypeId, UIA_EditControlTypeId, UIA_ComboBoxControlTypeId, UIA_CheckBoxControlTypeId,
                            UIA_RadioButtonControlTypeId, UIA_SliderControlTypeId, UIA_SpinnerControlTypeId, UIA_SplitButtonControlTypeId,
                            UIA_MenuItemControlTypeId, UIA_TabItemControlTypeId}) {
        auto one = isEqual(uia, UIA_ControlTypePropertyId, VT_I4, kind);
        kinds = kinds ? either(uia, kinds, one) : std::move(one);
    }
    // Every control is asked for, and the ones out of sight are left out below unless their edge still shows:
    // a link cut by the bottom of the window is offscreen for UI Automation, and is the first result asked for.
    RECT pageRect{};
    const bool hasPageRect = SUCCEEDED(page.element->get_CurrentBoundingRectangle(&pageRect))
        && pageRect.right > pageRect.left && pageRect.bottom > pageRect.top;
    ComPtr<IUIAutomationElementArray> found;
    int count = 0;
    if (!kinds || FAILED(page.element->FindAllBuildCache(TreeScope_Descendants, kinds.get(), state.cache, found.out()))
        || (found && FAILED(found->get_Length(&count)))) return false;
    // Of what it shows out of sight, and of the texts, nothing is known.
    state.leftOut = true;
    for (int place = 0; place < count; ++place) {
        if (static_cast<int>(state.nodes.size()) >= state.maxElements || std::chrono::steady_clock::now() > state.deadline) {
            state.truncated = true;
            break;
        }
        ComPtr<IUIAutomationElement> control;
        if (FAILED(found->GetElement(place, control.out())) || !control) continue;
        NodeInfo node = readNode(control.get(), state.cache, page.depth + 1, state.focusedId, "", true, state.isKept);
        if (node.runtimeId.empty()) continue;
        if (!state.includeOffscreen && node.offscreen
            && !(node.hasRect && hasPageRect && intersectsWindow(node.rect, pageRect))) continue;
        node.parentIndex = page.index;
        state.nodes.push_back(std::move(node));
    }
    return true;
}

// Back to the order of the tree: what was read of a page goes after the page, not at the end.
void restoreTreeOrder(std::vector<NodeInfo>& nodes) {
    std::vector<std::vector<int>> children(nodes.size() + 1);
    for (int i = 0; i < static_cast<int>(nodes.size()); ++i) children[static_cast<size_t>(nodes[i].parentIndex + 1)].push_back(i);
    std::vector<int> place(nodes.size(), -1), pending(children[0].rbegin(), children[0].rend());
    std::vector<NodeInfo> ordered;
    ordered.reserve(nodes.size());
    while (!pending.empty()) {
        const int i = pending.back();
        pending.pop_back();
        place[static_cast<size_t>(i)] = static_cast<int>(ordered.size());
        ordered.push_back(std::move(nodes[static_cast<size_t>(i)]));
        // A parent always comes before its children, so its new place is known.
        if (ordered.back().parentIndex >= 0) ordered.back().parentIndex = place[static_cast<size_t>(ordered.back().parentIndex)];
        const auto& inside = children[static_cast<size_t>(i) + 1];
        pending.insert(pending.end(), inside.rbegin(), inside.rend());
    }
    nodes = std::move(ordered);
}

// True when `focused` lives inside the tree of one of `roots`. RuntimeId prefixes do
// NOT encode ancestry (siblings under one window have unrelated ids), so
// test real ancestry: same top-level HWND, else climb parents comparing
// element identity with the root.
bool isInRootTree(IUIAutomation* uia, IUIAutomationTreeWalker* walker, IUIAutomationElement* focused,
                  const std::vector<IUIAutomationElement*>& roots) {
    void* focusedRaw = nullptr;
    if (SUCCEEDED(focused->get_CurrentNativeWindowHandle(&focusedRaw)) && focusedRaw) {
        const HWND holder = GetAncestor(static_cast<HWND>(focusedRaw), GA_ROOT);
        bool allKnown = true;
        for (IUIAutomationElement* root : roots) {
            void* rootRaw = nullptr;
            if (FAILED(root->get_CurrentNativeWindowHandle(&rootRaw)) || !rootRaw) allKnown = false;
            else if (static_cast<HWND>(rootRaw) == holder) return true;
        }
        if (allKnown) return false;
    }
    if (!walker) return false;
    ComPtr<IUIAutomationElement> current;
    current.ptr = focused;
    focused->AddRef();
    for (int depth = 0; depth < 64 && current; ++depth) {
        for (IUIAutomationElement* root : roots) {
            BOOL same = FALSE;
            if (SUCCEEDED(uia->CompareElements(current.get(), root, &same)) && same) return true;
        }
        ComPtr<IUIAutomationElement> parent;
        if (FAILED(walker->GetParentElement(current.get(), parent.out())) || !parent) break;
        current.reset();
        current.ptr = parent.ptr;
        parent.ptr = nullptr;
    }
    return false;
}

std::string elementsJson(const std::vector<NodeInfo>& nodes, bool truncated = false, bool leftOut = false, const std::string& focusedId = "") {
    std::string json = "{\"truncated\":";
    json += truncated ? "true" : "false";
    json += ",\"offscreen_left_out\":";
    json += leftOut ? "true" : "false";
    json += ",\"focused_id\":";
    json += focusedId.empty() ? "null" : "\"" + jsonEscape(focusedId) + "\"";
    json += ",\"elements\":[";
    for (size_t i = 0; i < nodes.size(); ++i) {
        if (i > 0) json += ",";
        json += elementJson(nodes[i]);
    }
    return json + "]}";
}

// `over`: what the same program shows over `root` in windows apart, the front one first.
char* snapshotJson(IUIAutomationElement* root, const uintptr_t* over, int overCount,
                   int maxElements, int maxInPage, int maxDepth, int interactiveOnly, int includeOffscreen, int options = 0) {
    IUIAutomation* uia = sharedUIA();
    if (!uia || !root) return nullptr;
    ComPtr<IUIAutomationTreeWalker> walker;
    if (FAILED(uia->get_ControlViewWalker(walker.out())) || !walker) return nullptr;
    const auto turn = rowsTurn(root);
    auto cache = makeCacheRequest(uia);
    ComPtr<IUIAutomationCondition> inView;
    uia->get_ControlViewCondition(inView.out());
    WalkState state;
    state.walker = walker.get();
    state.inView = inView.get();
    state.cache = cache.get();
    ComPtr<IUIAutomationElement> focused;
    state.focusedId = focusedRuntimeId(uia, walker.get(), focused);
    state.maxElements = maxElements > 0 ? maxElements : 200;
    state.maxVisited = state.maxElements * 20 + 500;
    // 0 is the window alone, what a short check asks for.
    state.maxDepth = maxDepth >= 0 ? maxDepth : 8;
    state.interactiveOnly = interactiveOnly != 0;
    state.includeOffscreen = includeOffscreen != 0;
    state.controlsOnly = (options & VERSAILLES_UIA_CONTROLS_ONLY) != 0;
    state.stopsAtPage = (options & VERSAILLES_UIA_STOP_AT_PAGE) != 0;
    state.isKept = (options & VERSAILLES_UIA_ONLY_LOOKED_AT) == 0;
    // A person waits for what shows; the rest is read behind.
    state.deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(state.includeOffscreen ? 5000 : 2000);
    std::vector<IUIAutomationElement*> roots{root};
    for (int i = 0; i < overCount; ++i) {
        ComPtr<IUIAutomationElement> window;
        if (!windowElement(uia, over[i], window, state.maxDepth > 0) || !isApart(walker.get(), window.get())) continue;
        roots.push_back(window.get());
        state.over.push_back(std::move(window));
    }
    walkNode(state, root, 0, -1, "");
    if (!state.pages.empty()) {
        state.readingPage = true;
        const int allowed = maxInPage > 0 ? maxInPage : state.maxElements;
        state.maxElements = maxInPage > 0 ? static_cast<int>(state.nodes.size()) + allowed : state.maxElements;
        state.maxVisited = state.visited + allowed * 20 + 500;
        // A reading of what shows is waited for; one of the whole page is not.
        if (maxInPage > 0 && !state.includeOffscreen) state.deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(600);
        for (auto& page : state.pages) {
            if (!state.controlsOnly || !readControls(state, uia, page)) walkChildren(state, page.element.get(), page.depth, page.index, page.id);
        }
        restoreTreeOrder(state.nodes);
    }
    // The focused element must always be present (contract: keyboard input
    // only goes to a focused element that was seen), even past maxElements
    // or when the walk pruned/skipped it.
    if (!state.focusedId.empty() &&
        !std::any_of(state.nodes.begin(), state.nodes.end(), [&state](const NodeInfo& node) { return node.runtimeId == state.focusedId; })) {
        if (focused) {
            NodeInfo extra = readNode(focused.get(), state.cache, 0, state.focusedId, state.focusedId);
            extra.parentIndex = -1;
            // Only append when the focused element really lives in this
            // root's tree (another app's focus must never enter this
            // snapshot, prompt, or gate evaluation as if it were the target's).
            if (extra.answered && extra.runtimeId == state.focusedId && isInRootTree(uia, walker.get(), focused.get(), roots)) {
                state.nodes.push_back(extra);
            }
        }
    }

    return dupJson(elementsJson(state.nodes, state.truncated, state.leftOut, state.focusedId));
}

// `until`: looking through a window takes one question for each element there is.
bool findByRuntimeId(IUIAutomationTreeWalker* walker, IUIAutomationElement* element, const std::string& target,
                     std::chrono::steady_clock::time_point until, ComPtr<IUIAutomationElement>& found) {
    if (std::chrono::steady_clock::now() > until) return false;
    if (runtimeIdString(element) == target) {
        found.reset();
        found.ptr = element;
        element->AddRef();
        return true;
    }
    ComPtr<IUIAutomationElement> child;
    if (FAILED(walker->GetFirstChildElement(element, child.out())) || !child) return false;
    while (child) {
        if (findByRuntimeId(walker, child.get(), target, until, found)) return true;
        if (std::chrono::steady_clock::now() > until) return false;
        ComPtr<IUIAutomationElement> next;
        if (FAILED(walker->GetNextSiblingElement(child.get(), next.out())) || !next) break;
        child = std::move(next);
    }
    return false;
}

// The window an id tells of: it is the second number, for what a window draws.
HWND windowOfId(const std::string& runtimeId) {
    const size_t comma = runtimeId.find(',');
    if (comma == std::string::npos) return nullptr;
    const HWND window = reinterpret_cast<HWND>(static_cast<intptr_t>(std::atoi(runtimeId.c_str() + comma + 1)));
    return window && IsWindow(window) ? window : nullptr;
}

// `onlyKnown`: one that was read before, or none. To look for it takes longer than most answers are worth.
bool resolveElement(const std::string& runtimeId, ComPtr<IUIAutomationElement>& found, bool onlyKnown = false) {
    IUIAutomation* uia = sharedUIA();
    if (!uia || runtimeId.empty()) return false;
    const size_t slash = runtimeId.rfind('/');
    if (slash != std::string::npos) {
        std::lock_guard<std::recursive_mutex> turn(rowsCursor());
        ComPtr<IUIAutomationTreeWalker> walker;
        ComPtr<IUIAutomationElement> holder;
        if (FAILED(uia->get_ControlViewWalker(walker.out())) || !walker || !resolveElement(runtimeId.substr(0, slash), holder, onlyKnown)
            || FAILED(walker->GetFirstChildElement(holder.get(), found.out()))) return false;
        // Whoever asks compares what is there now with what was seen: a list that changed is told apart.
        for (int place = std::atoi(runtimeId.c_str() + slash + 1); place > 0 && found; --place) {
            ComPtr<IUIAutomationElement> next;
            if (FAILED(walker->GetNextSiblingElement(found.get(), next.out()))) return false;
            found = std::move(next);
        }
        return static_cast<bool>(found);
    }
    // Handle cache first: the hit is AddRef'd under the lock, then verified
    // outside it so a stale/recycled runtime id falls back to the tree walk.
    if (IUIAutomationElement* cached = elementHandleCache().get(runtimeId)) {
        ComPtr<IUIAutomationElement> candidate;
        candidate.ptr = cached;
        if (runtimeIdString(candidate.get()) == runtimeId) {
            found = std::move(candidate);
            return true;
        }
        // It is gone: a number is not given again to another one while the window lives.
        elementHandleCache().remove(runtimeId);
        return false;
    }
    if (onlyKnown) return false;
    ComPtr<IUIAutomationTreeWalker> walker;
    if (FAILED(uia->get_ControlViewWalker(walker.out())) || !walker) return false;
    ComPtr<IUIAutomationElement> root;
    const HWND window = windowOfId(runtimeId);
    if (FAILED(window ? uia->ElementFromHandle(window, root.out()) : uia->GetRootElement(root.out())) || !root) return false;
    const auto turn = rowsTurn(root.get());
    const auto until = std::chrono::steady_clock::now() + std::chrono::milliseconds(1000);
    if (!findByRuntimeId(walker.get(), root.get(), runtimeId, until, found)) return false;
    elementHandleCache().put(runtimeId, found.get());
    return true;
}

std::string lowercased(const char* text) {
    std::string out = text ? text : "";
    for (char& c : out) {
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    return out;
}

// One element alone. `knownAs`: the id it was asked for by.
char* singleJson(IUIAutomation* uia, IUIAutomationElement* element, const char* knownAs = nullptr) {
    ComPtr<IUIAutomationTreeWalker> walker;
    if (FAILED(uia->get_ControlViewWalker(walker.out())) || !walker) return nullptr;
    auto cache = makeCacheRequest(uia);
    ComPtr<IUIAutomationElement> focused;
    const NodeInfo node = readNode(element, cache.get(), 0, focusedRuntimeId(uia, walker.get(), focused),
                                   knownAs ? knownAs : elementId(walker.get(), element));
    return node.answered ? dupJson(elementJson(node)) : nullptr;
}

// --- What an element says of itself, asked again and again --------------

struct HeldElement {
    ComPtr<IUIAutomationElement> element;
    ComPtr<IUIAutomationCacheRequest> questions;
    bool isPage = false;
};

// --- Asked of one element, right before a step -------------------------
// Only of one that was read: what is not known any more is not looked for. All of the answer or none.

bool isSecret(IUIAutomationElement* element) {
    BOOL password = TRUE;
    return FAILED(element->get_CurrentIsPassword(&password)) || password;
}

std::wstring textOf(IUIAutomationTextRange* range, int longest) {
    BSTR text = nullptr;
    if (FAILED(range->GetText(longest, &text)) || !text) return L"";
    std::wstring out(text, SysStringLen(text));
    SysFreeString(text);
    return out;
}

std::string utf8(const std::wstring& text) {
    if (text.empty()) return "";
    const int needed = WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), nullptr, 0, nullptr, nullptr);
    std::string out(static_cast<size_t>((std::max)(needed, 0)), '\0');
    WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()), out.data(), needed, nullptr, nullptr);
    return out;
}

// The control of Windows itself, which counts its text in the units it is read in. Nil for any other.
HWND plainEdit(IUIAutomationElement* element) {
    UIA_HWND window = nullptr;
    wchar_t name[8] = L"";
    if (FAILED(element->get_CurrentNativeWindowHandle(&window)) || !window) return nullptr;
    GetClassNameW(static_cast<HWND>(window), name, ARRAYSIZE(name));
    return _wcsicmp(name, L"Edit") == 0 ? static_cast<HWND>(window) : nullptr;
}

bool ask(HWND window, UINT message, WPARAM wide, LPARAM low) {
    DWORD_PTR answer = 0;
    return SendMessageTimeoutW(window, message, wide, low, SMTO_ABORTIFHUNG | SMTO_BLOCK, 500, &answer) != 0;
}

// What a text holds and what is selected in it, counted in UTF-16 units of that very text.
struct Writing {
    ComPtr<IUIAutomationTextPattern> pattern;
    ComPtr<IUIAutomationTextRange> all;
    HWND edit = nullptr;
    std::wstring text, selected;
    int start = -1, end = -1;
};

bool readWriting(IUIAutomationElement* element, Writing& out) {
    if (isSecret(element)) return false;
    if ((out.edit = plainEdit(element))) {
        DWORD start = 0, end = 0;
        if (!ask(out.edit, EM_GETSEL, reinterpret_cast<WPARAM>(&start), reinterpret_cast<LPARAM>(&end))) return false;
        if (GetWindowLongW(out.edit, GWL_STYLE) & ES_PASSWORD) return false;
        const int length = GetWindowTextLengthW(out.edit);
        if (length < 0 || length > kLongestText) return false;
        out.text.resize(static_cast<size_t>(length) + 1);
        out.text.resize(static_cast<size_t>(GetWindowTextW(out.edit, out.text.data(), length + 1)));
        if (start > end || end > out.text.size()) return false;
        out.start = static_cast<int>(start);
        out.end = static_cast<int>(end);
        out.selected = out.text.substr(start, end - start);
        return true;
    }
    if (FAILED(element->GetCurrentPatternAs(UIA_TextPatternId, __uuidof(IUIAutomationTextPattern), reinterpret_cast<void**>(out.pattern.out()))) || !out.pattern
        || FAILED(out.pattern->get_DocumentRange(out.all.out())) || !out.all) return false;
    out.text = textOf(out.all.get(), kLongestText + 1);
    if (out.text.size() > static_cast<size_t>(kLongestText)) return false;
    ComPtr<IUIAutomationTextRangeArray> chosen;
    ComPtr<IUIAutomationTextRange> range, before;
    int count = 0;
    // Several at once, or none that it tells: where the next letter goes is not known.
    if (FAILED(out.pattern->GetSelection(chosen.out())) || !chosen || FAILED(chosen->get_Length(&count)) || count != 1
        || FAILED(chosen->GetElement(0, range.out())) || !range || FAILED(out.all->Clone(before.out())) || !before
        || FAILED(before->MoveEndpointByRange(TextPatternRangeEndpoint_End, range.get(), TextPatternRangeEndpoint_Start))) return true;
    const std::wstring head = textOf(before.get(), -1);
    out.selected = textOf(range.get(), -1);
    // A program that tells one text for all of it and another for a part of it cannot be counted in.
    if (out.text.compare(0, head.size(), head) != 0 || out.text.compare(head.size(), out.selected.size(), out.selected) != 0) return true;
    out.start = static_cast<int>(head.size());
    out.end = out.start + static_cast<int>(out.selected.size());
    return true;
}

// Moves one end of `range` to `place`, counted as in `writing.text`. A program moves by letters of its own: an emoji or the end of a
// line may be one or two. What is before the place tells how far it went.
bool moveEnd(const Writing& writing, IUIAutomationTextRange* range, TextPatternRangeEndpoint end, int place) {
    const auto letters = [&](int from, int to) {
        int count = 0;
        for (int i = from; i < to; ++i) {
            const wchar_t unit = writing.text[static_cast<size_t>(i)];
            if (!IS_LOW_SURROGATE(unit) && !(unit == L'\n' && i > 0 && writing.text[static_cast<size_t>(i) - 1] == L'\r')) ++count;
        }
        return count;
    };
    ComPtr<IUIAutomationTextRange> head;
    if (FAILED(writing.all->Clone(head.out())) || !head
        || FAILED(head->MoveEndpointByRange(TextPatternRangeEndpoint_End, writing.all.get(), TextPatternRangeEndpoint_Start))) return false;
    int at = 0;
    for (int round = 0; round < 6; ++round) {
        if (at == place) return SUCCEEDED(range->MoveEndpointByRange(end, head.get(), TextPatternRangeEndpoint_End));
        const int steps = at < place ? letters(at, place) : -letters(place, at);
        int moved = 0;
        if (steps == 0 || FAILED(head->MoveEndpointByUnit(TextPatternRangeEndpoint_End, TextUnit_Character, steps, &moved)) || moved == 0) return false;
        const std::wstring now = textOf(head.get(), -1);
        if (writing.text.compare(0, now.size(), now) != 0) return false;
        at = static_cast<int>(now.size());
    }
    return false;
}

// What someone writes in, whatever a page calls it, with what a page or a document is too: whoever asks tells them apart.
ComPtr<IUIAutomationCondition> writtenIn(IUIAutomation* uia) {
    const auto is = [uia](PROPERTYID property, VARTYPE type, long value) { return isEqual(uia, property, type, value); };
    const auto kind = either(uia, either(uia, is(UIA_ControlTypePropertyId, VT_I4, UIA_EditControlTypeId), is(UIA_ControlTypePropertyId, VT_I4, UIA_ComboBoxControlTypeId)),
                             is(UIA_ControlTypePropertyId, VT_I4, UIA_DocumentControlTypeId));
    // A part of a page that takes text is told as a group.
    const auto writable = either(uia, is(UIA_IsTextEditPatternAvailablePropertyId, VT_BOOL, 1),
                                 both(uia, is(UIA_IsValuePatternAvailablePropertyId, VT_BOOL, 1), is(UIA_ValueIsReadOnlyPropertyId, VT_BOOL, 0)));
    const auto taking = both(uia, writable, is(UIA_IsKeyboardFocusablePropertyId, VT_BOOL, 1));
    return either(uia, kind, taking);
}

// The page an element is in, the outermost one when there is one inside another, else its window. Null when it does not answer.
ComPtr<IUIAutomationElement> wholeAround(IUIAutomation* uia, IUIAutomationElement* element) {
    ComPtr<IUIAutomationTreeWalker> walker;
    ComPtr<IUIAutomationElement> page, cursor;
    if (FAILED(uia->get_ControlViewWalker(walker.out())) || !walker) return page;
    element->AddRef();
    cursor.ptr = element;
    for (int level = 0; level < 64; ++level) {
        NodeInfo node;
        CONTROLTYPEID type = 0;
        BSTR framework = nullptr;
        UIA_HWND window = nullptr;
        if (FAILED(cursor->get_CurrentControlType(&type)) || FAILED(cursor->get_CurrentFrameworkId(&framework))) return ComPtr<IUIAutomationElement>();
        node.controlType = type;
        node.framework = utf8FromBSTR(framework);
        SysFreeString(framework);
        if (isWebDocument(node)) {
            cursor->AddRef();
            page = ComPtr<IUIAutomationElement>(cursor.get());
        }
        cursor->get_CurrentNativeWindowHandle(&window);
        if (window && GetAncestor(static_cast<HWND>(window), GA_ROOT) == window) return page ? std::move(page) : std::move(cursor);
        ComPtr<IUIAutomationElement> holder;
        if (FAILED(walker->GetParentElement(cursor.get(), holder.out())) || !holder) break;
        cursor = std::move(holder);
    }
    return ComPtr<IUIAutomationElement>();
}

// --- Everything there is, seen or not, a part at a time ----------------
// To look for orders hidden in a page. What is left waits here, and the next part goes on from it, in the order of the tree.

struct Sweep {
    struct Left { ComPtr<IUIAutomationElement> element; int depth; int parent; std::string id; };
    ComPtr<IUIAutomationTreeWalker> walker;
    ComPtr<IUIAutomationCondition> inView;
    ComPtr<IUIAutomationCacheRequest> cache;
    // The next one last.
    std::vector<Left> left;
    int told = 0;
    bool missed = false;
};

// What holds nothing more to read.
bool isLeaf(int controlType) { return controlType == UIA_TextControlTypeId || controlType == UIA_ScrollBarControlTypeId || controlType == UIA_SeparatorControlTypeId; }

// --- What changes in a program ------------------------------------------
// Two sources, on threads of their own and only while somebody listens. The hook of Windows is in place at once and costs next to
// nothing: browsers and older programs tell everything there. What is drawn with XAML or WPF tells only UI Automation, whose
// handlers take tens of milliseconds to put in place and may hang with the program: nobody waits for them.

enum ChangeKind { kTree = 0, kFocus = 1, kValue = 2, kWindowOpened = 3, kWindowClosed = 4, kCameToFront = 5, kLeftFront = 6 };

struct ChangeWatcher {
    // Held while the callback runs: once `versailles_uia_events_stop` returns it is never called again.
    std::recursive_mutex mutex;
    versailles_uia_event_callback callback = nullptr;
    void* context = nullptr;
    std::chrono::steady_clock::time_point lastTold[kValue + 1] = {};

    // 0 for every program.
    DWORD program = 0;
    DWORD hookThread = 0;
    std::atomic<bool> hearsWindows{false};
    // Also when nothing is drawn in a way that needs it.
    std::atomic<bool> hearsDrawn{false};
    const std::chrono::steady_clock::time_point asked = std::chrono::steady_clock::now();
    std::atomic<int> took{0};
    HANDLE inPlace = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    HANDLE stopping = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    HANDLE moreToHear = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    std::mutex toHearMutex;
    std::vector<HWND> toHear;

    // Only the thread of the hook.
    bool isInFront = false;
    std::unordered_set<HWND> windows, heard;

    ~ChangeWatcher() {
        for (HANDLE event : {inPlace, stopping, moreToHear}) if (event) CloseHandle(event);
    }

    void hearEverything() {
        took = static_cast<int>(std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - asked).count());
        hearsDrawn = true;
    }

    void tell(int kind, DWORD from) {
        std::lock_guard<std::recursive_mutex> lock(mutex);
        if (!callback) return;
        if (kind <= kValue) {
            // They come by the hundred when a page is built: the ones that come together are told once.
            const auto now = std::chrono::steady_clock::now();
            if (now - lastTold[kind] < std::chrono::milliseconds(20)) return;
            lastTold[kind] = now;
        }
        callback(kind, static_cast<int32_t>(from != 0 ? from : program), nullptr, context);
    }
};

// The program whose content a window shows. A Store app draws inside a frame that belongs to another one, the same for all.
DWORD programOf(HWND window) {
    DWORD program = 0;
    if (!window) return 0;
    wchar_t name[32] = L"";
    GetClassNameW(window, name, ARRAYSIZE(name));
    if (wcscmp(name, L"ApplicationFrameWindow") == 0) {
        if (const HWND inside = FindWindowExW(window, nullptr, L"Windows.UI.Core.CoreWindow", nullptr)) window = inside;
    }
    GetWindowThreadProcessId(window, &program);
    return program;
}

bool tellsWindows(HWND window) {
    wchar_t name[24] = L"";
    GetClassNameW(window, name, ARRAYSIZE(name));
    return wcsncmp(name, L"Chrome_WidgetWin_", 17) == 0 || wcscmp(name, L"MozillaWindowClass") == 0;
}

class DrawnListener final : public IUIAutomationEventHandler, public IUIAutomationPropertyChangedEventHandler,
                            public IUIAutomationStructureChangedEventHandler {
public:
    explicit DrawnListener(std::shared_ptr<ChangeWatcher> watcher) : watcher_(std::move(watcher)) {}

    IFACEMETHODIMP QueryInterface(REFIID wanted, void** out) override {
        if (!out) return E_POINTER;
        *out = nullptr;
        if (wanted == __uuidof(IUnknown) || wanted == __uuidof(IUIAutomationEventHandler)) *out = static_cast<IUIAutomationEventHandler*>(this);
        else if (wanted == __uuidof(IUIAutomationPropertyChangedEventHandler)) *out = static_cast<IUIAutomationPropertyChangedEventHandler*>(this);
        else if (wanted == __uuidof(IUIAutomationStructureChangedEventHandler)) *out = static_cast<IUIAutomationStructureChangedEventHandler*>(this);
        else return E_NOINTERFACE;
        AddRef();
        return S_OK;
    }
    IFACEMETHODIMP_(ULONG) AddRef() override { return ++references_; }
    IFACEMETHODIMP_(ULONG) Release() override {
        const ULONG left = --references_;
        if (left == 0) delete this;
        return left;
    }
    IFACEMETHODIMP HandleAutomationEvent(IUIAutomationElement*, EVENTID event) override {
        watcher_->tell(event == UIA_Text_TextChangedEventId || event == UIA_Selection_InvalidatedEventId
                       || event == UIA_SelectionItem_ElementSelectedEventId ? kValue : kTree, 0);
        return S_OK;
    }
    IFACEMETHODIMP HandlePropertyChangedEvent(IUIAutomationElement*, PROPERTYID property, VARIANT) override {
        watcher_->tell(property == UIA_NamePropertyId || property == UIA_IsEnabledPropertyId
                       || property == UIA_ExpandCollapseExpandCollapseStatePropertyId ? kTree : kValue, 0);
        return S_OK;
    }
    IFACEMETHODIMP HandleStructureChangedEvent(IUIAutomationElement*, StructureChangeType, SAFEARRAY*) override {
        watcher_->tell(kTree, 0);
        return S_OK;
    }

private:
    ~DrawnListener() = default;
    std::atomic<ULONG> references_{1};
    std::shared_ptr<ChangeWatcher> watcher_;
};

DWORD WINAPI hearDrawn(LPVOID parameter) {
    const std::unique_ptr<std::shared_ptr<ChangeWatcher>> own(static_cast<std::shared_ptr<ChangeWatcher>*>(parameter));
    const std::shared_ptr<ChangeWatcher> watcher = *own;
    // One of its own: taking its handlers away touches nobody else's. Only this class has the group, added and taken away at once.
    ComPtr<IUIAutomation6> uia;
    ComPtr<IUIAutomationCacheRequest> nothing;
    ComPtr<IUIAutomationEventHandlerGroup> group;
    ComPtr<DrawnListener> listener(new DrawnListener(watcher));
    if (!sharedUIA() || FAILED(CoCreateInstance(__uuidof(CUIAutomation8), nullptr, CLSCTX_INPROC_SERVER, __uuidof(IUIAutomation6), reinterpret_cast<void**>(uia.out())))
        || FAILED(uia->CreateCacheRequest(nothing.out())) || FAILED(uia->CreateEventHandlerGroup(group.out()))) return 0;
    // Only that something changed is wanted, never what: no element is asked for.
    nothing->put_AutomationElementMode(AutomationElementMode_None);
    PROPERTYID properties[] = {
        UIA_NamePropertyId, UIA_IsEnabledPropertyId, UIA_ToggleToggleStatePropertyId, UIA_SelectionItemIsSelectedPropertyId,
        UIA_ValueValuePropertyId, UIA_RangeValueValuePropertyId, UIA_ExpandCollapseExpandCollapseStatePropertyId,
    };
    group->AddStructureChangedEventHandler(TreeScope_Subtree, nothing.get(), listener.get());
    group->AddPropertyChangedEventHandler(TreeScope_Subtree, nothing.get(), listener.get(), properties, ARRAYSIZE(properties));
    for (const EVENTID event : {UIA_Text_TextChangedEventId, UIA_Selection_InvalidatedEventId, UIA_SelectionItem_ElementSelectedEventId,
                                UIA_MenuOpenedEventId, UIA_MenuClosedEventId, UIA_LayoutInvalidatedEventId,
                                UIA_AsyncContentLoadedEventId, UIA_LiveRegionChangedEventId}) {
        group->AddAutomationEventHandler(event, TreeScope_Subtree, nothing.get(), listener.get());
    }
    std::vector<ComPtr<IUIAutomationElement>> heard;
    const HANDLE news[] = {watcher->stopping, watcher->moreToHear};
    while (WaitForMultipleObjects(2, news, FALSE, INFINITE) == WAIT_OBJECT_0 + 1) {
        std::vector<HWND> windows;
        {
            std::lock_guard<std::mutex> lock(watcher->toHearMutex);
            windows.swap(watcher->toHear);
        }
        bool all = true;
        for (const HWND window : windows) {
            ComPtr<IUIAutomationElement> element;
            if (FAILED(uia->ElementFromHandle(window, element.out())) || !element
                || FAILED(uia->AddEventHandlerGroup(element.get(), group.get()))) {
                all = all && !IsWindow(window);
                continue;
            }
            heard.push_back(std::move(element));
        }
        std::lock_guard<std::mutex> lock(watcher->toHearMutex);
        if (all && watcher->toHear.empty()) watcher->hearEverything();
    }
    for (const auto& element : heard) uia->RemoveEventHandlerGroup(element.get(), group.get());
    return 0;
}

thread_local const std::shared_ptr<ChangeWatcher>* hookWatcher = nullptr;

// The window a person sees is the one whose drawing is listened to; the others, once they come to the front.
void hearWindow(const std::shared_ptr<ChangeWatcher>& watcher, HWND window) {
    if (!window || tellsWindows(window) || !watcher->heard.insert(window).second) return;
    watcher->hearsDrawn = false;
    if (watcher->heard.size() == 1) {
        auto* own = new std::shared_ptr<ChangeWatcher>(watcher);
        if (const HANDLE thread = CreateThread(nullptr, 0, hearDrawn, own, 0, nullptr)) CloseHandle(thread);
        else delete own;
    }
    {
        std::lock_guard<std::mutex> lock(watcher->toHearMutex);
        watcher->toHear.push_back(window);
    }
    SetEvent(watcher->moreToHear);
}

void CALLBACK heardFromWindows(HWINEVENTHOOK, DWORD event, HWND window, LONG object, LONG child, DWORD, DWORD) {
    if (!hookWatcher) return;
    const std::shared_ptr<ChangeWatcher>& watcher = *hookWatcher;
    if (event == EVENT_SYSTEM_FOREGROUND) {
        const DWORD program = programOf(window);
        const bool isInFront = watcher->program == 0 || program == watcher->program;
        // From one of its windows to another it did not come from anywhere.
        const bool stays = isInFront && watcher->isInFront && watcher->program != 0;
        if (isInFront) watcher->tell(stays ? kFocus : kCameToFront, program);
        else if (watcher->isInFront) watcher->tell(kLeftFront, watcher->program);
        watcher->isInFront = isInFront;
        if (isInFront && watcher->program != 0) hearWindow(watcher, window);
        return;
    }
    // The blinking cursor, the mouse and the sounds change nothing that is read.
    if (object == OBJID_CARET || object == OBJID_CURSOR || object == OBJID_SOUND || event == EVENT_OBJECT_CREATE) return;
    const bool isWindow = object == OBJID_WINDOW && child == CHILDID_SELF && window;
    DWORD program = 0;
    if (window) GetWindowThreadProcessId(window, &program);
    switch (event) {
        case EVENT_OBJECT_SHOW:
            if (isWindow && isWorkedIn(window) && watcher->windows.insert(window).second) return watcher->tell(kWindowOpened, program);
            break;
        case EVENT_OBJECT_HIDE: case EVENT_OBJECT_DESTROY:
            if (isWindow && watcher->windows.erase(window) > 0) return watcher->tell(kWindowClosed, program);
            break;
        case EVENT_OBJECT_FOCUS:
            return watcher->tell(kFocus, program);
        case EVENT_OBJECT_VALUECHANGE: case EVENT_OBJECT_SELECTION: case EVENT_OBJECT_SELECTIONADD: case EVENT_OBJECT_SELECTIONREMOVE:
        case EVENT_OBJECT_SELECTIONWITHIN: case EVENT_OBJECT_TEXTSELECTIONCHANGED:
            return watcher->tell(kValue, program);
        case EVENT_OBJECT_LOCATIONCHANGE:
            // Of a window that opens sliding, or is moved: what is in it moves with it.
            if (!isWindow) return;
            break;
        case EVENT_OBJECT_REORDER: case EVENT_OBJECT_STATECHANGE: case EVENT_OBJECT_NAMECHANGE: case EVENT_OBJECT_CONTENTSCROLLED:
        case EVENT_OBJECT_LIVEREGIONCHANGED:
            break;
        default:
            return;
    }
    watcher->tell(kTree, program);
}

DWORD WINAPI hearWindows(LPVOID parameter) {
    const std::unique_ptr<std::shared_ptr<ChangeWatcher>> own(static_cast<std::shared_ptr<ChangeWatcher>*>(parameter));
    hookWatcher = own.get();
    ChangeWatcher& watcher = **own;
    // So that the message that ends this one has where to arrive.
    MSG message;
    PeekMessageW(&message, nullptr, WM_USER, WM_USER, PM_NOREMOVE);
    const DWORD flags = WINEVENT_OUTOFCONTEXT | (watcher.program == GetCurrentProcessId() ? 0 : WINEVENT_SKIPOWNPROCESS);
    const HWINEVENTHOOK hooks[] = {
        // Of any program: that it left the front is told by the one that came.
        SetWinEventHook(EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND, nullptr, heardFromWindows, 0, 0, WINEVENT_OUTOFCONTEXT),
        SetWinEventHook(EVENT_OBJECT_CREATE, EVENT_OBJECT_VALUECHANGE, nullptr, heardFromWindows, watcher.program, 0, flags),
        SetWinEventHook(EVENT_OBJECT_TEXTSELECTIONCHANGED, EVENT_OBJECT_LIVEREGIONCHANGED, nullptr, heardFromWindows, watcher.program, 0, flags),
    };
    // After the hook, which only speaks once messages are taken: nothing that opens meanwhile is missed.
    EnumWindows([](HWND window, LPARAM parameter) -> BOOL {
        auto& watcher = *reinterpret_cast<ChangeWatcher*>(parameter);
        if (isWorkedIn(window) && (watcher.program == 0 || programOf(window) == watcher.program)) watcher.windows.insert(window);
        return TRUE;
    }, reinterpret_cast<LPARAM>(&watcher));
    const HWND front = GetForegroundWindow();
    watcher.isInFront = watcher.program != 0 && programOf(front) == watcher.program;
    watcher.hearsWindows = std::all_of(std::begin(hooks), std::end(hooks), [](HWINEVENTHOOK hook) { return hook != nullptr; });
    watcher.hearEverything();
    if (watcher.isInFront) hearWindow(*own, front);
    SetEvent(watcher.inPlace);

    while (GetMessageW(&message, nullptr, 0, 0) > 0) DispatchMessageW(&message);
    for (const HWINEVENTHOOK hook : hooks) if (hook) UnhookWinEvent(hook);
    hookWatcher = nullptr;
    return 0;
}

} // namespace

extern "C" {

int versailles_uia_notify(uintptr_t hwnd, const char* text_utf8) {
    BOOL active = FALSE;
    if (!hwnd || !text_utf8 || !*text_utf8
        || !SystemParametersInfoW(SPI_GETSCREENREADER, 0, &active, 0) || !active) return 0;
    IRawElementProviderSimple* provider = nullptr;
    if (FAILED(UiaHostProviderFromHwnd(reinterpret_cast<HWND>(hwnd), &provider)) || !provider) return 0;
    BSTR text = bstrFromUtf8(text_utf8);
    BSTR activity = SysAllocString(L"Versailles");
    const HRESULT result = text && activity
        ? UiaRaiseNotificationEvent(provider, NotificationKind_ItemAdded,
                                    NotificationProcessing_ImportantMostRecent, text, activity)
        : E_OUTOFMEMORY;
    if (text) SysFreeString(text);
    if (activity) SysFreeString(activity);
    provider->Release();
    return SUCCEEDED(result) ? 1 : 0;
}

char* versailles_uia_snapshot_for_window(uintptr_t hwnd, int max_elements, int max_in_page, int max_depth, int interactive_only, int include_offscreen) {
    return versailles_uia_snapshot_for_windows(&hwnd, 1, max_elements, max_in_page, max_depth, interactive_only, include_offscreen, 0);
}

char* versailles_uia_snapshot_for_windows(const uintptr_t* hwnds, int count, int max_elements, int max_in_page, int max_depth,
                                          int interactive_only, int include_offscreen, int options) {
    try {
        ComPtr<IUIAutomationElement> root;
        // A look at the window alone does not wait for its page.
        if (!hwnds || count < 1 || !windowElement(sharedUIA(), hwnds[0], root, max_depth != 0)) return nullptr;
        return snapshotJson(root.get(), hwnds + 1, count - 1, max_elements, max_in_page, max_depth, interactive_only, include_offscreen, options);
    } catch (...) {
        return nullptr;
    }
}

char* versailles_uia_snapshot_of_element(const char* runtime_id, int max_elements, int max_depth) {
    try {
        ComPtr<IUIAutomationElement> element;
        if (!resolveElement(runtime_id ? runtime_id : "", element)) return nullptr;
        return snapshotJson(element.get(), nullptr, 0, max_elements, 0, max_depth, 0, 0);
    } catch (...) {
        return nullptr;
    }
}

char* versailles_uia_snapshot_desktop(int max_elements, int max_in_page, int max_depth, int interactive_only, int include_offscreen) {
    try {
        IUIAutomation* uia = sharedUIA();
        if (!uia) return nullptr;
        ComPtr<IUIAutomationElement> root;
        if (FAILED(uia->GetRootElement(root.out())) || !root) return nullptr;
        return snapshotJson(root.get(), nullptr, 0, max_elements, max_in_page, max_depth, interactive_only, include_offscreen);
    } catch (...) {
        return nullptr;
    }
}

char* versailles_uia_element_from_point(int x, int y) {
    try {
        IUIAutomation* uia = sharedUIA();
        if (!uia) return nullptr;
        POINT point{x, y};
        ComPtr<IUIAutomationElement> element;
        if (FAILED(uia->ElementFromPoint(point, element.out())) || !element) return nullptr;
        return singleJson(uia, element.get());
    } catch (...) {
        return nullptr;
    }
}

char* versailles_uia_element_by_runtime_id(const char* runtime_id) {
    try {
        ComPtr<IUIAutomationElement> element;
        if (!resolveElement(runtime_id ? runtime_id : "", element)) return nullptr;
        return singleJson(sharedUIA(), element.get(), runtime_id);
    } catch (...) {
        return nullptr;
    }
}

// An item of a list of Windows itself: a file in the Explorer or in the window that asks for one, a line of a classic program.
// Its Invoke is the double click, which opens it; one click only chooses it.
static bool isItemOpenedByTwoClicks(IUIAutomationElement* element) {
    CONTROLTYPEID kind = 0;
    if (FAILED(element->get_CurrentControlType(&kind))
        || (kind != UIA_ListItemControlTypeId && kind != UIA_DataItemControlTypeId && kind != UIA_TreeItemControlTypeId)) return false;
    BSTR read = nullptr;
    if (FAILED(element->get_CurrentFrameworkId(&read)) || !read) return false;
    const std::wstring framework(read, SysStringLen(read));
    SysFreeString(read);
    return framework == L"DirectUI" || framework == L"Win32";
}

// What is typed next goes to the item too, as after a click by hand; a window that is behind stays there.
static int chooseItem(IUIAutomationElement* element) {
    ComPtr<IUIAutomationSelectionItemPattern> item;
    if (!(SUCCEEDED(element->GetCurrentPatternAs(UIA_SelectionItemPatternId, __uuidof(IUIAutomationSelectionItemPattern), reinterpret_cast<void**>(item.out()))) && item)) return 2;
    int owner = 0;
    DWORD front = 0;
    GetWindowThreadProcessId(GetForegroundWindow(), &front);
    if (SUCCEEDED(element->get_CurrentProcessId(&owner)) && front == static_cast<DWORD>(owner)) element->SetFocus();
    return SUCCEEDED(item->Select()) ? 0 : 3;
}

int versailles_uia_perform(const char* runtime_id, const char* action) {
    try {
        ComPtr<IUIAutomationElement> element;
        if (!resolveElement(runtime_id ? runtime_id : "", element)) return 1;
        std::string name = lowercased(action);
        if (name == "setfocus" || name == "focus" || name == "axfocus") {
            return SUCCEEDED(element->SetFocus()) ? 0 : 3;
        }
        if (name == "invoke" || name == "axpress" || name == "press" || name == "click" || name == "axconfirm" || name == "confirm") {
            if (isItemOpenedByTwoClicks(element.get())) return chooseItem(element.get());
            ComPtr<IUIAutomationInvokePattern> invoke;
            if (SUCCEEDED(element->GetCurrentPatternAs(UIA_InvokePatternId, __uuidof(IUIAutomationInvokePattern), reinterpret_cast<void**>(invoke.out()))) && invoke) {
                return SUCCEEDED(invoke->Invoke()) ? 0 : 3;
            }
            ComPtr<IUIAutomationTogglePattern> toggle;
            if (SUCCEEDED(element->GetCurrentPatternAs(UIA_TogglePatternId, __uuidof(IUIAutomationTogglePattern), reinterpret_cast<void**>(toggle.out()))) && toggle) {
                return SUCCEEDED(toggle->Toggle()) ? 0 : 3;
            }
            // A tab or a list item is pressed by selecting it.
            ComPtr<IUIAutomationSelectionItemPattern> item;
            if (SUCCEEDED(element->GetCurrentPatternAs(UIA_SelectionItemPatternId, __uuidof(IUIAutomationSelectionItemPattern), reinterpret_cast<void**>(item.out()))) && item) {
                return SUCCEEDED(item->Select()) ? 0 : 3;
            }
            return 2;
        }
        if (name == "axincrement" || name == "axdecrement") {
            ComPtr<IUIAutomationRangeValuePattern> range;
            double value = 0, step = 0, low = 0, high = 0;
            if (!(SUCCEEDED(element->GetCurrentPatternAs(UIA_RangeValuePatternId, __uuidof(IUIAutomationRangeValuePattern), reinterpret_cast<void**>(range.out()))) && range)
                || FAILED(range->get_CurrentValue(&value)) || FAILED(range->get_CurrentMinimum(&low))
                || FAILED(range->get_CurrentMaximum(&high)) || !(high > low)) return 2;
            if (FAILED(range->get_CurrentSmallChange(&step)) || !(step > 0)) step = (high - low) / 20;
            value += name == "axincrement" ? step : -step;
            return SUCCEEDED(range->SetValue((std::min)(high, (std::max)(low, value)))) ? 0 : 3;
        }
        if (name == "toggle" || name == "axtoggle") {
            ComPtr<IUIAutomationTogglePattern> toggle;
            if (!(SUCCEEDED(element->GetCurrentPatternAs(UIA_TogglePatternId, __uuidof(IUIAutomationTogglePattern), reinterpret_cast<void**>(toggle.out()))) && toggle)) return 2;
            return SUCCEEDED(toggle->Toggle()) ? 0 : 3;
        }
        if (name == "expand" || name == "collapse" || name == "expandcollapse" || name == "axexpand" || name == "axcollapse") {
            ComPtr<IUIAutomationExpandCollapsePattern> pattern;
            if (!(SUCCEEDED(element->GetCurrentPatternAs(UIA_ExpandCollapsePatternId, __uuidof(IUIAutomationExpandCollapsePattern), reinterpret_cast<void**>(pattern.out()))) && pattern)) return 2;
            if (name == "expand" || name == "axexpand") return SUCCEEDED(pattern->Expand()) ? 0 : 3;
            if (name == "collapse" || name == "axcollapse") return SUCCEEDED(pattern->Collapse()) ? 0 : 3;
            ExpandCollapseState state = ExpandCollapseState_LeafNode;
            if (FAILED(pattern->get_CurrentExpandCollapseState(&state))) return 3;
            if (state == ExpandCollapseState_Collapsed) return SUCCEEDED(pattern->Expand()) ? 0 : 3;
            if (state == ExpandCollapseState_Expanded || state == ExpandCollapseState_PartiallyExpanded) {
                return SUCCEEDED(pattern->Collapse()) ? 0 : 3;
            }
            return 2;
        }
        if (name == "select" || name == "axselect") {
            return chooseItem(element.get());
        }
        if (name == "scrollintoview" || name == "axscrolltovisible") {
            ComPtr<IUIAutomationScrollItemPattern> pattern;
            if (!(SUCCEEDED(element->GetCurrentPatternAs(UIA_ScrollItemPatternId, __uuidof(IUIAutomationScrollItemPattern), reinterpret_cast<void**>(pattern.out()))) && pattern)) return 2;
            return SUCCEEDED(pattern->ScrollIntoView()) ? 0 : 3;
        }
        return 2;
    } catch (...) {
        return 3;
    }
}

int versailles_uia_set_value(const char* runtime_id, const char* value_utf8) {
    try {
        ComPtr<IUIAutomationElement> element;
        if (!resolveElement(runtime_id ? runtime_id : "", element)) return 1;
        BSTR value = bstrFromUtf8(value_utf8 ? value_utf8 : "");
        int result = 2;
        ComPtr<IUIAutomationValuePattern> pattern;
        if (SUCCEEDED(element->GetCurrentPatternAs(UIA_ValuePatternId, __uuidof(IUIAutomationValuePattern), reinterpret_cast<void**>(pattern.out()))) && pattern) {
            result = SUCCEEDED(pattern->SetValue(value)) ? 0 : 3;
        } else {
            ComPtr<IUIAutomationRangeValuePattern> range;
            if (SUCCEEDED(element->GetCurrentPatternAs(UIA_RangeValuePatternId, __uuidof(IUIAutomationRangeValuePattern), reinterpret_cast<void**>(range.out()))) && range) {
                const char* text = value_utf8 ? value_utf8 : "";
                char* endPtr = nullptr;
                double parsed = std::strtod(text, &endPtr);
                // Unparseable input must not silently set the range to 0.
                result = endPtr == text ? 2 : (SUCCEEDED(range->SetValue(parsed)) ? 0 : 3);
            }
            // No WM_SETTEXT fallback: NativeWindowHandle is often the
            // top-level/container HWND, so writing to it could rename the
            // window or hit a control other than the pinned element.
        }
        SysFreeString(value);
        return result;
    } catch (...) {
        return 3;
    }
}

int versailles_uia_set_focus(const char* runtime_id) {
    try {
        ComPtr<IUIAutomationElement> element;
        if (!resolveElement(runtime_id ? runtime_id : "", element)) return 1;
        return SUCCEEDED(element->SetFocus()) ? 0 : 3;
    } catch (...) {
        return 3;
    }
}

char* versailles_uia_focused_element(void) {
    try {
        IUIAutomation* uia = sharedUIA();
        if (!uia) return nullptr;
        ComPtr<IUIAutomationElement> element;
        if (FAILED(uia->GetFocusedElement(element.out())) || !element) return nullptr;
        return singleJson(uia, element.get());
    } catch (...) {
        return nullptr;
    }
}

char* versailles_uia_page_address(uintptr_t hwnd) {
    try {
        IUIAutomation* uia = sharedUIA();
        ComPtr<IUIAutomationElement> root;
        if (!windowElement(uia, hwnd, root)) return nullptr;
        VARIANT type, no;
        type.vt = VT_I4;
        type.lVal = UIA_DocumentControlTypeId;
        no.vt = VT_BOOL;
        no.boolVal = VARIANT_FALSE;
        ComPtr<IUIAutomationCondition> isDocument, isShown, both;
        if (FAILED(uia->CreatePropertyCondition(UIA_ControlTypePropertyId, type, isDocument.out()))
            || FAILED(uia->CreatePropertyCondition(UIA_IsOffscreenPropertyId, no, isShown.out()))
            || FAILED(uia->CreateAndCondition(isDocument.get(), isShown.get(), both.out()))) return nullptr;
        ComPtr<IUIAutomationElement> page;
        const auto turn = rowsTurn(root.get());
        if (FAILED(root->FindFirst(TreeScope_Subtree, both.get(), page.out())) || !page) return nullptr;
        auto cache = makeCacheRequest(uia);
        NodeInfo node = readNode(page.get(), cache.get(), 0, "", "");
        return isWebDocument(node) ? dupJson(elementJson(node)) : nullptr;
    } catch (...) {
        return nullptr;
    }
}

void versailles_uia_forget_pages(unsigned int patience_ms) {
    std::lock_guard<std::mutex> lock(pagesMutex);
    pages.clear();
    pagePatience = patience_ms ? patience_ms : PAGE_PATIENCE_MS;
}

// How many password fields were written, or -1 when they could not be checked: a program that does not answer, a
// page that did not come yet, a read that fails, or a field with no usable position. Zero is a checked window with no
// password fields. The three answers differ in what the caller may show: only a complete read may leave the window
// unpainted.
int versailles_uia_password_rects(uintptr_t hwnd, double* rects, int capacity) {
    try {
        IUIAutomation* uia = sharedUIA();
        ComPtr<IUIAutomationElement> root;
        ComPtr<IUIAutomationCacheRequest> cache;
        ComPtr<IUIAutomationCondition> isPassword;
        ComPtr<IUIAutomationElementArray> fields;
        VARIANT yes;
        yes.vt = VT_BOOL;
        yes.boolVal = VARIANT_TRUE;
        bool isKnown = false;
        // Windows answers for a program that stopped answering only after a long wait: one that hung is not asked,
        // it is reported unchecked and covered whole, without holding the picture up.
        if (!uia || !rects || capacity < 0 || IsHungAppWindow(reinterpret_cast<HWND>(hwnd))
            || !windowElement(uia, hwnd, root, true, &isKnown) || !isKnown
            || FAILED(uia->CreateCacheRequest(cache.out())) || FAILED(cache->AddProperty(UIA_BoundingRectanglePropertyId))
            || FAILED(uia->CreatePropertyCondition(UIA_IsPasswordPropertyId, yes, isPassword.out()))) return -1;
        const auto turn = rowsTurn(root.get());
        if (FAILED(root->FindAllBuildCache(TreeScope_Descendants, isPassword.get(), cache.get(), fields.out())) || !fields) return -1;
        int length = 0, count = 0;
        if (FAILED(fields->get_Length(&length)) || length < 0) return -1;
        for (int i = 0; i < length && count < capacity; ++i) {
            ComPtr<IUIAutomationElement> field;
            RECT rect{};
            // A field whose position cannot be trusted makes the whole read unchecked: skipping it could leave a
            // secret showing.
            if (FAILED(fields->GetElement(i, field.out())) || !field || !cachedRect(field.get(), rect)
                || rect.right <= rect.left || rect.bottom <= rect.top) return -1;
            double* out = rects + 4 * count++;
            out[0] = rect.left;
            out[1] = rect.top;
            out[2] = rect.right - rect.left;
            out[3] = rect.bottom - rect.top;
        }
        return count;
    } catch (...) {
        return -1;
    }
}

uintptr_t versailles_uia_window_of(const char* runtime_id) {
    try {
        IUIAutomation* uia = sharedUIA();
        ComPtr<IUIAutomationTreeWalker> walker;
        ComPtr<IUIAutomationElement> cursor;
        if (!uia || FAILED(uia->get_ControlViewWalker(walker.out())) || !walker || !resolveElement(runtime_id ? runtime_id : "", cursor)) return 0;
        for (int level = 0; level < 64 && cursor; ++level) {
            UIA_HWND handle = nullptr;
            if (SUCCEEDED(cursor->get_CurrentNativeWindowHandle(&handle)) && handle) {
                return reinterpret_cast<uintptr_t>(GetAncestor(static_cast<HWND>(handle), GA_ROOT));
            }
            ComPtr<IUIAutomationElement> parent;
            if (FAILED(walker->GetParentElement(cursor.get(), parent.out()))) break;
            cursor = std::move(parent);
        }
        return 0;
    } catch (...) {
        return 0;
    }
}

int versailles_uia_same_window(const char* one_runtime_id, const char* other_runtime_id) {
    const uintptr_t one = versailles_uia_window_of(one_runtime_id);
    return one && one == versailles_uia_window_of(other_runtime_id) ? 1 : 0;
}

int versailles_uia_is_descendant_of(const char* ancestor_runtime_id, const char* descendant_runtime_id) {
    try {
        const std::string ancestorId = ancestor_runtime_id ? ancestor_runtime_id : "";
        const std::string descendantId = descendant_runtime_id ? descendant_runtime_id : "";
        if (ancestorId.empty() || descendantId.empty()) return 0;
        if (ancestorId == descendantId || descendantId.rfind(ancestorId + "/", 0) == 0) return 1;
        IUIAutomation* uia = sharedUIA();
        if (!uia) return 0;
        ComPtr<IUIAutomationElement> ancestor;
        ComPtr<IUIAutomationElement> descendant;
        if (!resolveElement(ancestorId, ancestor) || !resolveElement(descendantId, descendant)) return 0;
        ComPtr<IUIAutomationTreeWalker> walker;
        if (FAILED(uia->get_ControlViewWalker(walker.out())) || !walker) return 0;
        ComPtr<IUIAutomationElement> cursor;
        cursor.ptr = descendant.get();
        cursor.ptr->AddRef();
        for (int level = 0; level < 64 && cursor; ++level) {
            ComPtr<IUIAutomationElement> parent;
            if (FAILED(walker->GetParentElement(cursor.get(), parent.out())) || !parent) break;
            BOOL same = FALSE;
            if (SUCCEEDED(uia->CompareElements(parent.get(), ancestor.get(), &same)) && same) return 1;
            cursor = std::move(parent);
        }
        return 0;
    } catch (...) {
        return 0;
    }
}

void* versailles_uia_events_start(int32_t target_pid, versailles_uia_event_callback callback, void* context) {
    try {
        if (!callback) return nullptr;
        auto watcher = std::make_shared<ChangeWatcher>();
        if (!watcher->inPlace || !watcher->stopping || !watcher->moreToHear) return nullptr;
        watcher->callback = callback;
        watcher->context = context;
        watcher->program = target_pid > 0 ? static_cast<DWORD>(target_pid) : 0;
        auto* own = new std::shared_ptr<ChangeWatcher>(watcher);
        const HANDLE thread = CreateThread(nullptr, 0, hearWindows, own, 0, &watcher->hookThread);
        if (!thread) {
            delete own;
            return nullptr;
        }
        CloseHandle(thread);
        WaitForSingleObject(watcher->inPlace, 2000);
        return new std::shared_ptr<ChangeWatcher>(std::move(watcher));
    } catch (...) {
        return nullptr;
    }
}

int versailles_uia_events_ready(void* handle) {
    if (!handle) return -1;
    const ChangeWatcher& watcher = **static_cast<std::shared_ptr<ChangeWatcher>*>(handle);
    return watcher.hearsWindows && watcher.hearsDrawn ? watcher.took.load() : -1;
}

void versailles_uia_events_stop(void* handle) {
    try {
        const std::unique_ptr<std::shared_ptr<ChangeWatcher>> own(static_cast<std::shared_ptr<ChangeWatcher>*>(handle));
        if (!own) return;
        ChangeWatcher& watcher = **own;
        {
            std::lock_guard<std::recursive_mutex> lock(watcher.mutex);
            watcher.callback = nullptr;
        }
        // The threads end by themselves: one of them may be waiting for a program that does not answer.
        SetEvent(watcher.stopping);
        PostThreadMessageW(watcher.hookThread, WM_QUIT, 0, 0);
    } catch (...) {
    }
}

void* versailles_uia_hold(const char* runtime_id) {
    try {
        IUIAutomation* uia = sharedUIA();
        const std::string id = runtime_id ? runtime_id : "";
        auto held = std::make_unique<HeldElement>();
        // Only one that was just read: to look for it on the whole screen takes longer than the answer is worth.
        if (id.find('/') == std::string::npos) held->element.ptr = elementHandleCache().get(id);
        else resolveElement(id, held->element);
        if (!uia || !held->element || FAILED(uia->CreateCacheRequest(held->questions.out()))) return nullptr;
        CONTROLTYPEID type = 0;
        BSTR framework = nullptr;
        held->element->get_CurrentControlType(&type);
        held->element->get_CurrentFrameworkId(&framework);
        NodeInfo node;
        node.controlType = type;
        node.framework = utf8FromBSTR(framework);
        SysFreeString(framework);
        held->isPage = isWebDocument(node);
        for (const PROPERTYID property : {UIA_NamePropertyId, UIA_IsSelectionItemPatternAvailablePropertyId, UIA_SelectionItemIsSelectedPropertyId,
                                          UIA_IsTogglePatternAvailablePropertyId, UIA_ToggleToggleStatePropertyId,
                                          UIA_IsRangeValuePatternAvailablePropertyId, UIA_RangeValueValuePropertyId}) {
            held->questions->AddProperty(property);
        }
        // Of a page, its address and whether it is all loaded. Of anything else it is a text, which someone may have typed.
        if (held->isPage) {
            held->questions->AddProperty(UIA_ValueValuePropertyId);
            held->questions->AddProperty(UIA_AriaPropertiesPropertyId);
        }
        return held.release();
    } catch (...) {
        return nullptr;
    }
}

char* versailles_uia_signs(void* held_element) {
    try {
        const auto* held = static_cast<HeldElement*>(held_element);
        if (!held) return nullptr;
        ComPtr<IUIAutomationElement> now;
        const HRESULT answer = held->element->BuildUpdatedCache(held->questions.get(), now.out());
        if (answer == static_cast<HRESULT>(UIA_E_ELEMENTNOTAVAILABLE)) return dupJson("{\"gone\":true}");
        if (FAILED(answer) || !now) return nullptr;
        std::string name, address, aria;
        bool can = false, selected = false;
        int toggle = -1;
        double number = 0;
        std::string out = "{\"gone\":false";
        if (cachedString(now.get(), UIA_NamePropertyId, name) && !name.empty()) out += ",\"name\":\"" + jsonEscape(name) + "\"";
        if (cachedBool(now.get(), UIA_IsSelectionItemPatternAvailablePropertyId, can) && can
            && cachedBool(now.get(), UIA_SelectionItemIsSelectedPropertyId, selected)) {
            out += std::string(",\"selected\":") + (selected ? "true" : "false");
        }
        if (cachedBool(now.get(), UIA_IsTogglePatternAvailablePropertyId, can) && can
            && cachedInt(now.get(), UIA_ToggleToggleStatePropertyId, toggle)) {
            out += ",\"state\":" + std::to_string(toggle);
        } else if (cachedBool(now.get(), UIA_IsRangeValuePatternAvailablePropertyId, can) && can
                   && cachedDouble(now.get(), UIA_RangeValueValuePropertyId, number)) {
            out += ",\"state\":" + std::to_string(number);
        }
        if (held->isPage) {
            if (cachedString(now.get(), UIA_ValueValuePropertyId, address)) out += ",\"address\":\"" + jsonEscape(address) + "\"";
            if (cachedString(now.get(), UIA_AriaPropertiesPropertyId, aria))
                out += std::string(",\"loaded\":") + (aria.find("busy=true") != std::string::npos ? "false" : "true");
        }
        return dupJson(out + "}");
    } catch (...) {
        return nullptr;
    }
}

void* versailles_uia_sweep_start(const uintptr_t* hwnds, int count) {
    try {
        IUIAutomation* uia = sharedUIA();
        auto sweep = std::make_unique<Sweep>();
        if (!uia || !hwnds || count < 1 || FAILED(uia->get_ControlViewWalker(sweep->walker.out())) || !sweep->walker
            || FAILED(uia->get_ControlViewCondition(sweep->inView.out()))) return nullptr;
        sweep->cache = makeCacheRequest(uia);
        for (int i = count - 1; i >= 0; --i) {
            ComPtr<IUIAutomationElement> window, ready;
            if (!windowElement(uia, hwnds[i], window) || (i > 0 && !isApart(sweep->walker.get(), window.get()))
                || FAILED(window->BuildUpdatedCache(sweep->cache.get(), ready.out())) || !ready) {
                if (i == 0) return nullptr;
                continue;
            }
            sweep->left.push_back({std::move(ready), 0, -1, ""});
        }
        return sweep.release();
    } catch (...) {
        return nullptr;
    }
}

char* versailles_uia_sweep_next(void* handle, int max_elements, int milliseconds) {
    try {
        auto* sweep = static_cast<Sweep*>(handle);
        if (!sweep) return nullptr;
        const auto until = std::chrono::steady_clock::now() + std::chrono::milliseconds(milliseconds);
        std::vector<NodeInfo> nodes;
        while (!sweep->left.empty() && static_cast<int>(nodes.size()) < max_elements && std::chrono::steady_clock::now() < until) {
            Sweep::Left next = std::move(sweep->left.back());
            sweep->left.pop_back();
            NodeInfo node = readNode(next.element.get(), sweep->cache.get(), next.depth, "", next.id, true, false);
            node.parentIndex = next.parent;
            const int index = sweep->told++;
            if (!isLeaf(node.controlType)) {
                const auto turn = rowsTurn(next.element.get());
                ComPtr<IUIAutomationElementArray> all;
                int count = 0;
                const HRESULT asked = next.element->FindAllBuildCache(TreeScope_Children, sweep->inView.get(), sweep->cache.get(), all.out());
                // One that left meanwhile holds nothing. One that does not answer may.
                if (FAILED(asked) && asked != static_cast<HRESULT>(UIA_E_ELEMENTNOTAVAILABLE)) sweep->missed = true;
                if (all) all->get_Length(&count);
                for (int place = count - 1; place >= 0; --place) {
                    ComPtr<IUIAutomationElement> child;
                    if (SUCCEEDED(all->GetElement(place, child.out())) && child) sweep->left.push_back({std::move(child), next.depth + 1, index, placeId(node.runtimeId, place)});
                }
            }
            nodes.push_back(std::move(node));
        }
        return dupJson(elementsJson(nodes, !sweep->left.empty() || sweep->missed));
    } catch (...) {
        return nullptr;
    }
}

void versailles_uia_sweep_end(void* handle) {
    delete static_cast<Sweep*>(handle);
}

char* versailles_uia_link_address(const char* runtime_id) {
    try {
        ComPtr<IUIAutomationElement> element;
        CONTROLTYPEID type = 0;
        if (!resolveElement(runtime_id ? runtime_id : "", element, true) || FAILED(element->get_CurrentControlType(&type))
            || type != UIA_HyperlinkControlTypeId) return nullptr;
        for (const PROPERTYID property : {UIA_ValueValuePropertyId, UIA_LegacyIAccessibleValuePropertyId}) {
            VARIANT value;
            VariantInit(&value);
            std::string address;
            if (SUCCEEDED(element->GetCurrentPropertyValue(property, &value)) && value.vt == VT_BSTR) address = utf8FromBSTR(value.bstrVal);
            VariantClear(&value);
            if (!address.empty()) return dupJson(address);
        }
        return nullptr;
    } catch (...) {
        return nullptr;
    }
}

char* versailles_uia_writing(const char* runtime_id) {
    try {
        ComPtr<IUIAutomationElement> element;
        Writing writing;
        if (!resolveElement(runtime_id ? runtime_id : "", element, true) || !readWriting(element.get(), writing) || writing.start < 0) return nullptr;
        return dupJson("{\"text\":\"" + jsonEscape(utf8(writing.text)) + "\",\"selected\":\"" + jsonEscape(utf8(writing.selected)) + "\",\"start\":"
                       + std::to_string(writing.start) + ",\"end\":" + std::to_string(writing.end) + "}");
    } catch (...) {
        return nullptr;
    }
}

int versailles_uia_select_text(const char* runtime_id, int start, int end) {
    try {
        ComPtr<IUIAutomationElement> element;
        Writing writing;
        if (!resolveElement(runtime_id ? runtime_id : "", element, true) || !readWriting(element.get(), writing)) return 1;
        if (start < 0 || end < start || end > static_cast<int>(writing.text.size())) return 2;
        if (writing.edit) {
            if (!ask(writing.edit, EM_SETSEL, static_cast<WPARAM>(start), static_cast<LPARAM>(end))) return 3;
            ask(writing.edit, EM_SCROLLCARET, 0, 0);
            return 0;
        }
        ComPtr<IUIAutomationTextRange> range;
        // The far end first: an end that goes past the other takes it along.
        if (FAILED(writing.all->Clone(range.out())) || !range || !moveEnd(writing, range.get(), TextPatternRangeEndpoint_End, end)
            || !moveEnd(writing, range.get(), TextPatternRangeEndpoint_Start, start)) return 2;
        return SUCCEEDED(range->Select()) ? 0 : 3;
    } catch (...) {
        return 3;
    }
}

char* versailles_uia_selected_items(const char* runtime_id) {
    try {
        ComPtr<IUIAutomationElement> list, first;
        ComPtr<IUIAutomationSelectionPattern> pattern;
        ComPtr<IUIAutomationElementArray> chosen;
        int count = 0;
        if (!resolveElement(runtime_id ? runtime_id : "", list, true)
            || FAILED(list->GetCurrentPatternAs(UIA_SelectionPatternId, __uuidof(IUIAutomationSelectionPattern), reinterpret_cast<void**>(pattern.out()))) || !pattern
            || FAILED(pattern->GetCurrentSelection(chosen.out()))) return nullptr;
        if (chosen && FAILED(chosen->get_Length(&count))) return nullptr;
        // Some tell only the ones in sight, and how many there are apart.
        ComPtr<IUIAutomationSelectionPattern2> counted;
        int all = 0;
        if (SUCCEEDED(list->GetCurrentPatternAs(UIA_SelectionPattern2Id, __uuidof(IUIAutomationSelectionPattern2), reinterpret_cast<void**>(counted.out())))
            && counted && SUCCEEDED(counted->get_CurrentItemCount(&all))) count = (std::max)(count, all);
        // An old list with nothing selected tells the item its keys would start from.
        ComPtr<IUIAutomationSelectionItemPattern> only;
        BOOL isSelected = TRUE;
        if (count == 1 && chosen && SUCCEEDED(chosen->GetElement(0, first.out())) && first
            && SUCCEEDED(first->GetCurrentPatternAs(UIA_SelectionItemPatternId, __uuidof(IUIAutomationSelectionItemPattern), reinterpret_cast<void**>(only.out())))
            && only && SUCCEEDED(only->get_CurrentIsSelected(&isSelected)) && !isSelected) return dupJson("{\"count\":0,\"first\":null}");
        std::string id;
        if (chosen && SUCCEEDED(chosen->GetElement(0, first.out())) && first) {
            ComPtr<IUIAutomationTreeWalker> walker;
            if (FAILED(sharedUIA()->get_ControlViewWalker(walker.out())) || !walker) return nullptr;
            id = elementId(walker.get(), first.get());
            elementHandleCache().put(runtimeIdString(first.get()), first.get());
        }
        return dupJson("{\"count\":" + std::to_string(count) + ",\"first\":" + (id.empty() ? std::string("null") : "\"" + jsonEscape(id) + "\"") + "}");
    } catch (...) {
        return nullptr;
    }
}

char* versailles_uia_text_fields(const char* runtime_id, int most) {
    try {
        IUIAutomation* uia = sharedUIA();
        ComPtr<IUIAutomationElement> element;
        if (!uia || !resolveElement(runtime_id ? runtime_id : "", element, true)) return nullptr;
        const auto whole = wholeAround(uia, element.get());
        const auto wanted = writtenIn(uia);
        const auto cache = makeCacheRequest(uia);
        ComPtr<IUIAutomationElementArray> found;
        int count = 0;
        if (!whole || !wanted || !cache) return nullptr;
        const auto turn = rowsTurn(whole.get());
        // Fails when it takes longer than is waited for any question.
        if (FAILED(whole->FindAllBuildCache(TreeScope_Descendants, wanted.get(), cache.get(), found.out()))) return nullptr;
        if (found && FAILED(found->get_Length(&count))) return nullptr;
        if (count > most) return nullptr;
        std::vector<NodeInfo> fields;
        const auto until = std::chrono::steady_clock::now() + std::chrono::milliseconds(1000);
        for (int place = 0; place < count; ++place) {
            ComPtr<IUIAutomationElement> field;
            if (FAILED(found->GetElement(place, field.out())) || !field || std::chrono::steady_clock::now() > until) return nullptr;
            fields.push_back(readNode(field.get(), cache.get(), 0, "", "field-" + std::to_string(place), true));
        }
        return dupJson(elementsJson(fields));
    } catch (...) {
        return nullptr;
    }
}

char* versailles_uia_holders(const char* runtime_id) {
    try {
        IUIAutomation* uia = sharedUIA();
        ComPtr<IUIAutomationTreeWalker> walker;
        ComPtr<IUIAutomationElement> cursor;
        if (!uia || FAILED(uia->get_ControlViewWalker(walker.out())) || !walker || !resolveElement(runtime_id ? runtime_id : "", cursor, true)) return nullptr;
        const auto cache = makeCacheRequest(uia);
        std::vector<NodeInfo> chain;
        std::string id = runtime_id;
        while (chain.size() < 64) {
            NodeInfo node = readNode(cursor.get(), cache.get(), static_cast<int>(chain.size()), "", id, !chain.empty());
            if (!node.answered) return nullptr;
            chain.push_back(std::move(node));
            UIA_HWND window = nullptr;
            cursor->get_CurrentNativeWindowHandle(&window);
            if (window && GetAncestor(static_cast<HWND>(window), GA_ROOT) == window) return dupJson(elementsJson(chain));
            ComPtr<IUIAutomationElement> holder;
            if (FAILED(walker->GetParentElementBuildCache(cursor.get(), cache.get(), holder.out())) || !holder) return nullptr;
            cursor = std::move(holder);
            id = elementId(walker.get(), cursor.get());
        }
        return nullptr;
    } catch (...) {
        return nullptr;
    }
}

char* versailles_uia_inside(const char* runtime_id) {
    try {
        IUIAutomation* uia = sharedUIA();
        ComPtr<IUIAutomationElement> holder;
        ComPtr<IUIAutomationCondition> inView;
        ComPtr<IUIAutomationElementArray> all;
        if (!uia || !resolveElement(runtime_id ? runtime_id : "", holder, true) || FAILED(uia->get_ControlViewCondition(inView.out()))) return nullptr;
        const auto cache = makeCacheRequest(uia);
        const auto turn = rowsTurn(holder.get());
        int count = 0;
        if (FAILED(holder->FindAllBuildCache(TreeScope_Children, inView.get(), cache.get(), all.out()))) return nullptr;
        if (all && FAILED(all->get_Length(&count))) return nullptr;
        std::vector<NodeInfo> children;
        for (int place = 0; place < count; ++place) {
            ComPtr<IUIAutomationElement> child;
            // More than any form or dialog has: the reading that wanted it is over anyway.
            if (place > 600 || FAILED(all->GetElement(place, child.out())) || !child) return nullptr;
            children.push_back(readNode(child.get(), cache.get(), 0, "", placeId(runtime_id, place), true));
        }
        return dupJson(elementsJson(children));
    } catch (...) {
        return nullptr;
    }
}

void versailles_uia_let_go(void* held_element) {
    delete static_cast<HeldElement*>(held_element);
}

void versailles_uia_free(char* text) {
    std::free(text);
}

} // extern "C"
