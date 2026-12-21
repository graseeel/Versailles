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
// Snapshot JSON: {"truncated":bool,"focused_id":string|null,"elements":[
//   {"id":runtime-id,"name":string,"role":control-type-name,
//    "rect":[x,y,w,h]|null,"enabled":bool,"focusable":bool,"focused":bool,
//    "offscreen":bool,"password":bool,"value":string|null,"depth":int,
//    "parent":index|null,"pid":int,"class_name":string}]}
// Single-element JSON: one element object, or NULL when there is none.

char* versailles_uia_snapshot_for_window(uintptr_t hwnd, int max_elements, int max_depth, int interactive_only);
char* versailles_uia_snapshot_desktop(int max_elements, int max_depth, int interactive_only);
char* versailles_uia_element_from_point(int x, int y);
char* versailles_uia_element_by_runtime_id(const char* runtime_id);

int versailles_uia_perform(const char* runtime_id, const char* action);
int versailles_uia_set_value(const char* runtime_id, const char* value_utf8);
int versailles_uia_set_focus(const char* runtime_id);

void versailles_uia_free(char* text);

#ifdef __cplusplus
}
#endif
