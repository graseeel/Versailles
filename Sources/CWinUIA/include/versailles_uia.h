#pragma once

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// UI Automation bridge for VersaillesWindows.
//
// Swift cannot import the C++ COM interfaces in UIAutomation.h, so this
// target exposes a plain C ABI: snapshots and single elements come back as
// UTF-8 JSON allocated with malloc (release with versailles_uia_free);
// actions return small integer codes (0 ok, 1 element not found,
// 2 pattern/action unavailable or never sent, 3 failed after sending).
//
// Snapshot JSON: {"truncated":bool,"offscreen_left_out":bool,"focused_id":string|null,"elements":[
//   {"id":runtime-id,"name":string,"role":control-type-name,
//    "rect":[x,y,w,h]|null,"enabled":bool,"focusable":bool,"focused":bool,
//    "offscreen":bool,"password":bool,"value":string|null,"depth":int,
//    "parent":index|null,"pid":int,"class_name":string,
//    "help":string,"label":string?,"description":string?,
//    "selected":bool,"framework":string,
//    "automation_id":string,"web":bool,"dialog":bool,"scrolls":bool,
//    "multiline":bool,"read_only":bool?,"toggle":int?,"range":[value,min,max]?,
//    "actions":[string]}]}
// "web" is the root of a page; its value is the page's address.
// max_in_page: elements read of pages, beside max_elements for the window
// around them; 0 = max_elements covers both.
// Single-element JSON: one element object, or NULL when there is none.
// "id" is the element's runtime id, or "<id of what holds it>/<place in it>" for one that has none.
// "actions" lists canonical action names derived from cached pattern
// availability (AXPress/AXToggle/AXSelect/AXExpand/AXCollapse/AXFocus).

char* versailles_uia_snapshot_for_window(uintptr_t hwnd, int max_elements, int max_in_page, int max_depth, int interactive_only, int include_offscreen);
// `hwnds`: the window, and then what the same program shows over it in windows apart, such as an open menu, the front one first.
// Those are told among what the window holds, before the rest of it; one that is there already is not told twice.
char* versailles_uia_snapshot_for_windows(const uintptr_t* hwnds, int count, int max_elements, int max_in_page, int max_depth,
                                          int interactive_only, int include_offscreen, int options);
// For `options`. Of a page, only what is pressed, dragged or written in, asked for all at once.
#define VERSAILLES_UIA_CONTROLS_ONLY 1
// No step will point at what is read: it takes the place of nothing that one may.
#define VERSAILLES_UIA_ONLY_LOOKED_AT 2
// The reading ends at the first page it meets, and is told as cut short.
#define VERSAILLES_UIA_STOP_AT_PAGE 4
// An element and what shows inside it.
char* versailles_uia_snapshot_of_element(const char* runtime_id, int max_elements, int max_depth);
char* versailles_uia_snapshot_desktop(int max_elements, int max_in_page, int max_depth, int interactive_only, int include_offscreen);
char* versailles_uia_element_from_point(int x, int y);
char* versailles_uia_element_by_runtime_id(const char* runtime_id);
char* versailles_uia_focused_element(void);
// The page shown in a window, as single-element JSON, or NULL.
char* versailles_uia_page_address(uintptr_t hwnd);
// Where the password fields of a window are, wherever in it: x, y, width and height each. How many were written,
// or -1 when they could not be checked (no answer, a page still to come, a failed read, an unusable position): the
// caller covers the whole window then. Zero is a complete read that found none.
int versailles_uia_password_rects(uintptr_t hwnd, double* rects, int capacity);
// For tests: as if no program had been asked for its page. `patience_ms`: how long until one with none is taken to have none,
// 0 for the usual.
void versailles_uia_forget_pages(unsigned int patience_ms);
// The window an element is in, or 0.
uintptr_t versailles_uia_window_of(const char* runtime_id);
int versailles_uia_same_window(const char* one_runtime_id, const char* other_runtime_id);
int versailles_uia_is_descendant_of(const char* ancestor_runtime_id, const char* descendant_runtime_id);

// What an element of the last reading says of itself, to ask again and again: NULL when it is not known any more. Every one that is
// held is let go. {"gone":bool,"name":string?,"selected":bool?,"state":number?,"address":string?,"loaded":bool?}; NULL when it
// does not answer. "state" is the one of a switch or of a bar, "address" and "loaded" the ones of a page: never the text of a field.
void* versailles_uia_hold(const char* runtime_id);
char* versailles_uia_signs(void* held);
void versailles_uia_let_go(void* held);

// Everything in some windows, seen or not, read in parts: each call goes on from where the last one stopped, for up to that long and
// that many. "parent" counts from the first part. "truncated" while there is more, and to the end when something did not answer.
void* versailles_uia_sweep_start(const uintptr_t* hwnds, int count);
char* versailles_uia_sweep_next(void* sweep, int max_elements, int milliseconds);
void versailles_uia_sweep_end(void* sweep);

// Asked of an element that was read, right before a step: NULL when it is not known any more, and when a part of the answer is missing.
// Where a link goes, as it is, not JSON.
char* versailles_uia_link_address(const char* runtime_id);
// What a text holds and what is selected in it: {"text":string,"selected":string,"start":int,"end":int}, in UTF-16 units of "text",
// with the ends of lines as the program has them. NULL for a password.
char* versailles_uia_writing(const char* runtime_id);
// Selects from `start` to `end` in it. 0 the program took it, which may show only a moment later; 1 not known; 2 it cannot; 3 it failed.
int versailles_uia_select_text(const char* runtime_id, int start, int end);
// What is selected in a list, the ones out of sight too: {"count":int,"first":runtime-id|null}.
char* versailles_uia_selected_items(const char* runtime_id);
// These three as the JSON of a reading. Every field someone writes in, of the page that holds the element or else of its window, in
// sight or not, with the pages inside it among them; NULL when there are more than `most`.
char* versailles_uia_text_fields(const char* runtime_id, int most);
// The element first and then what holds it, up to its window.
char* versailles_uia_holders(const char* runtime_id);
// What is right inside it, in sight or not.
char* versailles_uia_inside(const char* runtime_id);

// What changes in a program. kind: 0=treeChanged, 1=focusChanged, 2=valueChanged, 3=windowCreated and 4=windowClosed (only windows
// someone works in: a menu or a hint is 0), 5=applicationActivated, 6=applicationDeactivated. Several of the kinds 0 to 2 that come
// together are told once. runtime_id is always NULL. pid is the program, or target_pid when Windows does not say.
typedef void (*versailles_uia_event_callback)(
    int kind,
    int32_t pid,
    const char* runtime_id,
    void* context
);
void* versailles_uia_events_start(int32_t target_pid, versailles_uia_event_callback callback, void* context);
// How many milliseconds it took until everything that is to be heard was; -1 while it is not: what UI Automation tells takes a
// moment more.
int versailles_uia_events_ready(void* handle);
// The callback is never called after this returns.
void versailles_uia_events_stop(void* handle);

int versailles_uia_perform(const char* runtime_id, const char* action);
int versailles_uia_set_value(const char* runtime_id, const char* value_utf8);
int versailles_uia_set_focus(const char* runtime_id);
// Tells the screen reader what changed in one of our windows, without moving focus.
// 1 = sent, 0 = no window, no provider or no screen reader active.
int versailles_uia_notify(uintptr_t hwnd, const char* text_utf8);

void versailles_uia_free(char* text);

#ifdef __cplusplus
}
#endif
