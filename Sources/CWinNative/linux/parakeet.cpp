// Parakeet on this computer, through the sherpa-onnx engine kept in the model's folder. Nothing links to the engine:
// it is loaded only when that folder is there.

#include "versailles_win_native.h"

#include <dlfcn.h>

#include <cstdlib>
#include <cstring>
#include <sstream>
#include <string>

namespace {

// The versions `RecognizerConfig` was tried with. The Windows files published as 1.12.37 say 1.12.36.
bool isKnownEngine(const char* version) {
    return version && (std::strcmp(version, "1.12.36") == 0 || std::strcmp(version, "1.12.37") == 0);
}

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

char* versailles_strdup(const char* text) { return strdup(text); }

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

template <typename F>
bool find(void* library, const char* name, F& function) {
    function = reinterpret_cast<F>(dlsym(library, name));
    return function != nullptr;
}

} // namespace

void* versailles_win_parakeet_load(const char* folder_utf8, int threads) {
    if (!folder_utf8) return nullptr;
    const std::string folder(folder_utf8);
    // The engine looks for the other library in its own folder first.
    void* library = dlopen((folder + "/libsherpa-onnx-c-api.so").c_str(), RTLD_NOW | RTLD_LOCAL);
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
        const std::string place = folder + "/";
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
        engine.recognizer = create(&config);
    }
    if (!engine.recognizer) {
        dlclose(library);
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
