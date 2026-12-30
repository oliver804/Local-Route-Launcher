// Demand-start, single-session SCM service. It never launches the target
// program, reads user settings or receives a remote proxy address.
#include <windows.h>
#include <sddl.h>
#include <strsafe.h>
#include "service.h"
#include "request.h"
#include "ProxyBridge.h"

__declspec(dllimport) BOOL LrlBindOwner(PSID owner, DWORD launcher);
static SERVICE_STATUS_HANDLE registration;
static HANDLE stopping;
static PSID owner;
static BOOL running;

typedef struct { UINT32 config, tcp, udp; } Route;
static Route routes[2];

static void report(DWORD state, DWORD error) {
    SERVICE_STATUS status = {0};
    status.dwServiceType = SERVICE_WIN32_OWN_PROCESS;
    status.dwCurrentState = state;
    status.dwWin32ExitCode = error;
    if (state == SERVICE_RUNNING) status.dwControlsAccepted = SERVICE_ACCEPT_STOP | SERVICE_ACCEPT_SHUTDOWN;
    if (state == SERVICE_START_PENDING || state == SERVICE_STOP_PENDING) {
        status.dwCheckPoint = 1;
        status.dwWaitHint = 45000;
    }
    SetServiceStatus(registration, &status);
}

static DWORD WINAPI control(DWORD code, DWORD event, void *data, void *context) {
    if (code == SERVICE_CONTROL_STOP || code == SERVICE_CONTROL_SHUTDOWN) SetEvent(stopping);
    else if (code != SERVICE_CONTROL_INTERROGATE) return ERROR_CALL_NOT_IMPLEMENTED;
    return NO_ERROR;
}

static void detach(Route *route) {
    if (route->tcp) ProxyBridge_DeleteRule(route->tcp);
    if (route->udp) ProxyBridge_DeleteRule(route->udp);
    route->tcp = route->udp = 0;
}

static DWORD apply(const RouteRequest *message) {
    Route *route = &routes[message->slot];
    if (!message->port) { detach(route); return ERROR_SUCCESS; }
    if (route->tcp || route->udp) return ERROR_INVALID_DATA;
    WCHAR executable[MAX_PATH];
    if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, message->path, -1, executable, ARRAYSIZE(executable))) return ERROR_INVALID_DATA;
    // Keep slots stable. Deleting one proxy config would compact ProxyBridge's
    // array while the other app is still using its slot.
    if (!route->config) {
        route->config = ProxyBridge_AddProxyConfig(PROXY_TYPE_HTTP, "127.0.0.1", message->port, "lrl", message->password, TRUE);
        if (!route->config) return ERROR_INVALID_DATA;
    } else if (!ProxyBridge_EditProxyConfig(route->config, PROXY_TYPE_HTTP, "127.0.0.1",
                                             message->port, "lrl", message->password, TRUE)) return ERROR_INVALID_DATA;
    route->udp = ProxyBridge_AddRule(message->path, "*", "*", "", RULE_PROTOCOL_UDP, RULE_ACTION_BLOCK, 0, FALSE);
    route->tcp = ProxyBridge_AddRule(message->path, "*", "*", "", RULE_PROTOCOL_TCP, RULE_ACTION_PROXY, route->config, FALSE);
    if (!route->udp || !route->tcp) { detach(route); return ERROR_INVALID_DATA; }
    if (!running) {
        SetLastError(ERROR_SUCCESS);
        running = ProxyBridge_Start();
        if (!running) {
            DWORD error = GetLastError();
            detach(route);
            return error ? error : ERROR_GEN_FAILURE;
        }
    }
    return ERROR_SUCCESS;
}

static BOOL transfer(HANDLE pipe, BOOL send, BYTE *buffer, DWORD *count) {
    OVERLAPPED io = {0};
    io.hEvent = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!io.hEvent) return FALSE;
    BOOL ok = send ? WriteFile(pipe, buffer, sizeof(DWORD), NULL, &io) : ReadFile(pipe, buffer, 1100, NULL, &io);
    if (!ok && GetLastError() != ERROR_IO_PENDING) { CloseHandle(io.hEvent); return FALSE; }
    HANDLE events[] = { stopping, io.hEvent };
    DWORD timeout = send || !running ? 15000 : INFINITE;
    BOOL complete = WaitForMultipleObjects(2, events, FALSE, timeout) == WAIT_OBJECT_0 + 1;
    if (!complete) CancelIoEx(pipe, &io);
    ok = GetOverlappedResult(pipe, &io, count, TRUE);
    CloseHandle(io.hEvent);
    return complete && ok && *count;
}

static DWORD serve(const wchar_t *nonce) {
    if (wcslen(nonce) != 32 || wcsspn(nonce, L"0123456789abcdef") != 32) return ERROR_INVALID_PARAMETER;
    wchar_t name[80];
    if (FAILED(StringCchPrintfW(name, ARRAYSIZE(name), LRL_PIPE L"%ls", nonce))) return ERROR_INVALID_PARAMETER;
    // Only a local pipe is permitted. Never grant impersonation of LocalSystem.
    HANDLE pipe = CreateFileW(name, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING,
        FILE_FLAG_OVERLAPPED | SECURITY_SQOS_PRESENT | SECURITY_ANONYMOUS, NULL);
    if (pipe == INVALID_HANDLE_VALUE) return GetLastError();
    DWORD mode = PIPE_READMODE_MESSAGE, pid;
    if (!SetNamedPipeHandleState(pipe, &mode, NULL, NULL) ||
        !GetNamedPipeServerProcessId(pipe, &pid) || !LrlBindOwner(owner, pid)) {
        CloseHandle(pipe);
        return ERROR_ACCESS_DENIED;
    }
    report(SERVICE_RUNNING, NO_ERROR);
    BYTE bytes[1100];
    DWORD count;
    while (transfer(pipe, FALSE, bytes, &count)) {
        RouteRequest request;
        DWORD error = parse_request(bytes, count, &request) ? apply(&request) : ERROR_INVALID_DATA;
        SecureZeroMemory(&request, sizeof(request));
        SecureZeroMemory(bytes, sizeof(bytes));
        if (!transfer(pipe, TRUE, (BYTE *)&error, &count) || !running) break;
    }
    CloseHandle(pipe);
    return NO_ERROR;
}

static void WINAPI service_main(DWORD argc, LPWSTR *argv) {
    registration = RegisterServiceCtrlHandlerExW(LRL_SERVICE, control, NULL);
    if (!registration) return;
    report(SERVICE_START_PENDING, NO_ERROR);
    DWORD result = argc == 2 ? serve(argv[1]) : ERROR_INVALID_PARAMETER;
    report(SERVICE_STOP_PENDING, NO_ERROR);
    if (running) ProxyBridge_Stop();
    report(SERVICE_STOPPED, result);
}

int wmain(int argc, wchar_t **argv) {
    if (argc != 2 || !ConvertStringSidToSidW(argv[1], &owner) ||
        !SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_APPLICATION_DIR | LOAD_LIBRARY_SEARCH_SYSTEM32)) return 1;
    stopping = CreateEventW(NULL, TRUE, FALSE, NULL);
    if (!stopping) return 1;
    SERVICE_TABLE_ENTRYW table[] = { { LRL_SERVICE, service_main }, { NULL, NULL } };
    BOOL ok = StartServiceCtrlDispatcherW(table);
    CloseHandle(stopping);
    LocalFree(owner);
    return ok ? 0 : 1;
}
