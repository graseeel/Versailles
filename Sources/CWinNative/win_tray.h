// win_tray.h - The icon by the clock and its menu. Everything here runs on the UI thread of win_ui.cpp.
#pragma once

#include <windows.h>

namespace tray {

// Without the icon it still takes what the menu offers (versailles_win_ui_open_running, tests).
void start(bool withIcon);
void stop();
// The mark of the app. It lives until stop.
HICON icon();

} // namespace tray
