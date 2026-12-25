// versailles_win_tray.h - What the app asks of win_tray.cpp.

#ifndef VERSAILLES_WIN_TRAY_H
#define VERSAILLES_WIN_TRAY_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// The app was opened again: the one that runs shows its Settings.
void versailles_win_ui_open_running(void);

// The icon by the clock and its menu, which come with the first call. state_code: which drawing, as in
// versailles_win_ui_overlay_show. tip: what the icon says under the mouse and to a screen reader. menu: one item per line,
// "id<TAB>kind<TAB>title"; an empty line is a divider. kind: empty, "off" for one that only says something, "main" for the
// one that a click on the icon stands for. What is chosen comes as the action 17.
void versailles_win_ui_set_tray(void* handle, int state_code, const char* tip_utf8, const char* menu_utf8);

// The drawing alone, for tests: size * size pixels, 0xAARRGGBB, already weighed by the alpha.
void versailles_win_tray_draw(int state_code, int size, uint32_t rgb, uint32_t* pixels);

#ifdef __cplusplus
}
#endif

#endif // VERSAILLES_WIN_TRAY_H
