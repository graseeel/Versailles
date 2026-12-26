// versailles_win_native.h - Windows-native shims for input hooks, WIC
// image encoding, and WASAPI audio.
//
// All functions are extern "C" and safe to call from Swift via the
// CWinNative Clang target. Buffers returned to the caller are malloc'd
// and must be released with versailles_win_free.
//
// Return-code conventions:
//   versailles_win_encode_image: 0 = ok.
//   versailles_win_audio_output_write: returns the number of int16 samples
//   consumed from the input, or -1 if the stream was stopped or a WASAPI
//   error aborted the write before completion.
//   versailles_win_has_microphone: 1 = capture endpoint present, 0 = absent.

#ifndef VERSAILLES_WIN_NATIVE_H
#define VERSAILLES_WIN_NATIVE_H

#include <stddef.h>
#include <stdint.h>
// The SQLite that comes with Windows.
#include <winsqlite/winsqlite3.h>
#include "versailles_win_screen.h"

#include "versailles_win_bar_keys.h"
#include "versailles_win_hands.h"
#include "versailles_win_http.h"
#include "versailles_win_keys.h"
#include "versailles_win_loopback.h"
#include "versailles_win_settings.h"
#include "versailles_win_signature.h"
#include "versailles_win_speech.h"
#include "versailles_win_time.h"
#include "versailles_win_tray.h"
#include "versailles_win_update.h"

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

typedef struct {
    int has_position;
    int32_t anchor_x;
    int32_t anchor_y;
    int32_t last_x;
    int32_t last_y;
    int has_last_event;
    int64_t last_event_ms;
    int has_emitted;
    int64_t last_emit_ms;
    uintptr_t agent_tag;
} versailles_win_mouse_filter;

typedef struct {
    int32_t left;
    int32_t top;
    int32_t right;
    int32_t bottom;
    uint32_t dpi;
} versailles_win_monitor_dpi;

// Returns the cached monitor DPI at (x, y) in physical screen pixels, or 96 when unknown.
uint32_t versailles_win_hooks_dpi_at(
    const versailles_win_monitor_dpi* monitors,
    size_t count,
    int32_t x,
    int32_t y
);

// Returns 1=mouseMoved, 2=mouseClicked, or -1 when ignored.
int versailles_win_hooks_classify_mouse(
    versailles_win_mouse_filter* filter,
    uint32_t message,
    int32_t x,
    int32_t y,
    uint32_t flags,
    uintptr_t extra_info,
    int64_t now_ms,
    uint32_t dpi
);

void* versailles_win_hooks_start(uintptr_t agent_tag, versailles_win_input_callback callback, void* context);
void* versailles_win_hooks_start_keyboard(uintptr_t agent_tag, versailles_win_input_callback callback, void* context);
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
// Error codes reported by audio input opening or capture failure.
enum {
    VERSAILLES_WIN_AUDIO_ERR_NONE = 0,
    VERSAILLES_WIN_AUDIO_ERR_NO_DEVICE = 1,
    VERSAILLES_WIN_AUDIO_ERR_ACCESS_DENIED = 2,
    VERSAILLES_WIN_AUDIO_ERR_IN_USE = 3,
    VERSAILLES_WIN_AUDIO_ERR_INIT = 5,
    VERSAILLES_WIN_AUDIO_ERR_CAPTURE_SERVICE = 6,
    VERSAILLES_WIN_AUDIO_ERR_START = 7,
    VERSAILLES_WIN_AUDIO_ERR_DISCONNECTED = 8,
    VERSAILLES_WIN_AUDIO_ERR_WAIT = 9
};

// The performance counter in nanoseconds. Every moment told by this file is on it; it never jumps, as the time of day does.
uint64_t versailles_win_host_time(void);

// ended_at: when the last sample was heard, as the device tells it.
typedef void (*versailles_win_audio_chunk_callback)(
    const int16_t* samples,
    size_t sample_count,
    float rms_level,
    int sample_rate,
    int channels,
    uint64_t ended_at,
    void* context
);
typedef void (*versailles_win_audio_error_callback)(int32_t error_code, const char* message, void* context);
// The microphone to open: an IMMDevice, with a reference for whoever opens it, or NULL when there is none.
typedef void* (*versailles_win_microphone_finder)(void* context);

// piece_ms: 0 tells each piece as it comes, 10 ms from most devices. More, up to 100, tells so much together: a microphone
// that stays open crosses into Swift less often. find: NULL opens the microphone that Windows has for calls.
// voice_processing: 1 asks Windows for the capture processing of a communications stream, when the device offers it.
void* versailles_win_audio_input_start(
    int target_sample_rate,
    int target_channels,
    int piece_ms,
    versailles_win_microphone_finder find,
    void* find_context,
    versailles_win_audio_chunk_callback on_chunk,
    versailles_win_audio_error_callback on_error,
    void* context,
    int voice_processing
);
// Waits up to timeout_ms for the capture thread to open and start the microphone.
// Returns 1 on success, 0 on failure (writing error code and HRESULT), or -1 on timeout.
int versailles_win_audio_input_wait_open(void* handle, int timeout_ms, int32_t* out_error, int32_t* out_hr);
// Signals that the default microphone changed (for tests with an injected device).
void versailles_win_audio_input_device_changed(void* handle);
// How late the open microphone is, in nanoseconds, as Windows tells it. 0 until it opened.
int64_t versailles_win_audio_input_latency(void* handle);
// Tells what was heard until now, and nothing after it returns.
void versailles_win_audio_input_stop(void* handle);
int versailles_win_has_microphone(void);

// --- WASAPI audio output ---------------------------------------------------
void* versailles_win_audio_output_open(int sample_rate, int channels);
int versailles_win_audio_output_write(void* handle, const int16_t* samples, size_t sample_count);
void versailles_win_audio_output_drain(void* handle);
void versailles_win_audio_output_stop(void* handle);
void versailles_win_audio_output_close(void* handle);

// --- Parakeet: speech to text on this computer ------------------------------
// folder_utf8 holds the model and the sherpa-onnx engine. NULL when it cannot be loaded. Takes 2-3 s.
void* versailles_win_parakeet_load(const char* folder_utf8, int threads);
// Exception code from the last failed load (e.g. 0xC000001D when an instruction like AVX is missing), or 0.
uint32_t versailles_win_parakeet_last_fault(void);
// The words in mono samples from -1 to 1, or NULL when it failed. One call at a time. Release with versailles_win_free.
char* versailles_win_parakeet_transcribe(void* handle, const float* samples, int count, int sample_rate);
// Same as transcribe, plus mean token confidence (0..1, or -1 when unknown), word marks in seconds (start of each
// word, then end of the last word), and optional per-word minimum token log-probability (count = max(0, mark_count - 1)).
// Release *out_text, *out_word_marks and *out_word_min_log_probs with versailles_win_free. 1 = ok, 0 = failed.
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
);
void versailles_win_parakeet_unload(void* handle);
// Comma-separated ISO language codes reported by Windows ELS language detection for text_utf8, or NULL on failure/empty.
// Release with versailles_win_free.
char* versailles_win_detect_language(const char* text_utf8);

// --- Downloads --------------------------------------------------------------
// Runs a program of Windows' own System32 (curl.exe, tar.exe) in folder_utf8, with no window. It ends with this
// process. NULL when it did not start; release with versailles_win_tool_end, which stops it if it still runs.
void* versailles_win_tool_start(const char* program_utf8, const char* arguments_utf8, const char* folder_utf8);
// The exit code, or -1 when it still runs after wait_ms.
int versailles_win_tool_wait(void* handle, int wait_ms);
void versailles_win_tool_end(void* handle);
// SHA-256 of a file, in lowercase hex. 0 when it cannot be read.
int versailles_win_sha256(const char* path_utf8, char hex[65]);
// SHA-256 of a byte buffer, in lowercase hex. 0 on failure.
int versailles_win_sha256_bytes(const uint8_t* data, size_t size, char hex[65]);

// --- Shell and system sound -------------------------------------------------
// Strings are malloc'd UTF-8 (release with versailles_win_free) or NULL.
// The program a .lnk opens; NULL when it also passes arguments to it.
char* versailles_win_shortcut_target(const char* path_utf8);
// The apps that came in a package, from the Store or not: they have no shortcut to read. One per line, "id<TAB>name<TAB>folder",
// with the name Windows shows and the folder of the package. Takes half a second.
char* versailles_win_store_apps(void);
// Opens or brings forward one of them. The process id of the app, or 0.
uint32_t versailles_win_open_store_app(const char* id_utf8);
// What opens the addresses of a scheme ("https", "mailto"), as the person chose it: its executable or, for an app of the Store, which
// has none that opens by itself, its id ("package!app").
char* versailles_win_default_program(const char* scheme_utf8);
// Process ids with a running stream on any active endpoint (capturing: 1 =
// microphones, 0 = outputs), system sounds left out. audible_only leaves out
// the streams too quiet to be heard. -1 = unknown.
int versailles_win_audio_processes(int capturing, int audible_only, uint32_t* pids, int capacity);
// Device id of the default output; NULL for headphones, muted or none.
char* versailles_win_output_to_lower(void);
// Default capture endpoint metadata (never reads the device display name).
// kind: 0 = other, 1 = built-in, 2 = bluetooth, 3 = usb. Returns 1 when a default microphone exists, 0 otherwise.
int versailles_win_default_microphone_info(
    char* id_utf8,
    int id_capacity,
    int* out_kind,
    int* out_sample_rate,
    int* out_channels,
    int* out_muted
);
// 0...1, or -1 when the device is not connected.
float versailles_win_output_volume(const char* device_id_utf8);
int versailles_win_set_output_volume(const char* device_id_utf8, float level);

// --- Native Win32 Overlay, PointerGuide & Desktop Shell --------------------
// What the agent's own keys and clicks carry (`WindowsInputDriver.agentTag`): an Esc of its own closes no answer.
#define VERSAILLES_WIN_AGENT_TAG 0x5645525341494C4CULL

// action_id:
//   1 = stop requested
//   2 = confirmation approved (payload = request_id)
//   3 = confirmation denied (payload = request_id)
//   4 = hotkey pressed
//   5 = invocation text submitted (payload = user text)
//   6 = invocation voice toggle (payload = "toggle")
//   9 = asked from outside to close: the installer, or the end of the session of Windows
//  12 = invocation cancelled
//  13 = the listening invocation bar is typed into or closed: stop listening
//  14 = the invocation bar opened, whatever for
//  15 = nobody is at the computer any more: locked, asleep or another user
//  16 = something done in the Settings window (payload = "id<TAB>value"; also "window.activated" and "window.closed")
//  17 = chosen from the icon by the clock or its menu (payload = id; versailles_win_tray.h)
//  18 = the pointer on a whole answer (payload = "over", "away" or "scrolled")
//  19 = retry requested from the error pill ("Tentar de novo" / "Try Again")
//  20 = the session was unlocked
//  21 = a second launch: show the app
//  22 = the Windows clock, zone or regional format changed
//  23 = the open microphone was closed by its pill: the window ends, nothing is stopped
//  24 = the field of the invocation bar (payload = "blank", "touched", "left", "written" or "gone"; never what is in it)
//  25 = what is in the field of the bar, for the `@` list (payload = "caret<TAB>text")
//  26 = a key or the pointer on the `@` list (payload = "up", "down", "dismiss", "take", "mark<TAB>row" or "take<TAB>row")
typedef void (*versailles_win_ui_action_callback)(
    int action_id,
    const char* payload_utf8,
    void* context
);

// enable_shell: with the icon by the clock. portuguese: the language of the words the native windows write by themselves.
// Null while the windows of another start are still there: a process has them once.
void* versailles_win_ui_start(int enable_shell, int portuguese, versailles_win_ui_action_callback callback, void* context);
// 0: its thread is still there after wait_ms, as happens on a busy computer. Nothing it uses is gone, and it can be asked again.
int versailles_win_ui_stop(void* handle, uint32_t wait_ms);

// state_code: 0=idle, 1=listening, 2=thinking, 3=acting, 4=awaitingConfirmation, 5=speaking, 6=interrupted, 7=error
// hold_ms: how long its words stay, although the session ends right after; 0 for a state with nothing to be read.
void versailles_win_ui_overlay_show(void* handle, int state_code, const char* title_utf8, const char* detail_utf8, int hold_ms);
// Something short from the app itself, with nothing going on. 0: the place is taken, and nothing was shown.
int versailles_win_ui_overlay_notice(void* handle, const char* title_utf8, const char* text_utf8, int hold_ms);
void versailles_win_ui_overlay_set_audio_level(void* handle, float level);
// style: 0=outline, 1=fill, 2=pulse
void versailles_win_ui_overlay_highlight(void* handle, double x, double y, double width, double height, int style);
void versailles_win_ui_overlay_pointer_intent(void* handle, double x, double y);
// mode: 0=hidden, 1=moving, 2=clicking, 3=typing; settled starts the idle float.
void versailles_win_ui_pointer_update(void* handle, double x, double y, int mode, double angle, int settled);
void versailles_win_ui_overlay_confirm(void* handle, const char* request_id_utf8, const char* summary_utf8, const char* risk_utf8, int timeout_seconds);
// One line under the question on the screen; does nothing without one.
void versailles_win_ui_overlay_confirm_hint(void* handle, const char* hint_utf8);
// Invitation under the question saying how to answer by voice; hint takes precedence, NULL/empty clears it.
void versailles_win_ui_overlay_confirm_invitation(void* handle, const char* invitation_utf8);
// All of the answer so far, written in the pill. Complete, it stays until it was read, Esc or what comes next.
void versailles_win_ui_overlay_answer(void* handle, const char* text_utf8, int is_complete);
// The time to read a whole answer is over.
void versailles_win_ui_overlay_answer_read(void* handle);
// Partial or final words being heard right now while listening (bar or pill). NULL or empty clears them.
void versailles_win_ui_overlay_live_words(void* handle, const char* words_utf8);
// Open-microphone pill (A12): countdown ring, words or explanation, close button.
// face: 0 = ready ("Pode falar" + "Microfone aberto · N s"), 1 = live words, 2 = explanation note.
// remaining_s <= 0 && total_s <= 0 hides it. is_of_the_session: it is the session that listens, and its next state hides it too.
void versailles_win_ui_overlay_microphone(void* handle, int remaining_s, int total_s, int face, const char* text_utf8, int is_of_the_session);
// Shows "Ainda transcrevendo / Esc cancela" (A30): thinking ring, stop button, and Esc cancels.
void versailles_win_ui_overlay_transcribing(void* handle);
void versailles_win_ui_overlay_hide(void* handle);
// The agent's own mouse and lookups by point must reach the app under the pill, never the pill's buttons: call it
// right before each. The pill takes the mouse again 400 ms after the last call. Without a UI it does nothing.
void versailles_win_ui_let_input_through(void);
int versailles_win_ui_is_own_point(void* handle, double x, double y);
// Asked in the mouse hook, for each press of the person's hand and never for one of the agent. 1: it is on the pill or on the microphone
// while the mouse goes through them. They take it, "Parar" too, and the hook must give it to nobody else.
int versailles_win_ui_takes_press(double x, double y, int is_main_button);

// focus_voice: the bar shows the listening itself, unless a request is under way.
void versailles_win_ui_show_invocation(void* handle, int focus_voice);
// Words were heard: the bar leaves and the app behind has the keyboard again when this returns. 0: the person types, the words do not count.
int versailles_win_ui_invocation_give_way(void* handle);
void versailles_win_ui_hide_invocation(void* handle);
void versailles_win_ui_invocation_set_status(void* handle, const char* status_utf8);
// Optional hint under the typing field ("Segure <atalho> para falar"). NULL or empty removes it.
void versailles_win_ui_invocation_set_talk_hint(void* handle, const char* hint_utf8);
// The `@` list under the bar. `tags`: each "@Name" tagged in the field, one per line. `rows`: "name<TAB>path" per line.
void versailles_win_ui_mention_list(void* handle, const char* tags_utf8, const char* rows_utf8, int selected, int open);
// The field after an app was tagged.
void versailles_win_ui_mention_take(void* handle, const char* text_utf8, int caret, const char* tags_utf8);
// The theme of the bar, the pill and the answer: 0 = as Windows, 1 = dark, 2 = light.
void versailles_win_ui_set_theme(void* handle, int theme);
// -1 = follow Windows (SPI_GETHIGHCONTRAST), 0 = off, 1 = on.
void versailles_win_ui_set_high_contrast(void* handle, int mode);
// The Settings window. The description has one line per item, fields apart by a tab (SettingsPage.swift). Opening it again
// brings it to the front. section: the page to show; NULL or empty keeps the one there is. hidden: beyond every screen and
// never active, for tests.
void versailles_win_ui_open_settings(void* handle, const char* description_utf8, const char* section_utf8, int hidden);
// Does nothing while the window is closed. What is being typed stays.
void versailles_win_ui_update_settings(void* handle, const char* description_utf8);
// Closes the Settings / setup window if open.
void versailles_win_ui_close_settings(void* handle);

#ifdef __cplusplus
}
#endif

#endif // VERSAILLES_WIN_NATIVE_H
