// Minimal COM smart pointer shared by the CWinNative translation units.
// Not a public header: lives outside include/ so Swift never sees it.

#ifndef VERSAILLES_WIN_NATIVE_COM_PTR_H
#define VERSAILLES_WIN_NATIVE_COM_PTR_H

#include <windows.h>
#include <combaseapi.h>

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

// IID_PPV_ARGS needs a real T**, which ComPtr<T>* is not. Pass the IID
// explicitly and hand out-params this helper instead:
//   CoCreateInstance(clsid, nullptr, ctx, IID_IFoo, ppv(foo));
template <typename T>
void** ppv(ComPtr<T>& p) {
    return reinterpret_cast<void**>(p.out());
}

// Before anything of COM. Swift calls from any of its threads and goes on in another after each await, so none can be told to
// enter an apartment and leave it: all are in the multithreaded one, which stays for as long as the process lives.
inline void useCOM() {
    static const HRESULT once = [] { CO_MTA_USAGE_COOKIE forGood; return CoIncrementMTAUsage(&forGood); }();
    (void)once;
}

#endif // VERSAILLES_WIN_NATIVE_COM_PTR_H
