// win_keys.h - The shortcut that calls the app from anywhere, and whether somebody is at the computer. Everything here
// runs on the UI thread of win_ui.cpp.
#pragma once

#include <string>

namespace keys {

void start();
void stop();
// The shortcut as the bar shows it.
const std::wstring& name();

} // namespace keys
