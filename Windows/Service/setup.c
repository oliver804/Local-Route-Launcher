// This short-lived, UAC-approved installer has no dependency on the launcher,
// .NET or any DLL from the extracted ZIP. Only its embedded payload is installed.
#include <windows.h>
#include <shlobj.h>
#include <sddl.h>
#include <strsafe.h>
#include <wchar.h>
#include "service.h"

static const wchar_t *files[] = {
    LRL_EXE, L"ProxyBridgeCore.dll", L"WinDivert.dll", L"WinDivert64.sys",
    L"ProxyBridge-LICENSE.txt", L"WinDivert-LICENSE.txt"
};

static BOOL secure_descriptor(const wchar_t *sddl, PSECURITY_DESCRIPTOR *result) {
    return ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, SDDL_REVISION_1, result, NULL);
}

static BOOL write_payload(unsigned index) {
    HRSRC entry = FindResourceW(NULL, MAKEINTRESOURCEW(index + 101), RT_RCDATA);
    if (!entry) return FALSE;
    DWORD size = SizeofResource(NULL, entry), written = 0;
    const void *data = LockResource(LoadResource(NULL, entry));
    if (!size || !data) return FALSE;
    HANDLE out = CreateFileW(files[index], GENERIC_WRITE, 0, NULL, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
    if (out == INVALID_HANDLE_VALUE) return FALSE;
    BOOL ok = WriteFile(out, data, size, &written, NULL) && written == size && FlushFileBuffers(out);
    CloseHandle(out);
    return ok;
}

static DWORD install(SC_HANDLE manager, const wchar_t *dir, const wchar_t *sid) {
    PSID owner = NULL;
    wchar_t *canonical = NULL;
    if (!ConvertStringSidToSidW(sid, &owner)) return ERROR_INVALID_SID;
    BOOL valid = ConvertSidToStringSidW(owner, &canonical) && !wcscmp(sid, canonical) &&
        wcslen(sid) < LRL_SID_MAX && (wcsncmp(sid, L"S-1-5-21-", 9) == 0 || wcsncmp(sid, L"S-1-12-1-", 9) == 0);
    LocalFree(owner);
    LocalFree(canonical);
    if (!valid) return ERROR_INVALID_SID;

    wchar_t image[2 * MAX_PATH], acl[512];
    if (FAILED(StringCchPrintfW(image, ARRAYSIZE(image), L"\"%ls\\%ls\" %ls", dir, LRL_EXE, sid)) ||
        FAILED(StringCchPrintfW(acl, ARRAYSIZE(acl),
            L"D:P(A;;GA;;;SY)(A;;GA;;;BA)(A;;LCRP;;;%ls)", sid))) return ERROR_INVALID_PARAMETER;
    PSECURITY_DESCRIPTOR folder = NULL, service = NULL;
    // Never overwrite or reuse a pre-existing directory, even a reparse point.
    if (!secure_descriptor(L"O:BAD:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FRFX;;;BU)", &folder))
        return GetLastError();
    SECURITY_ATTRIBUTES sa = { sizeof(sa), folder, FALSE };
    DWORD error = CreateDirectoryW(dir, &sa) ? ERROR_SUCCESS : GetLastError();
    LocalFree(folder);
    if (error) return error;
    if (!SetCurrentDirectoryW(dir)) { error = GetLastError(); RemoveDirectoryW(dir); return error; }

    for (unsigned i = 0; i < ARRAYSIZE(files); ++i) {
        if (!write_payload(i)) { error = ERROR_WRITE_FAULT; goto rollback; }
    }
    if (!secure_descriptor(acl, &service)) { error = GetLastError(); goto rollback; }
    SC_HANDLE handle = CreateServiceW(manager, LRL_SERVICE, LRL_DISPLAY, WRITE_DAC | DELETE | SERVICE_CHANGE_CONFIG,
        SERVICE_WIN32_OWN_PROCESS, SERVICE_DEMAND_START, SERVICE_ERROR_NORMAL,
        image, NULL, NULL, NULL, NULL, NULL);
    if (!handle) { error = GetLastError(); goto rollback; }
    SERVICE_DESCRIPTIONW description = {
        L"Routes Gemini and Muse for Local Route Launcher. Stops when the last route closes."
    };
    ChangeServiceConfig2W(handle, SERVICE_CONFIG_DESCRIPTION, &description);
    // The installing account gets query-status + start, never change-config.
    if (!SetServiceObjectSecurity(handle, DACL_SECURITY_INFORMATION, service)) {
        error = GetLastError();
        DeleteService(handle);
    }
    CloseServiceHandle(handle);
rollback:
    LocalFree(service);
    if (error) {
        for (unsigned i = 0; i < ARRAYSIZE(files); ++i) DeleteFileW(files[i]);
        SetCurrentDirectoryW(L"..");
        RemoveDirectoryW(dir);
    }
    return error;
}

static DWORD remove_service(SC_HANDLE manager, const wchar_t *dir) {
    SC_HANDLE handle = OpenServiceW(manager, LRL_SERVICE, DELETE | SERVICE_QUERY_CONFIG | SERVICE_QUERY_STATUS);
    if (!handle) return GetLastError();
    DWORD result = ERROR_INVALID_DATA, needed = 0;
    BYTE buffer[8192];
    QUERY_SERVICE_CONFIGW *config = (QUERY_SERVICE_CONFIGW *)buffer;
    SERVICE_STATUS status;
    wchar_t prefix[MAX_PATH + 64];
    if (FAILED(StringCchPrintfW(prefix, ARRAYSIZE(prefix), L"\"%ls\\%ls\" S-1-", dir, LRL_EXE)) ||
        !QueryServiceConfigW(handle, config, sizeof(buffer), &needed) ||
        wcsncmp(prefix, config->lpBinaryPathName, wcslen(prefix)) ||
        !QueryServiceStatus(handle, &status)) goto done;
    if (status.dwCurrentState != SERVICE_STOPPED) { result = ERROR_SERVICE_CANNOT_ACCEPT_CTRL; goto done; }
    DWORD attrs = GetFileAttributesW(dir);
    if (attrs == INVALID_FILE_ATTRIBUTES || (attrs & FILE_ATTRIBUTE_REPARSE_POINT) || !SetCurrentDirectoryW(dir)) goto done;
    if (!DeleteService(handle)) { result = GetLastError(); goto done; }
    result = ERROR_SUCCESS;
    // Do not stop/delete the shared WinDivert driver. A loaded image can
    // remain locked until reboot; only schedule our own file for removal.
    for (unsigned i = 0; i < ARRAYSIZE(files); ++i) {
        if (!DeleteFileW(files[i]) && GetLastError() != ERROR_FILE_NOT_FOUND) {
            wchar_t full[MAX_PATH];
            if (SUCCEEDED(StringCchPrintfW(full, ARRAYSIZE(full), L"%ls\\%ls", dir, files[i])) &&
                MoveFileExW(full, NULL, MOVEFILE_DELAY_UNTIL_REBOOT)) result = ERROR_SUCCESS_REBOOT_REQUIRED;
            else result = ERROR_ACCESS_DENIED;
        }
    }
    SetCurrentDirectoryW(L"..");
    if (!RemoveDirectoryW(dir) && result == ERROR_SUCCESS_REBOOT_REQUIRED)
        MoveFileExW(dir, NULL, MOVEFILE_DELAY_UNTIL_REBOOT);
done:
    CloseServiceHandle(handle);
    return result;
}

int WINAPI wWinMain(HINSTANCE instance, HINSTANCE previous, PWSTR command, int show) {
    if (!SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_SYSTEM32)) return ERROR_ACCESS_DENIED;
    int count = 0;
    LPWSTR *args = CommandLineToArgvW(GetCommandLineW(), &count);
    BOOL add = args && count == 3 && !wcscmp(args[1], L"--install");
    if (!add && !(args && count == 2 && !wcscmp(args[1], L"--remove"))) return ERROR_INVALID_PARAMETER;
    wchar_t *root = NULL, dir[MAX_PATH];
    if (FAILED(SHGetKnownFolderPath(&FOLDERID_ProgramFiles, KF_FLAG_DEFAULT, NULL, &root)) ||
        FAILED(StringCchPrintfW(dir, ARRAYSIZE(dir), L"%ls\\%ls", root, LRL_DIR))) return ERROR_PATH_NOT_FOUND;
    CoTaskMemFree(root);
    SC_HANDLE manager = OpenSCManagerW(NULL, NULL, SC_MANAGER_CONNECT | (add ? SC_MANAGER_CREATE_SERVICE : 0));
    if (!manager) return GetLastError();
    DWORD result = add ? install(manager, dir, args[2]) : remove_service(manager, dir);
    CloseServiceHandle(manager);
    LocalFree(args);
    return (int)result;
}
