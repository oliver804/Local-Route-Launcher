// Compiled into the routing DLL. A path match alone must not redirect an
// identically named app run by another Windows account or login session.
#include <windows.h>
static BYTE owner[SECURITY_MAX_SID_SIZE];
static DWORD session;

BOOL lrl_owns_process(DWORD pid) {
    DWORD actual;
    if (!ProcessIdToSessionId(pid, &actual) || actual != session) return FALSE;
    HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!process) return FALSE;
    HANDLE token = NULL;
    BOOL ok = OpenProcessToken(process, TOKEN_QUERY, &token);
    CloseHandle(process);
    if (!ok) return FALSE;
    union { TOKEN_USER user; BYTE buffer[sizeof(TOKEN_USER) + SECURITY_MAX_SID_SIZE]; } info;
    DWORD size;
    ok = GetTokenInformation(token, TokenUser, &info, sizeof(info), &size) && EqualSid(info.user.User.Sid, owner);
    CloseHandle(token);
    return ok;
}

__declspec(dllexport) BOOL LrlBindOwner(PSID sid, DWORD launcher) {
    return CopySid(sizeof(owner), owner, sid) && ProcessIdToSessionId(launcher, &session)
        && session != 0 && lrl_owns_process(launcher);
}
