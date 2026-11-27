/* injector.c -- minimal LoadLibrary injector used only to test ap_luamod.dll.
 *   injector.exe <pid> <full path to dll>
 * Returns 0 on success.  (The game-side injector will do the same thing.)
 */
#include <windows.h>
#include <stdio.h>

int main(int argc, char** argv)
{
    if (argc < 3) { printf("usage: injector.exe <pid> <dll>\n"); return 2; }
    DWORD pid = (DWORD)strtoul(argv[1], NULL, 10);
    const char* dll = argv[2];

    HANDLE proc = OpenProcess(PROCESS_ALL_ACCESS, FALSE, pid);
    if (!proc) { printf("OpenProcess failed %lu\n", GetLastError()); return 3; }

    size_t len = strlen(dll) + 1;
    void* remote = VirtualAllocEx(proc, NULL, len, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
    if (!remote) { printf("VirtualAllocEx failed %lu\n", GetLastError()); return 4; }
    if (!WriteProcessMemory(proc, remote, dll, len, NULL)) { printf("WriteProcessMemory failed %lu\n", GetLastError()); return 5; }

    HMODULE k32 = GetModuleHandleA("kernel32.dll");
    void* loadLib = (void*)GetProcAddress(k32, "LoadLibraryA");
    HANDLE th = CreateRemoteThread(proc, NULL, 0, (LPTHREAD_START_ROUTINE)loadLib, remote, 0, NULL);
    if (!th) { printf("CreateRemoteThread failed %lu\n", GetLastError()); return 6; }
    WaitForSingleObject(th, 10000);

    DWORD code = 0;
    GetExitCodeThread(th, &code);
    printf("LoadLibraryA in remote process returned 0x%lx\n", code);
    CloseHandle(th);
    CloseHandle(proc);
    return code ? 0 : 7;
}
