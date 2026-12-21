// UI Automation bridge: COM implementation behind the plain C ABI in
// versailles_uia.h. Swift cannot import UIAutomation.h (C++ COM interfaces),
// so every UIA call lives here and Swift sees only JSON and integer codes.

#include "versailles_uia.h"

#include <windows.h>
#include <UIAutomation.h>

#include <cctype>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <mutex>
#include <string>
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

// Swift calls in from arbitrary cooperative threads that never initialized
// COM. Cross-process pattern calls (ValuePattern etc.) fail marshaling on
// such threads even though basic/cached element reads succeed, so every
// entry point initializes the calling thread first.
void ensureThreadCOM() {
    static thread_local bool initialized = false;
    if (!initialized) {
        HRESULT ignored = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        (void)ignored;
        initialized = true;
    }
}

IUIAutomation* sharedUIA() {
    static ComPtr<IUIAutomation> uia;
    static std::once_flag once;
    std::call_once(once, [] {
        // Never CoUninitialize: the automation object lives for the process.
        HRESULT ignored = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        (void)ignored;
        IUIAutomation* raw = nullptr;
        if (SUCCEEDED(CoCreateInstance(CLSID_CUIAutomation, nullptr, CLSCTX_INPROC_SERVER, IID_IUIAutomation, reinterpret_cast<void**>(&raw)))) {
            uia.ptr = raw;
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

std::string runtimeIdString(IUIAutomationElement* element) {
    // RuntimeId has no Current* getter on IUIAutomationElement; read it as a property.
    VARIANT value;
    VariantInit(&value);
    if (FAILED(element->GetCurrentPropertyValue(UIA_RuntimeIdPropertyId, &value)) || value.vt != (VT_ARRAY | VT_I4) || !value.parray) {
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

std::string controlTypeName(int id) {
    switch (id) {
        case 50000: return "Button";
        case 50001: return "Calendar";
        case 50002: return "CheckBox";
        case 50003: return "ComboBox";
        case 50004: return "Edit";
        case 50005: return "Hyperlink";
        case 50006: return "Image";
        case 50007: return "ListItem";
        case 50008: return "List";
        case 50009: return "Menu";
        case 50010: return "MenuItem";
        case 50011: return "ProgressBar";
        case 50012: return "RadioButton";
        case 50013: return "ScrollBar";
        case 50014: return "Slider";
        case 50015: return "Spinner";
        case 50016: return "SplitButton";
        case 50017: return "Tab";
        case 50018: return "TabItem";
        case 50019: return "Table";
        case 50020: return "Header";
        case 50021: return "HeaderItem";
        case 50022: return "DataGrid";
        case 50023: return "DataItem";
        case 50024: return "Document";
        case 50025: return "Custom";
        case 50026: return "Group";
        case 50027: return "Text";
        case 50028: return "Separator";
        case 50029: return "Pane";
        case 50032: return "Window";
        default: return "ControlType" + std::to_string(id);
    }
}

struct NodeInfo {
    std::string runtimeId;
    std::string name;
    std::string roleName;
    std::string value;
    std::string className;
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
    bool hasRect = false;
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

NodeInfo readNode(IUIAutomationElement* element, IUIAutomationCacheRequest* cache, int depth, const std::string& focusedId) {
    NodeInfo node;
    node.depth = depth;
    node.runtimeId = runtimeIdString(element);
    node.focused = !focusedId.empty() && node.runtimeId == focusedId;
    ComPtr<IUIAutomationElement> updated;
    IUIAutomationElement* cachedSource = element;
    if (cache) {
        if (SUCCEEDED(element->BuildUpdatedCache(cache, updated.out())) && updated) {
            cachedSource = updated.get();
        }
    }
    cachedString(cachedSource, UIA_NamePropertyId, node.name);
    cachedString(cachedSource, UIA_ClassNamePropertyId, node.className);
    cachedInt(cachedSource, UIA_ControlTypePropertyId, node.controlType);
    cachedInt(cachedSource, UIA_ProcessIdPropertyId, node.pid);
    cachedBool(cachedSource, UIA_IsEnabledPropertyId, node.enabled);
    cachedBool(cachedSource, UIA_IsKeyboardFocusablePropertyId, node.focusable);
    cachedBool(cachedSource, UIA_IsOffscreenPropertyId, node.offscreen);
    if (!cachedBool(cachedSource, UIA_IsPasswordPropertyId, node.password)) {
        // Fail closed: without a live fallback a cache miss would leave
        // password=false and the gate would treat a secret field as plain.
        BOOL isPassword = FALSE;
        if (SUCCEEDED(element->get_CurrentIsPassword(&isPassword))) {
            node.password = isPassword != FALSE;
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
        ComPtr<IUIAutomationValuePattern> pattern;
        if (SUCCEEDED(element->GetCurrentPatternAs(UIA_ValuePatternId, __uuidof(IUIAutomationValuePattern), reinterpret_cast<void**>(pattern.out()))) && pattern) {
            BSTR bstr = nullptr;
            if (SUCCEEDED(pattern->get_CurrentValue(&bstr)) && bstr) {
                node.value = truncateUtf8(utf8FromBSTR(bstr), 500);
                node.hasValue = true;
                SysFreeString(bstr);
            }
        }
        if (!node.hasValue && node.focusable) {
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
        case 50000: case 50002: case 50003: case 50004: case 50005:
        case 50007: case 50010: case 50012: case 50014: case 50016:
        case 50018: case 50022: case 50023:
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

std::string focusedRuntimeId(IUIAutomation* uia) {
    ComPtr<IUIAutomationElement> focused;
    if (SUCCEEDED(uia->GetFocusedElement(focused.out())) && focused) {
        return runtimeIdString(focused.get());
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
};

void walkNode(WalkState& state, IUIAutomationElement* element, int depth, int parentIndex) {
    // Bound total work, not just emitted nodes: with interactiveOnly most
    // visited nodes are skipped, so emitted count alone does not cap cost.
    if (++state.visited > state.maxVisited) {
        state.truncated = true;
        return;
    }
    if (static_cast<int>(state.nodes.size()) >= state.maxElements) {
        state.truncated = true;
        return;
    }
    NodeInfo node = readNode(element, state.cache, depth, state.focusedId);
    int myIndex = -1;
    if (!state.interactiveOnly || depth == 0 || isInteractive(node)) {
        node.parentIndex = parentIndex;
        myIndex = static_cast<int>(state.nodes.size());
        state.nodes.push_back(node);
    }
    if (depth >= state.maxDepth) return;
    if (static_cast<int>(state.nodes.size()) >= state.maxElements) {
        state.truncated = true;
        return;
    }
    ComPtr<IUIAutomationElement> child;
    if (FAILED(state.walker->GetFirstChildElement(element, child.out())) || !child) return;
    while (child) {
        walkNode(state, child.get(), depth + 1, myIndex >= 0 ? myIndex : parentIndex);
        if (static_cast<int>(state.nodes.size()) >= state.maxElements) {
            state.truncated = true;
            break;
        }
        ComPtr<IUIAutomationElement> next;
        if (FAILED(state.walker->GetNextSiblingElement(child.get(), next.out())) || !next) break;
        child.reset();
        child.ptr = next.ptr;
        next.ptr = nullptr;
    }
}

char* snapshotJson(IUIAutomationElement* root, int maxElements, int maxDepth, int interactiveOnly) {
    IUIAutomation* uia = sharedUIA();
    if (!uia || !root) return nullptr;
    ComPtr<IUIAutomationTreeWalker> walker;
    if (FAILED(uia->get_ControlViewWalker(walker.out())) || !walker) return nullptr;
    auto cache = makeCacheRequest(uia);
    WalkState state;
    state.walker = walker.get();
    state.cache = cache.get();
    state.focusedId = focusedRuntimeId(uia);
    state.maxElements = maxElements > 0 ? maxElements : 200;
    state.maxVisited = state.maxElements * 20 + 500;
    state.maxDepth = maxDepth > 0 ? maxDepth : 8;
    state.interactiveOnly = interactiveOnly != 0;
    walkNode(state, root, 0, -1);

    std::string json = "{\"truncated\":";
    json += state.truncated ? "true" : "false";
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
    ComPtr<IUIAutomationTreeWalker> walker;
    if (FAILED(uia->get_ControlViewWalker(walker.out())) || !walker) return false;
    ComPtr<IUIAutomationElement> root;
    if (FAILED(uia->GetRootElement(root.out())) || !root) return false;
    int budget = 20000;
    return findByRuntimeId(walker.get(), root.get(), runtimeId, budget, found);
}

std::string lowercased(const char* text) {
    std::string out = text ? text : "";
    for (char& c : out) {
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    return out;
}

} // namespace

extern "C" {

char* versailles_uia_snapshot_for_window(uintptr_t hwnd, int max_elements, int max_depth, int interactive_only) {
    try {
        ensureThreadCOM();
        IUIAutomation* uia = sharedUIA();
        if (!uia || hwnd == 0) return nullptr;
        ComPtr<IUIAutomationElement> root;
        if (FAILED(uia->ElementFromHandle(reinterpret_cast<HWND>(hwnd), root.out())) || !root) return nullptr;
        return snapshotJson(root.get(), max_elements, max_depth, interactive_only);
    } catch (...) {
        return nullptr;
    }
}

char* versailles_uia_snapshot_desktop(int max_elements, int max_depth, int interactive_only) {
    try {
        ensureThreadCOM();
        IUIAutomation* uia = sharedUIA();
        if (!uia) return nullptr;
        ComPtr<IUIAutomationElement> root;
        if (FAILED(uia->GetRootElement(root.out())) || !root) return nullptr;
        return snapshotJson(root.get(), max_elements, max_depth, interactive_only);
    } catch (...) {
        return nullptr;
    }
}

char* versailles_uia_element_from_point(int x, int y) {
    try {
        ensureThreadCOM();
        IUIAutomation* uia = sharedUIA();
        if (!uia) return nullptr;
        POINT point{x, y};
        ComPtr<IUIAutomationElement> element;
        if (FAILED(uia->ElementFromPoint(point, element.out())) || !element) return nullptr;
        auto cache = makeCacheRequest(uia);
        NodeInfo node = readNode(element.get(), cache.get(), 0, focusedRuntimeId(uia));
        return dupJson(elementJson(node));
    } catch (...) {
        return nullptr;
    }
}

char* versailles_uia_element_by_runtime_id(const char* runtime_id) {
    try {
        ensureThreadCOM();
        ComPtr<IUIAutomationElement> element;
        if (!resolveElement(runtime_id ? runtime_id : "", element)) return nullptr;
        IUIAutomation* uia = sharedUIA();
        auto cache = makeCacheRequest(uia);
        NodeInfo node = readNode(element.get(), cache.get(), 0, focusedRuntimeId(uia));
        return dupJson(elementJson(node));
    } catch (...) {
        return nullptr;
    }
}

int versailles_uia_perform(const char* runtime_id, const char* action) {
    try {
        ensureThreadCOM();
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
            return 2;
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
        ensureThreadCOM();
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
        ensureThreadCOM();
        ComPtr<IUIAutomationElement> element;
        if (!resolveElement(runtime_id ? runtime_id : "", element)) return 1;
        return SUCCEEDED(element->SetFocus()) ? 0 : 3;
    } catch (...) {
        return 3;
    }
}

void versailles_uia_free(char* text) {
    std::free(text);
}

} // extern "C"
