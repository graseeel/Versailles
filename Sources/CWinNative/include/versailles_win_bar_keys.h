// versailles_win_bar_keys.h - Keyboard navigation for the invocation bar.
// Kept apart from win_ui.cpp so the overlay's drawing and confirmation rules stay independent.

#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Installs Tab and Shift+Tab navigation on the bar and its children.
// Other keys, including Enter, Space and Escape, keep their existing procedures.
// Safe to call again after the bar is recreated; returns 1 when the bar was found.
int32_t versailles_win_bar_keys_install(uintptr_t invocation_hwnd);

#ifdef __cplusplus
}
#endif
