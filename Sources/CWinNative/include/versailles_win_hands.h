// versailles_win_hands.h - What acting on the computer needs to ask of Windows through C++: which modifier keys are under the
// person's fingers, and which application a window or a shortcut belongs to.
//
// Strings are malloc'd UTF-8 (release with versailles_win_free) or NULL.

#ifndef VERSAILLES_WIN_HANDS_H
#define VERSAILLES_WIN_HANDS_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// The modifier keys the keyboard itself says are down, whatever programs sent since. Bit 0: left Shift, 1: right Shift,
// 2: left Ctrl, 3: right Ctrl, 4: left Alt, 5: right Alt, 6: left Windows, 7: right Windows. -1 when no hook of
// versailles_win_hooks_start is on to know it.
int versailles_win_hooks_held_modifiers(void);

// The name the taskbar groups a window by (its AppUserModelID): its own, or the one of the package its program came in.
// NULL for a window that has none, as those of most programs.
char* versailles_win_window_app_id(void* window);
// The same name, as a shortcut of the Start menu gives it.
char* versailles_win_shortcut_app_id(const char* path_utf8);
// 1 when the window is in another virtual desktop, where it is as hidden as one of an app that sleeps.
int versailles_win_window_is_in_another_desktop(void* window);

// 1 when what is chosen in this window of the Explorer, or the folder it shows when nothing is, has no Recycle Bin to go to, and
// when that window could not be read. 0 when it has, and in a window that is none of the Explorer.
int versailles_win_explorer_has_no_bin(void* window);
// The same of one file or folder: a USB stick, a folder of the network, a disk told to keep nothing, and what is on no disk (a phone, a .zip).
int versailles_win_path_has_no_bin(const char* path_utf8);
// The classic menu bar of a window, as UTF-8 JSON (release with versailles_win_free), or NULL when it has none.
// Each top menu has its direct items: title, enabled, command id, and the Ctrl+letter of its accelerator, if any.
// update_ms: how long the program may take to say which items are grey now; 0 reads them as they were left.
char* versailles_win_menu_bar(void* window, uint32_t update_ms);
// Posts WM_COMMAND with this item id to the window. 0 sent, 1 no window, 2 not sent.
int versailles_win_press_menu_command(void* window, uint32_t command);

#ifdef __cplusplus
}
#endif

#endif // VERSAILLES_WIN_HANDS_H
