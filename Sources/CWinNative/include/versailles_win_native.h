// versailles_win_native.h - Windows-native shims for input hooks, WIC
// image encoding, WASAPI audio, and SAPI speech synthesis.
//
// All functions are extern "C" and safe to call from Swift via the
// CWinNative Clang target. Buffers returned to the caller are malloc'd
// and must be released with versailles_win_free.
//
// Return-code conventions:
//   versailles_win_encode_image / versailles_win_sapi_synthesize: 0 = ok.
//   versailles_win_audio_output_write: returns the number of int16 samples
//   consumed from the input, or -1 if the stream was stopped or a WASAPI
//   error aborted the write before completion.
//   versailles_win_has_microphone: 1 = capture endpoint present, 0 = absent.

#ifndef VERSAILLES_WIN_NATIVE_H
#define VERSAILLES_WIN_NATIVE_H

#include <stddef.h>
#include <stdint.h>
#ifdef _WIN32
// The SQLite that comes with Windows.
#include <winsqlite/winsqlite3.h>
#else
// On Linux only what the shared code uses is there, in the folder `linux`.
#include <sqlite3.h>
#endif

#ifdef __cplusplus
extern "C" {
#endif

// --- Low-level input hooks -------------------------------------------------
// event_kind: 0=escapePressed, 1=mouseMoved, 2=mouseClicked, 3=keyPressed.
// x/y are screen coordinates in physical pixels. timestamp_ms is Unix epoch
// milliseconds. agent_tag is compared against KBDLLHOOKSTRUCT/MSLLHOOKSTRUCT
// dwExtraInfo so hooks installed with a marker can ignore our own injected
// input; injected events flagged LLKHF_INJECTED/LLMHF_INJECTED are always
// ignored. Pass 0 to disable the tag check.
typedef void (*versailles_win_input_callback)(
    int event_kind,
    double x,
    double y,
    int64_t timestamp_ms,
    void* context
);

void* versailles_win_hooks_start(uintptr_t agent_tag, versailles_win_input_callback callback, void* context);
void versailles_win_hooks_stop(void* handle);

// --- WIC image encoding ----------------------------------------------------
// format: 0=PNG, 1=JPEG. rgba is width*height*4 tightly packed RGBA8.
// quality is clamped to 0.05...1.0 for JPEG and ignored for PNG.
// On success returns 0 and sets *out_data (malloc'd, release with
// versailles_win_free) and *out_size.
int versailles_win_encode_image(
    const uint8_t* rgba,
    int width,
    int height,
    int format,
    float quality,
    uint8_t** out_data,
    size_t* out_size
);
void versailles_win_free(void* ptr);

// --- WASAPI audio input ----------------------------------------------------
typedef void (*versailles_win_audio_chunk_callback)(
    const int16_t* samples,
    size_t sample_count,
    float rms_level,
    int sample_rate,
    int channels,
    void* context
);
typedef void (*versailles_win_audio_error_callback)(int32_t error_code, const char* message, void* context);

void* versailles_win_audio_input_start(
    int target_sample_rate,
    int target_channels,
    versailles_win_audio_chunk_callback on_chunk,
    versailles_win_audio_error_callback on_error,
    void* context
);
void versailles_win_audio_input_stop(void* handle);
int versailles_win_has_microphone(void);

// --- WASAPI audio output ---------------------------------------------------
void* versailles_win_audio_output_open(int sample_rate, int channels);
int versailles_win_audio_output_write(void* handle, const int16_t* samples, size_t sample_count);
void versailles_win_audio_output_drain(void* handle);
void versailles_win_audio_output_stop(void* handle);
void versailles_win_audio_output_close(void* handle);

// --- SAPI text-to-speech ---------------------------------------------------
// Synthesizes text_utf8 with the voice best matching locale_utf8 (BCP-47,
// e.g. "en-US"; NULL/empty picks the default voice). On success returns 0
// and sets *out_samples (malloc'd int16 PCM), *out_sample_count, and
// *out_sample_rate (typically 24000). Release with versailles_win_free.
int versailles_win_sapi_synthesize(
    const char* text_utf8,
    const char* locale_utf8,
    int16_t** out_samples,
    size_t* out_sample_count,
    int* out_sample_rate
);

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

#ifndef _WIN32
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
// In the place of versailles_win_audio_input_start here; it is stopped in the same way.
void* versailles_linux_audio_input_start(versailles_linux_audio_compared_callback on_block, versailles_win_audio_error_callback on_error,
                                         void* context);
// 0 once the person chose another microphone, or unplugged this one.
int versailles_linux_audio_input_is_current(void* handle);
#endif

// --- Downloads --------------------------------------------------------------
// Runs a program of Windows' own System32 (curl.exe, tar.exe) in folder_utf8, with no window. It ends with this
// process. NULL when it did not start; release with versailles_win_tool_end, which stops it if it still runs.
void* versailles_win_tool_start(const char* program_utf8, const char* arguments_utf8, const char* folder_utf8);
// The exit code, or -1 when it still runs after wait_ms.
int versailles_win_tool_wait(void* handle, int wait_ms);
void versailles_win_tool_end(void* handle);
// SHA-256 of a file, in lowercase hex. 0 when it cannot be read.
int versailles_win_sha256(const char* path_utf8, char hex[65]);

// --- Shell and system sound -------------------------------------------------
// Strings are malloc'd UTF-8 (release with versailles_win_free) or NULL.
// The program a .lnk opens; NULL when it also passes arguments to it.
char* versailles_win_shortcut_target(const char* path_utf8);
// The apps that came in a package, from the Store or not: they have no shortcut to read. One per line, "id<TAB>name<TAB>folder",
// with the name Windows shows and the folder of the package. Takes half a second.
char* versailles_win_store_apps(void);
// Opens or brings forward one of them. The process id of the app, or 0.
uint32_t versailles_win_open_store_app(const char* id_utf8);
// Executable that opens https addresses.
char* versailles_win_default_browser(void);
// Process ids with a running stream on any active endpoint (capturing: 1 =
// microphones, 0 = outputs), system sounds left out. audible_only leaves out
// the streams too quiet to be heard. -1 = unknown.
int versailles_win_audio_processes(int capturing, int audible_only, uint32_t* pids, int capacity);
// Device id of the default output; NULL for headphones, muted or none.
char* versailles_win_output_to_lower(void);
// 0...1, or -1 when the device is not connected.
float versailles_win_output_volume(const char* device_id_utf8);
int versailles_win_set_output_volume(const char* device_id_utf8, float level);

// --- Native Win32 Overlay, PointerGuide & Desktop Shell --------------------
// action_id:
//   1 = stop requested
//   2 = confirmation approved (payload = request_id)
//   3 = confirmation denied (payload = request_id)
//   4 = hotkey pressed
//   5 = invocation text submitted (payload = user text)
//   6 = invocation voice toggle (payload = "toggle")
//   7 = tray open settings
//   8 = tray open onboarding
//   9 = tray quit
//  12 = invocation cancelled
//  13 = the listening invocation bar is typed into or closed: stop listening
//  14 = the invocation bar opened, whatever for
//  15 = nobody is at the computer any more: locked, asleep or another user
//  16 = something done in the Settings window (payload = "id<TAB>value"; also "window.activated" and "window.closed")
typedef void (*versailles_win_ui_action_callback)(
    int action_id,
    const char* payload_utf8,
    void* context
);

// enable_shell: with the icon by the clock. portuguese: the language of the words the native windows write by themselves.
void* versailles_win_ui_start(int enable_shell, int portuguese, versailles_win_ui_action_callback callback, void* context);
void versailles_win_ui_stop(void* handle);
// The app was opened again: the one that runs shows its Settings.
void versailles_win_ui_open_running(void);

// state_code: 0=idle, 1=listening, 2=thinking, 3=acting, 4=awaitingConfirmation, 5=speaking, 6=interrupted, 7=error
void versailles_win_ui_overlay_show(void* handle, int state_code, const char* title_utf8, const char* detail_utf8);
void versailles_win_ui_overlay_set_audio_level(void* handle, float level);
// style: 0=outline, 1=fill, 2=pulse
void versailles_win_ui_overlay_highlight(void* handle, double x, double y, double width, double height, int style);
void versailles_win_ui_overlay_pointer_intent(void* handle, double x, double y);
// mode: 0=hidden, 1=moving, 2=clicking, 3=typing
void versailles_win_ui_pointer_update(void* handle, double x, double y, int mode);
void versailles_win_ui_overlay_confirm(void* handle, const char* request_id_utf8, const char* summary_utf8, const char* risk_utf8, int timeout_seconds);
// One line under the question on the screen; does nothing without one.
void versailles_win_ui_overlay_confirm_hint(void* handle, const char* hint_utf8);
// Invitation under the question saying how to answer by voice; hint takes precedence, NULL/empty clears it.
void versailles_win_ui_overlay_confirm_invitation(void* handle, const char* invitation_utf8);
// All of the answer so far; complete (1), it closes by itself after the time it takes to read, and in a moment when 2.
void versailles_win_ui_overlay_answer(void* handle, const char* text_utf8, int is_complete);
void versailles_win_ui_overlay_hide(void* handle);
// The agent's own mouse and lookups by point must reach the app under the pill, never the pill's buttons: call it
// right before each. The pill takes the mouse again 400 ms after the last call. Without a UI it does nothing.
void versailles_win_ui_let_input_through(void);
int versailles_win_ui_is_own_point(void* handle, double x, double y);

// focus_voice: the bar shows the listening itself, unless a request is under way.
void versailles_win_ui_show_invocation(void* handle, int focus_voice);
// Words were heard: the bar leaves and the app behind has the keyboard again when this returns. 0: the person types, the words do not count.
int versailles_win_ui_invocation_give_way(void* handle);
void versailles_win_ui_hide_invocation(void* handle);
void versailles_win_ui_invocation_set_status(void* handle, const char* status_utf8);
// The theme of the bar, the pill and the answer: 0 = as Windows, 1 = dark, 2 = light.
void versailles_win_ui_set_theme(void* handle, int theme);
// The Settings window. The description has one line per item, fields apart by a tab (SettingsPage.swift). Opening it again
// brings it to the front. section: the page to show; NULL or empty keeps the one there is. hidden: beyond every screen and
// never active, for tests.
void versailles_win_ui_open_settings(void* handle, const char* description_utf8, const char* section_utf8, int hidden);
// Does nothing while the window is closed. What is being typed stays.
void versailles_win_ui_update_settings(void* handle, const char* description_utf8);
// The keys that open the bar (MOD_*, VK_*), and the name the bar shows. 0 when another program has them: the ones before stay.
int versailles_win_ui_set_hotkey(void* handle, unsigned int modifiers, unsigned int vk, const char* name_utf8);

#ifdef __cplusplus
}
#endif

#endif // VERSAILLES_WIN_NATIVE_H
