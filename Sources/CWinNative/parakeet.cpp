// Parakeet on this computer, through the sherpa-onnx engine kept in the model's folder. Nothing links to the engine:
// it is loaded only when that folder is there.

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "versailles_win_native.h"

#include <windows.h>

#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>

namespace {

// MSVC C++ exception code on Windows.
constexpr DWORD kMsvcCppException = 0xE06D7363;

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

struct Result {
    const char* text; // the fields after it are not read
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

void versailles_win_parakeet_unload(void* handle) {
    try {
        auto* engine = static_cast<Engine*>(handle);
        if (!engine) return;
        safeDestroyRecognizer(engine); // the engine's code stays mapped: it may still have threads ending
        delete engine;
    } catch (...) {
    }
}
