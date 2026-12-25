// versailles_win_screen.h - What Windows says about the screen, where the WinSDK of Swift has no header for it.

#ifndef VERSAILLES_WIN_SCREEN_H
#define VERSAILLES_WIN_SCREEN_H

#ifdef __cplusplus
extern "C" {
#endif

// 1 while the session of this process is locked. A fraction of a millisecond.
int versailles_win_is_locked(void);

#ifdef __cplusplus
}
#endif

#endif
