// win_ui.h - What the other native files may ask of win_ui.cpp, which owns the UI thread. All of it runs on that thread,
// except post.
#pragma once

#include <windows.h>

#include <functional>

namespace ui {

// Runs the command on the UI thread of the handle versailles_win_ui_start gave. From any thread.
void post(void* handle, std::function<void()> command);
// Tells the app what the person did: the action_id and payload of versailles_win_ui_action_callback.
void fire(int actionId, const char* payload = "");
// The words the native files write by themselves, in the language of the person.
const wchar_t* say(const wchar_t* portuguese, const wchar_t* english);
// A window nobody sees, to receive messages.
HWND hiddenWindow(const wchar_t* className, WNDPROC procedure);
// Shows a window of this process in front and with the keyboard, retrying when Windows initially keeps it behind.
void activate(HWND window);

// The bar where the person speaks or types.
void showBar();
// As Esc does. False when it was not there.
bool closeBar();
void redrawBar();

} // namespace ui
