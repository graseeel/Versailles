// versailles_win_time.h - The clock and the hour format of this Windows user.

#ifndef VERSAILLES_WIN_TIME_H
#define VERSAILLES_WIN_TIME_H

#ifdef __cplusplus
extern "C" {
#endif

// The IANA zone of the dynamic Windows time zone, converted by the ICU that Foundation uses.
// Strings are malloc'd UTF-8 (release with versailles_win_free) or NULL when Windows or the mapping has none.
char* versailles_win_time_zone_identifier(void);
// The short-time pattern chosen in Windows, as ICU/Foundation writes it ("HH:mm", "h:mm a", …), or NULL.
char* versailles_win_short_time_format(void);
// Applies the current Windows zone to the C runtime and Foundation. Safe to call again after a settings change.
void versailles_win_adopt_time_zone(void);

#ifdef __cplusplus
}
#endif

#endif // VERSAILLES_WIN_TIME_H
