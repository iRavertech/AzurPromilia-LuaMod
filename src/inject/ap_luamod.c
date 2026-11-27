/*
 * ap_luamod.c -- INJECTED variant of the Lua-mod loader.
 *
 * Differences from the xlua.dll proxy:
 *   - nothing on disk is replaced; inject this DLL into AzurPromilia.exe at any time
 *   - we hook the already-loaded xlua.dll in memory (self-contained x64 inline hook)
 *   - identical Mods folder, identical log file, identical Lua side (main.lua,
 *     LUAMOD_TICK, costume mod ...) -> the two variants are interchangeable
 *
 * Injection: any LoadLibrary-based injector works (DllMain spawns the worker).
 */
#define WIN32_LEAN_AND_MEAN
#define _CRT_SECURE_NO_WARNINGS
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdarg.h>
#include <string.h>
#include <time.h>
#include "hook_x64.h"
#include "ildump_core.h"
#include "luanative.h"

/* ------------------------------------------------------------------ lua API */
typedef void lua_State;

#define LUA_TNIL 0
#define LUA_OK   0
#define LUA_TFUNCTION 6

typedef lua_State* (*t_newstate)(void);
typedef void       (*t_settop)(lua_State*, int);
typedef int        (*t_gettop)(lua_State*);
typedef int        (*t_type)(lua_State*, int);
typedef int        (*t_getglobal)(lua_State*, const char*);
typedef void       (*t_setglobal)(lua_State*, const char*);
typedef void       (*t_pushlstring)(lua_State*, const char*, size_t);
typedef int        (*t_loadbufferx)(lua_State*, const char*, size_t, const char*, const char*);
typedef int        (*t_pcallk)(lua_State*, int, int, int, void*, void*);
typedef const char*(*t_tolstring)(lua_State*, int, size_t*);
typedef int        (*t_xluaLoadbuffer)(lua_State*, const char*, int, const char*);

static HMODULE g_xlua;
static t_gettop       p_gettop;
static t_settop       p_settop;
static t_type         p_type;
static t_getglobal    p_getglobal;
static t_setglobal    p_setglobal;
static t_pushlstring  p_pushlstring;
static t_loadbufferx  p_loadbufferx;
static t_pcallk       p_pcallk;
static t_tolstring    p_tolstring;

/* trampolines (original code) */
static t_settop        o_settop;
static t_xluaLoadbuffer o_xluaLoadbuffer;
static t_gettop        o_gettop;
static t_type          o_type;

/* ------------------------------------------------------------------ state */
static lua_State* g_state;
static volatile LONG g_inMod;
static volatile LONG g_ranMain;
static volatile LONG g_dumpState;   /* 0 = pending, 1 = started */
static int g_nativeReady;
static lua_State* g_primary;              /* the VM that hosts the mods */
static char     g_livePath[MAX_PATH];     /* my out-of-tree hot script */
static FILETIME g_liveStamp;
static int      g_liveInit;
static volatile LONG g_liveDirty;   /* set by the watcher thread, cleared by the runner */
static DWORD WINAPI live_watch_thread(LPVOID unused);
static ULONGLONG g_readyAt;
static volatile LONG g_ticks;
static int g_ready;
static int g_f8Down;
static char g_modDir[MAX_PATH];
static char g_logPath[MAX_PATH];

/* ------------------------------------------------------------------ log */
static void logf_(const char* fmt, ...)
{
    char buf[2048];
    va_list ap;
    va_start(ap, fmt);
    _vsnprintf_s(buf, sizeof(buf), _TRUNCATE, fmt, ap);
    va_end(ap);

    FILE* f = fopen(g_logPath, "a");
    if (!f) return;
    time_t t = time(NULL);
    struct tm lt;
    localtime_s(&lt, &t);
    fprintf(f, "[%02d:%02d:%02d] %s\n", lt.tm_hour, lt.tm_min, lt.tm_sec, buf);
    fclose(f);
}

static void init_paths(void)
{
    char exe[MAX_PATH] = { 0 };
    DWORD n = GetModuleFileNameA(NULL, exe, MAX_PATH);
    if (!n) lstrcpyA(exe, ".");
    char* slash = strrchr(exe, '\\');
    if (slash) *slash = 0;

    char env[MAX_PATH];
    DWORD e = GetEnvironmentVariableA("XLUA_PROXY_MODDIR", env, MAX_PATH);
    if (e > 0 && e < MAX_PATH) lstrcpynA(g_modDir, env, MAX_PATH);
    else _snprintf_s(g_modDir, MAX_PATH, _TRUNCATE, "%s\\Mods", exe);

    _snprintf_s(g_logPath, MAX_PATH, _TRUNCATE, "%s\\luamod.log", g_modDir);
    CreateDirectoryA(g_modDir, NULL);
}

/* ------------------------------------------------------------------ files */
static char* read_file(const char* path, size_t* outLen)
{
    FILE* f = fopen(path, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz < 0) { fclose(f); return NULL; }
    char* b = (char*)malloc((size_t)sz + 1);
    if (!b) { fclose(f); return NULL; }
    size_t got = fread(b, 1, (size_t)sz, f);
    fclose(f);
    b[got] = 0;
    if (outLen) *outLen = got;
    return b;
}

static void run_chunk(lua_State* L, const char* path, const char* displayName)
{
    size_t len = 0;
    char* src = read_file(path, &len);
    if (!src) { logf_("  [skip] cannot read %s", path); return; }

    char chunkName[512];
    _snprintf_s(chunkName, sizeof(chunkName), _TRUNCATE, "@%s", displayName);

    int base = p_gettop(L);
    if (p_loadbufferx(L, src, len, chunkName, NULL) != LUA_OK) {
        size_t e = 0;
        const char* err = p_tolstring ? p_tolstring(L, -1, &e) : "?";
        logf_("  [load error] %s: %s", displayName, err ? err : "?");
        free(src);
        p_settop(L, base);
        return;
    }
    free(src);
    if (p_pcallk(L, 0, 0, 0, NULL, NULL) != LUA_OK) {
        size_t e = 0;
        const char* err = p_tolstring ? p_tolstring(L, -1, &e) : "?";
        logf_("  [runtime error] %s: %s", displayName, err ? err : "?");
    } else {
        logf_("  [ok] %s", displayName);
    }
    p_settop(L, base);
}

static void run_modpack(lua_State* L)
{
    if (InterlockedExchange(&g_inMod, 1) != 0) return;

    if (p_pushlstring && p_setglobal) {
        p_pushlstring(L, g_modDir, strlen(g_modDir));
        p_setglobal(L, "LUA_MOD_DIR");
    }
    /* live script watcher: event-driven, started once.
       NOT armed at boot: at this point the game is still inside
       GameStartNew.StartGame() and no world avatar exists yet, so running the script
       here would only produce noise.  It runs when - and only when - the file changes
       (or when LUAMOD_LIVE_ONCE=1 is set explicitly). */
    {
        static LONG started;
        if (InterlockedExchange(&started, 1) == 0) {
            HANDLE w = CreateThread(NULL, 0, live_watch_thread, NULL, 0, NULL);
            if (w) CloseHandle(w);
            char once[8] = { 0 };
            if (GetEnvironmentVariableA("LUAMOD_LIVE_ONCE", once, sizeof(once)) > 0 && once[0] == '1') {
                InterlockedExchange(&g_liveDirty, 1);
                logf_("live script armed for one run at boot (LUAMOD_LIVE_ONCE=1)");
            } else {
                logf_("live script NOT armed - it runs only when the file changes");
            }
        }
    }

    /* native il2cpp bridge -> global LUAMOD_NATIVE */
    if (!g_nativeReady) {
        luanative_set_log(logf_);
        g_nativeReady = luanative_init(g_xlua, GetModuleHandleA("GameAssembly.dll"));
        logf_("native bridge (il2cpp) %s", g_nativeReady ? "ready" : "UNAVAILABLE");
    }
    if (g_nativeReady) luanative_register(L);

    char buf[MAX_PATH];
    _snprintf_s(buf, MAX_PATH, _TRUNCATE, "%s\\main.lua", g_modDir);
    logf_("--- running mod pack in lua_State %p ---", (void*)L);
    run_chunk(L, buf, "mods/main.lua");

    _snprintf_s(buf, MAX_PATH, _TRUNCATE, "%s\\mods\\*.lua", g_modDir);
    WIN32_FIND_DATAA fd;
    HANDLE h = FindFirstFileA(buf, &fd);
    if (h != INVALID_HANDLE_VALUE) {
        char names[256][128];
        int n = 0;
        do {
            if (n >= 256) break;
            lstrcpynA(names[n], fd.cFileName, 128);
            n++;
        } while (FindNextFileA(h, &fd));
        FindClose(h);
        for (int i = 1; i < n; i++) {
            char key[128];
            lstrcpyA(key, names[i]);
            int j = i - 1;
            while (j >= 0 && lstrcmpiA(names[j], key) > 0) { lstrcpyA(names[j + 1], names[j]); j--; }
            lstrcpyA(names[j + 1], key);
        }
        for (int i = 0; i < n; i++) {
            char p[MAX_PATH], dn[256];
            _snprintf_s(p, MAX_PATH, _TRUNCATE, "%s\\mods\\%s", g_modDir, names[i]);
            _snprintf_s(dn, sizeof(dn), _TRUNCATE, "mods/%s", names[i]);
            run_chunk(L, p, dn);
        }
    }
    InterlockedExchange(&g_inMod, 0);
}


/* ---------------------------------------------------------------- live hot script
 * Runs a Lua file that lives OUTSIDE the framework tree whenever its mtime changes.
 * Default: <Mods>\..\..\LuaMod\dev\live.lua   (override with env LUAMOD_LIVE)
 * This lets tooling iterate without touching Mods\ or pressing F8.
 */
static void live_path_init(void)
{
    if (g_liveInit) return;
    char env[MAX_PATH];
    if (GetEnvironmentVariableA("LUAMOD_LIVE", env, MAX_PATH) > 0 && env[0])
        lstrcpynA(g_livePath, env, MAX_PATH);
    else
        _snprintf_s(g_livePath, MAX_PATH, _TRUNCATE, "%s\\..\\..\\LuaMod\\dev\\live.lua", g_modDir);
    g_liveInit = 1;
    logf_("live script: %s", g_livePath);
}

/* Event-driven watcher: ReadDirectoryChangesW on the script's folder.  No polling,
   no periodic reads - the disk is only touched when the file actually changes. */
static DWORD WINAPI live_watch_thread(LPVOID unused)
{
    (void)unused;
    live_path_init();

    char dir[MAX_PATH], base[128];
    lstrcpynA(dir, g_livePath, MAX_PATH);
    char* slash = strrchr(dir, '\\');
    if (slash) { lstrcpynA(base, slash + 1, sizeof(base)); *slash = 0; }
    else { lstrcpynA(base, g_livePath, sizeof(base)); lstrcpyA(dir, "."); }

    HANDLE h = CreateFileA(dir, FILE_LIST_DIRECTORY,
                           FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                           NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
    if (h == INVALID_HANDLE_VALUE) {
        logf_("live watcher: cannot watch %s (err %lu) - live script disabled", dir, GetLastError());
        return 0;
    }
    logf_("live watcher: event-driven on %s (waiting for %s)", dir, base);

    char buf[4096];
    for (;;) {
        DWORD got = 0;
        if (!ReadDirectoryChangesW(h, buf, sizeof(buf), FALSE,
                                   FILE_NOTIFY_CHANGE_LAST_WRITE | FILE_NOTIFY_CHANGE_FILE_NAME,
                                   &got, NULL, NULL)) {
            logf_("live watcher: ReadDirectoryChangesW failed (err %lu)", GetLastError());
            break;
        }
        int hit = 0;
        FILE_NOTIFY_INFORMATION* fni = (FILE_NOTIFY_INFORMATION*)buf;
        for (;;) {
            char name[128];
            int n = (int)(fni->FileNameLength / sizeof(WCHAR));
            if (n > 0 && n < (int)sizeof(name) - 1) {
                WideCharToMultiByte(CP_ACP, 0, fni->FileName, n, name, (int)sizeof(name) - 1, NULL, NULL);
                name[n] = 0;
                if (lstrcmpiA(name, base) == 0) hit = 1;
            }
            if (fni->NextEntryOffset == 0) break;
            fni = (FILE_NOTIFY_INFORMATION*)((char*)fni + fni->NextEntryOffset);
        }
        if (hit) InterlockedExchange(&g_liveDirty, 1);
    }
    CloseHandle(h);
    return 0;
}

/* execute the script once; called from pump only when the watcher flagged a change */
static void maybe_run_live(lua_State* L)
{
    if (InterlockedCompareExchange(&g_liveDirty, 0, 1) != 1) return;   /* nothing new */

    static ULONGLONG last;
    ULONGLONG now = GetTickCount64();
    if (now - last < 800) { InterlockedExchange(&g_liveDirty, 1); return; }  /* debounce */
    last = now;

    live_path_init();
    size_t len = 0;
    char* src = read_file(g_livePath, &len);
    if (!src) return;
    int base = p_gettop(L);
    if (p_loadbufferx(L, src, len, "@live.lua", NULL) == LUA_OK) {
        if (p_pcallk(L, 0, 0, 0, NULL, NULL) == LUA_OK) {
            logf_("live.lua ran (%zu bytes) [trigger: file change]", len);
        } else {
            size_t e = 0;
            const char* err = p_tolstring ? p_tolstring(L, -1, &e) : "?";
            logf_("live.lua RUNTIME ERROR: %s", err ? err : "?");
        }
    } else {
        size_t e = 0;
        const char* err = p_tolstring ? p_tolstring(L, -1, &e) : "?";
        logf_("live.lua LOAD ERROR: %s", err ? err : "?");
    }
    free(src);
    p_settop(L, base);
}
/* ------------------------------------------------------------------ tick */
static void call_lua_tick(lua_State* L)
{
    if (!p_getglobal || !p_type || !p_pcallk) return;
    static ULONGLONG last;
    ULONGLONG now = GetTickCount64();
    if (now - last < 16) return;
    last = now;

    int base = p_gettop(L);
    p_getglobal(L, "LUAMOD_TICK");
    if (p_type(L, -1) == LUA_TFUNCTION) {
        if (p_pcallk(L, 0, 0, 0, NULL, NULL) != LUA_OK) {
            static LONG warned = 0;
            if (InterlockedExchange(&warned, 1) == 0 && p_tolstring) {
                size_t e = 0;
                const char* err = p_tolstring(L, -1, &e);
                logf_("LUAMOD_TICK error: %s", err ? err : "?");
            }
        }
    }
    p_settop(L, base);
}

static void pump(lua_State* L)
{
    static LONG busy;
    if (!L || InterlockedCompareExchange(&g_inMod, 0, 0) != 0) return;
    if (InterlockedExchange(&busy, 1) != 0) return;   /* guard against hook re-entry */

    /* The game runs more than one Lua VM (we have seen two alternating), so pin the
       mod pack to the first one and ignore the rest - otherwise the pack would be
       reloaded every time a call arrives through the other VM. */
    if (!g_primary) {
        g_primary = L;
        g_ready = 0;
        InterlockedExchange(&g_ranMain, 0);
        InterlockedExchange(&g_ticks, 0);
        logf_("primary lua_State: %p (further VMs are ignored)", (void*)L);
    }
    if (L != g_primary) return;
    g_state = L;

    if (!g_ready) {
        LONG t = InterlockedIncrement(&g_ticks);
        int hasCS = 0;
        if (p_getglobal && p_type && p_settop) {
            int base = p_gettop(L);
            p_getglobal(L, "CS");
            hasCS = p_type(L, -1) != LUA_TNIL;
            p_settop(L, base);
        }
        if (hasCS || t > 600) {
            g_ready = 1;
            g_readyAt = GetTickCount64();
            logf_("host lua_State ready (CS table: %s)", hasCS ? "yes" : "no");
        }
        if (!g_ready) goto done;
    }

    if (InterlockedCompareExchange(&g_ranMain, 0, 0) == 0) {
        InterlockedExchange(&g_ranMain, 1);
        run_modpack(L);
        goto done;
    }

    {
        int down = (GetAsyncKeyState(VK_F8) & 0x8000) != 0;
        if (down && !g_f8Down) {
            g_f8Down = 1;
            logf_("F8 pressed -> reload mod pack");
            run_modpack(L);
            goto done;
        } else if (!down) {
            g_f8Down = 0;
        }
    }
    /* Runtime IL2CPP metadata dump.  It MUST run on this thread: it is the game's own
       main thread, already registered with the IL2CPP GC.  Doing it from a thread of
       our own triggers "Fatal error in GC: Collecting from unknown thread". */
    if (g_dumpState == 0 && g_readyAt && (GetTickCount64() - g_readyAt) > 5000) {
        InterlockedExchange(&g_dumpState, 1);
        /* OPT-IN ONLY: this used to run on every boot and dropped a 1.2 MB file into the
           framework's Mods directory.  Now it only runs when asked for, via
           env ILD_DUMP=1 or a marker file Mods\ildump.request (which it consumes). */
        char env[8] = { 0 };
        int want = (GetEnvironmentVariableA("ILD_DUMP", env, sizeof(env)) > 0 && env[0] == '1');
        char marker[MAX_PATH];
        _snprintf_s(marker, MAX_PATH, _TRUNCATE, "%s\\ildump.request", g_modDir);
        if (!want && GetFileAttributesA(marker) != INVALID_FILE_ATTRIBUTES) {
            want = 1;
            DeleteFileA(marker);
        }
        if (!want) {
            logf_("il2cpp dump idle (create Mods\\ildump.request or set ILD_DUMP=1 to run it)");
        } else {
            logf_("il2cpp metadata dump: running on the game main thread ...");
            int n = ildump_run(g_modDir);
            if (n >= 0) logf_("il2cpp metadata dump: %d classes -> Mods\\il2cpp_api.txt", n);
            else        logf_("il2cpp metadata dump failed (see Mods\\ildump.log)");
        }
    }

    maybe_run_live(L);
    call_lua_tick(L);

done:
    InterlockedExchange(&busy, 0);
}
/* ------------------------------------------------------------------ detours */
static void det_settop(lua_State* L, int idx)
{
    o_settop(L, idx);
    if (L) pump(L);
}

static int det_gettop(lua_State* L)
{
    int r = o_gettop(L);
    if (L) pump(L);
    return r;
}

static int det_type(lua_State* L, int idx)
{
    int r = o_type(L, idx);
    if (L) pump(L);
    return r;
}

static int det_loadbuffer(lua_State* L, const char* b, int n, const char* name)
{
    if (L) {
        pump(L);
        if (InterlockedCompareExchange(&g_ranMain, 0, 0) == 0 && g_state == L)
            logf_("host requires chunk: %s (%d bytes)", name ? name : "(null)", n);
    }
    return o_xluaLoadbuffer(L, b, n, name);
}

/* ------------------------------------------------------------------ worker */
static int try_hook(const char* name, void* detour, void** orig)
{
    void* target = (void*)GetProcAddress(g_xlua, name);
    if (!target) { logf_("hook %-20s : export missing", name); return 0; }
    void* tramp = xhook_install(target, detour);
    if (!tramp) { logf_("hook %-20s : refused (prologue needs relocation)", name); return 0; }
    *orig = tramp;
    logf_("hook %-20s : ok @ %p -> trampoline %p", name, target, tramp);
    return 1;
}

static void resolve_api(void)
{
    p_gettop      = (t_gettop)GetProcAddress(g_xlua, "lua_gettop");
    p_settop      = (t_settop)GetProcAddress(g_xlua, "lua_settop");
    p_type        = (t_type)GetProcAddress(g_xlua, "lua_type");
    p_getglobal   = (t_getglobal)GetProcAddress(g_xlua, "lua_getglobal");
    p_setglobal   = (t_setglobal)GetProcAddress(g_xlua, "lua_setglobal");
    p_pushlstring = (t_pushlstring)GetProcAddress(g_xlua, "lua_pushlstring");
    p_loadbufferx = (t_loadbufferx)GetProcAddress(g_xlua, "luaL_loadbufferx");
    p_pcallk      = (t_pcallk)GetProcAddress(g_xlua, "lua_pcallk");
    p_tolstring   = (t_tolstring)GetProcAddress(g_xlua, "lua_tolstring");
}


static DWORD WINAPI bootstrap(LPVOID unused)
{
    (void)unused;
    init_paths();
    logf_("=== ap_luamod (injected) booting, mods: %s ===", g_modDir);



    /* The game loads xlua.dll lazily (first xLua P/Invoke), which may only happen
       after login / when gameplay logic starts - so wait as long as it takes
       instead of giving up after a minute. */
    int waited = 0;
    for (;;) {
        g_xlua = GetModuleHandleA("xlua.dll");
        if (g_xlua) break;
        Sleep(100);
        waited += 100;
        if (waited % 10000 == 0 && waited <= 600000)
            logf_("still waiting for xlua.dll (%d s) - the game has not created its Lua VM yet", waited / 1000);
    }
    logf_("xlua.dll @ %p (waited %d.%03d s)", (void*)g_xlua, waited / 1000, waited % 1000);

    resolve_api();
    if (!p_gettop || !p_loadbufferx || !p_pcallk || !p_getglobal) {
        logf_("lua API resolve failed, aborting");
        return 0;
    }

    int hooked = 0;
    hooked += try_hook("lua_settop",        (void*)det_settop,      (void**)&o_settop);
    hooked += try_hook("xluaL_loadbuffer",  (void*)det_loadbuffer,  (void**)&o_xluaLoadbuffer);
    if (!hooked) {
        hooked += try_hook("lua_gettop",    (void*)det_gettop,      (void**)&o_gettop);
        hooked += try_hook("lua_type",      (void*)det_type,        (void**)&o_type);
    }
    if (!hooked) { logf_("no hook could be installed - cannot reach the lua_State"); return 0; }

    /* CRITICAL: our own lua API calls must skip the detours, otherwise
       pump() -> lua_settop -> detour -> pump() recurses until the stack dies. */
    if (o_settop)          p_settop      = o_settop;
    if (o_gettop)          p_gettop      = o_gettop;
    if (o_type)            p_type        = o_type;
    if (o_xluaLoadbuffer)  p_loadbufferx = (t_loadbufferx)GetProcAddress(g_xlua, "luaL_loadbufferx");

    logf_("waiting for the first lua_State ... (Mods\\main.lua runs as soon as it appears)");
    return 0;
}

BOOL WINAPI DllMain(HINSTANCE h, DWORD reason, LPVOID rsv)
{
    if (reason == DLL_PROCESS_ATTACH) {
        DisableThreadLibraryCalls(h);
        HANDLE t = CreateThread(NULL, 0, bootstrap, NULL, 0, NULL);
        if (t) CloseHandle(t);
    }
    return TRUE;
}
