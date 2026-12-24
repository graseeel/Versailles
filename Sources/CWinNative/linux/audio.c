// The sound of versailles_win_native.h on Linux: PipeWire, or PulseAudio, through the library of the latter.
#define _GNU_SOURCE
#include "versailles_win_native.h"

#include <math.h>
#include <pthread.h>
#include <pulse/pulseaudio.h>
#include <pulse/simple.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>
#include <unistd.h>

// ------------------------------------------------------------- questions ----

// One conversation with the sound server. Nothing stays open between one and the next.
typedef struct {
    pa_mainloop *loop;
    pa_context *context;
} Server;

static void nap(int ms) { usleep((useconds_t)ms * 1000); }

static int64_t now_ms(void) {
    struct timespec time;
    clock_gettime(CLOCK_MONOTONIC, &time);
    return (int64_t)time.tv_sec * 1000 + time.tv_nsec / 1000000;
}

static void leave(Server *server) {
    if (server->context) {
        pa_context_disconnect(server->context);
        pa_context_unref(server->context);
    }
    if (server->loop) pa_mainloop_free(server->loop);
}

// A server that does not answer is as good as none.
static int turn(Server *server, int64_t deadline) {
    if (now_ms() > deadline || pa_mainloop_prepare(server->loop, 50000) < 0 || pa_mainloop_poll(server->loop) < 0) return 0;
    return pa_mainloop_dispatch(server->loop) >= 0;
}

static int enter(Server *server) {
    server->loop = pa_mainloop_new();
    server->context = server->loop ? pa_context_new(pa_mainloop_get_api(server->loop), "Versailles") : NULL;
    if (server->context && pa_context_connect(server->context, NULL, PA_CONTEXT_NOAUTOSPAWN, NULL) >= 0) {
        const int64_t deadline = now_ms() + 1000;
        while (turn(server, deadline)) {
            const pa_context_state_t state = pa_context_get_state(server->context);
            if (state == PA_CONTEXT_READY) return 1;
            if (!PA_CONTEXT_IS_GOOD(state)) break;
        }
    }
    leave(server);
    return 0;
}

static int finish(Server *server, pa_operation *operation) {
    if (!operation) return 0;
    const int64_t deadline = now_ms() + 1000;
    while (pa_operation_get_state(operation) == PA_OPERATION_RUNNING && turn(server, deadline)) {}
    const int done = pa_operation_get_state(operation) == PA_OPERATION_DONE;
    if (!done) pa_operation_cancel(operation);
    pa_operation_unref(operation);
    return done;
}

typedef struct { char source[256], sink[256]; } Defaults;

static void on_server(pa_context *context, const pa_server_info *info, void *data) {
    (void)context;
    Defaults *defaults = data;
    if (!info) return;
    if (info->default_source_name) strncpy(defaults->source, info->default_source_name, 255);
    if (info->default_sink_name) strncpy(defaults->sink, info->default_sink_name, 255);
}

typedef struct { const char *wanted; char name[256]; } Microphone;

static void on_source(pa_context *context, const pa_source_info *info, int end, void *data) {
    (void)context;
    Microphone *microphone = data;
    // The monitor of an output hears what the computer plays, not the person.
    if (end || !info || !info->name || info->monitor_of_sink != PA_INVALID_INDEX) return;
    if (!microphone->name[0] || strcmp(info->name, microphone->wanted) == 0) strncpy(microphone->name, info->name, 255);
}

// The one the person chose, or any other real one.
static int find_microphone(char name[256]) {
    Server server = {0};
    if (!enter(&server)) return 0;
    Defaults defaults = {0};
    finish(&server, pa_context_get_server_info(server.context, on_server, &defaults));
    Microphone microphone = {.wanted = defaults.source};
    finish(&server, pa_context_get_source_info_list(server.context, on_source, &microphone));
    leave(&server);
    memcpy(name, microphone.name, 256);
    return name[0] != 0;
}

int versailles_win_has_microphone(void) {
    char name[256];
    return find_microphone(name);
}

typedef struct { uint32_t *pids; int capacity, count, audible_only; } Processes;

static void add_process(Processes *found, pa_proplist *properties) {
    const char *text = pa_proplist_gets(properties, PA_PROP_APPLICATION_PROCESS_ID);
    const uint32_t pid = text ? (uint32_t)strtoul(text, NULL, 10) : 0;
    if (pid && found->count < found->capacity) found->pids[found->count++] = pid;
}

// ponytail: a stream that is open and sends silence counts as heard; telling it apart takes listening to it.
static void on_player(pa_context *context, const pa_sink_input_info *info, int end, void *data) {
    (void)context;
    Processes *found = data;
    if (end || !info || info->corked) return;
    if (found->audible_only && (info->mute || (info->has_volume && pa_cvolume_is_muted(&info->volume)))) return;
    // The sounds of clicks and warnings are nobody's music.
    const char *role = pa_proplist_gets(info->proplist, PA_PROP_MEDIA_ROLE);
    if (!role || strcmp(role, "event") != 0) add_process(found, info->proplist);
}

static void on_listener(pa_context *context, const pa_source_output_info *info, int end, void *data) {
    (void)context;
    if (!end && info && !info->corked) add_process(data, info->proplist);
}

int versailles_win_audio_processes(int capturing, int audible_only, uint32_t *pids, int capacity) {
    Server server = {0};
    if (!enter(&server)) return -1;
    Processes found = {.pids = pids, .capacity = capacity, .audible_only = audible_only};
    const int done = finish(&server, capturing
        ? pa_context_get_source_output_info_list(server.context, on_listener, &found)
        : pa_context_get_sink_input_info_list(server.context, on_player, &found));
    leave(&server);
    return done ? found.count : -1;
}

typedef struct { pa_cvolume volume; int found, muted, headphones; } Output;

static int is_headphones(const pa_sink_info *info) {
    const char *shape = pa_proplist_gets(info->proplist, PA_PROP_DEVICE_FORM_FACTOR);
    if (shape && (strcmp(shape, "headset") == 0 || strcmp(shape, "headphone") == 0 || strcmp(shape, "hands-free") == 0)) return 1;
    return info->active_port && info->active_port->name
        && (strcasestr(info->active_port->name, "headphone") || strcasestr(info->active_port->name, "headset"));
}

static void on_sink(pa_context *context, const pa_sink_info *info, int end, void *data) {
    (void)context;
    Output *output = data;
    if (end || !info) return;
    output->volume = info->volume;
    output->muted = info->mute;
    output->headphones = is_headphones(info);
    output->found = 1;
}

char *versailles_win_output_to_lower(void) {
    Server server = {0};
    if (!enter(&server)) return NULL;
    Defaults defaults = {0};
    Output output = {0};
    finish(&server, pa_context_get_server_info(server.context, on_server, &defaults));
    if (defaults.sink[0]) finish(&server, pa_context_get_sink_info_by_name(server.context, defaults.sink, on_sink, &output));
    leave(&server);
    return output.found && !output.muted && !output.headphones ? strdup(defaults.sink) : NULL;
}

float versailles_win_output_volume(const char *name) {
    Server server = {0};
    if (!name || !enter(&server)) return -1;
    Output output = {0};
    finish(&server, pa_context_get_sink_info_by_name(server.context, name, on_sink, &output));
    leave(&server);
    return output.found ? (float)pa_cvolume_max(&output.volume) / PA_VOLUME_NORM : -1;
}

static void on_done(pa_context *context, int success, void *data) {
    (void)context;
    *(int *)data = success;
}

int versailles_win_set_output_volume(const char *name, float level) {
    Server server = {0};
    if (!name || !(level >= 0) || !enter(&server)) return 0;
    Output output = {0};
    int done = 0;
    finish(&server, pa_context_get_sink_info_by_name(server.context, name, on_sink, &output));
    // All its channels together: the balance between left and right stays.
    if (output.found && pa_cvolume_scale(&output.volume, (pa_volume_t)lroundf(level * PA_VOLUME_NORM)))
        finish(&server, pa_context_set_sink_volume_by_name(server.context, name, &output.volume, on_done, &done));
    leave(&server);
    return done;
}

// ----------------------------------------------------------------- input ----

typedef struct {
    atomic_int stop;
    pthread_t thread;
    int rate, channels;
    versailles_win_audio_chunk_callback on_chunk;
    versailles_win_audio_error_callback on_error;
    void *context;
} Input;

static void hand_on(Input *input, const int16_t *samples, size_t count) {
    double sum = 0;
    for (size_t i = 0; i < count; ++i) sum += (double)samples[i] * samples[i];
    input->on_chunk(samples, count, (float)(sqrt(sum / (double)count) / 32768.0), input->rate, input->channels, input->context);
}

static void *listen_to_microphone(void *data) {
    Input *input = data;
    char name[256];
    Server server = {0};
    pa_stream *stream = NULL;
    int entered = 0, heard = 0;
    const size_t count = (size_t)input->rate / 50 * (size_t)input->channels, whole = count * sizeof(int16_t); // 20 ms
    size_t filled = 0;
    int16_t *samples = malloc(whole);
    if (samples && find_microphone(name)) entered = enter(&server);
    if (entered) {
        const pa_sample_spec format = {.format = PA_SAMPLE_S16NE, .rate = (uint32_t)input->rate, .channels = (uint8_t)input->channels};
        const pa_buffer_attr sizes = {.maxlength = (uint32_t)-1, .tlength = (uint32_t)-1, .prebuf = (uint32_t)-1, .minreq = (uint32_t)-1,
                                      .fragsize = (uint32_t)whole};
        stream = pa_stream_new(server.context, "Voice", &format, NULL);
        // Not moved: when a microphone is unplugged, the sound server would go on with what the computer itself plays, and a
        // video would be taken for the person. The library's simple way to record cannot say so.
        heard = stream && pa_stream_connect_record(stream, name, &sizes, PA_STREAM_DONT_MOVE | PA_STREAM_ADJUST_LATENCY) >= 0;
    }
    // A microphone sends sound all the time, silence too. One that is gone just stops, and nobody says so; a wireless one takes
    // a while to begin.
    int64_t deadline = now_ms() + 5000;
    while (heard && !atomic_load(&input->stop)) {
        heard = turn(&server, deadline) && PA_STREAM_IS_GOOD(pa_stream_get_state(stream));
        while (heard && pa_stream_get_state(stream) == PA_STREAM_READY && pa_stream_readable_size(stream) > 0) {
            const char *piece = NULL;
            size_t size = 0;
            heard = pa_stream_peek(stream, (const void **)&piece, &size) >= 0;
            if (!heard || !size) break;
            deadline = now_ms() + 1000;
            for (size_t read = 0; read < size && !atomic_load(&input->stop);) {
                const size_t part = size - read < whole - filled ? size - read : whole - filled;
                // A hole in the recording has a length and no sound.
                if (piece) memcpy((char *)samples + filled, piece + read, part);
                else memset((char *)samples + filled, 0, part);
                read += part;
                filled = (filled + part) % whole;
                if (!filled) hand_on(input, samples, count);
            }
            pa_stream_drop(stream);
        }
    }
    // After a stop nobody is there to hear of it.
    if (!heard && input->on_error && !atomic_load(&input->stop))
        input->on_error(1, "audio input", input->context);
    if (stream) {
        pa_stream_disconnect(stream);
        pa_stream_unref(stream);
    }
    if (entered) leave(&server);
    free(samples);
    return NULL;
}

void *versailles_win_audio_input_start(int rate, int channels, versailles_win_audio_chunk_callback on_chunk,
                                    versailles_win_audio_error_callback on_error, void *context) {
    if (rate <= 0 || !on_chunk) return NULL;
    Input *input = calloc(1, sizeof *input);
    if (!input) return NULL;
    input->rate = rate;
    input->channels = channels > 0 ? channels : 1;
    input->on_chunk = on_chunk;
    input->on_error = on_error;
    input->context = context;
    if (pthread_create(&input->thread, NULL, listen_to_microphone, input) == 0) return input;
    free(input);
    return NULL;
}

void versailles_win_audio_input_stop(void *handle) {
    Input *input = handle;
    if (!input) return;
    atomic_store(&input->stop, 1);
    struct timespec deadline;
    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_sec += 5;
    // A device that holds the thread for longer than that keeps what the thread reads when it comes back.
    if (pthread_timedjoin_np(input->thread, NULL, &deadline) == 0) free(input);
    else pthread_detach(input->thread);
}

// ---------------------------------------------------------------- output ----

typedef struct {
    atomic_int stop;
    pthread_mutex_t mutex;
    pa_simple *stream;
    size_t channels, piece;
} Speakers;

void *versailles_win_audio_output_open(int rate, int channels) {
    if (rate <= 0 || channels <= 0 || channels > PA_CHANNELS_MAX) return NULL;
    const pa_sample_spec format = {.format = PA_SAMPLE_S16NE, .rate = (uint32_t)rate, .channels = (uint8_t)channels};
    // 200 ms ahead, and it starts with the first sound: a short reply would never fill the wait there is otherwise.
    const pa_buffer_attr sizes = {.maxlength = (uint32_t)-1, .tlength = (uint32_t)pa_usec_to_bytes(200000, &format), .prebuf = 0,
                                  .minreq = (uint32_t)-1, .fragsize = (uint32_t)-1};
    Speakers *speakers = calloc(1, sizeof *speakers);
    if (!speakers) return NULL;
    speakers->stream = pa_simple_new(NULL, "Versailles", PA_STREAM_PLAYBACK, NULL, "Reply", &format, NULL, &sizes, NULL);
    if (!speakers->stream) {
        free(speakers);
        return NULL;
    }
    pthread_mutex_init(&speakers->mutex, NULL);
    speakers->channels = (size_t)channels;
    speakers->piece = (size_t)(rate / 20 > 0 ? rate / 20 : 1) * (size_t)channels; // 50 ms: how long a stop may wait
    return speakers;
}

int versailles_win_audio_output_write(void *handle, const int16_t *samples, size_t sample_count) {
    Speakers *speakers = handle;
    if (!speakers || !samples) return -1;
    const size_t count = sample_count - sample_count % speakers->channels;
    for (size_t written = 0; written < count;) {
        const size_t piece = count - written < speakers->piece ? count - written : speakers->piece;
        pthread_mutex_lock(&speakers->mutex);
        const int done = !atomic_load(&speakers->stop)
            && pa_simple_write(speakers->stream, samples + written, piece * sizeof *samples, NULL) >= 0;
        pthread_mutex_unlock(&speakers->mutex);
        if (!done) return -1;
        written += piece;
    }
    return (int)count;
}

void versailles_win_audio_output_drain(void *handle) {
    Speakers *speakers = handle;
    if (!speakers) return;
    pthread_mutex_lock(&speakers->mutex);
    const pa_usec_t left = atomic_load(&speakers->stop) ? 0 : pa_simple_get_latency(speakers->stream, NULL);
    pthread_mutex_unlock(&speakers->mutex);
    // Not the library's own wait, which a stop could not end. An answer of an error is an enormous time.
    const int64_t deadline = now_ms() + (left < 2000000 ? (int64_t)(left / 1000) + 30 : 300);
    while (!atomic_load(&speakers->stop) && now_ms() < deadline) nap(10);
}

void versailles_win_audio_output_stop(void *handle) {
    Speakers *speakers = handle;
    if (!speakers) return;
    atomic_store(&speakers->stop, 1);
    pthread_mutex_lock(&speakers->mutex);
    pa_simple_flush(speakers->stream, NULL);
    pthread_mutex_unlock(&speakers->mutex);
}

void versailles_win_audio_output_close(void *handle) {
    Speakers *speakers = handle;
    if (!speakers) return;
    versailles_win_audio_output_stop(speakers);
    pa_simple_free(speakers->stream);
    pthread_mutex_destroy(&speakers->mutex);
    free(speakers);
}
