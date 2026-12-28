#define _POSIX_C_SOURCE 200809L
#include "../../capture/ScreenMoorCapture.c"
#include <assert.h>

static DataCallback captured_callback;
static int init_count, start_count, stop_count, touch_count, release_count, create_count, rotate_count;
static int last_stage;
static unsigned negotiated_size;
static bool concurrent_frames;
static pthread_t frame_thread;
static bool frame_thread_started;

static void *send_frames(void *unused)
{
    (void)unused;
    static const char jpeg[] = {(char)0xff, (char)0xd8, (char)0xff, (char)0xd9};
    for (int n = 0; n < 64; ++n) captured_callback((Text){jpeg, sizeof(jpeg)});
    return NULL;
}

static RetCode fake_call(Text input, ReceiveBuffer output, bool *fatal)
{
    const char *reply;
    assert(input.data && input.size == strlen(input.data));
    *fatal = false;
    if (strstr(input.data, "Driver.create")) {
        create_count++;
        reply = "{\"result\":\"Driver#1\"}";
    } else {
        assert(strstr(input.data, "Driver.setDisplayRotation"));
        assert(strstr(input.data, "\"this\":\"Driver#1\""));
        rotate_count++;
        reply = "{\"result\":null}";
    }
    size_t size = strlen(reply);
    assert(size <= output.capacity);
    memcpy(output.data, reply, size);
    *output.size = size;
    return 0;
}

static RetCode fake_touch(int32_t stage, int32_t x, int32_t y)
{
    assert(stage >= 1 && stage <= 3 && x >= 0 && x <= 100000 && y >= 0 && y <= 100000);
    touch_count++;
    last_stage = stage;
    if (stage == 3) release_count++;
    return 0;
}

static RetCode fake_start(Text name, DataCallback callback, Text options)
{
    assert(name.size == 10 && strcmp(name.data, "copyScreen") == 0);
    assert(strstr(options.data, "\"scale\":0.500"));
    assert(options.size == strlen(options.data));
    captured_callback = callback;
    start_count++;
    static const char jpeg[] = {(char)0xff, (char)0xd8, (char)0xff, (char)0xd9};
    callback((Text){jpeg, sizeof(jpeg)});
    if (concurrent_frames) {
        assert(pthread_create(&frame_thread, NULL, send_frames, NULL) == 0);
        frame_thread_started = true;
    }
    return 0;
}

static RetCode fake_stop(Text name)
{
    assert(strcmp(name.data, "copyScreen") == 0);
    if (frame_thread_started) {
        assert(pthread_join(frame_thread, NULL) == 0);
        frame_thread_started = false;
    }
    stop_count++;
    return 0;
}

static RetCode fake_init(LowLevelFunctions *api)
{
    negotiated_size = (unsigned)(uintptr_t)api->callThroughMessage;
    assert(negotiated_size == 6u * sizeof(void *));
    api->callThroughMessage = fake_call;
    api->atomicTouch = fake_touch;
    api->startCapture = fake_start;
    api->stopCapture = fake_stop;
    init_count++;
    return 0;
}

static void write_bytes(int fd, const uint8_t *bytes, size_t length)
{
    size_t offset = 0;
    while (offset < length) {
        ssize_t n = write(fd, bytes + offset, length - offset);
        assert(n > 0);
        offset += (size_t)n;
    }
}

static void read_bytes(int fd, uint8_t *bytes, size_t length)
{
    size_t offset = 0;
    while (offset < length) {
        ssize_t n = read(fd, bytes + offset, length - offset);
        assert(n > 0);
        offset += (size_t)n;
    }
}

static uint8_t read_record(int fd, size_t *length)
{
    uint8_t header[5];
    read_bytes(fd, header, sizeof(header));
    *length = read_be32(header + 1);
    return header[0];
}

static void write_touch(int fd, uint8_t stage, uint32_t x, uint32_t y)
{
    uint8_t packet[9] = {stage, (uint8_t)(x >> 24), (uint8_t)(x >> 16),
                         (uint8_t)(x >> 8), (uint8_t)x, (uint8_t)(y >> 24),
                         (uint8_t)(y >> 16), (uint8_t)(y >> 8), (uint8_t)y};
    write_bytes(fd, packet, sizeof(packet));
}

typedef struct { int server; bool drop_with_touch; bool reject_auth; } ServerArgs;

static void *serve(void *opaque)
{
    ServerArgs *args = opaque;
    int fd = accept(args->server, NULL, NULL);
    assert(fd >= 0);
    uint8_t token[32];
    read_bytes(fd, token, sizeof(token));
    assert(memcmp(token, "0123456789abcdef0123456789abcdef", 32) == 0);
    uint8_t ack = args->reject_auth ? 0x10 : 0x11;
    write_bytes(fd, &ack, 1);
    if (args->reject_auth) { close(fd); return NULL; }
    size_t length;
    assert(read_record(fd, &length) == 2 && length == 0);
    if (!args->drop_with_touch) {
        assert(read_record(fd, &length) == 1 && length == 4);
        uint8_t frame[4];
        read_bytes(fd, frame, sizeof(frame));
        const uint8_t expected[4] = {0xff, 0xd8, 0xff, 0xd9};
        assert(memcmp(frame, expected, sizeof(frame)) == 0);
        write_touch(fd, 1, 10, 20);
        write_touch(fd, 2, 11, 21);
        write_touch(fd, 3, 11, 21);
        const uint8_t ops[] = {4, 5, 7, 6};
        write_bytes(fd, ops, sizeof(ops));
        assert(read_record(fd, &length) == 4 && length == 0);
        uint8_t exit_op = 8;
        write_bytes(fd, &exit_op, 1);
    } else {
        write_touch(fd, 1, 10, 20);
        // EOF while pressed must cause an UP in the extension.
    }
    close(fd);
    return NULL;
}

static void run_case(bool drop_with_touch, bool reject_auth)
{
    int server = socket(AF_INET, SOCK_STREAM, 0);
    assert(server >= 0);
    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_family = AF_INET;
    assert(inet_pton(AF_INET, "127.0.0.1", &address.sin_addr) == 1);
    address.sin_port = 0;
    assert(bind(server, (struct sockaddr *)&address, sizeof(address)) == 0);
    assert(listen(server, 1) == 0);
    socklen_t size = sizeof(address);
    assert(getsockname(server, (struct sockaddr *)&address, &size) == 0);
    char port[8];
    (void)snprintf(port, sizeof(port), "%u", ntohs(address.sin_port));
    char *argv[] = {port, "0123456789abcdef0123456789abcdef", "500"};
    UiTestPort api = {0};
    api.initLowLevelFunctions = fake_init;
    assert(UiTestExtension_OnInit(api, 3, argv) == 0);
    ServerArgs args = {server, drop_with_touch, reject_auth};
    pthread_t thread;
    assert(pthread_create(&thread, NULL, serve, &args) == 0);
    assert(UiTestExtension_OnRun() == (reject_auth ? -1 : 0));
    assert(pthread_join(thread, NULL) == 0);
    close(server);
}

int main(void)
{
    unsigned value = 0;
    assert(parse_uint("65535", 1, 65535, &value) && value == 65535);
    assert(!parse_uint("65536", 1, 65535, &value));
    assert(!parse_uint("00x1", 1, 65535, &value));
    assert(valid_token("0123456789abcdef0123456789abcdef"));
    assert(!valid_token("0123456789ABCDEF0123456789ABCDEF"));
    assert(read_be32((const uint8_t[]){0, 1, 0x86, 0xa0}) == 100000u);
    assert(!ping_expired(6999u, 1000u) && ping_expired(7000u, 1000u));
    run_case(true, true);
    assert(start_count == 0 && stop_count == 0);
    run_case(false, false);
    assert(init_count == 2 && start_count == 1 && stop_count == 1);
    assert(touch_count == 3 && release_count == 1 && last_stage == 3);
    assert(create_count == 1 && rotate_count == 2);
    run_case(true, false);
    assert(start_count == 2 && stop_count == 2 && release_count == 2);
    concurrent_frames = true;
    for (int n = 0; n < 12; ++n) run_case(true, false);
    assert(start_count == 14 && stop_count == 14 && release_count >= 2);
    puts("ScreenMoorCaptureTest OK");
    return 0;
}
