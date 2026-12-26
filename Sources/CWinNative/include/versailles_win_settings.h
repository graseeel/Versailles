// versailles_win_settings.h - What the Settings window hears without a new description of its pages.

#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// How loud it is now, from 0 to 100, for the level bar of the page that is open. From any thread, and many times a second:
/// without a window it does nothing.
void versailles_win_settings_level(int32_t percent);

/// 1 when Windows reports an active screen reader (SPI_GETSCREENREADER), 0 otherwise.
int32_t versailles_win_screen_reader_active(void);

/// 1 when the pointer is over the Settings window or the person moved keyboard focus onto one of its buttons.
int32_t versailles_win_settings_held_by_person(void);

/// Shows the native `IFileSaveDialog` and returns a malloc'd UTF-8 file path (release with `versailles_win_free`), or NULL when
/// cancelled or failed.
char* versailles_win_save_file(const char* default_name, const char* filter_name, const char* filter_spec, const char* default_ext);

#ifdef __cplusplus
}
#endif
