// Natural speech synthesis via Windows.Media.SpeechSynthesis (WinRT ABI).
//
// No C++ exception escapes this file. Calls run in the process-wide MTA via
// useCOM() (and fall back to RoInitialize if WinRT is not yet initialized).
// Asynchronous WinRT calls wait on a manual-reset Win32 event so they wake
// immediately on completion or on versailles_win_tts_cancel_signal.

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "versailles_win_native.h"
#include "com_ptr.h"

#include <windows.h>
#include <roapi.h>
#include <winstring.h>
#include <asyncinfo.h>
#include <windows.foundation.h>
#include <windows.foundation.collections.h>
#include <windows.storage.streams.h>
#include <windows.media.speechsynthesis.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

namespace {

using ABI::Windows::Foundation::AsyncStatus;
using ABI::Windows::Foundation::Collections::IVectorView;
using ABI::Windows::Media::SpeechSynthesis::IInstalledVoicesStatic;
using ABI::Windows::Media::SpeechSynthesis::ISpeechSynthesizer;
using ABI::Windows::Media::SpeechSynthesis::ISpeechSynthesisStream;
using ABI::Windows::Media::SpeechSynthesis::IVoiceInformation;
using ABI::Windows::Media::SpeechSynthesis::VoiceInformation;
using ABI::Windows::Storage::Streams::IDataReader;
using ABI::Windows::Storage::Streams::IDataReaderFactory;
using ABI::Windows::Storage::Streams::IInputStream;
using ABI::Windows::Storage::Streams::IRandomAccessStream;

using SpeechStreamAsyncOp = __FIAsyncOperation_1_Windows__CMedia__CSpeechSynthesis__CSpeechSynthesisStream;
using SpeechStreamCompletedHandler = __FIAsyncOperationCompletedHandler_1_Windows__CMedia__CSpeechSynthesis__CSpeechSynthesisStream;
using LoadAsyncOp = __FIAsyncOperation_1_UINT32;
using LoadCompletedHandler = __FIAsyncOperationCompletedHandler_1_UINT32;
using VoiceList = __FIVectorView_1_Windows__CMedia__CSpeechSynthesis__CVoiceInformation;

constexpr UINT64 kMaxWavBytes = 64ull * 1024ull * 1024ull;
constexpr UINT32 kReadChunkBytes = 65536u;
constexpr DWORD kAsyncTimeoutMs = 30000u;

const GUID kWavSubformatPCM = {
    0x00000001, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}
};
const GUID kWavSubformatFloat = {
    0x00000003, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}
};

struct CancelState {
    std::atomic<bool> cancelled{false};
    HANDLE event = nullptr;
    std::mutex mutex;
    IAsyncInfo* activeOp = nullptr;

    CancelState() : event(CreateEventW(nullptr, TRUE, FALSE, nullptr)) {}
    ~CancelState() {
        if (event) CloseHandle(event);
    }

    void signal() {
        cancelled.store(true, std::memory_order_release);
        if (event) SetEvent(event);
        IAsyncInfo* toCancel = nullptr;
        {
            std::lock_guard<std::mutex> lock(mutex);
            if (activeOp) {
                toCancel = activeOp;
                toCancel->AddRef();
            }
        }
        if (toCancel) {
            toCancel->Cancel();
            toCancel->Release();
        }
    }

    bool isCancelled() const {
        return cancelled.load(std::memory_order_acquire);
    }

    // Registers an active IAsyncInfo. Returns false if already cancelled (after calling Cancel()).
    bool attach(IAsyncInfo* info) {
        if (!info) return false;
        {
            std::lock_guard<std::mutex> lock(mutex);
            if (cancelled.load(std::memory_order_acquire)) {
                info->Cancel();
                return false;
            }
            activeOp = info;
            activeOp->AddRef();
        }
        return true;
    }

    void detach(IAsyncInfo* info) {
        IAsyncInfo* releaseMe = nullptr;
        {
            std::lock_guard<std::mutex> lock(mutex);
            if (activeOp == info) {
                releaseMe = activeOp;
                activeOp = nullptr;
            }
        }
        if (releaseMe) releaseMe->Release();
    }
};

struct ScopedHString {
    HSTRING value = nullptr;
    ScopedHString() = default;
    ~ScopedHString() { reset(); }
    ScopedHString(const ScopedHString&) = delete;
    ScopedHString& operator=(const ScopedHString&) = delete;
    void reset() {
        if (value) {
            WindowsDeleteString(value);
            value = nullptr;
        }
    }
    HSTRING* out() {
        reset();
        return &value;
    }
    bool set(const std::wstring& text) {
        reset();
        return SUCCEEDED(WindowsCreateString(text.c_str(), static_cast<UINT32>(text.size()), &value));
    }
    bool setStatic(const wchar_t* text) {
        reset();
        if (!text) return false;
        return SUCCEEDED(WindowsCreateString(text, static_cast<UINT32>(std::wcslen(text)), &value));
    }
};

bool ensureWinRT() {
    useCOM();
    // RoInitialize is idempotent in an MTA thread; RPC_E_CHANGED_MODE means STA already set on caller thread.
    static const HRESULT once = [] {
        HRESULT hr = RoInitialize(RO_INIT_MULTITHREADED);
        if (hr == S_FALSE || hr == RPC_E_CHANGED_MODE) return S_OK;
        return hr;
    }();
    return SUCCEEDED(once);
}

std::wstring utf8ToWide(const char* text) {
    if (!text || !*text) return {};
    const int needed = MultiByteToWideChar(CP_UTF8, 0, text, -1, nullptr, 0);
    if (needed <= 0) return {};
    std::wstring out(static_cast<size_t>(needed), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, text, -1, out.data(), needed);
    out.resize(static_cast<size_t>(needed - 1));
    return out;
}

std::string wideToUtf8(const wchar_t* text, size_t length) {
    if (!text || length == 0) return {};
    const int needed = WideCharToMultiByte(CP_UTF8, 0, text, static_cast<int>(length), nullptr, 0, nullptr, nullptr);
    if (needed <= 0) return {};
    std::string out(static_cast<size_t>(needed), '\0');
    WideCharToMultiByte(CP_UTF8, 0, text, static_cast<int>(length), out.data(), needed, nullptr, nullptr);
    return out;
}

std::string hstringToUtf8(HSTRING value) {
    if (!value) return {};
    UINT32 length = 0;
    const wchar_t* raw = WindowsGetStringRawBuffer(value, &length);
    return wideToUtf8(raw, static_cast<size_t>(length));
}

std::string trimAscii(const std::string& s) {
    size_t start = 0;
    while (start < s.size() && (s[start] == ' ' || s[start] == '\t' || s[start] == '\r' || s[start] == '\n')) {
        ++start;
    }
    size_t end = s.size();
    while (end > start && (s[end - 1] == ' ' || s[end - 1] == '\t' || s[end - 1] == '\r' || s[end - 1] == '\n')) {
        --end;
    }
    return s.substr(start, end - start);
}

std::string lowerAscii(const std::string& s) {
    std::string out;
    out.reserve(s.size());
    for (unsigned char c : s) {
        out.push_back((c >= 'A' && c <= 'Z') ? static_cast<char>(c - 'A' + 'a') : static_cast<char>(c));
    }
    return out;
}

std::string normalizeLocale(const std::string& raw) {
    std::string out = lowerAscii(trimAscii(raw));
    for (char& c : out) {
        if (c == '_') c = '-';
    }
    return out;
}

std::string primaryLanguage(const std::string& normalizedLocale) {
    const size_t dash = normalizedLocale.find('-');
    return dash == std::string::npos ? normalizedLocale : normalizedLocale.substr(0, dash);
}

std::string cleanTabField(std::string s) {
    for (char& c : s) {
        if (c == '\t' || c == '\r' || c == '\n') c = ' ';
    }
    return s;
}

template <typename Op, typename Handler>
class CompletionHandler final : public Handler {
    std::atomic<ULONG> refs{1};
    HANDLE doneEvent;
    const GUID handlerIid;

public:
    CompletionHandler(HANDLE done, const GUID& iid) : doneEvent(done), handlerIid(iid) {}

    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID riid, void** ppvObject) override {
        if (!ppvObject) return E_POINTER;
        if (riid == IID_IUnknown || riid == handlerIid || riid == IID_IAgileObject) {
            *ppvObject = static_cast<Handler*>(this);
            AddRef();
            return S_OK;
        }
        *ppvObject = nullptr;
        return E_NOINTERFACE;
    }

    ULONG STDMETHODCALLTYPE AddRef() override {
        return refs.fetch_add(1, std::memory_order_relaxed) + 1;
    }

    ULONG STDMETHODCALLTYPE Release() override {
        const ULONG next = refs.fetch_sub(1, std::memory_order_acq_rel) - 1;
        if (next == 0) delete this;
        return next;
    }

    HRESULT STDMETHODCALLTYPE Invoke(Op* /*asyncInfo*/, AsyncStatus /*status*/) override {
        if (doneEvent) SetEvent(doneEvent);
        return S_OK;
    }
};

// Waits for a WinRT async operation, waking immediately on completion or cancellation.
// Returns VERSAILLES_WIN_TTS_OK when status == Completed.
template <typename Op, typename Handler>
int waitForAsync(Op* op, CancelState* cancel) {
    if (!op) return VERSAILLES_WIN_TTS_ERROR;
    if (cancel && cancel->isCancelled()) {
        ComPtr<IAsyncInfo> info;
        if (SUCCEEDED(op->QueryInterface(__uuidof(IAsyncInfo), ppv(info))) && info) {
            info->Cancel();
        }
        return VERSAILLES_WIN_TTS_CANCELLED;
    }

    ComPtr<IAsyncInfo> info;
    if (FAILED(op->QueryInterface(__uuidof(IAsyncInfo), ppv(info))) || !info) {
        return VERSAILLES_WIN_TTS_ERROR;
    }
    if (cancel && !cancel->attach(info.get())) {
        return VERSAILLES_WIN_TTS_CANCELLED;
    }

    HANDLE doneEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!doneEvent) {
        if (cancel) cancel->detach(info.get());
        return VERSAILLES_WIN_TTS_ERROR;
    }

    auto* handler = new (std::nothrow) CompletionHandler<Op, Handler>(doneEvent, __uuidof(Handler));
    if (!handler) {
        CloseHandle(doneEvent);
        if (cancel) cancel->detach(info.get());
        return VERSAILLES_WIN_TTS_ERROR;
    }

    const HRESULT putHr = op->put_Completed(handler);
    handler->Release();
    if (FAILED(putHr)) {
        CloseHandle(doneEvent);
        if (cancel) cancel->detach(info.get());
        return VERSAILLES_WIN_TTS_ERROR;
    }

    HANDLE waits[2] = {doneEvent, cancel ? cancel->event : nullptr};
    const DWORD waitCount = (cancel && cancel->event) ? 2u : 1u;
    const DWORD waitResult = WaitForMultipleObjects(waitCount, waits, FALSE, kAsyncTimeoutMs);

    if (cancel) cancel->detach(info.get());
    CloseHandle(doneEvent);

    if (cancel && cancel->isCancelled()) return VERSAILLES_WIN_TTS_CANCELLED;
    if (waitResult != WAIT_OBJECT_0) {
        info->Cancel();
        return VERSAILLES_WIN_TTS_ERROR;
    }

    AsyncStatus status = AsyncStatus::Error;
    if (FAILED(info->get_Status(&status))) return VERSAILLES_WIN_TTS_ERROR;
    if (status == AsyncStatus::Canceled) return VERSAILLES_WIN_TTS_CANCELLED;
    if (status != AsyncStatus::Completed) return VERSAILLES_WIN_TTS_ERROR;
    return VERSAILLES_WIN_TTS_OK;
}

bool getVoicesStatic(ComPtr<IInstalledVoicesStatic>& statics) {
    ScopedHString className;
    if (!className.setStatic(RuntimeClass_Windows_Media_SpeechSynthesis_SpeechSynthesizer)) return false;
    return SUCCEEDED(RoGetActivationFactory(className.value, __uuidof(IInstalledVoicesStatic), ppv(statics))) && statics;
}

int selectVoice(const char* voiceUtf8, const char* localeUtf8, ComPtr<IVoiceInformation>& chosen) {
    ComPtr<IInstalledVoicesStatic> statics;
    if (!getVoicesStatic(statics)) return VERSAILLES_WIN_TTS_ERROR;

    ComPtr<VoiceList> voices;
    if (FAILED(statics->get_AllVoices(voices.out())) || !voices) return VERSAILLES_WIN_TTS_ERROR;

    UINT32 count = 0;
    if (FAILED(voices->get_Size(&count))) return VERSAILLES_WIN_TTS_ERROR;

    const std::string wantedVoice = voiceUtf8 ? lowerAscii(trimAscii(voiceUtf8)) : std::string();
    const std::string wantedLocale = localeUtf8 ? normalizeLocale(localeUtf8) : std::string();
    const std::string wantedLang = primaryLanguage(wantedLocale);

    ComPtr<IVoiceInformation> exactLocaleMatch;
    ComPtr<IVoiceInformation> sameLangMatch;

    for (UINT32 i = 0; i < count; ++i) {
        ComPtr<IVoiceInformation> info;
        if (FAILED(voices->GetAt(i, info.out())) || !info) continue;

        if (!wantedVoice.empty()) {
            ScopedHString nameH, idH;
            info->get_DisplayName(nameH.out());
            info->get_Id(idH.out());
            const std::string name = lowerAscii(trimAscii(hstringToUtf8(nameH.value)));
            const std::string id = lowerAscii(trimAscii(hstringToUtf8(idH.value)));
            if (name == wantedVoice || id == wantedVoice) {
                chosen = std::move(info);
                return VERSAILLES_WIN_TTS_OK;
            }
        }

        if (!wantedLocale.empty()) {
            ScopedHString langH;
            if (FAILED(info->get_Language(langH.out()))) continue;
            const std::string voiceLocale = normalizeLocale(hstringToUtf8(langH.value));
            if (voiceLocale == wantedLocale && !exactLocaleMatch) {
                exactLocaleMatch = std::move(info);
            } else if (!wantedLang.empty() && primaryLanguage(voiceLocale) == wantedLang && !sameLangMatch) {
                sameLangMatch = std::move(info);
            }
        }
    }

    if (exactLocaleMatch) {
        chosen = std::move(exactLocaleMatch);
        return VERSAILLES_WIN_TTS_OK;
    }
    if (sameLangMatch) {
        chosen = std::move(sameLangMatch);
        return VERSAILLES_WIN_TTS_OK;
    }
    return VERSAILLES_WIN_TTS_NO_VOICE;
}

int readStreamBytes(ISpeechSynthesisStream* speechStream, CancelState* cancel, std::vector<uint8_t>& outBytes) {
    ComPtr<IRandomAccessStream> randomStream;
    if (FAILED(speechStream->QueryInterface(__uuidof(IRandomAccessStream), ppv(randomStream))) || !randomStream) {
        return VERSAILLES_WIN_TTS_ERROR;
    }

    UINT64 size64 = 0;
    if (FAILED(randomStream->get_Size(&size64)) || size64 == 0 || size64 > kMaxWavBytes) {
        return VERSAILLES_WIN_TTS_ERROR;
    }

    ComPtr<IInputStream> input;
    if (FAILED(randomStream->GetInputStreamAt(0, input.out())) || !input) {
        return VERSAILLES_WIN_TTS_ERROR;
    }

    ScopedHString readerClass;
    if (!readerClass.setStatic(RuntimeClass_Windows_Storage_Streams_DataReader)) {
        return VERSAILLES_WIN_TTS_ERROR;
    }

    ComPtr<IDataReaderFactory> factory;
    if (FAILED(RoGetActivationFactory(readerClass.value, __uuidof(IDataReaderFactory), ppv(factory))) || !factory) {
        return VERSAILLES_WIN_TTS_ERROR;
    }

    ComPtr<IDataReader> reader;
    if (FAILED(factory->CreateDataReader(input.get(), reader.out())) || !reader) {
        return VERSAILLES_WIN_TTS_ERROR;
    }

    outBytes.clear();
    outBytes.reserve(static_cast<size_t>(size64));
    UINT64 remaining = size64;

    while (remaining > 0) {
        if (cancel && cancel->isCancelled()) return VERSAILLES_WIN_TTS_CANCELLED;
        const UINT32 requestCount = static_cast<UINT32>(std::min<UINT64>(remaining, kReadChunkBytes));

        ComPtr<LoadAsyncOp> loadOp;
        if (FAILED(reader->LoadAsync(requestCount, loadOp.out())) || !loadOp) {
            return VERSAILLES_WIN_TTS_ERROR;
        }
        const int waited = waitForAsync<LoadAsyncOp, LoadCompletedHandler>(loadOp.get(), cancel);
        if (waited != VERSAILLES_WIN_TTS_OK) return waited;

        UINT32 loaded = 0;
        if (FAILED(loadOp->GetResults(&loaded)) || loaded == 0) {
            return VERSAILLES_WIN_TTS_ERROR;
        }
        UINT32 available = 0;
        if (FAILED(reader->get_UnconsumedBufferLength(&available)) || available == 0) {
            return VERSAILLES_WIN_TTS_ERROR;
        }
        const UINT32 readCount = std::min(loaded, available);
        const size_t offset = outBytes.size();
        outBytes.resize(offset + readCount);
        if (FAILED(reader->ReadBytes(readCount, outBytes.data() + offset))) {
            return VERSAILLES_WIN_TTS_ERROR;
        }
        if (readCount >= remaining) break;
        remaining -= readCount;
    }

    return outBytes.empty() ? VERSAILLES_WIN_TTS_ERROR : VERSAILLES_WIN_TTS_OK;
}

uint16_t readU16LE(const uint8_t* p) {
    return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

uint32_t readU32LE(const uint8_t* p) {
    return static_cast<uint32_t>(p[0])
        | (static_cast<uint32_t>(p[1]) << 8)
        | (static_cast<uint32_t>(p[2]) << 16)
        | (static_cast<uint32_t>(p[3]) << 24);
}

int16_t clampFloatToPcm16(float value) {
    if (value > 1.0f) value = 1.0f;
    if (value < -1.0f) value = -1.0f;
    return static_cast<int16_t>(value * 32767.0f);
}

bool decodeWavToMonoPcm16(const std::vector<uint8_t>& wav, std::vector<int16_t>& outSamples, int& outSampleRate) {
    if (wav.size() < 12) return false;
    if (std::memcmp(wav.data(), "RIFF", 4) != 0 || std::memcmp(wav.data() + 8, "WAVE", 4) != 0) return false;

    bool hasFmt = false;
    bool isFloat = false;
    uint16_t channels = 0;
    uint32_t sampleRate = 0;
    uint16_t bitsPerSample = 0;
    uint16_t blockAlign = 0;
    const uint8_t* dataPtr = nullptr;
    size_t dataSize = 0;

    size_t pos = 12;
    while (pos + 8 <= wav.size()) {
        const uint8_t* header = wav.data() + pos;
        const uint32_t chunkSize = readU32LE(header + 4);
        const size_t payload = pos + 8;
        if (chunkSize > wav.size() - payload) break;

        if (std::memcmp(header, "fmt ", 4) == 0 && chunkSize >= 16) {
            const uint8_t* fmt = wav.data() + payload;
            const uint16_t formatTag = readU16LE(fmt);
            channels = readU16LE(fmt + 2);
            sampleRate = readU32LE(fmt + 4);
            blockAlign = readU16LE(fmt + 12);
            bitsPerSample = readU16LE(fmt + 14);
            if (formatTag == 1) {
                isFloat = false;
                hasFmt = true;
            } else if (formatTag == 3) {
                isFloat = true;
                hasFmt = true;
            } else if (formatTag == 0xFFFE && chunkSize >= 40) {
                GUID subformat{};
                std::memcpy(&subformat, fmt + 24, sizeof(GUID));
                if (std::memcmp(&subformat, &kWavSubformatPCM, sizeof(GUID)) == 0) {
                    isFloat = false;
                    hasFmt = true;
                } else if (std::memcmp(&subformat, &kWavSubformatFloat, sizeof(GUID)) == 0) {
                    isFloat = true;
                    hasFmt = true;
                }
            }
        } else if (std::memcmp(header, "data", 4) == 0) {
            dataPtr = wav.data() + payload;
            dataSize = static_cast<size_t>(chunkSize);
        }

        const size_t padded = static_cast<size_t>(chunkSize) + (chunkSize & 1u);
        if (padded > wav.size() - payload) break;
        pos = payload + padded;
    }

    if (!hasFmt || !dataPtr || dataSize == 0 || channels == 0 || sampleRate == 0) return false;
    const size_t bytesPerSample = static_cast<size_t>(bitsPerSample / 8);
    if (bytesPerSample == 0) return false;
    const size_t frameBytes = blockAlign > 0 ? static_cast<size_t>(blockAlign) : bytesPerSample * channels;
    if (frameBytes < bytesPerSample * channels) return false;

    const size_t frames = dataSize / frameBytes;
    if (frames == 0) return false;

    outSamples.clear();
    outSamples.resize(frames);

    for (size_t f = 0; f < frames; ++f) {
        const uint8_t* frame = dataPtr + f * frameBytes;
        double sum = 0.0;
        for (uint16_t ch = 0; ch < channels; ++ch) {
            const uint8_t* s = frame + static_cast<size_t>(ch) * bytesPerSample;
            if (isFloat && bitsPerSample == 32) {
                float v = 0.0f;
                std::memcpy(&v, s, sizeof(float));
                sum += static_cast<double>(clampFloatToPcm16(v));
            } else if (!isFloat && bitsPerSample == 16) {
                int16_t v = 0;
                std::memcpy(&v, s, sizeof(int16_t));
                sum += static_cast<double>(v);
            } else if (!isFloat && bitsPerSample == 8) {
                const int v = (static_cast<int>(s[0]) - 128) * 256;
                sum += static_cast<double>(v);
            } else if (!isFloat && bitsPerSample == 24) {
                int32_t v = static_cast<int32_t>(s[0])
                    | (static_cast<int32_t>(s[1]) << 8)
                    | (static_cast<int32_t>(static_cast<int8_t>(s[2])) << 16);
                sum += static_cast<double>(v >> 8);
            } else if (!isFloat && bitsPerSample == 32) {
                int32_t v = 0;
                std::memcpy(&v, s, sizeof(int32_t));
                sum += static_cast<double>(v >> 16);
            } else {
                return false;
            }
        }
        const double averaged = sum / static_cast<double>(channels);
        const int32_t clamped = std::max<int32_t>(-32768, std::min<int32_t>(32767, static_cast<int32_t>(averaged)));
        outSamples[f] = static_cast<int16_t>(clamped);
    }

    outSampleRate = static_cast<int>(sampleRate);
    return true;
}

} // namespace

extern "C" {

void* versailles_win_tts_cancel_create(void) {
    try {
        return new (std::nothrow) CancelState();
    } catch (...) {
        return nullptr;
    }
}

void versailles_win_tts_cancel_signal(void* cancel_handle) {
    if (!cancel_handle) return;
    try {
        static_cast<CancelState*>(cancel_handle)->signal();
    } catch (...) {
    }
}

void versailles_win_tts_cancel_destroy(void* cancel_handle) {
    if (!cancel_handle) return;
    try {
        delete static_cast<CancelState*>(cancel_handle);
    } catch (...) {
    }
}

char* versailles_win_tts_list_voices(void) {
    try {
        if (!ensureWinRT()) return nullptr;
        ComPtr<IInstalledVoicesStatic> statics;
        if (!getVoicesStatic(statics)) return nullptr;

        ComPtr<VoiceList> voices;
        if (FAILED(statics->get_AllVoices(voices.out())) || !voices) return nullptr;

        UINT32 count = 0;
        if (FAILED(voices->get_Size(&count))) return nullptr;

        std::string result;
        for (UINT32 i = 0; i < count; ++i) {
            ComPtr<IVoiceInformation> info;
            if (FAILED(voices->GetAt(i, info.out())) || !info) continue;
            ScopedHString langH, nameH, idH;
            info->get_Language(langH.out());
            info->get_DisplayName(nameH.out());
            info->get_Id(idH.out());
            if (!result.empty()) result.push_back('\n');
            result += cleanTabField(hstringToUtf8(langH.value));
            result.push_back('\t');
            result += cleanTabField(hstringToUtf8(nameH.value));
            result.push_back('\t');
            result += cleanTabField(hstringToUtf8(idH.value));
        }

        char* copy = static_cast<char*>(std::malloc(result.size() + 1));
        if (!copy) return nullptr;
        if (!result.empty()) std::memcpy(copy, result.data(), result.size());
        copy[result.size()] = '\0';
        return copy;
    } catch (...) {
        return nullptr;
    }
}

int versailles_win_tts_synthesize(
    const char* text_utf8,
    const char* voice_utf8,
    const char* locale_utf8,
    void* cancel_handle,
    int16_t** out_samples,
    size_t* out_sample_count,
    int* out_sample_rate,
    int* out_channels) {
    try {
        if (!text_utf8 || !*text_utf8 || !out_samples || !out_sample_count || !out_sample_rate || !out_channels) {
            return VERSAILLES_WIN_TTS_INVALID;
        }
        *out_samples = nullptr;
        *out_sample_count = 0;
        *out_sample_rate = 0;
        *out_channels = 0;

        auto* cancel = static_cast<CancelState*>(cancel_handle);
        if (cancel && cancel->isCancelled()) return VERSAILLES_WIN_TTS_CANCELLED;
        if (!ensureWinRT()) return VERSAILLES_WIN_TTS_ERROR;

        ComPtr<IVoiceInformation> chosenVoice;
        const int voiceStatus = selectVoice(voice_utf8, locale_utf8, chosenVoice);
        if (voiceStatus != VERSAILLES_WIN_TTS_OK || !chosenVoice) return voiceStatus;
        if (cancel && cancel->isCancelled()) return VERSAILLES_WIN_TTS_CANCELLED;

        ScopedHString className;
        if (!className.setStatic(RuntimeClass_Windows_Media_SpeechSynthesis_SpeechSynthesizer)) {
            return VERSAILLES_WIN_TTS_ERROR;
        }
        ComPtr<IInspectable> instance;
        if (FAILED(RoActivateInstance(className.value, instance.out())) || !instance) {
            return VERSAILLES_WIN_TTS_ERROR;
        }
        ComPtr<ISpeechSynthesizer> synth;
        if (FAILED(instance->QueryInterface(__uuidof(ISpeechSynthesizer), ppv(synth))) || !synth) {
            return VERSAILLES_WIN_TTS_ERROR;
        }
        if (FAILED(synth->put_Voice(chosenVoice.get()))) {
            return VERSAILLES_WIN_TTS_ERROR;
        }

        const std::wstring wideText = utf8ToWide(text_utf8);
        if (wideText.empty()) return VERSAILLES_WIN_TTS_INVALID;
        ScopedHString textH;
        if (!textH.set(wideText)) return VERSAILLES_WIN_TTS_ERROR;

        ComPtr<SpeechStreamAsyncOp> synthOp;
        if (FAILED(synth->SynthesizeTextToStreamAsync(textH.value, synthOp.out())) || !synthOp) {
            return VERSAILLES_WIN_TTS_ERROR;
        }
        const int synthWait = waitForAsync<SpeechStreamAsyncOp, SpeechStreamCompletedHandler>(synthOp.get(), cancel);
        if (synthWait != VERSAILLES_WIN_TTS_OK) return synthWait;

        ComPtr<ISpeechSynthesisStream> speechStream;
        if (FAILED(synthOp->GetResults(speechStream.out())) || !speechStream) {
            return VERSAILLES_WIN_TTS_ERROR;
        }

        std::vector<uint8_t> wavBytes;
        const int readStatus = readStreamBytes(speechStream.get(), cancel, wavBytes);
        if (readStatus != VERSAILLES_WIN_TTS_OK) return readStatus;

        std::vector<int16_t> samples;
        int sampleRate = 0;
        if (!decodeWavToMonoPcm16(wavBytes, samples, sampleRate) || samples.empty() || sampleRate <= 0) {
            return VERSAILLES_WIN_TTS_ERROR;
        }
        if (cancel && cancel->isCancelled()) return VERSAILLES_WIN_TTS_CANCELLED;

        int16_t* copy = static_cast<int16_t*>(std::malloc(samples.size() * sizeof(int16_t)));
        if (!copy) return VERSAILLES_WIN_TTS_ERROR;
        std::memcpy(copy, samples.data(), samples.size() * sizeof(int16_t));

        *out_samples = copy;
        *out_sample_count = samples.size();
        *out_sample_rate = sampleRate;
        *out_channels = 1;
        return VERSAILLES_WIN_TTS_OK;
    } catch (...) {
        return VERSAILLES_WIN_TTS_ERROR;
    }
}

} // extern "C"
