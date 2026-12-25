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
    VERSAILLES_WIN_KEYS_LOOK = 3,     // time to see whether the shortcut is still down: Windows may stop showing the keys without a word
    VERSAILLES_WIN_KEYS_MODIFIER = 4  // a modifier changed: `key` is its left/right VK_*
};
// With a modifier chord, `detail` of the last two: in the first byte the physical modifiers this thread was told are down, wrong
// once Windows stops telling, and in the second the ones of them that the agent let go to act.

// key: VK_*, with left and right apart. at: when, on the clock of versailles_win_host_time.
// Returns 0 to hear nothing more until the shortcut goes down again, 1 to go on, and 2 to go on and keep this key from every
// program.
typedef int (*versailles_win_keys_callback)(int event, unsigned int key, uintptr_t detail, uint64_t at, void* context);
// Called on the keys thread only after Windows accepted the new shortcut. The listener changes here, never before an answer.
typedef void (*versailles_win_shortcut_accepted_callback)(void* context);

// The keys that open the bar (MOD_*, VK_*), and the name the bar shows. 0 when another program has them: the ones before stay.
int versailles_win_ui_set_hotkey(void* handle, unsigned int modifiers, unsigned int vk, const char* name_utf8,
                                versailles_win_keys_callback callback, void* context,
                                versailles_win_shortcut_accepted_callback accepted, void* accepted_context);
// A chord made only of physical modifier keys (the WindowsModifierFlags mask), with no RegisterHotKey.
// The hook that discovers the press stays on only in this mode; the timer and the other-key watch start when it is armed.
int versailles_win_ui_set_modifier_chord(void* handle, unsigned int physical_modifiers, const char* name_utf8,
                                         versailles_win_keys_callback callback, void* context,
                                         versailles_win_shortcut_accepted_callback accepted, void* accepted_context);

// Session presence signals delivered by the hidden keys window (lock, unlock, sleep, wake, display, user switch).
enum {
    VERSAILLES_WIN_PRESENCE_LOCKED = 0,
    VERSAILLES_WIN_PRESENCE_UNLOCKED = 1,
    VERSAILLES_WIN_PRESENCE_WILL_SLEEP = 2,
    VERSAILLES_WIN_PRESENCE_DID_WAKE = 3,
    VERSAILLES_WIN_PRESENCE_DISPLAY_OFF = 4,
    VERSAILLES_WIN_PRESENCE_DISPLAY_ON = 5,
    VERSAILLES_WIN_PRESENCE_SESSION_RESIGNED = 6,
    VERSAILLES_WIN_PRESENCE_SESSION_ACTIVATED = 7
};

typedef void (*versailles_win_presence_callback)(int signal, void* context);
void versailles_win_keys_set_presence_callback(versailles_win_presence_callback callback, void* context);
// Queries the current session state: locked (0/1) and active on screen (0/1). Returns 1 when read.
int versailles_win_session_facts(int* out_locked, int* out_on_screen);
// Last reported laptop lid state: 1 = closed, 0 = open, -1 = unknown (no lid or not yet reported).
int versailles_win_lid_closed(void);

#ifdef __cplusplus
}
#endif

#endif // VERSAILLES_WIN_KEYS_H
