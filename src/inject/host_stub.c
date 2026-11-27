/* host_stub.c -- fake game process used to test ap_luamod.dll without the real game.
 *
 * It does what an xLua host does: loads xlua.dll, creates a lua_State, opens the libs,
 * creates a `CS` table, and keeps calling lua_settop in a loop (which is what
 * LuaEnv.Tick() effectively does).
 */
#include <windows.h>
#include <stdio.h>
#include <string.h>

typedef void lua_State;
typedef lua_State* (*fn_newstate)(void);
typedef void       (*fn_openlibs)(lua_State*);
typedef void       (*fn_settop)(lua_State*, int);
typedef int        (*fn_loadbuf)(lua_State*, const char*, int, const char*);
typedef int        (*fn_pcallk)(lua_State*, int, int, int, void*, void*);

int main(int argc, char** argv)
{
    int seconds = (argc > 1) ? atoi(argv[1]) : 8;

    HMODULE h = LoadLibraryA("xlua.dll");
    if (!h) { printf("LoadLibrary(xlua.dll) failed %lu\n", GetLastError()); return 1; }

    fn_newstate newstate = (fn_newstate)GetProcAddress(h, "luaL_newstate");
    fn_openlibs openlibs = (fn_openlibs)GetProcAddress(h, "luaL_openlibs");
    fn_settop   settop   = (fn_settop)GetProcAddress(h, "lua_settop");
    fn_loadbuf  loadbuf  = (fn_loadbuf)GetProcAddress(h, "xluaL_loadbuffer");
    fn_pcallk   pcallk   = (fn_pcallk)GetProcAddress(h, "lua_pcallk");

    lua_State* L = newstate();
    openlibs(L);

    const char* boot = "CS = { VERSION = 'stub' } print('[stub] CS created')";
    if (loadbuf(L, boot, (int)strlen(boot), "=boot") == 0) pcallk(L, 0, 0, 0, NULL, NULL);

    printf("HOST_READY pid=%lu state=%p\n", GetCurrentProcessId(), (void*)L);
    fflush(stdout);

    /* behave like a game loop: steady lua_settop traffic */
    ULONGLONG end = GetTickCount64() + (ULONGLONG)seconds * 1000;
    while (GetTickCount64() < end) {
        { const char* tick = "local t={} for i=1,8 do t[i]=i end";
        if (loadbuf(L, tick, (int)strlen(tick), "=tick") == 0)
            pcallk(L, 0, 0, 0, NULL, NULL); }
        settop(L, 0);
        Sleep(16);
    }

    printf("HOST_EXIT\n");
    return 0;
}
