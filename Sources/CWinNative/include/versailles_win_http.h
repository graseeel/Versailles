#ifndef VERSAILLES_WIN_HTTP_H
#define VERSAILLES_WIN_HTTP_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

enum { VHTTP_SECURE = 1, VHTTP_COMPRESSED = 2 }; // The options of versailles_http_open.
enum { VHTTP_SENT = 1, VHTTP_HEADERS, VHTTP_AVAILABLE, VHTTP_READ, VHTTP_ERROR, VHTTP_CLOSED };
// Bytes are valid only in this callback. The last event, CLOSED, releases the context and upload buffer.
typedef void (*versailles_http_callback)(void *context, int event, const void *bytes, uint32_t count_or_error);

// Direct: without the proxy of the system, for a server on this computer.
void *versailles_http_session(int direct);
void versailles_http_end_session(void *session);
void *versailles_http_open(void *session, const uint16_t *host, uint16_t port, int options,
                           const uint16_t *method, const uint16_t *path, int timeout_ms, int send_timeout_ms,
                           versailles_http_callback callback, void *context);
// Zero on successful submission, otherwise the Windows error code.
uint32_t versailles_http_send(void *request, const uint16_t *headers, const void *body, uint32_t size);
uint32_t versailles_http_receive(void *request);
uint32_t versailles_http_available(void *request);
uint32_t versailles_http_read(void *request, uint32_t available);
int versailles_http_headers(void *request, uint16_t *headers, uint32_t capacity);
void versailles_http_close(void *request);

#ifdef __cplusplus
}
#endif
#endif
