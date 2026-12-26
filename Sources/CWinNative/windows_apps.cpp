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
#include <exdisp.h>
#include <shlguid.h>
#include <shlwapi.h>

#include <cstdlib>
#include <cstring>
#include <cwchar>
#include <string>
#include <thread>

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

bool saysYes(const wchar_t* key, const wchar_t* name) {
    DWORD value = 0, size = sizeof(value);
    return RegGetValueW(HKEY_CURRENT_USER, key, name, RRF_RT_REG_DWORD, nullptr, &value, &size) == ERROR_SUCCESS && value != 0;
}

// What has no place on a disk of this computer (in a phone, inside a .zip) has none.
bool hasNoBin(const std::wstring& path) {
    if (PathIsUNCW(path.c_str())) return true;
    const int drive = PathGetDriveNumberW(path.c_str());
    if (drive < 0) return true;
    const wchar_t root[] = {static_cast<wchar_t>(L'A' + drive), L':', L'\\', 0};
    const UINT kind = GetDriveTypeW(root);
    if (kind == DRIVE_REMOVABLE || kind == DRIVE_REMOTE) return true;
    // "Don't move files to the Recycle Bin", said for all of them or for this disk.
    if (saysYes(L"Software\\Microsoft\\Windows\\CurrentVersion\\Policies\\Explorer", L"NoRecycleFiles")) return true;
    wchar_t volume[64] = {};
    if (!GetVolumeNameForVolumeMountPointW(root, volume, ARRAYSIZE(volume))) return false;
    const std::wstring name = volume;
    const size_t from = name.find(L'{'), to = name.find(L'}');
    if (from == std::wstring::npos || to == std::wstring::npos || to < from) return false;
    return saysYes((L"Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\BitBucket\\Volume\\" + name.substr(from, to - from + 1)).c_str(), L"NukeOnDelete");
}

std::wstring pathOf(IShellItem* item) {
    PWSTR text = nullptr;
    std::wstring out;
    SFGAOF kind = 0;
    if (item && item->GetAttributes(SFGAO_FILESYSTEM, &kind) == S_OK && SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &text)) && text) out = text;
    if (text) CoTaskMemFree(text);
    return out;
}

// The list of files on show in a window of the Explorer, which may have others in tabs behind it.
ComPtr<IFolderView2> filesOnShow(HWND window) {
    ComPtr<IFolderView2> none;
    HWND root = GetAncestor(window, GA_ROOT);
    HWND tab = FindWindowExW(root, nullptr, L"ShellTabWindowClass", nullptr);
    ComPtr<IShellWindows> windows;
    long count = 0;
    if (FAILED(CoCreateInstance(CLSID_ShellWindows, nullptr, CLSCTX_ALL, __uuidof(IShellWindows), ppv(windows))) || FAILED(windows->get_Count(&count))) return none;
    for (long index = 0; index < count; ++index) {
        VARIANT at;
        VariantInit(&at);
        at.vt = VT_I4;
        at.lVal = index;
        ComPtr<IDispatch> one;
        ComPtr<IServiceProvider> services;
        ComPtr<IShellBrowser> browser;
        ComPtr<IShellView> view;
        ComPtr<IFolderView2> files;
        HWND own = nullptr;
        if (windows->Item(at, one.out()) != S_OK || !one || FAILED(one->QueryInterface(__uuidof(IServiceProvider), ppv(services)))
            || FAILED(services->QueryService(SID_STopLevelBrowser, __uuidof(IShellBrowser), ppv(browser))) || FAILED(browser->GetWindow(&own))
            || (own != root && (!tab || own != tab))) continue;
        if (SUCCEEDED(browser->QueryActiveShellView(view.out())) && view && SUCCEEDED(view->QueryInterface(__uuidof(IFolderView2), ppv(files)))) return files;
    }
    return none;
}

// One that nobody could read counts as having none: the question then says that it is for good.
bool showsWhatHasNoBin(HWND window) {
    ComPtr<IFolderView2> files = filesOnShow(window);
    if (!files) return true;
    ComPtr<IShellItemArray> chosen;
    DWORD count = 0;
    // Of many, one that would be gone is enough: they are nearly always of one folder.
    if (files->GetSelection(FALSE, chosen.out()) == S_OK && chosen && SUCCEEDED(chosen->GetCount(&count)) && count > 0) {
        for (DWORD index = 0; index < count && index < 20; ++index) {
            ComPtr<IShellItem> item;
            if (FAILED(chosen->GetItemAt(index, item.out())) || hasNoBin(pathOf(item.get()))) return true;
        }
        return false;
    }
    ComPtr<IShellItem> folder;
    return FAILED(files->GetFolder(__uuidof(IShellItem), ppv(folder))) || hasNoBin(pathOf(folder.get()));
}

} // namespace

extern "C" {

int versailles_win_path_has_no_bin(const char* path_utf8) {
    try {
        return path_utf8 && hasNoBin(wideFromUtf8(path_utf8)) ? 1 : 0;
    } catch (...) {
        return 0;
    }
}

int versailles_win_explorer_has_no_bin(void* window) {
    try {
        HWND handle = static_cast<HWND>(window);
        wchar_t kind[32] = {};
        // The desktop is of this computer.
        if (!handle || !GetClassNameW(GetAncestor(handle, GA_ROOT), kind, ARRAYSIZE(kind)) || std::wcscmp(kind, L"CabinetWClass") != 0) return 0;
        // Windows only says which tab a folder is in to a thread that has an apartment of its own.
        int answer = 1;
        std::thread([&] {
            if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) return;
            try {
                answer = showsWhatHasNoBin(handle) ? 1 : 0;
            } catch (...) {
                answer = 1;
            }
            CoUninitialize();
        }).join();
        return answer;
    } catch (...) {
        return 1;
    }
}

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
