// Parakeet on this computer, through the sherpa-onnx engine kept in the model's folder. Nothing links to the engine:
// it is loaded only when that folder is there.

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "versailles_win_native.h"

#include <windows.h>
#include <elscore.h>
#include <elssrvc.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

namespace {

// MSVC C++ exception code on Windows.
constexpr DWORD kMsvcCppException = 0xE06D7363;
std::atomic<uint32_t> gLastFault{0};

// The versions `RecognizerConfig` was tried with. The Windows files published as 1.12.37 say 1.12.36.
bool isKnownEngine(const char* version) {
    return version && (std::strcmp(version, "1.12.36") == 0 || std::strcmp(version, "1.12.37") == 0);
}

// The engine opens some of its files by the ANSI name, so a folder such as C:/Users/José fails. It gets bare file
// names instead, with that folder as the current one while it loads.
struct CurrentFolder {
    wchar_t before[32768]{};
    bool changed = false;
    explicit CurrentFolder(const std::wstring& folder) {
        changed = GetCurrentDirectoryW(32768, before) != 0 && SetCurrentDirectoryW(folder.c_str());
    }
    ~CurrentFolder() { if (changed) SetCurrentDirectoryW(before); }
};

// The start of SherpaOnnxOfflineRecognizerConfig (sherpa-onnx/c-api/c-api.h, Apache 2.0). It changes between
// versions, so no other version of the engine is accepted.
struct RecognizerConfig {
    int32_t sampleRate, featureSize;
    const char *encoder, *decoder, *joiner;
    const char *paraformer, *nemoCtc;
    const char* whisper[4];
    int32_t whisperOptions[3];
    const char* tdnn;
    const char* tokens;
    int32_t threads, debug;
    const char *provider, *modelType;
    void* rest[128]; // other models and decoding options, larger than the real one: zero is the engine's default
};

// Prefix of SherpaOnnxOfflineRecognizerResult (sherpa-onnx 1.12.36/1.12.37 c-api.h, Apache 2.0).
struct Result {
    const char* text;
    float* timestamps;
    int32_t count;
    const char* tokens;
    const char* const* tokensArr;
    const char* json;
    const char* lang;
    const char* emotion;
    const char* event;
    float* durations;
    float* ysLogProbs;
};

struct Engine {
    const void* recognizer = nullptr;
    void (*destroy)(const void*) = nullptr;
    const void* (*createStream)(const void*) = nullptr;
    void (*destroyStream)(const void*) = nullptr;
    void (*accept)(const void*, int32_t, const float*, int32_t) = nullptr;
    void (*decode)(const void*, const void*) = nullptr;
    const Result* (*result)(const void*) = nullptr;
    void (*destroyResult)(const Result*) = nullptr;
};

// Keep raw DLL calls in C-only helpers with SEH so neither C++ exceptions (0xE06D7363) nor faults inside a corrupted
// model or engine can terminate the process.
bool safeIsKnownVersion(const char* (*version)()) {
    __try {
        return isKnownEngine(version());
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        return false;
    }
}

bool safeCreateRecognizer(const void* (*create)(const RecognizerConfig*), const RecognizerConfig* config,
                          const void** out, DWORD* outCode) {
    DWORD code = 0;
    __try {
        *out = create(config);
        return true;
    } __except (code = GetExceptionCode(), EXCEPTION_EXECUTE_HANDLER) {
        *out = nullptr;
        if (outCode) *outCode = code;
        return false;
    }
}

bool safeRunTranscribe(const Engine* engine, const float* samples, int count, int sampleRate,
                       const void** outStream, const Result** outResult) {
    *outStream = nullptr;
    *outResult = nullptr;
    __try {
        const void* stream = engine->createStream(engine->recognizer);
        if (!stream) return false;
        *outStream = stream;
        engine->accept(stream, sampleRate, samples, count);
        engine->decode(engine->recognizer, stream);
        *outResult = engine->result(stream);
        return true;
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        return false;
    }
}

char* safeCopyResultText(const Result* result) {
    if (!result) return nullptr;
    __try {
        return result->text ? _strdup(result->text) : nullptr;
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        return nullptr;
    }
}

bool hasWordStartPrefix(const char* token, size_t& skip) {
    skip = 0;
    if (token[0] == ' ') {
        skip = 1;
        return true;
    }
    const auto* bytes = reinterpret_cast<const unsigned char*>(token);
    if (bytes[0] == 0xE2 && bytes[1] == 0x96 && bytes[2] == 0x81) {
        skip = 3;
        return true;
    }
    return false;
}

bool hasWordContent(const char* token) {
    for (const auto* p = reinterpret_cast<const unsigned char*>(token); *p; ++p) {
        if (*p >= 0x80 || std::isalnum(*p)) return true;
    }
    return false;
}

bool safeCopyReading(const Result* result, int count, int sampleRate,
                     char** outText, double* outConfidence, float** outMarks, int* outMarkCount,
                     float** outWordMinLogProbs) {
    *outText = nullptr;
    *outConfidence = -1.0;
    *outMarks = nullptr;
    *outMarkCount = 0;
    if (outWordMinLogProbs) *outWordMinLogProbs = nullptr;
    if (!result) return false;

    const float durationSec = static_cast<float>(static_cast<double>(count) / static_cast<double>(sampleRate));
    constexpr float kFallbackLastWordSec = 0.45f; // Matches Mac ParakeetTDTRuntime.lastWord (7200 / 16000 s).
    __try {
        if (!result->text) return false;
        char* textCopy = _strdup(result->text);
        if (!textCopy) return false;
        *outText = textCopy;

        if (result->ysLogProbs && result->count > 0) {
            double total = 0.0;
            int valid = 0;
            for (int32_t i = 0; i < result->count; ++i) {
                const float lp = result->ysLogProbs[i];
                if (std::isfinite(lp)) {
                    total += std::clamp(std::exp(static_cast<double>(lp)), 0.0, 1.0);
                    ++valid;
                }
            }
            if (valid > 0) *outConfidence = total / static_cast<double>(valid);
        }

        if (result->tokensArr && result->timestamps && result->count > 0) {
            std::vector<float> marks;
            std::vector<float> minLogs;
            marks.reserve(static_cast<size_t>(result->count) + 1);
            minLogs.reserve(static_cast<size_t>(result->count));
            float lastWordEnd = 0.0f;
            for (int32_t i = 0; i < result->count; ++i) {
                const char* tok = result->tokensArr[i];
                if (!tok || tok[0] == '\0') continue;
                size_t skip = 0;
                const bool prefixed = hasWordStartPrefix(tok, skip);
                if (!hasWordContent(tok + skip)) continue;
                const float rawStart = result->timestamps[i];
                if (!std::isfinite(rawStart)) continue;
                const float start = std::clamp(rawStart, 0.0f, durationSec);
                const float tokDur = (result->durations && std::isfinite(result->durations[i]) && result->durations[i] > 0.0f)
                    ? result->durations[i] : 0.0f;
                const float end = std::clamp(start + tokDur, start, durationSec);
                const float tokLog = (result->ysLogProbs && std::isfinite(result->ysLogProbs[i]))
                    ? result->ysLogProbs[i] : 0.0f;
                if (prefixed || marks.empty()) {
                    marks.push_back(start);
                    minLogs.push_back(tokLog);
                    lastWordEnd = end;
                } else {
                    if (tokLog < minLogs.back()) minLogs.back() = tokLog;
                    if (end > lastWordEnd) lastWordEnd = end;
                }
            }
            if (!marks.empty()) {
                const float finalEnd = result->durations
                    ? std::max(marks.back(), lastWordEnd)
                    : std::min(durationSec, marks.back() + kFallbackLastWordSec);
                marks.push_back(finalEnd);
                const size_t bytes = marks.size() * sizeof(float);
                auto* buffer = static_cast<float*>(std::malloc(bytes));
                if (buffer) {
                    std::memcpy(buffer, marks.data(), bytes);
                    *outMarks = buffer;
                    *outMarkCount = static_cast<int>(marks.size());
                }
                if (outWordMinLogProbs && result->ysLogProbs && !minLogs.empty() && *outMarks) {
                    const size_t logBytes = minLogs.size() * sizeof(float);
                    auto* logBuffer = static_cast<float*>(std::malloc(logBytes));
                    if (logBuffer) {
                        std::memcpy(logBuffer, minLogs.data(), logBytes);
                        *outWordMinLogProbs = logBuffer;
                    }
                }
            }
        }
        return true;
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        std::free(*outText);
        *outText = nullptr;
        std::free(*outMarks);
        *outMarks = nullptr;
        if (outWordMinLogProbs) {
            std::free(*outWordMinLogProbs);
            *outWordMinLogProbs = nullptr;
        }
        *outMarkCount = 0;
        *outConfidence = -1.0;
        return false;
    }
}

void safeDestroyResult(const Engine* engine, const Result* result) {
    if (!result || !engine->destroyResult) return;
    __try {
        engine->destroyResult(result);
    } __except (EXCEPTION_EXECUTE_HANDLER) {
    }
}

void safeDestroyStream(const Engine* engine, const void* stream) {
    if (!stream || !engine->destroyStream) return;
    __try {
        engine->destroyStream(stream);
    } __except (EXCEPTION_EXECUTE_HANDLER) {
    }
}

void safeDestroyRecognizer(const Engine* engine) {
    if (!engine->recognizer || !engine->destroy) return;
    __try {
        engine->destroy(engine->recognizer);
    } __except (EXCEPTION_EXECUTE_HANDLER) {
    }
}

std::wstring wide(const char* utf8) {
    if (!utf8) return {};
    int count = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, nullptr, 0);
    std::wstring text(count > 0 ? count - 1 : 0, L'\0');
    if (count > 1) MultiByteToWideChar(CP_UTF8, 0, utf8, -1, text.data(), count);
    return text;
}

template <typename F>
bool find(HMODULE library, const char* name, F& function) {
    function = reinterpret_cast<F>(reinterpret_cast<void*>(GetProcAddress(library, name)));
    return function != nullptr;
}

} // namespace

void* versailles_win_parakeet_load(const char* folder_utf8, int threads) {
    gLastFault.store(0, std::memory_order_relaxed);
    try {
        if (!folder_utf8 || folder_utf8[0] == '\0') return nullptr;
        const std::string folder(folder_utf8);
        DWORD previousErrorMode = 0;
        const BOOL changedErrorMode = SetThreadErrorMode(SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX, &previousErrorMode);
        // Windows has an onnxruntime.dll of its own: the one beside the engine comes first.
        HMODULE library = LoadLibraryExW(wide((folder + "\\sherpa-onnx-c-api.dll").c_str()).c_str(), nullptr,
                                         LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
        if (changedErrorMode) SetThreadErrorMode(previousErrorMode, nullptr);
        if (!library) return nullptr;
        Engine engine;
        DWORD faultCode = 0;
        const char* (*version)() = nullptr;
        const void* (*create)(const RecognizerConfig*) = nullptr;
        if (find(library, "SherpaOnnxGetVersionStr", version) && safeIsKnownVersion(version)
            && find(library, "SherpaOnnxCreateOfflineRecognizer", create)
            && find(library, "SherpaOnnxDestroyOfflineRecognizer", engine.destroy)
            && find(library, "SherpaOnnxCreateOfflineStream", engine.createStream)
            && find(library, "SherpaOnnxDestroyOfflineStream", engine.destroyStream)
            && find(library, "SherpaOnnxAcceptWaveformOffline", engine.accept)
            && find(library, "SherpaOnnxDecodeOfflineStream", engine.decode)
            && find(library, "SherpaOnnxGetOfflineStreamResult", engine.result)
            && find(library, "SherpaOnnxDestroyOfflineRecognizerResult", engine.destroyResult)) {
            // The process has one current folder. Whoever tries one model and then the other has both loading, and each would
            // find files of the other.
            static std::mutex loading;
            std::lock_guard<std::mutex> lock(loading);
            const auto current = std::make_unique<CurrentFolder>(wide(folder_utf8));
            RecognizerConfig config{};
            config.sampleRate = 16000;
            config.featureSize = 80;
            config.encoder = "encoder.int8.onnx";
            config.decoder = "decoder.int8.onnx";
            config.joiner = "joiner.int8.onnx";
            config.tokens = "tokens.txt";
            config.threads = threads > 0 ? threads : 1;
            config.provider = "cpu";
            config.modelType = "nemo_transducer";
            if (current->changed) {
                safeCreateRecognizer(create, &config, &engine.recognizer, &faultCode);
            }
        }
        if (!engine.recognizer) {
            gLastFault.store(static_cast<uint32_t>(faultCode), std::memory_order_relaxed);
            // If a non-C++ fault happened inside the DLL, keep it mapped in case it started worker threads.
            if (faultCode == 0 || faultCode == kMsvcCppException) FreeLibrary(library);
            return nullptr;
        }
        try {
            return new Engine(engine);
        } catch (...) {
            safeDestroyRecognizer(&engine);
            return nullptr;
        }
    } catch (...) {
        return nullptr;
    }
}

char* versailles_win_parakeet_transcribe(void* handle, const float* samples, int count, int sample_rate) {
    try {
        auto* engine = static_cast<Engine*>(handle);
        if (!engine || !engine->recognizer || !samples || count <= 0 || sample_rate <= 0) return nullptr;
        const void* stream = nullptr;
        const Result* result = nullptr;
        const bool ok = safeRunTranscribe(engine, samples, count, sample_rate, &stream, &result);
        char* text = ok ? safeCopyResultText(result) : nullptr;
        safeDestroyResult(engine, result);
        safeDestroyStream(engine, stream);
        return text;
    } catch (...) {
        return nullptr;
    }
}

uint32_t versailles_win_parakeet_last_fault(void) {
    return gLastFault.load(std::memory_order_relaxed);
}

int versailles_win_parakeet_read(
    void* handle,
    const float* samples,
    int count,
    int sample_rate,
    char** out_text,
    double* out_confidence,
    float** out_word_marks,
    int* out_mark_count,
    float** out_word_min_log_probs
) {
    try {
        if (!out_text || !out_confidence || !out_word_marks || !out_mark_count) return 0;
        *out_text = nullptr;
        *out_confidence = -1.0;
        *out_word_marks = nullptr;
        *out_mark_count = 0;
        if (out_word_min_log_probs) *out_word_min_log_probs = nullptr;
        auto* engine = static_cast<Engine*>(handle);
        if (!engine || !engine->recognizer || !samples || count <= 0 || sample_rate <= 0) return 0;
        const void* stream = nullptr;
        const Result* result = nullptr;
        const bool ran = safeRunTranscribe(engine, samples, count, sample_rate, &stream, &result);
        const bool copied = ran && safeCopyReading(result, count, sample_rate, out_text, out_confidence,
                                                   out_word_marks, out_mark_count, out_word_min_log_probs);
        safeDestroyResult(engine, result);
        safeDestroyStream(engine, stream);
        return copied ? 1 : 0;
    } catch (...) {
        return 0;
    }
}

void versailles_win_parakeet_unload(void* handle) {
    try {
        auto* engine = static_cast<Engine*>(handle);
        if (!engine) return;
        safeDestroyRecognizer(engine); // the engine's code stays mapped: it may still have threads ending
        delete engine;
    } catch (...) {
    }
}

namespace {

bool safeDetectLanguage(PMAPPING_SERVICE_INFO service, const wchar_t* text, DWORD length, char** outCsv) {
    *outCsv = nullptr;
    MAPPING_PROPERTY_BAG bag{};
    bag.Size = sizeof(bag);
    __try {
        if (FAILED(MappingRecognizeText(service, text, length, 0, nullptr, &bag))) return false;
        if (bag.dwRangesCount == 0 || !bag.prgResultRanges || !bag.prgResultRanges[0].pData) {
            MappingFreePropertyBag(&bag);
            return false;
        }
        const auto* data = reinterpret_cast<const wchar_t*>(bag.prgResultRanges[0].pData);
        const size_t chars = bag.prgResultRanges[0].dwDataSize / sizeof(wchar_t);
        std::string csv;
        bool needComma = false;
        for (size_t i = 0; i < chars;) {
            if (data[i] == L'\0') { ++i; continue; }
            std::wstring one;
            while (i < chars && data[i] != L'\0') { one.push_back(data[i]); ++i; }
            const int n = WideCharToMultiByte(CP_UTF8, 0, one.c_str(), static_cast<int>(one.size()), nullptr, 0, nullptr, nullptr);
            if (n <= 0) continue;
            std::string utf8(static_cast<size_t>(n), '\0');
            WideCharToMultiByte(CP_UTF8, 0, one.c_str(), static_cast<int>(one.size()), utf8.data(), n, nullptr, nullptr);
            if (needComma) csv.push_back(',');
            csv += utf8;
            needComma = true;
        }
        MappingFreePropertyBag(&bag);
        if (csv.empty()) return false;
        *outCsv = _strdup(csv.c_str());
        return *outCsv != nullptr;
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        return false;
    }
}

} // namespace

char* versailles_win_detect_language(const char* text_utf8) {
    try {
        if (!text_utf8 || text_utf8[0] == '\0') return nullptr;
        static std::mutex serviceLock;
        static PMAPPING_SERVICE_INFO service = nullptr;
        static bool lookedUp = false;
        const std::wstring text = wide(text_utf8);
        if (text.empty()) return nullptr;
        std::lock_guard<std::mutex> lock(serviceLock);
        if (!lookedUp) {
            lookedUp = true;
            GUID guid = ELS_GUID_LANGUAGE_DETECTION;
            MAPPING_ENUM_OPTIONS options{};
            options.Size = sizeof(options);
            options.pGuid = &guid;
            DWORD count = 0;
            if (FAILED(MappingGetServices(&options, &service, &count)) || count == 0) {
                service = nullptr;
            }
        }
        if (!service) return nullptr;
        char* csv = nullptr;
        return safeDetectLanguage(service, text.c_str(), static_cast<DWORD>(text.size()), &csv) ? csv : nullptr;
    } catch (...) {
        return nullptr;
    }
}
