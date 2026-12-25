// versailles_win_keys.h - The shortcut that calls the app, from its keys going down until they come up.
//
// It has a thread and a window of its own. While the shortcut is held, Windows shows that thread every key of the computer and
// waits for its answer: nothing that draws or waits belongs there. With no key down it sleeps, and hears no key at all.

#ifndef VERSAILLES_WIN_KEYS_H
#define VERSAILLES_WIN_KEYS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum {
    VERSAILLES_WIN_KEYS_SHORTCUT = 0, // the shortcut went down: `key` is its own, `detail` its MOD_*
    VERSAILLES_WIN_KEYS_DOWN = 1,     // a key went down, or repeats: `detail` is what its sender marked it with (dwExtraInfo)
    VERSAILLES_WIN_KEYS_UP = 2,       // a key came up
    VERSAILLES_WIN_KEYS_LOOK = 3      // time to see whether the shortcut is still down: Windows may stop showing the keys without a word
};

// key: VK_*, with left and right apart. at: when, on the clock of versailles_win_host_time.
// Returns 0 to hear nothing more until the shortcut goes down again, 1 to go on, and 2 to go on and keep this key from every
// program.
typedef int (*versailles_win_keys_callback)(int event, unsigned int key, uintptr_t detail, uint64_t at, void* context);

// The keys that open the bar (MOD_*, VK_*), and the name the bar shows. 0 when another program has them: the ones before stay.
int versailles_win_ui_set_hotkey(void* handle, unsigned int modifiers, unsigned int vk, const char* name_utf8,
                                versailles_win_keys_callback callback, void* context);

#ifdef __cplusplus
}
#endif

#endif // VERSAILLES_WIN_KEYS_H
