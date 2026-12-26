// What the Linux layer asks of C, by the names it has on Windows (`Sources/CWinNative/include`), so that the files that come from
// there say the same thing. Only what is done here is declared.
//
// Everything returned to the caller is malloc'd and is released with versailles_win_free.
//   versailles_win_audio_output_write: how many samples it took, or -1 when it was stopped or failed before the end.
//   versailles_win_has_microphone: 1 = there is one, 0 = there is none.

#ifndef VERSAILLES_WIN_NATIVE_H
#define VERSAILLES_WIN_NATIVE_H

#include <stddef.h>
#include <stdint.h>
#include <sqlite3.h>

#ifdef __cplusplus
extern "C" {
#endif

void versailles_win_free(void* ptr);

// --- Audio input ------------------------------------------------------------
typedef void (*versailles_win_audio_chunk_callback)(
    const int16_t* samples,
    size_t sample_count,
    float rms_level,
    int sample_rate,
    int channels,
    void* context
);
typedef void (*versailles_win_audio_error_callback)(int32_t error_code, const char* message, void* context);

void versailles_win_audio_input_stop(void* handle);
int versailles_win_has_microphone(void);

// --- Audio output -----------------------------------------------------------
void* versailles_win_audio_output_open(int sample_rate, int channels);
int versailles_win_audio_output_write(void* handle, const int16_t* samples, size_t sample_count);
void versailles_win_audio_output_drain(void* handle);
void versailles_win_audio_output_stop(void* handle);
void versailles_win_audio_output_close(void* handle);

// --- The voice of the system -------------------------------------------------
// text_utf8 in the voice nearest to locale_utf8 (BCP-47). 0 when it worked; release the samples with versailles_win_free.
int versailles_win_sapi_synthesize(const char* text_utf8, const char* locale_utf8, int16_t** out_samples, size_t* out_sample_count,
                                   int* out_sample_rate);

// --- Parakeet: speech to text on this computer ------------------------------
// folder_utf8 holds the model and the sherpa-onnx engine. NULL when it cannot be loaded. Takes 2-3 s.
void* versailles_win_parakeet_load(const char* folder_utf8, int threads);
// The words in mono samples from -1 to 1 and, in a second line, the second where each word starts; NULL when it failed.
// One call at a time. Release with versailles_win_free.
char* versailles_win_parakeet_transcribe(void* handle, const float* samples, int count, int sample_rate);
void versailles_win_parakeet_unload(void* handle);

// --- The sound of the name ----------------------------------------------------
// The network of `Resources/NameSound`, from the bytes of its file. NULL when they are not of this network.
void* versailles_win_name_sound_load(const uint8_t* bytes, size_t size);
// 0 to 1 for 24,000 samples at 16 kHz; less than 0 without memory for it.
float versailles_win_name_sound_score(const void* handle, const float* samples);
void versailles_win_name_sound_unload(void* handle);

// --- The voice of the answers -----------------------------------------------
// How a text sounds in one of eSpeak's voices, in the letters of phonetics and one line for each pause. `data`: the folder with
// another espeak-ng-data, or NULL for its own. Release with versailles_win_free; NULL when it failed.
char* versailles_linux_sounds(const char* text, const char* voice, const char* data);
// A Piper model, with the onnxruntime in `folder`. NULL when it cannot be loaded.
void* versailles_linux_voice_load(const char* folder, const char* model);
// The sound of those numbers, each a sound of the model. 1 when it worked; release the samples with versailles_win_free. One
// call at a time for each voice.
int versailles_linux_voice_say(void* handle, const int64_t* sounds, size_t count, float noise, float length, float noise_width,
                               int16_t** out_samples, size_t* out_count);
void versailles_linux_voice_unload(void* handle);
// 256 samples of the microphone, in one channel of 16 kHz, and what the computer played some moments before their echo, before
// the volume of the loudspeaker: NULL when it did not come. `loudspeaker`: another number each time it is listened to again, 0
// while nothing plays through any.
typedef void (*versailles_linux_audio_compared_callback)(const int16_t* heard, const float* left, const float* right, float volume,
                                                         int loudspeaker, void* context);
// Stopped with versailles_win_audio_input_stop.
void* versailles_linux_audio_input_start(versailles_linux_audio_compared_callback on_block, versailles_win_audio_error_callback on_error,
                                         void* context);
// 0 once the person chose another microphone, or unplugged this one.
int versailles_linux_audio_input_is_current(void* handle);

// --- Downloads --------------------------------------------------------------
// Runs a program in folder_utf8. It ends with this process. NULL when it did not start; release with versailles_win_tool_end,
// which stops it if it still runs.
void* versailles_win_tool_start(const char* program_utf8, const char* arguments_utf8, const char* folder_utf8);
// The exit code, or -1 when it still runs after wait_ms.
int versailles_win_tool_wait(void* handle, int wait_ms);
void versailles_win_tool_end(void* handle);
// SHA-256 of a file, in lowercase hex. 0 when it cannot be read.
int versailles_win_sha256(const char* path_utf8, char hex[65]);

// --- System sound -----------------------------------------------------------
// Process ids with a running stream on any active endpoint (capturing: 1 =
// microphones, 0 = outputs), system sounds left out. audible_only leaves out
// the streams too quiet to be heard. -1 = unknown.
int versailles_win_audio_processes(int capturing, int audible_only, uint32_t* pids, int capacity);
// Device id of the default output; NULL for headphones, muted or none.
char* versailles_win_output_to_lower(void);
// 0...1, or -1 when the device is not connected.
float versailles_win_output_volume(const char* device_id_utf8);
int versailles_win_set_output_volume(const char* device_id_utf8, float level);

#ifdef __cplusplus
}
#endif

#endif // VERSAILLES_WIN_NATIVE_H
