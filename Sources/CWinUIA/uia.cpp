// UI Automation bridge: COM implementation behind the plain C ABI in
// versailles_uia.h. Swift cannot import UIAutomation.h (C++ COM interfaces),
// so every UIA call lives here and Swift sees only JSON and integer codes.

#include "versailles_uia.h"

#include <windows.h>
#include <UIAutomation.h>

#include <cctype>
#include <algorithm>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <list>
#include <mutex>
#include <string>
#include <unordered_map>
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
        if (SUCCEEDED(CoCreateInstance(CLSID_CUIAutomation, nullptr, CLSCTX_INPROC_SERVER, IID_IUIAutomation, reinterpret_cast<void**>(&raw)))) {
            uia.ptr = raw;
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

std::string utf8FromBSTR(BSTR bstr) {
    if (!bstr) return "";
    int needed = WideCharToMultiByte(CP_UTF8, 0, bstr, -1, nullptr, 0, nullptr, nullptr);
    if (needed <= 1) return "";
    std::string out(static_cast<size_t>(needed - 1), '\0');
    WideCharToMultiByte(CP_UTF8, 0, bstr, -1, out.data(), needed, nullptr, nullptr);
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
    long lower = 0;
    long upper = -1;
    SafeArrayGetLBound(array, 1, &lower);
    SafeArrayGetUBound(array, 1, &upper);
    std::string out;
    LONG* data = nullptr;
    if (SUCCEEDED(SafeArrayAccessData(array, reinterpret_cast<void**>(&data))) && data) {
        for (long i = lower; i <= upper; ++i) {
            if (!out.empty()) out += ",";
            out += std::to_string(data[i]);
        }
        SafeArrayUnaccessData(array);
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
void awaitPage(IUIAutomation* uia, IUIAutomationElement* root, HWND window) {
    DWORD pid = 0;
    const auto look = [](HWND window, LPARAM pid) -> BOOL {
        wchar_t name[20] = L"";
        GetClassNameW(window, name, ARRAYSIZE(name));
        if (!IsWindowVisible(window) || (wcsncmp(name, L"Chrome_WidgetWin_", 17) != 0 && wcscmp(name, L"MozillaWindowClass") != 0)) return TRUE;
        GetWindowThreadProcessId(window, reinterpret_cast<DWORD*>(pid));
        return FALSE;
    };
    if (look(window, reinterpret_cast<LPARAM>(&pid))) EnumChildWindows(window, look, reinterpret_cast<LPARAM>(&pid));
    if (pid == 0) return;
    static std::mutex mutex;
    static std::unordered_map<DWORD, ULONGLONG> lastAsked;
    const ULONGLONG start = GetTickCount64();
    {
        std::lock_guard<std::mutex> lock(mutex);
        const auto known = lastAsked.find(pid);
        if (known != lastAsked.end() && start - known->second < 20000) {
            known->second = start;
            return;
        }
    }
    VARIANT document;
    document.vt = VT_I4;
    document.lVal = UIA_DocumentControlTypeId;
    ComPtr<IUIAutomationCondition> isDocument;
    ComPtr<IUIAutomationTreeWalker> walker;
    if (FAILED(uia->CreatePropertyCondition(UIA_ControlTypePropertyId, document, isDocument.out()))
        || FAILED(uia->get_ControlViewWalker(walker.out())) || !walker) return;
    while (GetTickCount64() - start < 2000) {
        ComPtr<IUIAutomationElement> page, inside;
        if (SUCCEEDED(root->FindFirst(TreeScope_Descendants, isDocument.get(), page.out())) && page
            && SUCCEEDED(walker->GetFirstChildElement(page.get(), inside.out())) && inside) break;
        Sleep(20);
    }
    std::lock_guard<std::mutex> lock(mutex);
    lastAsked[pid] = GetTickCount64();
}

// A window, with the page it shows.
bool windowElement(IUIAutomation* uia, uintptr_t hwnd, ComPtr<IUIAutomationElement>& root) {
    const HWND window = reinterpret_cast<HWND>(hwnd);
    if (!uia || !window || FAILED(uia->ElementFromHandle(window, root.out())) || !root) return false;
    awaitPage(uia, root.get(), window);
    return true;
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
// for every pinned/actioned element. Entries hold their own AddRef and are
// evicted FIFO once the bound is hit; resolveElement re-verifies the
// runtime id before trusting a hit, so a recycled runtime id can never
// alias a different element.
class ElementHandleCache {
public:
    static constexpr size_t kMaxEntries = 2048;

    void put(const std::string& id, IUIAutomationElement* element) {
        if (id.empty() || !element) return;
        std::lock_guard<std::mutex> lock(mutex_);
        if (entries_.find(id) != entries_.end()) return;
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
    std::string runtimeId;
    std::string name;
    std::string roleName;
    std::string value;
    std::string className;
    std::string help;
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
    bool scrollItemAvailable = false;
    RECT rect{};
};

bool cachedString(IUIAutomationElement* element, PROPERTYID id, std::string& out) {
    VARIANT value;
    VariantInit(&value);
    HRESULT hr = element->GetCachedPropertyValue(id, &value);
    bool ok = SUCCEEDED(hr) && value.vt == VT_BSTR && value.bstrVal != nullptr;
    if (ok) out = utf8FromBSTR(value.bstrVal);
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
    bool ok = false;
    DOUBLE* data = nullptr;
    if (SUCCEEDED(SafeArrayAccessData(array, reinterpret_cast<void**>(&data))) && data) {
        out.left = static_cast<LONG>(std::floor(data[0]));
        out.top = static_cast<LONG>(std::floor(data[1]));
        out.right = out.left + static_cast<LONG>(std::floor(data[2]));
        out.bottom = out.top + static_cast<LONG>(std::floor(data[3]));
        ok = true;
        SafeArrayUnaccessData(array);
    }
    SafeArrayDestroy(array);
    return ok;
}

// Truncate to maxBytes without splitting a UTF-8 sequence (snapshot JSON
// must stay valid UTF-8 for the Swift decoder).
std::string truncateUtf8(const std::string& input, size_t maxBytes) {
    if (input.size() <= maxBytes) return input;
    size_t cut = maxBytes;
    while (cut > 0 && (static_cast<unsigned char>(input[cut]) & 0xC0) == 0x80) {
        cut--;
    }
    return input.substr(0, cut);
}

// The page of a browser (or of an app made of one), not a text document: browsers expose the page root as Document.
bool isWebDocument(const NodeInfo& node) {
    return node.controlType == UIA_DocumentControlTypeId
        && (node.framework == "Chrome" || node.framework == "Gecko" || node.framework == "InternetExplorer" || node.framework == "MicrosoftEdge");
}

// `prefetched`: the walker already brought the cached properties with the element, in the same call.
// `ownId`: what it is known by when it has no runtime id.
NodeInfo readNode(IUIAutomationElement* element, IUIAutomationCacheRequest* cache, int depth, const std::string& focusedId,
                  const std::string& ownId, bool prefetched = false) {
    NodeInfo node;
    node.depth = depth;
    if (prefetched) node.runtimeId = runtimeIdString(element, true);
    if (node.runtimeId.empty()) node.runtimeId = runtimeIdString(element);
    elementHandleCache().put(node.runtimeId, element);
    if (node.runtimeId.empty()) node.runtimeId = ownId;
    node.focused = !focusedId.empty() && node.runtimeId == focusedId;
    ComPtr<IUIAutomationElement> updated;
    IUIAutomationElement* cachedSource = element;
    if (cache && !prefetched) {
        if (SUCCEEDED(element->BuildUpdatedCache(cache, updated.out())) && updated) {
            cachedSource = updated.get();
        }
    }
    cachedString(cachedSource, UIA_NamePropertyId, node.name);
    cachedString(cachedSource, UIA_ClassNamePropertyId, node.className);
    cachedString(cachedSource, UIA_HelpTextPropertyId, node.help);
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
    if (node.name.empty()) {
        BSTR bstr = nullptr;
        if (SUCCEEDED(element->get_CurrentName(&bstr)) && bstr) {
            node.name = utf8FromBSTR(bstr);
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
    node.roleName = controlTypeName(node.controlType);
    if (!node.password) {
        // ValuePattern where offered (Edit, Document, and rich editors that
        // expose it despite a Custom control type, like modern Notepad).
        if (node.valueAvailable && cachedString(cachedSource, UIA_ValueValuePropertyId, node.value)) {
            // An address is only useful whole.
            node.value = truncateUtf8(node.value, isWebDocument(node) ? 4096 : 500);
            node.hasValue = true;
        }
        if (!node.hasValue && node.focusable && node.textAvailable && !isWebDocument(node)) {
            // TextPattern fallback for focusable rich-text surfaces.
            ComPtr<IUIAutomationTextPattern> textPattern;
            if (SUCCEEDED(element->GetCurrentPatternAs(UIA_TextPatternId, __uuidof(IUIAutomationTextPattern), reinterpret_cast<void**>(textPattern.out()))) && textPattern) {
                ComPtr<IUIAutomationTextRange> range;
                if (SUCCEEDED(textPattern->get_DocumentRange(range.out())) && range) {
                    BSTR bstr = nullptr;
                    if (SUCCEEDED(range->GetText(500, &bstr)) && bstr) {
                        node.value = truncateUtf8(utf8FromBSTR(bstr), 500);
                        node.hasValue = true;
                        SysFreeString(bstr);
                    }
                }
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
    out += ",\"selected\":" + std::string(node.selected ? "true" : "false");
    out += ",\"framework\":\"" + jsonEscape(node.framework) + "\"";
    out += ",\"automation_id\":\"" + jsonEscape(node.automationId) + "\"";
    out += ",\"web\":" + std::string(isWebDocument(node) ? "true" : "false");
    out += ",\"dialog\":" + std::string(node.dialog || node.modal || node.className == "#32770" ? "true" : "false");
    out += ",\"scrolls\":" + std::string(node.scrollAvailable ? "true" : "false");
    out += ",\"multiline\":" + std::string(node.aria.find("multiline=true") != std::string::npos ? "true" : "false");
    if (node.toggleState >= 0) out += ",\"toggle\":" + std::to_string(node.toggleState);
    if (node.hasRange) {
        out += ",\"range\":[" + std::to_string(node.rangeValue) + "," + std::to_string(node.rangeMin) + "," + std::to_string(node.rangeMax) + "]";
    }
    std::vector<std::string> actions;
    if (node.invokeAvailable || node.toggleAvailable || node.selectionItemAvailable) {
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

std::string focusedRuntimeId(IUIAutomation* uia, IUIAutomationTreeWalker* walker) {
    ComPtr<IUIAutomationElement> focused;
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
        UIA_IsPasswordPropertyId, UIA_RuntimeIdPropertyId,
        UIA_HelpTextPropertyId, UIA_SelectionItemIsSelectedPropertyId,
        UIA_IsInvokePatternAvailablePropertyId, UIA_IsTogglePatternAvailablePropertyId,
        UIA_IsExpandCollapsePatternAvailablePropertyId, UIA_IsSelectionItemPatternAvailablePropertyId,
        UIA_IsValuePatternAvailablePropertyId, UIA_IsScrollItemPatternAvailablePropertyId,
        UIA_ValueValuePropertyId, UIA_IsTextPatternAvailablePropertyId, UIA_IsScrollPatternAvailablePropertyId,
        UIA_ToggleToggleStatePropertyId, UIA_FrameworkIdPropertyId, UIA_AutomationIdPropertyId, UIA_AriaPropertiesPropertyId,
        UIA_IsDialogPropertyId, UIA_WindowIsModalPropertyId, UIA_IsRangeValuePatternAvailablePropertyId,
        UIA_RangeValueValuePropertyId, UIA_RangeValueMinimumPropertyId, UIA_RangeValueMaximumPropertyId,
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
    bool readingPage = false;
    bool includeOffscreen = true;
    bool leftOut = false;
    std::chrono::steady_clock::time_point deadline = (std::chrono::steady_clock::time_point::max)();
};

void walkChildren(WalkState& state, IUIAutomationElement* element, int depth, int index, const std::string& id);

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
    NodeInfo node = readNode(element, state.cache, depth, state.focusedId, ownId, prefetched);
    // What is out of sight takes its content with it. One without a size may still hold something that shows.
    if (!state.includeOffscreen && depth > 0 && node.offscreen) {
        state.leftOut = true;
        if (node.hasRect && node.rect.right > node.rect.left && node.rect.bottom > node.rect.top) return;
    }
    int myIndex = -1;
    if (!state.interactiveOnly || depth == 0 || isInteractive(node)) {
        node.parentIndex = parentIndex;
        myIndex = static_cast<int>(state.nodes.size());
        state.nodes.push_back(node);
    }
    if (depth >= state.maxDepth) return;
    const int index = myIndex >= 0 ? myIndex : parentIndex;
    if (!state.readingPage && depth > 0 && isWebDocument(node)) {
        element->AddRef();
        state.pages.push_back({ComPtr<IUIAutomationElement>(element), depth, index, node.runtimeId});
        return;
    }
    walkChildren(state, element, depth, index, node.runtimeId);
}

void walkChildren(WalkState& state, IUIAutomationElement* element, int depth, int index, const std::string& id) {
    if (static_cast<int>(state.nodes.size()) >= state.maxElements) {
        state.truncated = true;
        return;
    }
    ComPtr<IUIAutomationElement> child;
    if (FAILED(state.walker->GetFirstChildElementBuildCache(element, state.cache, child.out())) || !child) return;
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
        if (FAILED(state.walker->GetNextSiblingElementBuildCache(child.get(), state.cache, next.out())) || !next) break;
        child = std::move(next);
    }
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

// True when `focused` lives inside `root`'s tree. RuntimeId prefixes do
// NOT encode ancestry (siblings under one window have unrelated ids), so
// test real ancestry: same top-level HWND, else climb parents comparing
// element identity with the root.
bool isInRootTree(IUIAutomation* uia, IUIAutomationTreeWalker* walker, IUIAutomationElement* focused, IUIAutomationElement* root) {
    void* focusedRaw = nullptr;
    void* rootRaw = nullptr;
    if (SUCCEEDED(focused->get_CurrentNativeWindowHandle(&focusedRaw)) &&
        SUCCEEDED(root->get_CurrentNativeWindowHandle(&rootRaw)) && focusedRaw && rootRaw) {
        HWND focusedHwnd = static_cast<HWND>(focusedRaw);
        HWND rootHwnd = static_cast<HWND>(rootRaw);
        return GetAncestor(focusedHwnd, GA_ROOT) == rootHwnd;
    }
    if (!walker) return false;
    ComPtr<IUIAutomationElement> current;
    current.ptr = focused;
    focused->AddRef();
    for (int depth = 0; depth < 64 && current; ++depth) {
        BOOL same = FALSE;
        if (SUCCEEDED(uia->CompareElements(current.get(), root, &same)) && same) return true;
        ComPtr<IUIAutomationElement> parent;
        if (FAILED(walker->GetParentElement(current.get(), parent.out())) || !parent) break;
        current.reset();
        current.ptr = parent.ptr;
        parent.ptr = nullptr;
    }
    return false;
}

char* snapshotJson(IUIAutomationElement* root, int maxElements, int maxInPage, int maxDepth, int interactiveOnly, int includeOffscreen) {
    IUIAutomation* uia = sharedUIA();
    if (!uia || !root) return nullptr;
    ComPtr<IUIAutomationTreeWalker> walker;
    if (FAILED(uia->get_ControlViewWalker(walker.out())) || !walker) return nullptr;
    const auto turn = rowsTurn(root);
    auto cache = makeCacheRequest(uia);
    WalkState state;
    state.walker = walker.get();
    state.cache = cache.get();
    state.focusedId = focusedRuntimeId(uia, walker.get());
    state.maxElements = maxElements > 0 ? maxElements : 200;
    state.maxVisited = state.maxElements * 20 + 500;
    // 0 is the window alone, what a short check asks for.
    state.maxDepth = maxDepth >= 0 ? maxDepth : 8;
    state.interactiveOnly = interactiveOnly != 0;
    state.includeOffscreen = includeOffscreen != 0;
    walkNode(state, root, 0, -1, "");
    if (!state.pages.empty()) {
        state.readingPage = true;
        const int allowed = maxInPage > 0 ? maxInPage : state.maxElements;
        state.maxElements = maxInPage > 0 ? static_cast<int>(state.nodes.size()) + allowed : state.maxElements;
        state.maxVisited = state.visited + allowed * 20 + 500;
        // A reading of what shows is waited for; one of the whole page is not.
        if (maxInPage > 0 && !state.includeOffscreen) state.deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds(600);
        for (auto& page : state.pages) walkChildren(state, page.element.get(), page.depth, page.index, page.id);
        restoreTreeOrder(state.nodes);
    }
    // The focused element must always be present (contract: keyboard input
    // only goes to a focused element that was seen), even past maxElements
    // or when the walk pruned/skipped it.
    if (!state.focusedId.empty() &&
        !std::any_of(state.nodes.begin(), state.nodes.end(), [&state](const NodeInfo& node) { return node.runtimeId == state.focusedId; })) {
        ComPtr<IUIAutomationElement> focused;
        if (SUCCEEDED(uia->GetFocusedElement(focused.out())) && focused) {
            NodeInfo extra = readNode(focused.get(), state.cache, 0, state.focusedId, state.focusedId);
            extra.parentIndex = -1;
            // Only append when the focused element really lives in this
            // root's tree (another app's focus must never enter this
            // snapshot, prompt, or gate evaluation as if it were the target's).
            if (extra.runtimeId == state.focusedId && isInRootTree(uia, walker.get(), focused.get(), root)) {
                state.nodes.push_back(extra);
            }
        }
    }

    std::string json = "{\"truncated\":";
    json += state.truncated ? "true" : "false";
    json += ",\"offscreen_left_out\":";
    json += state.leftOut ? "true" : "false";
    json += ",\"focused_id\":";
    json += state.focusedId.empty() ? "null" : "\"" + jsonEscape(state.focusedId) + "\"";
    json += ",\"elements\":[";
    for (size_t i = 0; i < state.nodes.size(); ++i) {
        if (i > 0) json += ",";
        json += elementJson(state.nodes[i]);
    }
    json += "]}";
    return dupJson(json);
}

bool findByRuntimeId(IUIAutomationTreeWalker* walker, IUIAutomationElement* element, const std::string& target, int& budget, ComPtr<IUIAutomationElement>& found) {
    if (budget-- <= 0) return false;
    if (runtimeIdString(element) == target) {
        found.reset();
        found.ptr = element;
        element->AddRef();
        return true;
    }
    ComPtr<IUIAutomationElement> child;
    if (FAILED(walker->GetFirstChildElement(element, child.out())) || !child) return false;
    while (child) {
        if (findByRuntimeId(walker, child.get(), target, budget, found)) return true;
        if (budget <= 0) return false;
        ComPtr<IUIAutomationElement> next;
        if (FAILED(walker->GetNextSiblingElement(child.get(), next.out())) || !next) break;
        child.reset();
        child.ptr = next.ptr;
        next.ptr = nullptr;
    }
    return false;
}

bool resolveElement(const std::string& runtimeId, ComPtr<IUIAutomationElement>& found) {
    IUIAutomation* uia = sharedUIA();
    if (!uia || runtimeId.empty()) return false;
    const size_t slash = runtimeId.rfind('/');
    if (slash != std::string::npos) {
        std::lock_guard<std::recursive_mutex> turn(rowsCursor());
        ComPtr<IUIAutomationTreeWalker> walker;
        ComPtr<IUIAutomationElement> holder;
        if (FAILED(uia->get_ControlViewWalker(walker.out())) || !walker || !resolveElement(runtimeId.substr(0, slash), holder)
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
        elementHandleCache().remove(runtimeId);
    }
    ComPtr<IUIAutomationTreeWalker> walker;
    if (FAILED(uia->get_ControlViewWalker(walker.out())) || !walker) return false;
    ComPtr<IUIAutomationElement> root;
    if (FAILED(uia->GetRootElement(root.out())) || !root) return false;
    const auto turn = rowsTurn(root.get());
    int budget = 20000;
    if (!findByRuntimeId(walker.get(), root.get(), runtimeId, budget, found)) return false;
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
    return dupJson(elementJson(readNode(element, cache.get(), 0, focusedRuntimeId(uia, walker.get()),
                                        knownAs ? knownAs : elementId(walker.get(), element))));
}

// --- UIA change-event watcher -------------------------------------------
// A dedicated thread owns a Win32 message loop; SetWinEventHook callbacks
// for WINEVENT_OUTOFCONTEXT hooks are delivered on the installing thread.
// The registry maps each hook handle back to its watcher so the shared
// WINEVENTPROC can dispatch. runtime_id is deliberately never resolved:
// the hook thread must stay cheap and must not make cross-process UIA
// calls (it would stall every queued UI event).

struct UiEventWatcher {
    DWORD threadId = 0;
    HANDLE thread = nullptr;
    HANDLE readyEvent = nullptr;
    HWINEVENTHOOK hookObjectRange = nullptr;  // EVENT_OBJECT_CREATE..EVENT_OBJECT_VALUECHANGE
    HWINEVENTHOOK hookForeground = nullptr;   // EVENT_SYSTEM_FOREGROUND
    versailles_uia_event_callback callback = nullptr;
    void* context = nullptr;
    int32_t targetPid = 0;
    long long lastReorderMs = -100000;  // steady-clock ms of last kind-0 emit
};

std::mutex g_eventRegistryMutex;
std::unordered_map<HWINEVENTHOOK, UiEventWatcher*> g_eventRegistry;

void CALLBACK uiEventProc(HWINEVENTHOOK hook, DWORD event, HWND hwnd, LONG idObject, LONG idChild, DWORD idEventThread, DWORD msEventTime) {
    UiEventWatcher* watcher = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_eventRegistryMutex);
        auto it = g_eventRegistry.find(hook);
        if (it != g_eventRegistry.end()) watcher = it->second;
    }
    if (!watcher || !watcher->callback) return;

    int kind = -1;
    switch (event) {
        case EVENT_SYSTEM_FOREGROUND:
            kind = 5;
            break;
        case EVENT_OBJECT_FOCUS:
            kind = 1;
            break;
        case EVENT_OBJECT_VALUECHANGE:
            kind = 2;
            break;
        case EVENT_OBJECT_CREATE:
            if (idObject == OBJID_WINDOW && idChild == CHILDID_SELF && hwnd != nullptr) kind = 3;
            break;
        case EVENT_OBJECT_DESTROY:
            if (idObject == OBJID_WINDOW && idChild == CHILDID_SELF && hwnd != nullptr) kind = 4;
            break;
        case EVENT_OBJECT_REORDER: {
            // Tree churn (list re-sorts, panel resizes) fires continuously;
            // cap notifications at one per 100 ms.
            auto nowMs = std::chrono::duration_cast<std::chrono::milliseconds>(
                std::chrono::steady_clock::now().time_since_epoch()).count();
            if (nowMs - watcher->lastReorderMs < 100) return;
            watcher->lastReorderMs = nowMs;
            kind = 0;
            break;
        }
        default:
            break;
    }
    if (kind < 0) return;

    DWORD pid = 0;
    if (hwnd != nullptr) {
        GetWindowThreadProcessId(hwnd, &pid);
    }
    if (pid == 0 && watcher->targetPid > 0) pid = static_cast<DWORD>(watcher->targetPid);
    watcher->callback(kind, static_cast<int32_t>(pid), nullptr, watcher->context);
}

DWORD WINAPI uiEventThreadProc(LPVOID param) {
    UiEventWatcher* watcher = static_cast<UiEventWatcher*>(param);
    const DWORD idProcess = watcher->targetPid > 0 ? static_cast<DWORD>(watcher->targetPid) : 0;
    const DWORD flags = WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS;
    watcher->hookObjectRange = SetWinEventHook(
        EVENT_OBJECT_CREATE, EVENT_OBJECT_VALUECHANGE, nullptr, uiEventProc, idProcess, 0, flags);
    watcher->hookForeground = SetWinEventHook(
        EVENT_SYSTEM_FOREGROUND, EVENT_SYSTEM_FOREGROUND, nullptr, uiEventProc, idProcess, 0, flags);
    {
        std::lock_guard<std::mutex> lock(g_eventRegistryMutex);
        if (watcher->hookObjectRange) g_eventRegistry[watcher->hookObjectRange] = watcher;
        if (watcher->hookForeground) g_eventRegistry[watcher->hookForeground] = watcher;
    }
    SetEvent(watcher->readyEvent);

    MSG message;
    while (GetMessageW(&message, nullptr, 0, 0) > 0) {
        TranslateMessage(&message);
        DispatchMessageW(&message);
    }
    if (watcher->hookObjectRange) UnhookWinEvent(watcher->hookObjectRange);
    if (watcher->hookForeground) UnhookWinEvent(watcher->hookForeground);
    watcher->hookObjectRange = nullptr;
    watcher->hookForeground = nullptr;
    return 0;
}

} // namespace

extern "C" {

char* versailles_uia_snapshot_for_window(uintptr_t hwnd, int max_elements, int max_in_page, int max_depth, int interactive_only, int include_offscreen) {
    try {
        ComPtr<IUIAutomationElement> root;
        if (!windowElement(sharedUIA(), hwnd, root)) return nullptr;
        return snapshotJson(root.get(), max_elements, max_in_page, max_depth, interactive_only, include_offscreen);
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
        return snapshotJson(root.get(), max_elements, max_in_page, max_depth, interactive_only, include_offscreen);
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

int versailles_uia_perform(const char* runtime_id, const char* action) {
    try {
        ComPtr<IUIAutomationElement> element;
        if (!resolveElement(runtime_id ? runtime_id : "", element)) return 1;
        std::string name = lowercased(action);
        if (name == "setfocus" || name == "focus" || name == "axfocus") {
            return SUCCEEDED(element->SetFocus()) ? 0 : 3;
        }
        if (name == "invoke" || name == "axpress" || name == "press" || name == "click" || name == "axconfirm" || name == "confirm") {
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
            ComPtr<IUIAutomationSelectionItemPattern> pattern;
            if (!(SUCCEEDED(element->GetCurrentPatternAs(UIA_SelectionItemPatternId, __uuidof(IUIAutomationSelectionItemPattern), reinterpret_cast<void**>(pattern.out()))) && pattern)) return 2;
            return SUCCEEDED(pattern->Select()) ? 0 : 3;
        }
        if (name == "scrollintoview") {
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
        // Windows answers for a program that stopped answering only after a long wait.
        if (IsHungAppWindow(reinterpret_cast<HWND>(hwnd)) || !windowElement(uia, hwnd, root)
            || FAILED(uia->CreateCacheRequest(cache.out())) || FAILED(cache->AddProperty(UIA_BoundingRectanglePropertyId))
            || FAILED(uia->CreatePropertyCondition(UIA_IsPasswordPropertyId, yes, isPassword.out()))) return 0;
        const auto turn = rowsTurn(root.get());
        if (FAILED(root->FindAllBuildCache(TreeScope_Descendants, isPassword.get(), cache.get(), fields.out())) || !fields) return 0;
        int length = 0, count = 0;
        fields->get_Length(&length);
        for (int i = 0; i < length && count < capacity; ++i) {
            ComPtr<IUIAutomationElement> field;
            RECT rect{};
            if (FAILED(fields->GetElement(i, field.out())) || !cachedRect(field.get(), rect) || rect.right <= rect.left || rect.bottom <= rect.top) continue;
            double* out = rects + 4 * count++;
            out[0] = rect.left;
            out[1] = rect.top;
            out[2] = rect.right - rect.left;
            out[3] = rect.bottom - rect.top;
        }
        return count;
    } catch (...) {
        return 0;
    }
}

int versailles_uia_same_window(const char* one_runtime_id, const char* other_runtime_id) {
    try {
        IUIAutomation* uia = sharedUIA();
        ComPtr<IUIAutomationTreeWalker> walker;
        if (!uia || FAILED(uia->get_ControlViewWalker(walker.out())) || !walker) return 0;
        auto window = [&](const char* id) -> HWND {
            ComPtr<IUIAutomationElement> cursor;
            if (!resolveElement(id ? id : "", cursor)) return nullptr;
            for (int level = 0; level < 64 && cursor; ++level) {
                UIA_HWND handle = nullptr;
                if (SUCCEEDED(cursor->get_CurrentNativeWindowHandle(&handle)) && handle) {
                    return GetAncestor(static_cast<HWND>(handle), GA_ROOT);
                }
                ComPtr<IUIAutomationElement> parent;
                if (FAILED(walker->GetParentElement(cursor.get(), parent.out()))) break;
                cursor = std::move(parent);
            }
            return nullptr;
        };
        const HWND one = window(one_runtime_id);
        return one && one == window(other_runtime_id) ? 1 : 0;
    } catch (...) {
        return 0;
    }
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
        auto* watcher = new UiEventWatcher();
        watcher->callback = callback;
        watcher->context = context;
        watcher->targetPid = target_pid;
        watcher->readyEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
        if (!watcher->readyEvent) {
            delete watcher;
            return nullptr;
        }
        watcher->thread = CreateThread(nullptr, 0, uiEventThreadProc, watcher, 0, &watcher->threadId);
        if (!watcher->thread) {
            CloseHandle(watcher->readyEvent);
            delete watcher;
            return nullptr;
        }
        WaitForSingleObject(watcher->readyEvent, 5000);
        return watcher;
    } catch (...) {
        return nullptr;
    }
}

void versailles_uia_events_stop(void* handle) {
    try {
        UiEventWatcher* watcher = static_cast<UiEventWatcher*>(handle);
        if (!watcher) return;
        // Unregister before unhooking/joining so a late callback can't find
        // the watcher; hooks themselves are removed on the watcher thread.
        {
            std::lock_guard<std::mutex> lock(g_eventRegistryMutex);
            if (watcher->hookObjectRange) g_eventRegistry.erase(watcher->hookObjectRange);
            if (watcher->hookForeground) g_eventRegistry.erase(watcher->hookForeground);
        }
        if (watcher->threadId != 0) {
            PostThreadMessageW(watcher->threadId, WM_QUIT, 0, 0);
        }
        if (watcher->thread) {
            WaitForSingleObject(watcher->thread, 5000);
            CloseHandle(watcher->thread);
        }
        if (watcher->readyEvent) CloseHandle(watcher->readyEvent);
        delete watcher;
    } catch (...) {
    }
}

void versailles_uia_free(char* text) {
    std::free(text);
}

} // extern "C"
