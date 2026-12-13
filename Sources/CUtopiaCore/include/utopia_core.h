#ifndef UTOPIA_CORE_H
#define UTOPIA_CORE_H

#include <stddef.h>
#include <stdint.h>

/// Calls a core method with JSON arguments. Returns `{"ok": …}` or
/// `{"err": "…"}`; release the reply with utopia_free_string.
char *utopia_call(const char *method, const char *args_json);
void utopia_free_string(char *ptr);

/// Highlights a document. Returns groups of four values: start and length in
/// UTF-16 units, colour as 0xRRGGBB, and flags (1 bold, 2 italic, 4 underline).
/// Release the reply with utopia_free_u32, passing the same length back.
uint32_t *utopia_highlight(const uint8_t *text, size_t len, const char *path,
                           const char *theme_id, size_t *out_len);
void utopia_free_u32(uint32_t *ptr, size_t len);

/// Sets the function that receives events from helper programs. It is called
/// on background threads; the JSON text is valid only during the call.
void utopia_set_event_handler(void (*handler)(const char *event_json));

#endif
