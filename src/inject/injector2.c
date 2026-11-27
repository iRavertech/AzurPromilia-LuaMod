/*
 * injector2.c -- diagnostic injector.
 *
 * Why: StarCoreInject.exe reports "Failed to open target application process!" â€? * that is OpenProcess() returning NULL, i.e. an access/integrity problem, not a
 * path problem.  This tool tells you exactly which:
 *
 *   1. prints our own elevation state
 *   2. enables SeDebugPrivilege (admin token has it, disabled by default)
 *   3. finds the target by image name (or PID)
 *   4. reads the target's integrity level
 *   5. retries OpenProcess with a ladder of access masks
 *      (ALL_ACCESS -> minimal injection rights) and reports each result
 *   6. injects LoadLibraryW only if a mask succeeded
 *
 * usage:
 *   injector2.exe AzurPromilia.exe [path\to\StarCore.dll]
 *   injector2.exe --pid 1234 [dll]
 *
 * default dll: .\StarCore.dll
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <tlhelp32.h>
#include <stdio.h>
#include <string.h>
#include <stdlib.h>

#define MASK_MIN_INJECT  (PROCESS_CREATE_THREAD | PROCESS_VM_OPERATION | PROCESS_VM_WRITE | PROCESS_QUERY_INFORMATION)
#define MASK_MIN_READ    (MASK_MIN_INJECT | PROCESS_VM_READ)
#define MASK_ALL         PROCESS_ALL_ACCESS

static int enable_privilege(const char* name)
{
    HANDLE tok;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &tok)) return 0;
    LUID luid;
    int ok = 0;
    if (LookupPrivilegeValueA(NULL, name, &luid)) {
        TOKEN_PRIVILEGES tp = { 0 };
        tp.PrivilegeCount = 1;
        tp.Privileges[0].Luid = luid;
        tp.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
        ok = AdjustTokenPrivileges(tok, FALSE, &tp, sizeof(tp), NULL, NULL) != 0
             && GetLastError() == ERROR_SUCCESS;
    }
    CloseHandle(tok);
    return ok;
}

static int is_elevated(void)
{
    HANDLE tok;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &tok)) return -1;
    TOKEN_ELEVATION el = { 0 };
    DWORD ret = 0;
    int r = -1;
    if (GetTokenInformation(tok, TokenElevation, &el, sizeof(el), &ret)) r = (int)el.TokenIsElevated;
    CloseHandle(tok);
    return r;
}

static const char* integrity_name(DWORD rid)
{
    switch (rid) {
    case 0x0000: return "Untrusted";
    case 0x1000: return "Low";
    case 0x2000: return "Medium";
    case 0x2100: return "Medium+";
    case 0x3000: return "High (elevated)";
    case 0x4000: return "System";
    case 0x5000: return "Protected (PPL)";
    default:     return "?";
    }
}

/* read target integrity level without needing injection rights */
static DWORD target_integrity(DWORD pid)
{
    HANDLE h = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
    if (!h) return (DWORD)-1;
    HANDLE tok;
    DWORD rid = (DWORD)-1;
    if (OpenProcessToken(h, TOKEN_QUERY, &tok)) {
        BYTE buf[256];
        DWORD ret = 0;
        if (GetTokenInformation(tok, TokenIntegrityLevel, buf, sizeof(buf), &ret)) {
            TOKEN_MANDATORY_LABEL* tml = (TOKEN_MANDATORY_LABEL*)buf;
            DWORD cnt = *GetSidSubAuthorityCount(tml->Label.Sid);
            rid = *GetSidSubAuthority(tml->Label.Sid, cnt - 1);
        }
        CloseHandle(tok);
    }
    CloseHandle(h);
    return rid;
}

static DWORD find_pid(const char* imageName)
{
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snap == INVALID_HANDLE_VALUE) return 0;
    PROCESSENTRY32 pe = { 0 };
    pe.dwSize = sizeof(pe);
    DWORD pid = 0;
    if (Process32First(snap, &pe)) {
        do {
            if (_stricmp(pe.szExeFile, imageName) == 0) { pid = pe.th32ProcessID; break; }
        } while (Process32Next(snap, &pe));
    }
    CloseHandle(snap);
    return pid;
}

int main(int argc, char** argv)
{
    if (argc < 2) {
        printf("usage: injector2.exe <exe name | --pid N> [dll path]   (default dll: .\\StarCore.dll)\n");
        return 2;
    }

    const char* target = argv[1];
    const char* dllArg = "StarCore.dll";
    DWORD pid = 0;

    if (_stricmp(target, "--pid") == 0) {
        if (argc < 3) { printf("[x] --pid needs a pid\n"); return 2; }
        pid = (DWORD)strtoul(argv[2], NULL, 10);
        if (argc > 3) dllArg = argv[3];
    } else {
        if (argc > 2) dllArg = argv[2];
    }

    char dllFull[MAX_PATH];
    if (!GetFullPathNameA(dllArg, MAX_PATH, dllFull, NULL)) { printf("bad dll path\n"); return 2; }
    if (GetFileAttributesA(dllFull) == INVALID_FILE_ATTRIBUTES) {
        printf("[x] dll not found: %s\n", dllFull);
        return 2;
    }

    int elev = is_elevated();
    printf("[i] this process elevated : %s\n", elev == 1 ? "YES" : (elev == 0 ? "NO (medium integrity!)" : "?"));
    printf("[i] SeDebugPrivilege      : %s\n", enable_privilege(SE_DEBUG_NAME) ? "enabled" : "NOT available (not admin?)");
    printf("[i] payload               : %s\n", dllFull);

    if (!pid) pid = find_pid(target);
    if (!pid) { printf("[x] target process not found: %s\n", target); return 3; }
    printf("[i] target pid            : %lu\n", pid);

    DWORD il = target_integrity(pid);
    if (il == (DWORD)-1) printf("[i] target integrity      : unknown (query denied)\n");
    else                 printf("[i] target integrity      : 0x%04x %s\n", il, integrity_name(il));

    struct { const char* name; DWORD mask; } tries[] = {
        { "ALL_ACCESS (what StarCoreInject asks for)", MASK_ALL },
        { "minimal inject rights",                     MASK_MIN_INJECT },
        { "minimal + VM_READ",                         MASK_MIN_READ },
    };

    HANDLE proc = NULL;
    for (int i = 0; i < 3; i++) {
        proc = OpenProcess(tries[i].mask, FALSE, pid);
        if (proc) { printf("[ok] OpenProcess %-42s : ok\n", tries[i].name); break; }
        DWORD e = GetLastError();
        printf("[--] OpenProcess %-42s : err %lu%s\n", tries[i].name, e,
               e == 5 ? "  (ACCESS_DENIED)" : (e == 87 ? "  (INVALID_PARAMETER => protected process)" : ""));
    }
    if (!proc) {
        printf("\n[x] cannot open the target. Consequence + fix:\n");
        printf("    * err 5  -> integrity mismatch: run this as ADMINISTRATOR (right-click -> run as admin).\n");
        printf("    * err 87 -> the process is protected (PPL) by the anti-cheat: user-mode injection is\n");
        printf("                impossible. Use the xlua.dll proxy variant instead (LuaMod\\install.ps1),\n");
        printf("                it needs no handle to the process at all.\n");
        return 4;
    }

    size_t len = strlen(dllFull) + 1;
    void* remote = VirtualAllocEx(proc, NULL, len, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    if (!remote) { printf("[x] VirtualAllocEx err %lu\n", GetLastError()); return 5; }
    if (!WriteProcessMemory(proc, remote, dllFull, len, NULL)) {
        printf("[x] WriteProcessMemory err %lu (token lacks PROCESS_VM_WRITE)\n", GetLastError());
        return 6;
    }
    void* loadLib = (void*)GetProcAddress(GetModuleHandleA("kernel32.dll"), "LoadLibraryA");
    HANDLE th = CreateRemoteThread(proc, NULL, 0, (LPTHREAD_START_ROUTINE)loadLib, remote, 0, NULL);
    if (!th) { printf("[x] CreateRemoteThread err %lu (token lacks PROCESS_CREATE_THREAD)\n", GetLastError()); return 7; }
    WaitForSingleObject(th, 10000);
    DWORD code = 0;
    GetExitCodeThread(th, &code);
    printf("[%s] LoadLibraryA in target returned 0x%lx\n", code ? "ok" : "x", code);
    printf("     -> check <game dir>\\Mods\\luamod.log\n");
    return code ? 0 : 8;
}
