// versailles_win_speech.h - Natural speech synthesis via Windows.Media.SpeechSynthesis (WinRT).
//
// All functions are extern "C" and safe to call from Swift via the
// CWinNative Clang target. No C++ exception leaves this boundary.
// Buffers returned to the caller are malloc'd and must be released with
// versailles_win_free.

#ifndef VERSAILLES_WIN_SPEECH_H
#define VERSAILLES_WIN_SPEECH_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Return codes for versailles_win_tts_synthesize:
//   0 = ok
//   1 = invalid arguments
//   2 = no installed voice matches the requested voice or locale
//   3 = cancelled through cancel_handle
//   4 = WinRT / synthesis / decoding failure
enum {
    VERSAILLES_WIN_TTS_OK = 0,
    VERSAILLES_WIN_TTS_INVALID = 1,
    VERSAILLES_WIN_TTS_NO_VOICE = 2,
    VERSAILLES_WIN_TTS_CANCELLED = 3,
    VERSAILLES_WIN_TTS_ERROR = 4
};

// Cooperative cancellation token shared across one synthesis call.
// versailles_win_tts_cancel_signal may be called concurrently from another thread.
// Destroy only after every versailles_win_tts_synthesize call using the handle has returned.
void* versailles_win_tts_cancel_create(void);
void versailles_win_tts_cancel_signal(void* cancel_handle);
void versailles_win_tts_cancel_destroy(void* cancel_handle);

// Synthesizes text_utf8 into mono int16 PCM using Windows.Media.SpeechSynthesis.
// Voice selection order:
//   1. Exact case-insensitive DisplayName or Id match for voice_utf8 (when non-empty).
//   2. Exact normalized BCP-47 Language match for locale_utf8 (e.g. "pt-BR").
//   3. Same primary language prefix match for locale_utf8 (e.g. "pt-BR" -> "pt-PT").
//   4. Otherwise returns VERSAILLES_WIN_TTS_NO_VOICE without falling back to another language.
// On success (0), sets *out_samples (malloc'd, release with versailles_win_free),
// *out_sample_count, *out_sample_rate, and *out_channels (1).
int versailles_win_tts_synthesize(
    const char* text_utf8,
    const char* voice_utf8,
    const char* locale_utf8,
    void* cancel_handle,
    int16_t** out_samples,
    size_t* out_sample_count,
    int* out_sample_rate,
    int* out_channels
);

// Installed WinRT voices, one per line as "language<TAB>displayName<TAB>id".
// Returns malloc'd UTF-8 (release with versailles_win_free), or NULL on error.
char* versailles_win_tts_list_voices(void);

// Live completion events shared by synthesis waits and their WinRT callbacks.
// Used by tests to prove that cancelled operations release every resource.
uint32_t versailles_win_tts_live_async_events(void);

// Test gates, inert unless explicitly armed. They let a test hold a completion
// callback or an audio read while the waiting synthesis is cancelled.
// phase: 1 = completion callback, 2 = audio read. 0 disarms and releases both.
// arm before the synthesis starts, or it may go through the gate first. Returns 0 when it cannot.
// held returns after the armed phase was entered, or 0 on timeout. It keeps its thread meanwhile.
int versailles_win_tts_test_arm(int phase);
int versailles_win_tts_test_held(uint32_t timeout_ms);
void versailles_win_tts_test_release(void);

#ifdef __cplusplus
}
#endif

#endif // VERSAILLES_WIN_SPEECH_H
