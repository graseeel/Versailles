// WASAPI capture/render + SAPI speech synthesis.
//
// Threading model:
//  - input: a dedicated capture thread owns the IAudioClient and sleeps
//    until Windows has sound for it or stop() ends it; stop() joins.
//  - output: the caller's thread owns the IAudioClient (open/write/drain/
//    stop/close are expected on one thread); a mutex serializes the
//    WASAPI calls so stop() from another thread can interrupt a blocked
//    write within one sleep tick.
//  - SAPI: synchronous Speak() into a SpMemoryStream; PCM is copied out.

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "versailles_win_native.h"
#include "com_ptr.h"

#include <windows.h>
#include <objbase.h>
#include <mmreg.h>
#include <mmdeviceapi.h>
#include <audioclient.h>
#include <sapi.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

namespace {

// CLSID_MMDeviceEnumerator / IID_IMMDeviceEnumerator are not provided by
// any SDK import lib on this toolchain; the IID comes from __uuidof and
// the CLSID is a stable, documented constant.
const GUID kClsidMMDeviceEnumerator = {
    0xBCDE0395, 0xE52F, 0x467C, {0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E}
};

bool createDeviceEnumerator(ComPtr<IMMDeviceEnumerator>& enumerator) {
    return SUCCEEDED(CoCreateInstance(kClsidMMDeviceEnumerator, nullptr, CLSCTX_ALL,
                                      __uuidof(IMMDeviceEnumerator), ppv(enumerator))) && enumerator;
}

bool defaultEndpoint(EDataFlow flow, ERole role, ComPtr<IMMDevice>& device) {
    ComPtr<IMMDeviceEnumerator> enumerator;
    return createDeviceEnumerator(enumerator) && SUCCEEDED(enumerator->GetDefaultAudioEndpoint(flow, role, device.out())) && device;
}

bool microphone(ComPtr<IMMDevice>& device) {
    return defaultEndpoint(eCapture, eCommunications, device) || defaultEndpoint(eCapture, eConsole, device);
}

// The performance counter in nanoseconds: the clock of what is heard, and of the keys.
uint64_t hostTime() {
    LARGE_INTEGER ticks, perSecond;
    QueryPerformanceCounter(&ticks);
    QueryPerformanceFrequency(&perSecond);
    const uint64_t count = ticks.QuadPart, rate = perSecond.QuadPart;
    return count / rate * 1'000'000'000 + count % rate * 1'000'000'000 / rate;
}

// Opens `device` for 16-bit samples at the rate and channels Swift asked for: Windows converts them to and from what the
// device uses, and across the seams between one piece and the next. `heard`: signaled when a microphone has sound to be taken.
HRESULT openClient(IMMDevice* device, int sampleRate, int channels, HANDLE heard, ComPtr<IAudioClient>& client) {
    WAVEFORMATEX format{};
    format.wFormatTag = WAVE_FORMAT_PCM;
    format.nChannels = static_cast<WORD>(channels);
    format.nSamplesPerSec = static_cast<DWORD>(sampleRate);
    format.wBitsPerSample = 16;
    format.nBlockAlign = static_cast<WORD>(channels * sizeof(int16_t));
    format.nAvgBytesPerSec = format.nSamplesPerSec * format.nBlockAlign;
    const DWORD flags = AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM | AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY | (heard ? AUDCLNT_STREAMFLAGS_EVENTCALLBACK : 0);
    HRESULT hr = E_FAIL;
    // The output needs room between writes. A larger input buffer also tolerates scheduling delays, but some drivers
    // require the shared event stream to use the default period and buffer size.
    for (const REFERENCE_TIME length : {heard ? 5'000'000 : 2'000'000, 0}) {
        // Another client each time: one that refused may refuse everything after.
        if (FAILED(hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr, ppv(client)))) return hr;
        hr = client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, length, 0, &format, nullptr);
        if (SUCCEEDED(hr) || !heard) break;
    }
    return SUCCEEDED(hr) && heard ? client->SetEventHandle(heard) : hr;
}

float rmsLevel(const std::vector<int16_t>& samples) {
    double sum = 0.0;
    for (int16_t sample : samples) sum += static_cast<double>(sample) * sample;
    return samples.empty() ? 0.0f : static_cast<float>(std::sqrt(sum / static_cast<double>(samples.size())) / 32768.0);
}

int16_t floatToPcm16(float v) {
    const float clamped = std::min(1.0f, std::max(-1.0f, v));
    return static_cast<int16_t>(clamped * 32767.0f);
}

// ---------------------------------------------------------------- input ----

struct AudioInputState {
    const HANDLE stopped = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    const HANDLE heard = CreateEventW(nullptr, FALSE, FALSE, nullptr);
    HANDLE thread = nullptr;
    int sampleRate = 0;
    int channels = 0;
    DWORD pieceMs = 0;
    versailles_win_microphone_finder find = nullptr;
    void* findContext = nullptr;
    versailles_win_audio_chunk_callback onChunk = nullptr;
    versailles_win_audio_error_callback onError = nullptr;
    void* context = nullptr;
    std::atomic<int64_t> latency{0};

    // The owner and the capture thread can finish in either order, even if the driver outlasts the join timeout.
    void release() {
        if (--owners == 0) delete this;
    }
    ~AudioInputState() {
        if (stopped) CloseHandle(stopped);
        if (heard) CloseHandle(heard);
    }
    bool isStopped() const { return WaitForSingleObject(stopped, 0) == WAIT_OBJECT_0; }

    // Nothing is told any more to who listened: the stop gave up waiting for the thread, and they are gone.
    void abandon() {
        std::lock_guard<std::mutex> lock(telling);
        isAbandoned = true;
    }
    template <typename Tell> void tell(const Tell& tell) {
        std::lock_guard<std::mutex> lock(telling);
        if (!isAbandoned) tell();
    }

private:
    std::atomic<int> owners{2};
    std::mutex telling;
    bool isAbandoned = false;
};

// When the last sample of a packet was heard, as its device tells it. Some tell nothing, or a moment that cannot be: then it
// is when the packet came. One that waited for a busy computer is seconds old, and still true.
uint64_t endOfPacket(UINT64 counter, DWORD flags, UINT32 frames, int sampleRate) {
    const uint64_t now = hostTime(), end = counter * 100 + frames * 1'000'000'000ull / sampleRate;
    const bool isTold = counter != 0 && !(flags & AUDCLNT_BUFFERFLAGS_TIMESTAMP_ERROR) && end <= now && now - end < 10'000'000'000;
    return isTold ? end : now;
}

DWORD WINAPI audioInputThreadProc(LPVOID param) {
    auto* state = static_cast<AudioInputState*>(param);
    struct ReleaseOnExit {
        AudioInputState* state;
        ~ReleaseOnExit() { state->release(); }
    } release{state};
    // After a stop nobody is there to hear of it.
    const auto fail = [state](int32_t code, const char* message) -> DWORD {
        if (state->onError && !state->isStopped()) state->tell([&] { state->onError(code, message, state->context); });
        return 0;
    };
    useCOM();
    ComPtr<IMMDevice> device;
    ComPtr<IAudioClient> client;
    ComPtr<IAudioCaptureClient> capture;
    if (state->find) *device.out() = static_cast<IMMDevice*>(state->find(state->findContext));
    else microphone(device);
    if (!device) return fail(1, "audio input: no capture endpoint");
    if (FAILED(openClient(device.get(), state->sampleRate, state->channels, state->heard, client))) return fail(5, "audio input: IAudioClient::Initialize failed");
    if (FAILED(client->GetService(__uuidof(IAudioCaptureClient), ppv(capture))) || !capture) return fail(6, "audio input: IAudioCaptureClient unavailable");
    // Hand larger pieces to Swift only when the driver has room for them and for a late reader.
    UINT32 room = 0;
    const size_t pieceFrames = static_cast<size_t>(state->sampleRate) * state->pieceMs / 1000;
    const size_t pieceSamples = pieceFrames && SUCCEEDED(client->GetBufferSize(&room)) && room / 2 >= pieceFrames
        ? pieceFrames * state->channels : 0;
    REFERENCE_TIME latency = 0;
    if (SUCCEEDED(client->GetStreamLatency(&latency))) state->latency.store(latency * 100, std::memory_order_relaxed);
    if (FAILED(client->Start())) return fail(7, "audio input: IAudioClient::Start failed");

    std::vector<int16_t> pcm;
    uint64_t end = 0;
    const auto give = [&] {
        if (pcm.empty()) return;
        state->tell([&] { state->onChunk(pcm.data(), pcm.size(), rmsLevel(pcm), state->sampleRate, state->channels, end, state->context); });
        pcm.clear();
    };
    const HANDLE wakes[] = {state->stopped, state->heard};
    for (bool goesOn = true; goesOn;) {
        // A device that went away may signal nothing: asked once a second, it says so.
        const DWORD woke = WaitForMultipleObjects(2, wakes, FALSE, 1000);
        if (woke == WAIT_FAILED) return fail(9, "audio input: wait failed");
        // What was said until the stop still goes.
        goesOn = woke != WAIT_OBJECT_0;
        for (;;) {
            BYTE* data = nullptr;
            UINT32 frames = 0;
            DWORD flags = 0;
            UINT64 counter = 0;
            if (FAILED(capture->GetBuffer(&data, &frames, &flags, nullptr, &counter))) {
                // Unplugged, most often. This client never hears again.
                give();
                return fail(8, "audio input: GetBuffer failed");
            }
            if (frames == 0) break;
            // Something was lost before this one: together they would be one piece with a hole that nobody knows of.
            if (flags & AUDCLNT_BUFFERFLAGS_DATA_DISCONTINUITY) give();
            const size_t before = pcm.size();
            pcm.resize(before + static_cast<size_t>(frames) * state->channels, 0);
            if (data && !(flags & AUDCLNT_BUFFERFLAGS_SILENT)) std::memcpy(pcm.data() + before, data, (pcm.size() - before) * sizeof(int16_t));
            capture->ReleaseBuffer(frames);
            end = endOfPacket(counter, flags, frames, state->sampleRate);
            if (pcm.size() >= pieceSamples) give();
        }
        if (!goesOn || woke == WAIT_TIMEOUT) give();
    }
    client->Stop();
    return 0;
}

// --------------------------------------------------------------- output ----

struct AudioOutputState {
    std::atomic<bool> stop{false};
    std::mutex mutex;
    ComPtr<IAudioClient> client;
    ComPtr<IAudioRenderClient> render;
    UINT32 bufferFrames = 0;
    size_t channels = 0;
};

} // namespace

extern "C" {

uint64_t versailles_win_host_time(void) {
    return hostTime();
}

void* versailles_win_audio_input_start(
    int target_sample_rate,
    int target_channels,
    int piece_ms,
    versailles_win_microphone_finder find,
    void* find_context,
    versailles_win_audio_chunk_callback on_chunk,
    versailles_win_audio_error_callback on_error,
    void* context) {
    try {
        if (target_sample_rate <= 0 || !on_chunk) return nullptr;
        auto state = std::make_unique<AudioInputState>();
        if (!state->stopped || !state->heard) return nullptr;
        state->sampleRate = target_sample_rate;
        state->channels = target_channels > 0 ? target_channels : 1;
        state->pieceMs = static_cast<DWORD>(std::clamp(piece_ms, 0, 100));
        state->find = find;
        state->findContext = find_context;
        state->onChunk = on_chunk;
        state->onError = on_error;
        state->context = context;
        state->thread = CreateThread(nullptr, 0, audioInputThreadProc, state.get(), 0, nullptr);
        return state->thread ? state.release() : nullptr;
    } catch (...) {
        return nullptr;
    }
}

int64_t versailles_win_audio_input_latency(void* handle) {
    auto* state = static_cast<AudioInputState*>(handle);
    return state ? state->latency.load(std::memory_order_relaxed) : 0;
}

void versailles_win_audio_input_stop(void* handle) {
    auto* state = static_cast<AudioInputState*>(handle);
    if (!state) return;
    SetEvent(state->stopped);
    const bool ended = WaitForSingleObject(state->thread, 10000) == WAIT_OBJECT_0;
    CloseHandle(state->thread);
    // A driver that holds the thread for longer than that keeps what the thread reads when it comes back.
    if (!ended) state->abandon();
    state->release();
}

int versailles_win_has_microphone(void) {
    useCOM();
    ComPtr<IMMDevice> device;
    return microphone(device) ? 1 : 0;
}

void* versailles_win_audio_output_open(int sample_rate, int channels) {
    try {
        if (sample_rate <= 0 || channels <= 0) return nullptr;
        useCOM();
        auto state = std::make_unique<AudioOutputState>();
        state->channels = static_cast<size_t>(channels);
        ComPtr<IMMDevice> device;
        if (!defaultEndpoint(eRender, eConsole, device) || FAILED(openClient(device.get(), sample_rate, channels, nullptr, state->client))
            || FAILED(state->client->GetService(__uuidof(IAudioRenderClient), ppv(state->render))) || !state->render
            || FAILED(state->client->GetBufferSize(&state->bufferFrames)) || state->bufferFrames == 0
            || FAILED(state->client->Start())) return nullptr;
        return state.release();
    } catch (...) {
        return nullptr;
    }
}

int versailles_win_audio_output_write(void* handle, const int16_t* samples, size_t sample_count) {
    auto* state = static_cast<AudioOutputState*>(handle);
    if (!state || !samples) return -1;
    const size_t frames = sample_count / state->channels;
    std::lock_guard<std::mutex> lock(state->mutex);
    for (size_t written = 0; written < frames;) {
        UINT32 padding = 0;
        BYTE* room = nullptr;
        if (state->stop.load(std::memory_order_relaxed) || FAILED(state->client->GetCurrentPadding(&padding))) return -1;
        const UINT32 count = static_cast<UINT32>(std::min<size_t>(state->bufferFrames - padding, frames - written));
        if (count == 0) {
            Sleep(10);
            continue;
        }
        if (FAILED(state->render->GetBuffer(count, &room)) || !room) return -1;
        std::memcpy(room, samples + written * state->channels, count * state->channels * sizeof(int16_t));
        if (FAILED(state->render->ReleaseBuffer(count, 0))) return -1;
        written += count;
    }
    return static_cast<int>(frames * state->channels);
}

void versailles_win_audio_output_drain(void* handle) {
    auto* state = static_cast<AudioOutputState*>(handle);
    if (!state) return;
    std::lock_guard<std::mutex> lock(state->mutex);
    // The buffer holds 200 ms: one that is not empty long after that is of a device that stopped.
    const ULONGLONG deadline = GetTickCount64() + 1000;
    UINT32 padding = 0;
    while (!state->stop.load(std::memory_order_relaxed) && GetTickCount64() < deadline
           && SUCCEEDED(state->client->GetCurrentPadding(&padding)) && padding > 0) Sleep(10);
    // Windows still has 50 ms on the way then, which not even its clock counts, and drops them when the client stops.
    for (int i = 0; i < 8 && !state->stop.load(std::memory_order_relaxed); ++i) Sleep(10);
}

void versailles_win_audio_output_stop(void* handle) {
    auto* state = static_cast<AudioOutputState*>(handle);
    if (!state) return;
    state->stop.store(true, std::memory_order_relaxed);
    std::lock_guard<std::mutex> lock(state->mutex);
    state->client->Stop();
    state->client->Reset();
}

void versailles_win_audio_output_close(void* handle) {
    versailles_win_audio_output_stop(handle);
    delete static_cast<AudioOutputState*>(handle);
}

} // extern "C"

// ----------------------------------------------------------------- SAPI ----

namespace {

std::wstring utf8ToWide(const char* text) {
    if (!text || !*text) return std::wstring();
    const int len = MultiByteToWideChar(CP_UTF8, 0, text, -1, nullptr, 0);
    if (len <= 0) return std::wstring();
    std::wstring out(static_cast<size_t>(len), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, text, -1, out.data(), len);
    out.resize(static_cast<size_t>(len - 1));
    return out;
}

bool wideContainsCI(const wchar_t* haystack, const char* needleUtf8) {
    if (!haystack || !needleUtf8 || !*needleUtf8) return false;
    const std::wstring needle = utf8ToWide(needleUtf8);
    if (needle.empty()) return false;
    // Case-insensitive substring search on the ASCII-folded forms.
    std::wstring hayLower;
    hayLower.reserve(std::wcslen(haystack));
    for (const wchar_t* p = haystack; *p; ++p) {
        wchar_t c = *p;
        if (c >= L'A' && c <= L'Z') c = static_cast<wchar_t>(c - L'A' + L'a');
        hayLower.push_back(c);
    }
    std::wstring needleLower;
    needleLower.reserve(needle.size());
    for (wchar_t c : needle) {
        if (c >= L'A' && c <= L'Z') c = static_cast<wchar_t>(c - L'A' + L'a');
        needleLower.push_back(c);
    }
    return hayLower.find(needleLower) != std::wstring::npos;
}

// Extracts a contiguous byte span from a GetData VARIANT (SAFEARRAY of
// bytes or BSTR).
bool variantBytes(const VARIANT& var, const uint8_t*& data, size_t& size) {
    data = nullptr;
    size = 0;
    if (var.vt == (VT_ARRAY | VT_UI1) && var.parray) {
        SAFEARRAY* sa = var.parray;
        LONG lbound = 0, ubound = -1;
        if (FAILED(SafeArrayGetLBound(sa, 1, &lbound)) ||
            FAILED(SafeArrayGetUBound(sa, 1, &ubound))) {
            return false;
        }
        const size_t count = static_cast<size_t>(ubound - lbound + 1);
        if (count == 0) return false;
        void* pv = nullptr;
        if (FAILED(SafeArrayAccessData(sa, &pv)) || !pv) return false;
        data = static_cast<const uint8_t*>(pv) + static_cast<size_t>(lbound);
        size = count;
        SafeArrayUnaccessData(sa);
        return true;
    }
    if (var.vt == VT_BSTR && var.bstrVal) {
        data = reinterpret_cast<const uint8_t*>(var.bstrVal);
        size = static_cast<size_t>(SysStringByteLen(var.bstrVal));
        return size > 0;
    }
    return false;
}

} // namespace

extern "C" {

int versailles_win_sapi_synthesize(
    const char* text_utf8,
    const char* locale_utf8,
    int16_t** out_samples,
    size_t* out_sample_count,
    int* out_sample_rate) {
    try {
        if (!text_utf8 || !*text_utf8 || !out_samples || !out_sample_count || !out_sample_rate) return 1;
        *out_samples = nullptr;
        *out_sample_count = 0;
        *out_sample_rate = 0;
        useCOM();
        int result = 2;

        ComPtr<ISpVoice> voice;
        ComPtr<ISpStream> memStream;
        ComPtr<ISpeechMemoryStream> memAuto;
        ComPtr<ISpeechAudioFormat> format;
        ComPtr<ISpStreamFormat> streamFormat;
        WAVEFORMATEX* wfx = nullptr;
        VARIANT data{};
        VariantInit(&data);
        const uint8_t* pcmBytes = nullptr;
        size_t pcmSize = 0;
        BSTR spoken = nullptr;

        if (FAILED(CoCreateInstance(CLSID_SpVoice, nullptr, CLSCTX_INPROC_SERVER,
                                    IID_ISpVoice, ppv(voice))) || !voice) goto done;
        if (FAILED(CoCreateInstance(CLSID_SpMemoryStream, nullptr, CLSCTX_INPROC_SERVER,
                                    IID_ISpStream, ppv(memStream))) || !memStream) goto done;
        if (FAILED(memStream->QueryInterface(IID_ISpeechMemoryStream, ppv(memAuto))) || !memAuto) goto done;
        if (FAILED(memAuto->get_Format(format.out())) || !format) goto done;
        if (FAILED(format->put_Type(SAFT24kHz16BitMono))) goto done;
        if (FAILED(memAuto->putref_Format(format.get()))) goto done;

        // Prefer a voice whose token id mentions the requested locale
        // (token ids look like "...\\TTS_MS_EN-US_ZIRA_11.0").
        if (locale_utf8 && *locale_utf8) {
            ComPtr<ISpObjectTokenCategory> category;
            ComPtr<IEnumSpObjectTokens> tokens;
            if (SUCCEEDED(CoCreateInstance(CLSID_SpObjectTokenCategory, nullptr, CLSCTX_INPROC_SERVER,
                                           IID_ISpObjectTokenCategory, ppv(category))) && category &&
                SUCCEEDED(category->SetId(SPCAT_VOICES, FALSE)) &&
                SUCCEEDED(category->EnumTokens(nullptr, nullptr, tokens.out())) && tokens) {
                ULONG count = 0;
                if (SUCCEEDED(tokens->GetCount(&count))) {
                    for (ULONG i = 0; i < count; ++i) {
                        ComPtr<ISpObjectToken> token;
                        if (FAILED(tokens->Item(i, token.out())) || !token) continue;
                        LPWSTR id = nullptr;
                        if (FAILED(token->GetId(&id)) || !id) continue;
                        const bool match = wideContainsCI(id, locale_utf8);
                        CoTaskMemFree(id);
                        if (match) {
                            voice->SetVoice(token.get());
                            break;
                        }
                    }
                }
            }
        }

        if (FAILED(voice->SetOutput(memStream.get(), TRUE))) goto done;

        {
            const std::wstring wide = utf8ToWide(text_utf8);
            if (wide.empty()) goto done;
            spoken = SysAllocStringLen(wide.c_str(), static_cast<UINT>(wide.size()));
            if (!spoken) goto done;
            if (FAILED(voice->Speak(spoken, SPF_DEFAULT, nullptr))) goto done;
        }

        if (FAILED(memAuto->GetData(&data))) goto done;
        if (!variantBytes(data, pcmBytes, pcmSize) || pcmSize == 0) goto done;

        if (SUCCEEDED(memStream->QueryInterface(IID_ISpStreamFormat, ppv(streamFormat))) && streamFormat) {
            GUID formatId{};
            streamFormat->GetFormat(&formatId, &wfx);
        }
        if (!wfx) goto done;
        {
            const int channels = wfx->nChannels > 0 ? wfx->nChannels : 1;
            const int rate = wfx->nSamplesPerSec;
            const size_t frames = pcmSize / static_cast<size_t>(wfx->nBlockAlign > 0 ? wfx->nBlockAlign : channels * 2);
            if (rate <= 0 || frames == 0) goto done;

            std::vector<int16_t> pcm(frames * static_cast<size_t>(channels));
            if (wfx->wFormatTag == WAVE_FORMAT_IEEE_FLOAT && wfx->wBitsPerSample == 32) {
                const float* src = reinterpret_cast<const float*>(pcmBytes);
                for (size_t i = 0; i < pcm.size(); ++i) pcm[i] = floatToPcm16(src[i]);
            } else if (wfx->wFormatTag == WAVE_FORMAT_PCM && wfx->wBitsPerSample == 16) {
                const size_t count = std::min(pcm.size(), pcmSize / 2);
                std::memcpy(pcm.data(), pcmBytes, count * 2);
                pcm.resize(count);
            } else {
                goto done;
            }
            if (pcm.empty()) goto done;

            int16_t* copy = static_cast<int16_t*>(std::malloc(pcm.size() * sizeof(int16_t)));
            if (!copy) goto done;
            std::memcpy(copy, pcm.data(), pcm.size() * sizeof(int16_t));
            *out_samples = copy;
            *out_sample_count = pcm.size();
            *out_sample_rate = rate;
            result = 0;
        }

done:
        if (wfx) CoTaskMemFree(wfx);
        if (spoken) SysFreeString(spoken);
        VariantClear(&data);
        format.reset();
        streamFormat.reset();
        memAuto.reset();
        memStream.reset();
        voice.reset();
        return result;
    } catch (...) {
        return 2;
    }
}

} // extern "C"
