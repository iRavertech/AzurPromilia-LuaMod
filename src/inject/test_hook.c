/* test_hook.c -- validate hook_x64 against the real xlua.dll (no game needed).
 *
 * Loads xlua.dll, hooks lua_settop and xluaL_loadbuffer, then checks that
 *   1) the detour fires,
 *   2) the trampoline still executes the original correctly,
 *   3) unhooking restores the original behaviour.
 */
#include <windows.h>
#include <stdio.h>
#include <string.h>
#include "hook_x64.h"

typedef void lua_State;
typedef lua_State* (*fn_newstate)(void);
typedef void       (*fn_openlibs)(lua_State*);
typedef void       (*fn_settop)(lua_State*, int);
typedef int        (*fn_gettop)(lua_State*);
typedef void       (*fn_pushinteger)(lua_State*, long long);
typedef int        (*fn_loadbuf)(lua_State*, const char*, int, const char*);
typedef int        (*fn_pcallk)(lua_State*, int, int, int, void*, void*);

static fn_settop  g_settop_orig;
static fn_loadbuf g_loadbuf_orig;
static volatile LONG g_settop_hits;
static volatile LONG g_loadbuf_hits;

static void hook_settop(lua_State* L, int idx)
{
    InterlockedIncrement(&g_settop_hits);
    g_settop_orig(L, idx);
}

static int hook_loadbuffer(lua_State* L, const char* b, int n, const char* name)
{
    InterlockedIncrement(&g_loadbuf_hits);
    return g_loadbuf_orig(L, b, n, name);
}

int main(void)
{
    HMODULE h = LoadLibraryA("xlua.dll");
    if (!h) { printf("LoadLibrary(xlua.dll) failed %lu\n", GetLastError()); return 1; }

    fn_newstate    newstate = (fn_newstate)GetProcAddress(h, "luaL_newstate");
    fn_openlibs    openlibs = (fn_openlibs)GetProcAddress(h, "luaL_openlibs");
    fn_gettop      gettop   = (fn_gettop)GetProcAddress(h, "lua_gettop");
    fn_pushinteger pushint  = (fn_pushinteger)GetProcAddress(h, "lua_pushinteger");
    fn_pcallk      pcallk   = (fn_pcallk)GetProcAddress(h, "lua_pcallk");
    void* settop_raw   = (void*)GetProcAddress(h, "lua_settop");
    void* loadbuf_raw  = (void*)GetProcAddress(h, "xluaL_loadbuffer");
    if (!newstate || !openlibs || !gettop || !pushint || !settop_raw || !loadbuf_raw) {
        printf("missing exports\n"); return 2;
    }

    printf("lua_settop       @ %p\n", settop_raw);
    printf("xluaL_loadbuffer @ %p\n", loadbuf_raw);

    void* t1 = xhook_install(settop_raw, (void*)hook_settop);
    printf("hook lua_settop      -> %s %p\n", t1 ? "OK" : "REFUSED", t1);
    void* t2 = xhook_install(loadbuf_raw, (void*)hook_loadbuffer);
    printf("hook xluaL_loadbuffer-> %s %p\n", t2 ? "OK" : "REFUSED", t2);
    if (!t1 || !t2) { printf("\nRESULT: hook not installable on this dll\n"); return 3; }

    g_settop_orig  = (fn_settop)t1;
    g_loadbuf_orig = (fn_loadbuf)t2;

    /* detour must fire and the VM must still behave */
    lua_State* L = newstate();
    openlibs(L);

    for (int i = 0; i < 5; i++) {
        pushint(L, 42);
        settop_raw ? 0 : 0;
        ((fn_settop)settop_raw)(L, 0);           /* goes through the hook */
    }
    int top = gettop(L);

    /* and the loadbuffer path */
    const char* chunk = "return 1+1";
    int rc = ((fn_loadbuf)loadbuf_raw)(L, chunk, (int)strlen(chunk), "=t");
    if (rc == 0) pcallk(L, 0, 0, 0, NULL, NULL);

    printf("\ntotal calls seen: lua_settop=%ld, xluaL_loadbuffer=%ld\n", g_settop_hits, g_loadbuf_hits);
    printf("lua_gettop after 5x settop(0) = %d (expect 0)\n", top);

    /* xlua.dll routes internal callers through the export thunk, so the detour sees\n       more calls than we make ourselves: assert "at least", not "exactly". */
    int ok = (g_settop_hits >= 5) && (g_loadbuf_hits == 1) && (top == 0) && (rc == 0);

    LONG before_unhook = g_settop_hits;
    /* unhook and re-verify the original path */
    xhook_remove(settop_raw);
    pushint(L, 7);
    ((fn_settop)settop_raw)(L, 0);
    int top2 = gettop(L);
    printf("after unhook: calls=%ld (expect unchanged), gettop=%d (expect 0)\n", g_settop_hits, top2);
    ok = ok && (g_settop_hits == before_unhook) && (top2 == 0);

    printf("\nRESULT: %s\n", ok ? "PASS" : "FAIL");
    return ok ? 0 : 4;
}
