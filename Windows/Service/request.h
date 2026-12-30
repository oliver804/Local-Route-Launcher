// One pipe message = protocol version, target, little-endian relay port,
// 48 ASCII hex digits and a UTF-8 executable path. Removal uses only 2 bytes.
#pragma once
#include <stddef.h>
#include <string.h>

typedef struct {
    unsigned slot;
    unsigned short port;
    char password[49];
    char path[1024];
} RouteRequest;

static int same_name(const char *input, const char *lower) {
    while (*input && *lower) {
        char ch = *input++;
        if (ch >= 'A' && ch <= 'Z') ch += 'a' - 'A';
        if (ch != *lower++) return 0;
    }
    return *input == *lower;
}

static int parse_request(const unsigned char *bytes, size_t size, RouteRequest *request) {
    memset(request, 0, sizeof(*request));
    if (size < 2 || bytes[0] != 1 || bytes[1] < 1 || bytes[1] > 2) return 0;
    request->slot = bytes[1] - 1;
    if (size == 2) return 1;
    if (size < 56 || size - 52 >= sizeof(request->path)) return 0;
    request->port = bytes[2] | ((unsigned)bytes[3] << 8);
    if (request->port < 1024) return 0;
    for (size_t i = 4; i < 52; ++i) {
        unsigned char c = bytes[i];
        if (!(c >= '0' && c <= '9') && !(c >= 'A' && c <= 'F')) return 0;
        request->password[i - 4] = (char)c;
    }
    if (!((bytes[52] >= 'A' && bytes[52] <= 'Z') || (bytes[52] >= 'a' && bytes[52] <= 'z')) ||
        bytes[53] != ':' || bytes[54] != '\\') return 0;
    for (size_t i = 52; i < size; ++i) {
        unsigned char c = bytes[i];
        if (c < 32 || strchr("*?,;/\"|<>", c) || (c == ':' && i != 53)) return 0;
        request->path[i - 52] = (char)c;
    }
    const char *name = strrchr(request->path, '\\') + 1;
    return request->slot == 0
        ? same_name(name, "gemini.exe") || same_name(name, "google gemini.exe")
        : same_name(name, "muse.exe") || same_name(name, "meta muse.exe");
}
