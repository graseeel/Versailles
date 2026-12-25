// Shell and Core Audio questions with one-shot answers: shortcut targets, the apps of
// the Store, the default browser, who is playing sound, and the volume of the output in use.

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "versailles_win_native.h"
#include "com_ptr.h"

#include <windows.h>
#include <objbase.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <shobjidl.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <audiopolicy.h>
#include <endpointvolume.h>

#include <algorithm>
#include <cwctype>
#include <cstdlib>
#include <cstring>
#include <string>

namespace {

const GUID kClsidMMDeviceEnumerator = {
    0xBCDE0395, 0xE52F, 0x467C, {0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E}
};
// PKEY_AudioEndpoint_FormFactor; no import lib on this toolchain defines it.
const PROPERTYKEY kFormFactor = {
    {0x1DA5D803, 0xD492, 0x4EDD, {0x8C, 0x23, 0xE0, 0xC0, 0xFF, 0xEE, 0x7F, 0x0E}}, 0
};
// DEVPKEY_Device_EnumeratorName: identifies bus (USB, BTHENUM, HDAUDIO, etc.) without reading the device name.
const PROPERTYKEY kEnumeratorName = {
    {0xA45C254E, 0xDF1C, 0x4EFD, {0x80, 0x20, 0x67, 0xD1, 0x46, 0xA8, 0x50, 0xE0}}, 24
};

int classifyMicrophoneKind(const std::wstring& enumerator, UINT32 formFactor) {
    std::wstring upper = enumerator;
    for (wchar_t& ch : upper) ch = static_cast<wchar_t>(std::towupper(ch));
    if (upper.find(L"BTH") != std::wstring::npos) return 2; // bluetooth
    if (upper.find(L"USB") != std::wstring::npos) return 3; // usb
    if (upper.find(L"HDAUDIO") != std::wstring::npos
        || upper.find(L"INTELAUDIO") != std::wstring::npos
        || upper.find(L"ACP") != std::wstring::npos
        || upper.find(L"SNDW") != std::wstring::npos) return 1; // built-in
    if (formFactor == Microphone || formFactor == DigitalAudioDisplayDevice) return 1;
    return 0;
}

char* utf8Copy(const wchar_t* text) {
    if (!text || !*text) return nullptr;
    const int needed = WideCharToMultiByte(CP_UTF8, 0, text, -1, nullptr, 0, nullptr, nullptr);
    if (needed <= 1) return nullptr;
    char* copy = static_cast<char*>(std::malloc(static_cast<size_t>(needed)));
    if (copy) WideCharToMultiByte(CP_UTF8, 0, text, -1, copy, needed, nullptr, nullptr);
    return copy;
}

std::wstring wide(const char* text) {
    if (!text) return L"";
    const int needed = MultiByteToWideChar(CP_UTF8, 0, text, -1, nullptr, 0);
    if (needed <= 1) return L"";
    std::wstring out(static_cast<size_t>(needed), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, text, -1, out.data(), needed);
    out.resize(static_cast<size_t>(needed - 1));
    return out;
}

// System.AppUserModel.PackageInstallPath; not in the headers of the SDK.
const PROPERTYKEY kPackageFolder = {
    {0x9F4C2855, 0x9F79, 0x4B39, {0xA8, 0xD0, 0xE1, 0xD4, 0x2D, 0xE1, 0xD5, 0xF3}}, 15
};

struct TaskText {
    LPWSTR text = nullptr;
    ~TaskText() { CoTaskMemFree(text); }
    std::wstring str() const { return text ? text : L""; }
};

bool enumerator(ComPtr<IMMDeviceEnumerator>& out) {
    return SUCCEEDED(CoCreateInstance(kClsidMMDeviceEnumerator, nullptr, CLSCTX_ALL,
                                      __uuidof(IMMDeviceEnumerator), ppv(out))) && out;
}

bool endpointVolume(const char* deviceId, ComPtr<IAudioEndpointVolume>& volume) {
    ComPtr<IMMDeviceEnumerator> devices;
    ComPtr<IMMDevice> device;
    DWORD state = 0;
    return enumerator(devices) && SUCCEEDED(devices->GetDevice(wide(deviceId).c_str(), device.out())) && device
        && SUCCEEDED(device->GetState(&state)) && state == DEVICE_STATE_ACTIVE
        && SUCCEEDED(device->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr, ppv(volume))) && volume;
}

} // namespace

extern "C" {

char* versailles_win_shortcut_target(const char* path_utf8) {
    useCOM();
    ComPtr<IShellLinkW> link;
    ComPtr<IPersistFile> file;
    if (FAILED(CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER, __uuidof(IShellLinkW), ppv(link))) || !link
        || FAILED(link->QueryInterface(__uuidof(IPersistFile), ppv(file))) || !file
        || FAILED(file->Load(wide(path_utf8).c_str(), STGM_READ))) return nullptr;
    wchar_t arguments[INFOTIPSIZE] = {};
    // What it opens is more than the program: the shortcut stays the way to open it.
    if (FAILED(link->GetArguments(arguments, INFOTIPSIZE)) || arguments[0]) return nullptr;
    wchar_t target[MAX_PATH * 4] = {};
    if (link->GetPath(target, ARRAYSIZE(target), nullptr, 0) != S_OK) return nullptr;
    return utf8Copy(target);
}

char* versailles_win_store_apps(void) {
    useCOM();
    ComPtr<IShellItem> folder;
    ComPtr<IEnumShellItems> items;
    if (FAILED(SHGetKnownFolderItem(FOLDERID_AppsFolder, KF_FLAG_DONT_VERIFY, nullptr, __uuidof(IShellItem), ppv(folder))) || !folder
        || FAILED(folder->BindToHandler(nullptr, BHID_EnumItems, __uuidof(IEnumShellItems), ppv(items))) || !items) return nullptr;
    std::wstring out;
    ComPtr<IShellItem> item;
    while (items->Next(1, item.out(), nullptr) == S_OK) {
        // The others are programs with a shortcut in the Start menu.
        TaskText id, name, place;
        if (FAILED(item->GetDisplayName(SIGDN_PARENTRELATIVEPARSING, &id.text)) || !wcschr(id.text, L'!')
            || FAILED(item->GetDisplayName(SIGDN_NORMALDISPLAY, &name.text))) continue;
        ComPtr<IShellItem2> details;
        if (SUCCEEDED(item->QueryInterface(__uuidof(IShellItem2), ppv(details)))) details->GetString(kPackageFolder, &place.text);
        out += id.str() + L"\t" + name.str() + L"\t" + place.str() + L"\n";
    }
    return utf8Copy(out.c_str());
}

uint32_t versailles_win_open_store_app(const char* id_utf8) {
    useCOM();
    ComPtr<IApplicationActivationManager> manager;
    DWORD pid = 0;
    if (FAILED(CoCreateInstance(__uuidof(ApplicationActivationManager), nullptr, CLSCTX_LOCAL_SERVER,
                                __uuidof(IApplicationActivationManager), ppv(manager))) || !manager) return 0;
    // Without this the window opens behind the others.
    CoAllowSetForegroundWindow(manager.get(), nullptr);
    return SUCCEEDED(manager->ActivateApplication(wide(id_utf8).c_str(), nullptr, AO_NONE, &pid)) ? pid : 0;
}

char* versailles_win_default_program(const char* scheme_utf8) {
    const auto scheme = wide(scheme_utf8);
    wchar_t found[MAX_PATH * 4] = {};
    // Any program may have an id, for the taskbar. Only one of the Store has the "!".
    for (const ASSOCSTR asked : {ASSOCSTR_APPID, ASSOCSTR_EXECUTABLE}) {
        DWORD size = ARRAYSIZE(found);
        if (FAILED(AssocQueryStringW(ASSOCF_IS_PROTOCOL, asked, scheme.c_str(), L"open", found, &size))) continue;
        if (asked == ASSOCSTR_EXECUTABLE || wcschr(found, L'!')) return utf8Copy(found);
    }
    return nullptr;
}

int versailles_win_audio_processes(int capturing, int audible_only, uint32_t* pids, int capacity) {
    useCOM();
    ComPtr<IMMDeviceEnumerator> devices;
    ComPtr<IMMDeviceCollection> endpoints;
    UINT count = 0;
    if (!pids || !enumerator(devices)
        || FAILED(devices->EnumAudioEndpoints(capturing ? eCapture : eRender, DEVICE_STATE_ACTIVE, endpoints.out())) || !endpoints
        || FAILED(endpoints->GetCount(&count))) return -1;
    int found = 0;
    for (UINT i = 0; i < count; ++i) {
        ComPtr<IMMDevice> device;
        ComPtr<IAudioSessionManager2> manager;
        ComPtr<IAudioSessionEnumerator> sessions;
        int total = 0;
        if (FAILED(endpoints->Item(i, device.out())) || !device
            || FAILED(device->Activate(__uuidof(IAudioSessionManager2), CLSCTX_ALL, nullptr, ppv(manager))) || !manager
            || FAILED(manager->GetSessionEnumerator(sessions.out())) || !sessions
            || FAILED(sessions->GetCount(&total))) continue;
        for (int s = 0; s < total && found < capacity; ++s) {
            ComPtr<IAudioSessionControl> control;
            ComPtr<IAudioSessionControl2> details;
            AudioSessionState state = AudioSessionStateInactive;
            DWORD pid = 0;
            if (FAILED(sessions->GetSession(s, control.out())) || !control
                || FAILED(control->GetState(&state)) || state != AudioSessionStateActive
                || FAILED(control->QueryInterface(__uuidof(IAudioSessionControl2), ppv(details))) || !details
                || details->IsSystemSoundsSession() == S_OK
                || FAILED(details->GetProcessId(&pid)) || pid == 0) continue;
            // Under -60 dB no microphone hears it (a quiet call sends -76). A stream whose level cannot be read counts as heard.
            ComPtr<IAudioMeterInformation> meter;
            float peak = 0;
            if (audible_only && SUCCEEDED(control->QueryInterface(__uuidof(IAudioMeterInformation), ppv(meter))) && meter
                && SUCCEEDED(meter->GetPeakValue(&peak)) && peak < 0.001f) continue;
            pids[found++] = pid;
        }
    }
    return found;
}

char* versailles_win_output_to_lower(void) {
    useCOM();
    ComPtr<IMMDeviceEnumerator> devices;
    ComPtr<IMMDevice> device;
    ComPtr<IPropertyStore> properties;
    if (!enumerator(devices) || FAILED(devices->GetDefaultAudioEndpoint(eRender, eConsole, device.out())) || !device) return nullptr;
    if (SUCCEEDED(device->OpenPropertyStore(STGM_READ, properties.out())) && properties) {
        PROPVARIANT form;
        PropVariantInit(&form);
        const bool worn = SUCCEEDED(properties->GetValue(kFormFactor, &form)) && form.vt == VT_UI4
            && (form.ulVal == Headphones || form.ulVal == Headset || form.ulVal == Handset);
        PropVariantClear(&form);
        if (worn) return nullptr;
    }
    ComPtr<IAudioEndpointVolume> volume;
    BOOL muted = FALSE;
    if (FAILED(device->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr, ppv(volume))) || !volume
        || FAILED(volume->GetMute(&muted)) || muted) return nullptr;
    LPWSTR id = nullptr;
    if (FAILED(device->GetId(&id))) return nullptr;
    char* copy = utf8Copy(id);
    CoTaskMemFree(id);
    return copy;
}

int versailles_win_default_microphone_info(
    char* id_utf8,
    int id_capacity,
    int* out_kind,
    int* out_sample_rate,
    int* out_channels,
    int* out_muted
) {
    useCOM();
    ComPtr<IMMDeviceEnumerator> devices;
    ComPtr<IMMDevice> device;
    if (!enumerator(devices)) return 0;
    if (FAILED(devices->GetDefaultAudioEndpoint(eCapture, eCommunications, device.out())) || !device) {
        if (FAILED(devices->GetDefaultAudioEndpoint(eCapture, eConsole, device.out())) || !device) return 0;
    }
    if (id_utf8 && id_capacity > 0) {
        id_utf8[0] = 0;
        TaskText id;
        if (SUCCEEDED(device->GetId(&id.text)) && id.text) {
            WideCharToMultiByte(CP_UTF8, 0, id.text, -1, id_utf8, id_capacity, nullptr, nullptr);
            id_utf8[id_capacity - 1] = 0;
        }
    }
    if (out_kind) {
        *out_kind = 0;
        ComPtr<IPropertyStore> properties;
        if (SUCCEEDED(device->OpenPropertyStore(STGM_READ, properties.out())) && properties) {
            UINT32 formFactor = 0;
            std::wstring bus;
            PROPVARIANT prop;
            PropVariantInit(&prop);
            if (SUCCEEDED(properties->GetValue(kFormFactor, &prop)) && prop.vt == VT_UI4) formFactor = prop.ulVal;
            PropVariantClear(&prop);
            PropVariantInit(&prop);
            if (SUCCEEDED(properties->GetValue(kEnumeratorName, &prop)) && prop.vt == VT_LPWSTR && prop.pwszVal) bus = prop.pwszVal;
            PropVariantClear(&prop);
            *out_kind = classifyMicrophoneKind(bus, formFactor);
        }
    }
    if (out_sample_rate || out_channels) {
        if (out_sample_rate) *out_sample_rate = 0;
        if (out_channels) *out_channels = 0;
        ComPtr<IAudioClient> client;
        WAVEFORMATEX* mix = nullptr;
        if (SUCCEEDED(device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, ppv(client))) && client
            && SUCCEEDED(client->GetMixFormat(&mix)) && mix) {
            if (out_sample_rate) *out_sample_rate = static_cast<int>(mix->nSamplesPerSec);
            if (out_channels) *out_channels = static_cast<int>(mix->nChannels);
            CoTaskMemFree(mix);
        }
    }
    if (out_muted) {
        *out_muted = 0;
        ComPtr<IAudioEndpointVolume> volume;
        BOOL isMuted = FALSE;
        if (SUCCEEDED(device->Activate(__uuidof(IAudioEndpointVolume), CLSCTX_ALL, nullptr, ppv(volume))) && volume
            && SUCCEEDED(volume->GetMute(&isMuted))) {
            *out_muted = isMuted ? 1 : 0;
        }
    }
    return 1;
}

float versailles_win_output_volume(const char* device_id_utf8) {
    useCOM();
    ComPtr<IAudioEndpointVolume> volume;
    float level = -1;
    if (!endpointVolume(device_id_utf8, volume) || FAILED(volume->GetMasterVolumeLevelScalar(&level))) return -1;
    return level;
}

int versailles_win_set_output_volume(const char* device_id_utf8, float level) {
    useCOM();
    ComPtr<IAudioEndpointVolume> volume;
    return level >= 0 && level <= 1 && endpointVolume(device_id_utf8, volume)
        && SUCCEEDED(volume->SetMasterVolumeLevelScalar(level, nullptr)) ? 1 : 0;
}

} // extern "C"
