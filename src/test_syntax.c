/* Syntax check .lua files with the game's own Lua 5.3 VM (compiled from xlua.dll).
 * Loads each chunk but never runs it, so `CS.*` not existing does not matter.
 */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef void lua_State;
typedef lua_State* (*fn_newstate)(void);
typedef void       (*fn_openlibs)(lua_State*);
typedef int        (*fn_loadbufx)(lua_State*, const char*, size_t, const char*, const char*);
typedef const char*(*fn_tolstring)(lua_State*, int, size_t*);
typedef void       (*fn_settop)(lua_State*, int);

static char* slurp(const char* p, size_t* n)
{
    FILE* f = fopen(p, "rb");
    if (!f) return NULL;
    fseek(f, 0, SEEK_END); long s = ftell(f); fseek(f, 0, SEEK_SET);
    char* b = malloc(s + 1);
    *n = fread(b, 1, s, f);
    b[*n] = 0;
    fclose(f);
    return b;
}

int main(int argc, char** argv)
{
    HMODULE h = LoadLibraryA("xlua.dll");
    if (!h) { printf("LoadLibrary(xlua.dll) failed %lu\n", GetLastError()); return 1; }
    fn_newstate newstate = (fn_newstate)GetProcAddress(h, "luaL_newstate");
    fn_openlibs openlibs = (fn_openlibs)GetProcAddress(h, "luaL_openlibs");
    fn_loadbufx loadbufx = (fn_loadbufx)GetProcAddress(h, "luaL_loadbufferx");
    fn_tolstring tolstr  = (fn_tolstring)GetProcAddress(h, "lua_tolstring");
    fn_settop settop     = (fn_settop)GetProcAddress(h, "lua_settop");

    lua_State* L = newstate();
    openlibs(L);

    int bad = 0;
    for (int i = 1; i < argc; i++) {
        size_t n = 0;
        char* src = slurp(argv[i], &n);
        if (!src) { printf("MISSING %s\n", argv[i]); bad++; continue; }
        int rc = loadbufx(L, src, n, argv[i], NULL);
        if (rc != 0) {
            size_t e = 0;
            const char* msg = tolstr(L, -1, &e);
            printf("FAIL    %s\n        %s\n", argv[i], msg ? msg : "?");
            settop(L, 0);
            bad++;
        } else {
            printf("OK      %s (%zu bytes)\n", argv[i], n);
            settop(L, 0);
        }
        free(src);
    }
    printf("\n%d file(s) checked, %d failed\n", argc - 1, bad);
    return bad ? 1 : 0;
}
