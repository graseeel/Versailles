// Which application a window or a shortcut belongs to, by the name the taskbar groups them by.

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "versailles_win_hands.h"
#include "com_ptr.h"
#include "utf8.h"

#include <windows.h>
#include <appmodel.h>
#include <objbase.h>
#include <propsys.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shobjidl.h>

#include <cstdlib>
#include <cstring>
#include <string>

namespace {

// System.AppUserModel.ID. No import library of this toolchain defines it.
const PROPERTYKEY kAppID = {
    {0x9F4C2855, 0x9F79, 0x4B39, {0xA8, 0xD0, 0xE1, 0xD4, 0x2D, 0xE1, 0xD5, 0xF3}}, 5
};

char* copied(const std::wstring& text) {
    const std::string out = utf8FromWide(text);
    if (out.empty()) return nullptr;
    char* copy = static_cast<char*>(std::malloc(out.size() + 1));
    if (copy) std::memcpy(copy, out.c_str(), out.size() + 1);
    return copy;
}

std::wstring appID(IPropertyStore* store) {
    PROPVARIANT value;
    PropVariantInit(&value);
    std::wstring out;
    if (store && SUCCEEDED(store->GetValue(kAppID, &value)) && value.vt == VT_LPWSTR && value.pwszVal) out = value.pwszVal;
    PropVariantClear(&value);
    return out;
}

} // namespace

extern "C" {

char* versailles_win_window_app_id(void* window) {
    try {
        useCOM();
        HWND handle = static_cast<HWND>(window);
        ComPtr<IPropertyStore> store;
        if (SUCCEEDED(SHGetPropertyStoreForWindow(handle, __uuidof(IPropertyStore), ppv(store)))) {
            const std::wstring own = appID(store.get());
            if (!own.empty()) return copied(own);
        }
        DWORD pid = 0;
        GetWindowThreadProcessId(handle, &pid);
        HANDLE process = pid ? OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid) : nullptr;
        if (!process) return nullptr;
        wchar_t name[APPLICATION_USER_MODEL_ID_MAX_LENGTH] = {};
        UINT32 length = ARRAYSIZE(name);
        const LONG result = GetApplicationUserModelId(process, &length, name);
        CloseHandle(process);
        return result == ERROR_SUCCESS ? copied(name) : nullptr;
    } catch (...) {
        return nullptr;
    }
}

char* versailles_win_shortcut_app_id(const char* path_utf8) {
    try {
        useCOM();
        ComPtr<IPropertyStore> store;
        if (FAILED(SHGetPropertyStoreFromParsingName(wideFromUtf8(path_utf8).c_str(), nullptr, GPS_DEFAULT, __uuidof(IPropertyStore), ppv(store)))) {
            return nullptr;
        }
        return copied(appID(store.get()));
    } catch (...) {
        return nullptr;
    }
}

int versailles_win_window_is_in_another_desktop(void* window) {
    useCOM();
    ComPtr<IVirtualDesktopManager> desktops;
    BOOL isHere = TRUE;
    const GUID none = {};
    GUID desktop = none;
    // The frame of an app that sleeps is in no desktop at all.
    return SUCCEEDED(CoCreateInstance(CLSID_VirtualDesktopManager, nullptr, CLSCTX_INPROC_SERVER, __uuidof(IVirtualDesktopManager), ppv(desktops)))
        && desktops && SUCCEEDED(desktops->IsWindowOnCurrentVirtualDesktop(static_cast<HWND>(window), &isHere)) && !isHere
        && SUCCEEDED(desktops->GetWindowDesktopId(static_cast<HWND>(window), &desktop)) && desktop != none ? 1 : 0;
}

} // extern "C"
