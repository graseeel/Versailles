// A Piper voice, run by the onnxruntime that comes with the speech engine. Nothing links to it: it is loaded from the folder of
// the voice, only when that is there.
#include "versailles_win_native.h"

#include <dlfcn.h>
#include <gio/gio.h>
#include <stdlib.h>
#include <string.h>

// ONNX Runtime gives its functions as a table that only grows (onnxruntime_c_api.h, MIT): these are the places of the ones used
// here. Each answers NULL or what went wrong.
typedef struct {
    void *(*create_env)(int log_level, const char *name, void **env);
    void *(*create_session)(void *env, const char *model, void *options, void **session);
    void *(*run)(void *session, void *options, const char *const *input_names, void *const *inputs, size_t input_count,
                 const char *const *output_names, size_t output_count, void **outputs);
    void *(*create_options)(void **options);
    void *(*set_threads)(void *options, int count);
    void *(*create_tensor)(void *memory, void *data, size_t bytes, const int64_t *shape, size_t dimensions, int type, void **tensor);
    void *(*tensor_data)(void *tensor, void **data);
    void *(*element_count)(void *shape, size_t *count);
    void *(*tensor_shape)(void *tensor, void **shape);
    void *(*cpu_memory)(int allocator, int type, void **memory);
    void (*release_env)(void *), (*release_status)(void *), (*release_memory)(void *), (*release_session)(void *),
        (*release_tensor)(void *), (*release_shape)(void *), (*release_options)(void *);
} Runtime;

typedef struct {
    Runtime runtime;
    void *env, *session, *memory;
} Voice;

typedef struct {
    const void *const *(*table)(uint32_t version);
    const char *(*version)(void);
} RuntimeBase;

static int load_runtime(const char *folder, Runtime *runtime) {
    char *path = g_build_filename(folder, "libonnxruntime.so", NULL);
    void *library = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    g_free(path);
    const RuntimeBase *(*base)(void) = NULL;
    if (library) *(void **)&base = dlsym(library, "OrtGetApiBase");
    const void *const *table = base ? base()->table(17) : NULL;
    if (!table) {
        if (library) dlclose(library);
        return 0;
    }
#define TAKE(function, place) memcpy(&runtime->function, &table[place], sizeof(void *))
    TAKE(create_env, 3); TAKE(create_session, 7); TAKE(run, 9); TAKE(create_options, 10); TAKE(set_threads, 24);
    TAKE(create_tensor, 49); TAKE(tensor_data, 51); TAKE(element_count, 64); TAKE(tensor_shape, 65); TAKE(cpu_memory, 69);
    TAKE(release_env, 92); TAKE(release_status, 93); TAKE(release_memory, 94); TAKE(release_session, 95);
    TAKE(release_tensor, 96); TAKE(release_shape, 99); TAKE(release_options, 100);
#undef TAKE
    return 1;
}

static int worked(const Runtime *runtime, void *status) {
    if (status) runtime->release_status(status);
    return status == NULL;
}

void versailles_linux_voice_unload(void *handle) {
    Voice *voice = handle;
    if (!voice) return;
    // Its code stays mapped, as the speech engine's.
    if (voice->memory) voice->runtime.release_memory(voice->memory);
    if (voice->session) voice->runtime.release_session(voice->session);
    if (voice->env) voice->runtime.release_env(voice->env);
    free(voice);
}

void *versailles_linux_voice_load(const char *folder, const char *model) {
    Voice *voice = folder && model ? calloc(1, sizeof *voice) : NULL;
    if (!voice) return NULL;
    const Runtime *run = &voice->runtime;
    void *options = NULL;
    // 3: only errors. One thread: more of them spin for a while after each sentence.
    const int done = load_runtime(folder, &voice->runtime) && worked(run, run->create_env(3, "versailles", &voice->env))
        && worked(run, run->create_options(&options)) && worked(run, run->set_threads(options, 1))
        && worked(run, run->create_session(voice->env, model, options, &voice->session)) && worked(run, run->cpu_memory(1, 0, &voice->memory));
    if (options) run->release_options(options);
    if (done) return voice;
    versailles_linux_voice_unload(voice);
    return NULL;
}

int versailles_linux_voice_say(void *handle, const int64_t *sounds, size_t count, float noise, float length, float noise_width,
                               int16_t **out_samples, size_t *out_count) {
    Voice *voice = handle;
    if (!voice || !sounds || !count || !out_samples || !out_count) return 0;
    const Runtime *run = &voice->runtime;
    int64_t amount = (int64_t)count;
    float scales[] = {noise, length, noise_width};
    const int64_t one = 1, three = 3, line[] = {1, (int64_t)count};
    void *inputs[3] = {NULL}, *output = NULL, *shape = NULL, *data = NULL;
    size_t made = 0;
    enum { FLOAT = 1, INT64 = 7 };
    // It only reads them.
    int done = worked(run, run->create_tensor(voice->memory, (void *)sounds, count * sizeof *sounds, line, 2, INT64, &inputs[0]))
        && worked(run, run->create_tensor(voice->memory, &amount, sizeof amount, &one, 1, INT64, &inputs[1]))
        && worked(run, run->create_tensor(voice->memory, scales, sizeof scales, &three, 1, FLOAT, &inputs[2]))
        && worked(run, run->run(voice->session, NULL, (const char *const[]){"input", "input_lengths", "scales"}, inputs, 3,
                                (const char *const[]){"output"}, 1, &output))
        && worked(run, run->tensor_shape(output, &shape)) && worked(run, run->element_count(shape, &made))
        && worked(run, run->tensor_data(output, &data));
    int16_t *samples = done && made ? malloc(made * sizeof *samples) : NULL;
    for (size_t at = 0; samples && at < made; ++at) samples[at] = (int16_t)(CLAMP(((const float *)data)[at], -1.0f, 1.0f) * 32767);
    if (shape) run->release_shape(shape);
    if (output) run->release_tensor(output);
    for (int at = 0; at < 3; ++at) if (inputs[at]) run->release_tensor(inputs[at]);
    *out_samples = samples;
    *out_count = made;
    return samples != NULL;
}
