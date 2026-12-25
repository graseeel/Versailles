// win_settings.h - The Settings window. Everything here runs on the UI thread of win_ui.cpp.
#pragma once

#include <windows.h>

#include <functional>
#include <string>

namespace settings {

// Hears "id<TAB>value" of each thing the person does.
using Changed = std::function<void(const std::string&)>;

// Opens the window, or brings the open one to the front with what was typed in it. `section`: the page to show; empty
// keeps the one there is. `hidden`: beyond every screen and never active, for tests.
void open(const std::string& description, const std::string& section, bool hidden, HICON icon, Changed changed);
// Does nothing while the window is closed.
void update(const std::string& description);
void close();
// True when the message was the window's own keyboard navigation and is done.
bool dialogMessage(MSG* message);
// The shortcut in force was pressed. True while another is being recorded: it is an answer, not a call.
bool tookHotkey(UINT modifiers, UINT key);

} // namespace settings
