// WinHTTP calls are serialized by the Swift owner. A callback can be synchronous, even inside CloseHandle.
#include "versailles_win_http.h"
#include <windows.h>
#include <winhttp.h>
#include <new>

namespace {
struct Request {
    HINTERNET connection, handle;
    versailles_http_callback callback;
    void *context;
    unsigned char buffer[32768];
};

void CALLBACK notify(HINTERNET, DWORD_PTR value, DWORD status, void *info, DWORD length) {
    auto *r = reinterpret_cast<Request *>(value);
    if (!r) return;
    switch (status) {
        case WINHTTP_CALLBACK_STATUS_SENDREQUEST_COMPLETE:
            r->callback(r->context, VHTTP_SENT, nullptr, 0);
            break;
        case WINHTTP_CALLBACK_STATUS_HEADERS_AVAILABLE:
            r->callback(r->context, VHTTP_HEADERS, nullptr, 0);
            break;
        case WINHTTP_CALLBACK_STATUS_DATA_AVAILABLE:
            r->callback(r->context, VHTTP_AVAILABLE, nullptr, *static_cast<DWORD *>(info));
            break;
        case WINHTTP_CALLBACK_STATUS_READ_COMPLETE:
            r->callback(r->context, VHTTP_READ, info, length);
            break;
        case WINHTTP_CALLBACK_STATUS_REQUEST_ERROR:
            r->callback(r->context, VHTTP_ERROR, nullptr, static_cast<WINHTTP_ASYNC_RESULT *>(info)->dwError);
            break;
        case WINHTTP_CALLBACK_STATUS_HANDLE_CLOSING:
            r->callback(r->context, VHTTP_CLOSED, nullptr, 0);
            delete r;
            break;
    }
}

LPCWSTR wide(const uint16_t *text) { return reinterpret_cast<LPCWSTR>(text); }

bool tune(HINTERNET handle, int options, DWORD timeout) {
    // Left alone, a model that takes over 90 seconds to begin its answer is cut off whatever the timeout says.
    if (!WinHttpSetOption(handle, WINHTTP_OPTION_RECEIVE_RESPONSE_TIMEOUT, &timeout, sizeof(timeout))) return false;
    if (options & VHTTP_COMPRESSED) {
        DWORD formats = WINHTTP_DECOMPRESSION_FLAG_GZIP | WINHTTP_DECOMPRESSION_FLAG_DEFLATE;
        WinHttpSetOption(handle, WINHTTP_OPTION_DECOMPRESSION, &formats, sizeof(formats));
    }
    return true;
}
}

void *versailles_http_session(int direct) {
    // An automatic session refuses to have the proxy taken from one of its requests, so a direct one is apart.
    auto session = WinHttpOpen(L"Versailles", direct ? WINHTTP_ACCESS_TYPE_NO_PROXY : WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                               nullptr, nullptr, WINHTTP_FLAG_ASYNC);
    if (!session) return nullptr;
    // Windows 10 does not know all of these. Without one of them requests still go, so a refusal is not a failure.
    DWORD http2 = WINHTTP_PROTOCOL_FLAG_HTTP2;
    WinHttpSetOption(session, WINHTTP_OPTION_ENABLE_HTTP_PROTOCOL, &http2, sizeof(http2));
    WinHttpSetOption(session, WINHTTP_OPTION_DISABLE_GLOBAL_POOLING, nullptr, 0);
    // "localhost" is ::1 first. A local model usually listens on 127.0.0.1 only and would cost two seconds.
    BOOL both = TRUE;
    WinHttpSetOption(session, WINHTTP_OPTION_IPV6_FAST_FALLBACK, &both, sizeof(both));
    return session;
}

void versailles_http_end_session(void *session) { WinHttpCloseHandle(session); }

void *versailles_http_open(void *session, const uint16_t *host, uint16_t port, int options,
                           const uint16_t *method, const uint16_t *path, int timeout, int send_timeout,
                           versailles_http_callback callback, void *context) {
    auto connection = WinHttpConnect(session, wide(host), port, 0);
    if (!connection) return nullptr;
    // The path and query are already percent-encoded. Redirects are decided in Swift before another send.
    DWORD flags = WINHTTP_FLAG_ESCAPE_DISABLE | (options & VHTTP_SECURE ? WINHTTP_FLAG_SECURE : 0);
    auto handle = WinHttpOpenRequest(connection, wide(method), wide(path), nullptr, nullptr, nullptr, flags);
    auto *r = new (std::nothrow) Request{connection, handle, callback, context, {}};
    DWORD off = WINHTTP_DISABLE_REDIRECTS | WINHTTP_DISABLE_COOKIES | WINHTTP_DISABLE_AUTHENTICATION;
    constexpr DWORD events = WINHTTP_CALLBACK_FLAG_ALL_COMPLETIONS | WINHTTP_CALLBACK_FLAG_HANDLES;
    // Install the context last. From here on only HANDLE_CLOSING may free the request.
    if (r && handle && WinHttpSetTimeouts(handle, timeout, timeout, send_timeout, timeout) &&
        WinHttpSetOption(handle, WINHTTP_OPTION_DISABLE_FEATURE, &off, sizeof(off)) &&
        tune(handle, options, timeout) &&
        WinHttpSetStatusCallback(handle, notify, events, 0) != WINHTTP_INVALID_STATUS_CALLBACK &&
        WinHttpSetOption(handle, WINHTTP_OPTION_CONTEXT_VALUE, &r, sizeof(r))) return r;
    if (handle) WinHttpCloseHandle(handle);
    WinHttpCloseHandle(connection);
    delete r;
    return nullptr;
}

uint32_t versailles_http_send(void *request, const uint16_t *headers, const void *body, uint32_t size) {
    auto *r = static_cast<Request *>(request);
    return WinHttpSendRequest(r->handle, wide(headers), static_cast<DWORD>(-1), const_cast<void *>(body),
                              size, size, reinterpret_cast<DWORD_PTR>(r)) ? 0 : GetLastError();
}

uint32_t versailles_http_receive(void *request) {
    return WinHttpReceiveResponse(static_cast<Request *>(request)->handle, nullptr) ? 0 : GetLastError();
}

int versailles_http_headers(void *request, uint16_t *headers, uint32_t capacity) {
    auto handle = static_cast<Request *>(request)->handle;
    DWORD status = 0, size = sizeof(status), bytes = capacity * sizeof(uint16_t);
    if (!WinHttpQueryHeaders(handle, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, nullptr,
                             &status, &size, nullptr) ||
        !WinHttpQueryHeaders(handle, WINHTTP_QUERY_RAW_HEADERS_CRLF, nullptr, headers, &bytes, nullptr)) return 0;
    return static_cast<int>(status);
}

uint32_t versailles_http_available(void *request) {
    return WinHttpQueryDataAvailable(static_cast<Request *>(request)->handle, nullptr) ? 0 : GetLastError();
}

uint32_t versailles_http_read(void *request, uint32_t available) {
    auto *r = static_cast<Request *>(request);
    // Asking for a full buffer can hold the first SSE event until the next 32 KiB arrive.
    // Confirm EOF with a read even when the availability notification reports zero.
    DWORD count = available && available < sizeof(r->buffer) ? available : sizeof(r->buffer);
    return WinHttpReadData(r->handle, r->buffer, count, nullptr) ? 0 : GetLastError();
}

void versailles_http_close(void *request) {
    auto *r = static_cast<Request *>(request);
    auto connection = r->connection;
    WinHttpCloseHandle(r->handle);
    WinHttpCloseHandle(connection);
}
