// One picture of a monitor through Windows.Graphics.Capture, without C++/WinRT: this tree is compiled with Clang.
// The session is opened for that picture and closed after it: nothing stays running while nobody asked.
#include "versailles_win_screen.h"
#include "versailles_win_native.h"
#include "com_ptr.h"

#include <windows.h>
#include <d3d11.h>
#include <dxgi.h>
#include <inspectable.h>
#include <roapi.h>
#include <winstring.h>
#include <windows.graphics.directx.direct3d11.interop.h>

#include <cstring>
#include <mutex>

namespace {

// IIDs from the Windows SDK. Declared here so the file does not need C++/WinRT.
const GUID IID_IGraphicsCaptureItemInterop = {0x3628E81B, 0x3CAC, 0x4C60, {0xB7, 0xF4, 0x23, 0xCE, 0x0E, 0x0C, 0x33, 0x56}};
const GUID IID_IDirect3DDxgiInterfaceAccess = {0xA9B3D012, 0x3DF2, 0x4EE3, {0xB8, 0xD1, 0x86, 0x95, 0xF4, 0x57, 0xD3, 0xC1}};
const GUID IID_IGraphicsCaptureItem = {0x79C3F95B, 0x31F7, 0x4EC2, {0xA4, 0x64, 0x63, 0x2E, 0xF5, 0xD3, 0x07, 0x60}};
const GUID IID_IDirect3D11CaptureFramePoolStatics2 = {0x589B103F, 0x6BBC, 0x5DF5, {0xA9, 0x91, 0x02, 0xE2, 0x8B, 0x3B, 0x66, 0xD5}};
const GUID IID_IDirect3D11CaptureFramePool = {0x24EB6D22, 0x1975, 0x422E, {0x82, 0xE7, 0x78, 0x0D, 0xBD, 0x8D, 0xDF, 0x24}};
const GUID IID_IGraphicsCaptureSession = {0x814E42A9, 0xF70F, 0x4AD7, {0x93, 0x9B, 0xFD, 0xDC, 0xC6, 0xEB, 0x88, 0x0D}};
const GUID IID_IGraphicsCaptureSession2 = {0x2C39AE40, 0x7D2E, 0x5044, {0x80, 0x4E, 0x8B, 0x67, 0x99, 0xD4, 0xCF, 0x9E}};
const GUID IID_IGraphicsCaptureSession3 = {0xF2CDD966, 0x22AE, 0x5EA1, {0x95, 0x96, 0x3A, 0x28, 0x93, 0x44, 0xC3, 0xBE}};
const GUID IID_IDirect3D11CaptureFrame = {0xFA50C623, 0x38DA, 0x4B32, {0xAC, 0xF3, 0xFA, 0x97, 0x34, 0xAD, 0x80, 0x0E}};
const GUID IID_IDirect3DSurface = {0x0BF4A146, 0x13C1, 0x4694, {0xBE, 0xE3, 0x7A, 0xBF, 0x15, 0xEA, 0xF5, 0x86}};
const GUID IID_IClosable = {0x30D5A829, 0x7FA4, 0x4026, {0x83, 0xBB, 0xD7, 0x5B, 0xAE, 0x4E, 0xA9, 0x9E}};
const GUID IID_IGraphicsCaptureSessionStatics = {0x2224A540, 0x5974, 0x49AA, {0xB2, 0x32, 0x08, 0x82, 0x53, 0x6F, 0x4C, 0xB5}};

struct SizeInt32 { INT32 Width; INT32 Height; };

MIDL_INTERFACE("3628E81B-3CAC-4C60-B7F4-23CE0E0C3356")
IGraphicsCaptureItemInterop : IUnknown {
    virtual HRESULT STDMETHODCALLTYPE CreateForWindow(HWND window, REFIID riid, void** result) = 0;
    virtual HRESULT STDMETHODCALLTYPE CreateForMonitor(HMONITOR monitor, REFIID riid, void** result) = 0;
};

MIDL_INTERFACE("A9B3D012-3DF2-4EE3-B8D1-8695F457D3C1")
IDirect3DDxgiInterfaceAccess : IUnknown {
    virtual HRESULT STDMETHODCALLTYPE GetInterface(REFIID iid, void** object) = 0;
};

MIDL_INTERFACE("79C3F95B-31F7-4EC2-A464-632EF5D30760")
IGraphicsCaptureItem : IInspectable {
    virtual HRESULT STDMETHODCALLTYPE get_DisplayName(HSTRING* value) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_Size(SizeInt32* value) = 0;
};

MIDL_INTERFACE("30D5A829-7FA4-4026-83BB-D75BAE4EA99E")
IClosable : IInspectable {
    virtual HRESULT STDMETHODCALLTYPE Close() = 0;
};

MIDL_INTERFACE("0BF4A146-13C1-4694-BEE3-7ABF15EAF586")
IDirect3DSurface : IInspectable {
    virtual HRESULT STDMETHODCALLTYPE get_Description(void* value) = 0;
};

MIDL_INTERFACE("FA50C623-38DA-4B32-ACF3-FA9734AD800E")
IDirect3D11CaptureFrame : IInspectable {
    virtual HRESULT STDMETHODCALLTYPE get_Surface(IDirect3DSurface** value) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_SystemRelativeTime(void* value) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_ContentSize(SizeInt32* value) = 0;
};

MIDL_INTERFACE("814E42A9-F70F-4AD7-939B-FDDCC6EB880D")
IGraphicsCaptureSession : IInspectable {
    virtual HRESULT STDMETHODCALLTYPE StartCapture() = 0;
};

// In the WinRT ABI each of these is its own interface on IInspectable: its
// methods come right after IInspectable's, with no StartCapture or Create before them.
MIDL_INTERFACE("2C39AE40-7D2E-5044-804E-8B6799D4CF9E")
IGraphicsCaptureSession2 : IInspectable {
    virtual HRESULT STDMETHODCALLTYPE get_IsCursorCaptureEnabled(boolean* value) = 0;
    virtual HRESULT STDMETHODCALLTYPE put_IsCursorCaptureEnabled(boolean value) = 0;
};

MIDL_INTERFACE("F2CDD966-22AE-5EA1-9596-3A289344C3BE")
IGraphicsCaptureSession3 : IInspectable {
    virtual HRESULT STDMETHODCALLTYPE get_IsBorderRequired(boolean* value) = 0;
    virtual HRESULT STDMETHODCALLTYPE put_IsBorderRequired(boolean value) = 0;
};

MIDL_INTERFACE("24EB6D22-1975-422E-82E7-780DBD8DDF24")
IDirect3D11CaptureFramePool : IInspectable {
    virtual HRESULT STDMETHODCALLTYPE Recreate(IInspectable* device, INT32 format, INT32 buffers, SizeInt32 size) = 0;
    virtual HRESULT STDMETHODCALLTYPE TryGetNextFrame(IDirect3D11CaptureFrame** result) = 0;
    virtual HRESULT STDMETHODCALLTYPE add_FrameArrived(IInspectable* handler, void* token) = 0;
    virtual HRESULT STDMETHODCALLTYPE remove_FrameArrived(INT64 token) = 0;
    virtual HRESULT STDMETHODCALLTYPE CreateCaptureSession(IGraphicsCaptureItem* item, IGraphicsCaptureSession** result) = 0;
    virtual HRESULT STDMETHODCALLTYPE get_DispatcherQueue(IInspectable** value) = 0;
};

MIDL_INTERFACE("589B103F-6BBC-5DF5-A991-02E28B3B66D5")
IDirect3D11CaptureFramePoolStatics2 : IInspectable {
    virtual HRESULT STDMETHODCALLTYPE CreateFreeThreaded(IInspectable* device, INT32 format, INT32 buffers, SizeInt32 size,
                                                         IDirect3D11CaptureFramePool** result) = 0;
};

MIDL_INTERFACE("2224A540-5974-49AA-B232-0882536F4CB5")
IGraphicsCaptureSessionStatics : IInspectable {
    virtual HRESULT STDMETHODCALLTYPE IsSupported(boolean* value) = 0;
};

std::mutex turn;

// RoInitialize binds to the calling thread: the thread that asks for the first picture may be gone by the next one.
// One MTA for the whole process instead, started once; its cookie is kept on purpose until the process ends.
void ensureCom() {
    static std::once_flag once;
    std::call_once(once, [] {
        CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        CO_MTA_USAGE_COOKIE cookie = nullptr;
        CoIncrementMTAUsage(&cookie);
    });
}

HSTRING name(const wchar_t* text) {
    HSTRING value = nullptr;
    WindowsCreateString(text, static_cast<UINT32>(wcslen(text)), &value);
    return value;
}

template <typename T>
bool factory(const wchar_t* className, const GUID& iid, ComPtr<T>& out) {
    HSTRING id = name(className);
    const HRESULT hr = RoGetActivationFactory(id, iid, reinterpret_cast<void**>(out.out()));
    WindowsDeleteString(id);
    return SUCCEEDED(hr);
}

bool supported() {
    ComPtr<IGraphicsCaptureSessionStatics> statics;
    boolean yes = 0;
    return factory(L"Windows.Graphics.Capture.GraphicsCaptureSession", IID_IGraphicsCaptureSessionStatics, statics)
        && SUCCEEDED(statics->IsSupported(&yes)) && yes;
}

bool makeDevice(ComPtr<ID3D11Device>& device, ComPtr<ID3D11DeviceContext>& context) {
    const D3D_FEATURE_LEVEL levels[] = {D3D_FEATURE_LEVEL_11_0, D3D_FEATURE_LEVEL_10_1, D3D_FEATURE_LEVEL_10_0};
    HRESULT hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_HARDWARE, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, levels, 3,
                                   D3D11_SDK_VERSION, device.out(), nullptr, context.out());
    if (FAILED(hr)) {
        hr = D3D11CreateDevice(nullptr, D3D_DRIVER_TYPE_WARP, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, levels, 3, D3D11_SDK_VERSION,
                               device.out(), nullptr, context.out());
    }
    return SUCCEEDED(hr);
}

bool wrapDevice(ID3D11Device* device, ComPtr<IInspectable>& wrapped) {
    ComPtr<IDXGIDevice> dxgi;
    if (FAILED(device->QueryInterface(__uuidof(IDXGIDevice), reinterpret_cast<void**>(dxgi.out())))) return false;
    return SUCCEEDED(CreateDirect3D11DeviceFromDXGIDevice(dxgi.get(), reinterpret_cast<IInspectable**>(wrapped.out())));
}

}  // namespace

extern "C" int versailles_win_capture_supported(void) {
    std::lock_guard<std::mutex> lock(turn);
    ensureCom();
    return supported() ? 1 : 0;
}

extern "C" int versailles_win_capture_monitor(int left, int top, int timeout_ms, uint8_t** bgra, int* width, int* height) {
    if (!bgra || !width || !height) return 1;
    *bgra = nullptr;
    *width = 0;
    *height = 0;
    std::lock_guard<std::mutex> lock(turn);
    ensureCom();
    if (!supported()) return 2;
    POINT point{left, top};
    HMONITOR monitor = MonitorFromPoint(point, MONITOR_DEFAULTTONEAREST);
    if (!monitor) return 3;
    ComPtr<ID3D11Device> device;
    ComPtr<ID3D11DeviceContext> context;
    if (!makeDevice(device, context)) return 4;
    ComPtr<IInspectable> wrapped;
    if (!wrapDevice(device.get(), wrapped)) return 5;
    ComPtr<IGraphicsCaptureItemInterop> interop;
    if (!factory(L"Windows.Graphics.Capture.GraphicsCaptureItem", IID_IGraphicsCaptureItemInterop, interop)) return 6;
    ComPtr<IGraphicsCaptureItem> item;
    if (FAILED(interop->CreateForMonitor(monitor, IID_IGraphicsCaptureItem, reinterpret_cast<void**>(item.out())))) return 7;
    SizeInt32 size{};
    if (FAILED(item->get_Size(&size)) || size.Width <= 0 || size.Height <= 0) return 8;
    ComPtr<IDirect3D11CaptureFramePoolStatics2> poolStatics;
    if (!factory(L"Windows.Graphics.Capture.Direct3D11CaptureFramePool", IID_IDirect3D11CaptureFramePoolStatics2, poolStatics)) return 9;
    ComPtr<IDirect3D11CaptureFramePool> pool;
    // DirectXPixelFormat.B8G8R8A8UIntNormalized = 87
    if (FAILED(poolStatics->CreateFreeThreaded(wrapped.get(), 87, 1, size, pool.out()))) return 10;
    ComPtr<IGraphicsCaptureSession> session;
    if (FAILED(pool->CreateCaptureSession(item.get(), session.out()))) {
        ComPtr<IClosable> closePoolOnly;
        if (SUCCEEDED(pool->QueryInterface(IID_IClosable, reinterpret_cast<void**>(closePoolOnly.out())))) closePoolOnly->Close();
        return 11;
    }
    ComPtr<IGraphicsCaptureSession2> session2;
    if (SUCCEEDED(session->QueryInterface(IID_IGraphicsCaptureSession2, reinterpret_cast<void**>(session2.out())))) {
        session2->put_IsCursorCaptureEnabled(0);
    }
    // Where the border cannot be turned off (Windows 10, older 11), Windows draws a yellow border around every
    // capture: the person would see a flash per picture. Give up before StartCapture; the caller uses BitBlt.
    ComPtr<IGraphicsCaptureSession3> session3;
    if (FAILED(session->QueryInterface(IID_IGraphicsCaptureSession3, reinterpret_cast<void**>(session3.out())))
        || !session3 || FAILED(session3->put_IsBorderRequired(0))) {
        ComPtr<IClosable> closeSession, closePool;
        if (SUCCEEDED(session->QueryInterface(IID_IClosable, reinterpret_cast<void**>(closeSession.out())))) closeSession->Close();
        if (SUCCEEDED(pool->QueryInterface(IID_IClosable, reinterpret_cast<void**>(closePool.out())))) closePool->Close();
        return 14;
    }
    if (FAILED(session->StartCapture())) {
        ComPtr<IClosable> closeSession, closePool;
        if (SUCCEEDED(session->QueryInterface(IID_IClosable, reinterpret_cast<void**>(closeSession.out())))) closeSession->Close();
        if (SUCCEEDED(pool->QueryInterface(IID_IClosable, reinterpret_cast<void**>(closePool.out())))) closePool->Close();
        return 12;
    }
    const DWORD start = GetTickCount(), limit = timeout_ms > 0 ? static_cast<DWORD>(timeout_ms) : 300;
    ComPtr<IDirect3D11CaptureFrame> frame;
    while (!frame) {
        pool->TryGetNextFrame(frame.out());
        if (frame) break;
        if (GetTickCount() - start >= limit) break;
        Sleep(5);
    }
    int status = 13;
    if (frame) {
        ComPtr<IDirect3DSurface> surface;
        ComPtr<IDirect3DDxgiInterfaceAccess> access;
        ComPtr<ID3D11Texture2D> texture;
        if (SUCCEEDED(frame->get_Surface(surface.out()))
            && SUCCEEDED(surface->QueryInterface(IID_IDirect3DDxgiInterfaceAccess, reinterpret_cast<void**>(access.out())))
            && SUCCEEDED(access->GetInterface(__uuidof(ID3D11Texture2D), reinterpret_cast<void**>(texture.out())))) {
            D3D11_TEXTURE2D_DESC desc{};
            texture->GetDesc(&desc);
            desc.Usage = D3D11_USAGE_STAGING;
            desc.BindFlags = 0;
            desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
            desc.MiscFlags = 0;
            ComPtr<ID3D11Texture2D> staging;
            D3D11_MAPPED_SUBRESOURCE mapped{};
            if (SUCCEEDED(device->CreateTexture2D(&desc, nullptr, staging.out()))) {
                context->CopyResource(staging.get(), texture.get());
                if (SUCCEEDED(context->Map(staging.get(), 0, D3D11_MAP_READ, 0, &mapped))) {
                    const int w = static_cast<int>(desc.Width), h = static_cast<int>(desc.Height);
                    auto* out = static_cast<uint8_t*>(malloc(static_cast<size_t>(w) * static_cast<size_t>(h) * 4));
                    if (out) {
                        for (int y = 0; y < h; ++y) {
                            memcpy(out + static_cast<size_t>(y) * static_cast<size_t>(w) * 4,
                                   static_cast<uint8_t*>(mapped.pData) + static_cast<size_t>(y) * mapped.RowPitch,
                                   static_cast<size_t>(w) * 4);
                        }
                        *bgra = out;
                        *width = w;
                        *height = h;
                        status = 0;
                    }
                    context->Unmap(staging.get(), 0);
                }
            }
        }
    }
    ComPtr<IClosable> closeSession, closePool;
    if (SUCCEEDED(session->QueryInterface(IID_IClosable, reinterpret_cast<void**>(closeSession.out())))) closeSession->Close();
    if (SUCCEEDED(pool->QueryInterface(IID_IClosable, reinterpret_cast<void**>(closePool.out())))) closePool->Close();
    return status;
}
