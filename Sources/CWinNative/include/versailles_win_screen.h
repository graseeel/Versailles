// versailles_win_screen.h - What Windows says about the screen, where the WinSDK of Swift has no header for it.

#ifndef VERSAILLES_WIN_SCREEN_H
#define VERSAILLES_WIN_SCREEN_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// 1 while the session of this process is locked. A fraction of a millisecond.
int versailles_win_is_locked(void);

// 1 when Windows.Graphics.Capture can run on this machine.
int versailles_win_capture_supported(void);
// One picture of the monitor that contains (left, top). 0 on success: *bgra is malloc'd BGRA, top-down, release with
// versailles_win_free. Any other value: use the older BitBlt path. timeout_ms is how long to wait for the first frame.
int versailles_win_capture_monitor(
    int left,
    int top,
    int timeout_ms,
    uint8_t** bgra,
    int* width,
    int* height
);
// Closes a capture session if one was left open. Idle, this does nothing.
void versailles_win_capture_close(void);

#ifdef __cplusplus
}
#endif

#endif
