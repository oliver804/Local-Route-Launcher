// Portable tests for the actual service parser (no Windows or driver needed).
#include "../Service/request.h"
#include <assert.h>
#include <stdio.h>

static unsigned char message[1100];

static size_t make_message(unsigned char target, const char *path) {
    message[0] = 1;
    message[1] = target;
    message[2] = 0x34;
    message[3] = 0xAB;
    memset(message + 4, 'B', 48);
    memcpy(message + 52, path, strlen(path));
    return strlen(path) + 52;
}

int main(void) {
    RouteRequest request;
    const char *path = "D:\\工具\\Google Gemini.EXE";
    size_t size = make_message(1, path);
    assert(parse_request(message, size, &request));
    assert(request.slot == 0 && request.port == 0xAB34 && !strcmp(request.path, path));
    assert(strlen(request.password) == 48 && request.password[47] == 'B');
    assert(parse_request(message, 2, &request) && !request.port && !request.slot);
    assert(!parse_request(message, 1, &request));
    assert(!parse_request(message, 3, &request));
    assert(!parse_request(message, size - 1, &request));
    assert(!parse_request(message, sizeof(message), &request));
    message[1] = 2;
    assert(!parse_request(message, size, &request));
    size = make_message(2, "C:\\Meta Muse.exe");
    assert(parse_request(message, size, &request) && request.slot == 1);
    assert(parse_request(message, 2, &request) && request.slot == 1 && !request.port);
    message[0] = 2;
    assert(!parse_request(message, 2, &request));
    message[0] = 1;
    message[1] = 3;
    assert(!parse_request(message, size, &request));
    size = make_message(2, "C:\\Muse.exe");
    message[3] = 0;
    assert(!parse_request(message, size, &request));
    message[3] = 0xAB;
    message[51] = 0;
    assert(!parse_request(message, size, &request));
    const char *bad[] = {"C:\\*\\Muse.exe", "C:\\foo;bar\\Muse.exe", "C:\\chatgpt.exe",
        "C:\\Muse.exe:ads", "Muse.exe", "\\\\share\\Muse.exe", "C:\\Muse.exe\\", "C:\\Muse.exe2"};
    for (size_t i = 0; i < sizeof(bad)/sizeof(*bad); i++) {
        size = make_message(2, bad[i]);
        assert(!parse_request(message, size, &request));
    }
    size = make_message(1, "C:\\App\\Gemini.exe");
    message[56] = 0;
    assert(!parse_request(message, size, &request));
    puts("PASS: routing service message parser");
    return 0;
}
