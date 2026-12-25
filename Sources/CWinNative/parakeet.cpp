// Parakeet on this computer, through the sherpa-onnx engine kept in the model's folder. Nothing links to the engine:
// it is loaded only when that folder is there.

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "versailles_win_native.h"

#ifdef _WIN32
#include <windows.h>
#else
#include <dlfcn.h>
#endif

#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
#include <sstream>
#include <string>

namespace {

// The versions `RecognizerConfig` was tried with. The Windows files published as 1.12.37 say 1.12.36.
bool isKnownEngine(const char* version) {
    return version && (std::strcmp(version, "1.12.36") == 0 || std::strcmp(version, "1.12.37") == 0);
}

#ifdef _WIN32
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
#endif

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

#ifdef _WIN32
char* versailles_strdup(const char* text) { return _strdup(text); }
#else
char* versailles_strdup(const char* text) { return strdup(text); }
#endif

// The start of SherpaOnnxOfflineRecognizerResult, in the same versions.
struct Result {
    const char* text;
    const float* timestamps; // one for each token, in seconds
    int32_t count;
    const char* tokens;
    const char* const* tokenList; // the fields after it are not read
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

#ifdef _WIN32
std::wstring wide(const char* utf8) {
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
#else
using HMODULE = void*;

template <typename F>
bool find(HMODULE library, const char* name, F& function) {
    function = reinterpret_cast<F>(dlsym(library, name));
    return function != nullptr;
}
#endif

} // namespace

void* versailles_win_parakeet_load(const char* folder_utf8, int threads) {
    if (!folder_utf8) return nullptr;
    const std::string folder(folder_utf8);
#ifdef _WIN32
    // Windows has an onnxruntime.dll of its own: the one beside the engine comes first.
    HMODULE library = LoadLibraryExW(wide((folder + "\\sherpa-onnx-c-api.dll").c_str()).c_str(), nullptr,
                                     LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32);
#else
    // The engine looks for the other library in its own folder first.
    HMODULE library = dlopen((folder + "/libsherpa-onnx-c-api.so").c_str(), RTLD_NOW | RTLD_LOCAL);
#endif
    if (!library) return nullptr;
    Engine engine;
    const char* (*version)() = nullptr;
    const void* (*create)(const RecognizerConfig*) = nullptr;
    if (find(library, "SherpaOnnxGetVersionStr", version) && isKnownEngine(version())
        && find(library, "SherpaOnnxCreateOfflineRecognizer", create)
        && find(library, "SherpaOnnxDestroyOfflineRecognizer", engine.destroy)
        && find(library, "SherpaOnnxCreateOfflineStream", engine.createStream)
        && find(library, "SherpaOnnxDestroyOfflineStream", engine.destroyStream)
        && find(library, "SherpaOnnxAcceptWaveformOffline", engine.accept)
        && find(library, "SherpaOnnxDecodeOfflineStream", engine.decode)
        && find(library, "SherpaOnnxGetOfflineStreamResult", engine.result)
        && find(library, "SherpaOnnxDestroyOfflineRecognizerResult", engine.destroyResult)) {
#ifdef _WIN32
        // The process has one current folder. Whoever tries one model and then the other has both loading, and each would
        // find files of the other.
        static std::mutex loading;
        std::lock_guard<std::mutex> lock(loading);
        const auto current = std::make_unique<CurrentFolder>(wide(folder_utf8));
        const bool isThere = current->changed;
        const std::string place;
#else
        const bool isThere = true;
        const std::string place = folder + "/";
#endif
        const std::string encoder = place + "encoder.int8.onnx", decoder = place + "decoder.int8.onnx",
                          joiner = place + "joiner.int8.onnx", tokens = place + "tokens.txt";
        RecognizerConfig config{};
        config.sampleRate = 16000;
        config.featureSize = 80;
        config.encoder = encoder.c_str();
        config.decoder = decoder.c_str();
        config.joiner = joiner.c_str();
        config.tokens = tokens.c_str();
        config.threads = threads;
        config.provider = "cpu";
        config.modelType = "nemo_transducer";
        if (isThere) engine.recognizer = create(&config);
    }
    if (!engine.recognizer) {
#ifdef _WIN32
        FreeLibrary(library);
#else
        dlclose(library);
#endif
        return nullptr;
    }
    return new Engine(engine);
}

char* versailles_win_parakeet_transcribe(void* handle, const float* samples, int count, int sample_rate) {
    auto* engine = static_cast<Engine*>(handle);
    if (!engine || !samples || count <= 0) return nullptr;
    const void* stream = engine->createStream(engine->recognizer);
    if (!stream) return nullptr;
    engine->accept(stream, sample_rate, samples, count);
    engine->decode(engine->recognizer, stream);
    const Result* result = engine->result(stream);
    char* text = nullptr;
    if (result && result->text) {
        std::ostringstream heard;
        heard.imbue(std::locale::classic());
        heard << result->text << '\n';
        // A word starts at the piece that brings the space before it.
        for (int32_t at = 0; result->timestamps && result->tokenList && at < result->count; ++at) {
            const char* piece = result->tokenList[at];
            if (piece && (piece[0] == ' ' || std::strncmp(piece, "\xE2\x96\x81", 3) == 0)) heard << result->timestamps[at] << ' ';
        }
        text = versailles_strdup(heard.str().c_str());
    }
    if (result) engine->destroyResult(result);
    engine->destroyStream(stream);
    return text;
}

void versailles_win_parakeet_unload(void* handle) {
    auto* engine = static_cast<Engine*>(handle);
    if (!engine) return;
    engine->destroy(engine->recognizer); // the engine's code stays mapped: it may still have threads ending
    delete engine;
}
