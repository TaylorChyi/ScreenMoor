// ScreenMoor's bounded UiTest extension. The ABI declarations mirror the public C API.
#define _POSIX_C_SOURCE 200809L
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

typedef int32_t RetCode;
typedef struct { const char *data; size_t size; } Text;
typedef struct { uint8_t *data; size_t capacity; size_t *size; } ReceiveBuffer;
typedef void (*DataCallback)(Text);
typedef struct {
    RetCode (*callThroughMessage)(Text, ReceiveBuffer, bool *);
    RetCode (*setCallbackMessageHandler)(DataCallback);
    RetCode (*atomicTouch)(int32_t, int32_t, int32_t);
    RetCode (*startCapture)(Text, DataCallback, Text);
    RetCode (*stopCapture)(Text);
    RetCode (*atomicMouseAction)(int32_t, int32_t, int32_t, int32_t);
} LowLevelFunctions;
typedef struct {
    RetCode (*getUiTestVersion)(ReceiveBuffer);
    RetCode (*printLog)(int32_t, Text, Text, va_list);
    RetCode (*getAndClearLastError)(int32_t *, ReceiveBuffer);
    RetCode (*initLowLevelFunctions)(LowLevelFunctions *);
} UiTestPort;

#define MAX_JPEG (8u * 1024u * 1024u)
#define FRAME_TIMEOUT_MS 1500u
static const Text capture_name = {"copyScreen", 10};
static LowLevelFunctions g_api;
static pthread_mutex_t g_send_mutex = PTHREAD_MUTEX_INITIALIZER;
static int g_fd = -1;
static uint16_t g_port;
static unsigned g_scale;
static char g_token[33];
static atomic_bool g_ready;
static atomic_bool g_stopping;
static bool g_touch_down;
static int32_t g_touch_x, g_touch_y;
static char g_driver[128];

static uint64_t now_ms(void)
{
    struct timespec ts;
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) return 0;
    return (uint64_t)ts.tv_sec * 1000u + (uint64_t)ts.tv_nsec / 1000000u;
}

static bool ping_expired(uint64_t now, uint64_t last_ping)
{
    return now >= last_ping && now - last_ping >= 6000u;
}

static bool wait_fd(int fd, short events, uint64_t deadline)
{
    for (;;) {
        uint64_t now = now_ms();
        if (now >= deadline) return false;
        int timeout = (int)(deadline - now);
        struct pollfd pfd = {fd, events, 0};
        int result = poll(&pfd, 1, timeout);
        if (result > 0) return (pfd.revents & events) != 0;
        if (result == 0) return false;
        if (errno != EINTR) return false;
    }
}

static bool send_all(int fd, const uint8_t *data, size_t length, uint64_t deadline)
{
    size_t offset = 0;
    while (offset < length) {
        if (!wait_fd(fd, POLLOUT, deadline)) return false;
#ifdef MSG_NOSIGNAL
        ssize_t sent = send(fd, data + offset, length - offset, MSG_NOSIGNAL);
#else
        ssize_t sent = send(fd, data + offset, length - offset, 0);
#endif
        if (sent > 0) { offset += (size_t)sent; continue; }
        if (sent < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) continue;
        return false;
    }
    return true;
}

static bool recv_all(int fd, uint8_t *data, size_t length, uint64_t deadline)
{
    size_t offset = 0;
    while (offset < length) {
        if (!wait_fd(fd, POLLIN, deadline)) return false;
        ssize_t count = recv(fd, data + offset, length - offset, 0);
        if (count > 0) { offset += (size_t)count; continue; }
        if (count < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) continue;
        return false;
    }
    return true;
}

static bool send_record(uint8_t kind, const uint8_t *payload, size_t length)
{
    if (length > MAX_JPEG) return false;
    uint8_t header[5] = {kind, (uint8_t)(length >> 24), (uint8_t)(length >> 16),
                         (uint8_t)(length >> 8), (uint8_t)length};
    pthread_mutex_lock(&g_send_mutex);
    bool ok = !atomic_load(&g_stopping) && g_fd >= 0;
    if (ok) {
        uint64_t deadline = now_ms() + FRAME_TIMEOUT_MS;
        ok = send_all(g_fd, header, sizeof(header), deadline) &&
             (length == 0 || send_all(g_fd, payload, length, deadline));
        if (!ok) { atomic_store(&g_stopping, true); shutdown(g_fd, SHUT_RDWR); }
    }
    pthread_mutex_unlock(&g_send_mutex);
    return ok;
}

static void on_jpeg(Text bytes)
{
    if (!atomic_load(&g_ready) || !bytes.data || bytes.size < 4 || bytes.size > MAX_JPEG) return;
    const uint8_t *p = (const uint8_t *)bytes.data;
    if (p[0] != 0xff || p[1] != 0xd8 || p[bytes.size - 2] != 0xff ||
        p[bytes.size - 1] != 0xd9) return;
    (void)send_record(1, p, bytes.size);
}

static bool parse_uint(const char *text, unsigned min, unsigned max, unsigned *value)
{
    if (!text || !*text) return false;
    unsigned n = 0;
    for (const unsigned char *p = (const unsigned char *)text; *p; ++p) {
        if (*p < '0' || *p > '9') return false;
        if (n > max / 10u) return false;
        n = n * 10u + (*p - '0');
        if (n > max) return false;
    }
    if (n < min) return false;
    *value = n;
    return true;
}

static bool valid_token(const char *token)
{
    if (!token || strlen(token) != 32u) return false;
    for (size_t i = 0; i < 32u; ++i)
        if (!((token[i] >= '0' && token[i] <= '9') ||
              (token[i] >= 'a' && token[i] <= 'f'))) return false;
    return true;
}

__attribute__((visibility("default"))) RetCode UiTestExtension_OnInit(
    UiTestPort port, size_t argc, char **argv)
{
    unsigned parsed_port, parsed_scale;
    if (argc != 3 || !argv || !parse_uint(argv[0], 1, 65535, &parsed_port) ||
        !valid_token(argv[1]) || !parse_uint(argv[2], 100, 999, &parsed_scale) ||
        !port.initLowLevelFunctions) return -1;
    memset(&g_api, 0, sizeof(g_api));
    // Public UiTest ABI: this first slot carries the caller's table byte length.
    g_api.callThroughMessage = (RetCode (*)(Text, ReceiveBuffer, bool *))(uintptr_t)sizeof(g_api);
    if (port.initLowLevelFunctions(&g_api) != 0 || !g_api.callThroughMessage ||
        !g_api.atomicTouch || !g_api.startCapture || !g_api.stopCapture) return -1;
    g_port = (uint16_t)parsed_port;
    g_scale = parsed_scale;
    memcpy(g_token, argv[1], sizeof(g_token));
    return 0;
}

static int connect_local(void)
{
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
#ifdef SO_NOSIGPIPE
    int one = 1;
    if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one)) != 0) { close(fd); return -1; }
#endif
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags < 0 || fcntl(fd, F_SETFL, flags | O_NONBLOCK) != 0) { close(fd); return -1; }
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons(g_port);
    if (inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr) != 1) { close(fd); return -1; }
    int result = connect(fd, (struct sockaddr *)&addr, sizeof(addr));
    if (result != 0 && errno != EINPROGRESS) { close(fd); return -1; }
    if (result != 0) {
        if (!wait_fd(fd, POLLOUT, now_ms() + 3000u)) { close(fd); return -1; }
        int error = 0;
        socklen_t size = sizeof(error);
        if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &size) != 0 || error != 0) {
            close(fd); return -1;
        }
    }
    return fd;
}

static uint32_t read_be32(const uint8_t *p)
{
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8) | p[3];
}

static bool call_api(const char *json, char *result, size_t result_size)
{
    uint8_t buffer[512];
    size_t output = 0;
    bool fatal = false;
    ReceiveBuffer receive = {buffer, sizeof(buffer) - 1u, &output};
    Text input = {json, strlen(json)};
    if (g_api.callThroughMessage(input, receive, &fatal) != 0 || fatal || output >= sizeof(buffer))
        return false;
    buffer[output] = 0;
    if (!result) return true;
    const char *p = strstr((const char *)buffer, "\"result\"");
    if (!p) return false;
    p += 8;
    while (*p == ' ' || *p == '\t') ++p;
    if (*p++ != ':') return false;
    while (*p == ' ' || *p == '\t') ++p;
    if (*p++ != '"') return false;
    size_t n = 0;
    while (*p && *p != '"') {
        char c = *p++;
        if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
              (c >= '0' && c <= '9') || c == '_' || c == '-' || c == '#'))
            return false;
        if (n + 1u >= result_size) return false;
        result[n++] = c;
    }
    if (*p != '"' || n == 0) return false;
    result[n] = 0;
    return true;
}

static bool rotate_display(int direction)
{
    char request[256];
    if (!g_driver[0] &&
        !call_api("{\"api\":\"Driver.create\",\"this\":null,\"args\":[]}",
                  g_driver, sizeof(g_driver))) return false;
    int count = snprintf(request, sizeof(request),
                         "{\"api\":\"Driver.setDisplayRotation\",\"this\":\"%s\",\"args\":[%d]}",
                         g_driver, direction);
    return count > 0 && (size_t)count < sizeof(request) && call_api(request, NULL, 0);
}

static bool handle_command(uint8_t op)
{
    if (op >= 1 && op <= 3) {
        uint8_t coords[8];
        if (!recv_all(g_fd, coords, sizeof(coords), now_ms() + 1000u)) return false;
        uint32_t x = read_be32(coords), y = read_be32(coords + 4);
        if (x > 100000u || y > 100000u) return false;
        if ((op == 1 && g_touch_down) || (op != 1 && !g_touch_down)) return false;
        if (g_api.atomicTouch(op, (int32_t)x, (int32_t)y) != 0) return false;
        g_touch_down = op != 3;
        g_touch_x = (int32_t)x;
        g_touch_y = (int32_t)y;
    } else if (op == 4 || op == 5) {
        if (!rotate_display(op == 4 ? 0 : 1)) (void)send_record(5, NULL, 0);
    } else if (op == 6) {
        // Screen capture is continuous; a heartbeat confirms a static screen is alive.
        if (!send_record(4, NULL, 0)) return false;
    } else if (op == 7) {
        return true;
    } else if (op == 8) {
        return false;
    } else return false;
    return true;
}

__attribute__((visibility("default"))) RetCode UiTestExtension_OnRun(void)
{
    atomic_store(&g_ready, false);
    atomic_store(&g_stopping, false);
    g_touch_down = false;
    g_driver[0] = 0;
    g_fd = connect_local();
    if (g_fd < 0) return -1;
    uint8_t ack = 0;
    if (!send_all(g_fd, (const uint8_t *)g_token, 32u, now_ms() + 3000u) ||
        !recv_all(g_fd, &ack, 1u, now_ms() + 3000u) || ack != 0x11) {
        close(g_fd); g_fd = -1; return -1;
    }
    char options[32];
    int count = snprintf(options, sizeof(options), "{\"scale\":0.%03u}", g_scale);
    Text opt = {options, (size_t)count};
    if (count <= 0 || (size_t)count >= sizeof(options) ||
        !send_record(2, NULL, 0)) {
        close(g_fd); g_fd = -1; return -1;
    }
    RetCode status = 0;
    atomic_store(&g_ready, true);
    if (g_api.startCapture(capture_name, on_jpeg, opt) != 0) {
        (void)send_record(3, NULL, 0);
        status = -1;
        goto cleanup_failed;
    }
    uint64_t last_ping = now_ms(), next_heartbeat = last_ping + 2000u;
    while (!atomic_load(&g_stopping)) {
        uint64_t now = now_ms();
        if (ping_expired(now, last_ping)) break;
        if (now >= next_heartbeat) {
            if (!send_record(4, NULL, 0)) break;
            next_heartbeat = now + 2000u;
        }
        struct pollfd pfd = {g_fd, POLLIN, 0};
        int event = poll(&pfd, 1, 100);
        if (event < 0) { if (errno == EINTR) continue; break; }
        if (event == 0) continue;
        if (!(pfd.revents & POLLIN)) break;
        uint8_t op;
        if (!recv_all(g_fd, &op, 1u, now_ms() + 1000u)) break;
        if (op == 7) last_ping = now_ms();
        if (!handle_command(op)) break;
    }
cleanup_failed:
    atomic_store(&g_ready, false);
    if (g_touch_down) {
        (void)g_api.atomicTouch(3, g_touch_x, g_touch_y);
        g_touch_down = false;
    }
    (void)g_api.stopCapture(capture_name);
    pthread_mutex_lock(&g_send_mutex);
    atomic_store(&g_stopping, true);
    shutdown(g_fd, SHUT_RDWR);
    close(g_fd);
    g_fd = -1;
    pthread_mutex_unlock(&g_send_mutex);
    return status;
}
