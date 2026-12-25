// What this computer plays, by WASAPI loopback, and the output it comes out of.
// Included by versailles_win_native.h. New native files each have their own header.

#ifndef VERSAILLES_WIN_LOOPBACK_H
#define VERSAILLES_WIN_LOOPBACK_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// 1 when Windows has an output to listen to.
int versailles_win_has_output(void);

// first_at: the moment of the first sample, on the clock of versailles_win_host_time.
typedef void (*versailles_win_loopback_callback)(
    const float* left,
    const float* right,
    size_t frames,
    uint64_t first_at,
    void* context
);
typedef void (*versailles_win_loopback_error_callback)(int32_t error_code, const char* message, void* context);

// 16 kHz stereo of the default output, the mix of every program, this one included. NULL when it did not start.
void* versailles_win_loopback_start(
    versailles_win_loopback_callback on_audio,
    versailles_win_loopback_error_callback on_error,
    void* context
);
void versailles_win_loopback_stop(void* handle);

// The default output, as far as the microphone is concerned. 0 when there is none.
typedef struct {
    uint32_t device;
    uint32_t input;
    int headphones;
    // 0...1, or below 0 when the device does not say.
    float gain;
    int muted;
    int running;
    int may_be_late;
} versailles_win_output;

int versailles_win_output_current(versailles_win_output* out);

#ifdef __cplusplus
}
#endif

#endif
