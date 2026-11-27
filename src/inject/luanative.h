#ifndef LUANATIVE_H
#define LUANATIVE_H
#include <windows.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef void lua_State;

/* resolve lua + il2cpp exports; returns 1 on success */
int  luanative_init(HMODULE xlua, HMODULE gameAssembly);

/* create/refresh the global table LUAMOD_NATIVE inside the game's lua_State */
void luanative_register(lua_State* L);
void luanative_set_log(void (*fn)(const char*, ...));

#ifdef __cplusplus
}
#endif
#endif
