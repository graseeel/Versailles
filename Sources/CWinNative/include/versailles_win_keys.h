// versailles_win_keys.h - What the app asks of win_keys.cpp.

#ifndef VERSAILLES_WIN_KEYS_H
#define VERSAILLES_WIN_KEYS_H

#ifdef __cplusplus
extern "C" {
#endif

// The keys that open the bar (MOD_*, VK_*), and the name the bar shows. 0 when another program has them: the ones before stay.
int versailles_win_ui_set_hotkey(void* handle, unsigned int modifiers, unsigned int vk, const char* name_utf8);

#ifdef __cplusplus
}
#endif

#endif // VERSAILLES_WIN_KEYS_H
