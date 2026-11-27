/*
 * luanative.c -- native bridge exposed to Lua as the global table `LUAMOD_NATIVE`.
 *
 * The game's IL2CPP build strips managed reflection, so Lua cannot find objects or
 * call methods through System.Type.  The il2cpp_* API can, so this bridge wraps it:
 *
 *   LUAMOD_NATIVE.class("Ns.Type")            -> handle | nil
 *   LUAMOD_NATIVE.find("Ns.Type")             -> handle | nil   (UnityEngine.Object.FindObjectOfType)
 *   LUAMOD_NATIVE.name(handle)                -> "Ns.Type"
 *   LUAMOD_NATIVE.call(obj, "Method", ...)    -> value
 *   LUAMOD_NATIVE.scall(cls, "Method", ...)   -> value          (static)
 *   LUAMOD_NATIVE.get(obj, "Field")           -> value
 *   LUAMOD_NATIVE.set(obj, "Field", v)
 *   LUAMOD_NATIVE.sget(cls, "Field") / LUAMOD_NATIVE.sset(cls, "Field", v)
 *
 * Handles are light userdata carrying raw Il2Cpp pointers.
 * Supported argument/return types: int32/int64/enum/single/double/bool/string/object.
 */
#define WIN32_LEAN_AND_MEAN
#define _CRT_SECURE_NO_WARNINGS
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdarg.h>
#include <string.h>
#include "luanative.h"
#include "hook_x64.h"

/* ------------------------------------------------------------------ typedefs */
typedef void lua_State;
typedef void* Il2CppClass;
typedef void* Il2CppType;
typedef void* Il2CppObject;
typedef void* MethodInfo;
typedef void* FieldInfo;
typedef void* PropertyInfo_;

/* lua */
typedef void           (*lua_pushcclosure_t)(lua_State*, int (*)(lua_State*), int);
typedef void           (*lua_createtable_t)(lua_State*, int, int);
typedef void           (*lua_setfield_t)(lua_State*, int, const char*);
typedef void           (*lua_setglobal_t)(lua_State*, const char*);
typedef void           (*lua_pushlightuserdata_t)(lua_State*, void*);
typedef void           (*lua_pushinteger_t)(lua_State*, long long);
typedef void           (*lua_pushnumber_t)(lua_State*, double);
typedef void           (*lua_pushboolean_t)(lua_State*, int);
typedef void           (*lua_pushstring_t)(lua_State*, const char*);
typedef void           (*lua_pushnil_t)(lua_State*);
typedef void*          (*lua_touserdata_t)(lua_State*, int);
typedef long long      (*lua_tointegerx_t)(lua_State*, int, int*);
typedef double         (*lua_tonumberx_t)(lua_State*, int, int*);
typedef int            (*lua_toboolean_t)(lua_State*, int);
typedef const char*    (*lua_tolstring_t)(lua_State*, int, size_t*);
typedef int            (*lua_type_t)(lua_State*, int);
typedef int            (*lua_gettop_t)(lua_State*);
typedef void           (*lua_settop_t)(lua_State*, int);
typedef void           (*lua_rawseti_t)(lua_State*, int, long long);

static lua_pushcclosure_t     p_pushcclosure;
static lua_createtable_t      p_createtable;
static lua_setfield_t         p_setfield;
static lua_setglobal_t        p_setglobal;
static lua_pushlightuserdata_t p_pushlightud;
static lua_pushinteger_t      p_pushinteger;
static lua_pushnumber_t       p_pushnumber;
static lua_pushboolean_t      p_pushboolean;
static lua_pushstring_t       p_pushstring;
static lua_touserdata_t       p_touserdata;
static lua_tointegerx_t       p_tointegerx;
static lua_tonumberx_t        p_tonumberx;
static lua_toboolean_t        p_toboolean;
static lua_tolstring_t        p_tolstring;
static lua_type_t             p_type;
static lua_gettop_t           p_gettop;
static lua_settop_t           p_settop;
static lua_pushnil_t          p_pushnil;
static lua_rawseti_t          p_rawseti;
static void (*p_field_static_set_value)(FieldInfo, void*);

/* il2cpp */
static Il2CppClass (*p_class_from_name)(void* image, const char* ns, const char* name);
static void*       (*p_assembly_get_image)(void* assembly);
static const void**(*p_domain_get_assemblies)(void* domain, size_t* n);
static void*       (*p_domain_get)(void);
static const char* (*p_class_get_name)(Il2CppClass);
static Il2CppClass (*p_class_get_parent)(Il2CppClass);
static const char* (*p_class_get_namespace)(Il2CppClass);
static Il2CppClass (*p_object_get_class)(Il2CppObject);
static MethodInfo  (*p_class_get_method_from_name)(Il2CppClass, const char*, int);
static unsigned int(*p_method_get_param_count)(MethodInfo);
static Il2CppType  (*p_method_get_param)(MethodInfo, unsigned int);
static Il2CppType  (*p_method_get_return_type)(MethodInfo);
static char*       (*p_type_get_name)(Il2CppType);
static Il2CppObject(*p_runtime_invoke)(MethodInfo, Il2CppObject, void**, Il2CppObject*);
static Il2CppObject(*p_string_new)(const char*);
static void*       (*p_object_unbox)(Il2CppObject);
static FieldInfo   (*p_class_get_field_from_name)(Il2CppClass, const char*);
static Il2CppObject(*p_field_get_value_object)(FieldInfo, Il2CppObject);
static void        (*p_field_set_value)(Il2CppObject, FieldInfo, void*);
static void        (*p_field_static_get_value)(FieldInfo, void*);
static Il2CppType  (*p_class_get_type)(Il2CppClass);
static FieldInfo   (*p_class_get_fields)(Il2CppClass, void**);
static const char* (*p_field_get_name)(FieldInfo);
static MethodInfo  (*p_class_get_methods)(Il2CppClass, void**);
static const char* (*p_method_get_name)(MethodInfo);
static PropertyInfo_ (*p_class_get_properties)(Il2CppClass, void**);
static const char* (*p_property_get_name)(PropertyInfo_);
static PropertyInfo_ (*p_class_get_property_from_name)(Il2CppClass, const char*);
static MethodInfo  (*p_property_get_get_method)(PropertyInfo_);
static size_t      (*p_array_length)(Il2CppObject);
static void*       (*p_domain_assembly_open)(void* domain, const char* name);
static size_t      (*p_image_get_class_count)(void* image);
static Il2CppClass (*p_image_get_class)(void* image, size_t index);
static Il2CppObject* (*p_type_get_object)(Il2CppType);

#define LUA_TNIL_      0
#define LUA_TLIGHTUD   2
#define LUA_TNUMBER    3
#define LUA_TSTRING    4
#define LUA_TBOOLEAN   5

static void* g_object_class;   /* UnityEngine.Object */
static void (*g_log)(const char*, ...);
static const char* exception_text(Il2CppObject* exc);
void luanative_set_log(void (*fn)(const char*, ...)) { g_log = fn; }
#define LNLOG(...) do { if (g_log) g_log(__VA_ARGS__); } while (0)

static const char* tn(Il2CppType t)
{
    if (!t || !p_type_get_name) return "?";
    char* s = p_type_get_name(t);
    return s ? s : "?";
}

static void* g_mainImage;

static void* main_image(void)
{
    if (g_mainImage) return g_mainImage;
    if (!p_domain_get || !p_domain_assembly_open || !p_assembly_get_image) return NULL;
    void* dom = p_domain_get();
    if (!dom) return NULL;
    const void* a = p_domain_assembly_open(dom, "Assembly-CSharp");
    if (!a) return NULL;
    g_mainImage = p_assembly_get_image(a);
    return g_mainImage;
}

/* "Assembly-CSharp" first, then every other image; guarded against bad images */
static Il2CppClass find_class(const char* full)
{
    if (!full || !p_class_from_name) return NULL;
    char ns[256] = { 0 }, name[256] = { 0 };
    const char* dot = strrchr(full, '.');
    if (dot) {
        size_t n = (size_t)(dot - full);
        if (n >= sizeof(ns)) n = sizeof(ns) - 1;
        memcpy(ns, full, n);
        lstrcpynA(name, dot + 1, sizeof(name));
    } else {
        lstrcpynA(name, full, sizeof(name));
    }

    __try {
        void* img = main_image();
        if (img) {
            Il2CppClass k = p_class_from_name(img, ns, name);
            if (k) return k;
        }
        size_t nAsm = 0;
        void* dom = p_domain_get();
        if (!dom) return NULL;
        const void** asms = p_domain_get_assemblies(dom, &nAsm);
        if (!asms) return NULL;
        for (size_t i = 0; i < nAsm; i++) {
            void* im = p_assembly_get_image(asms[i]);
            if (!im || im == img) continue;
            Il2CppClass k = p_class_from_name(im, ns, name);
            if (k) return k;
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        return NULL;
    }
    return NULL;
}
static Il2CppClass class_of_handle(void* h)
{
    if (!h) return NULL;
    return p_object_get_class ? p_object_get_class(h) : NULL;
}

static void push_value(lua_State* L, Il2CppObject* obj)
{
    if (!obj) { p_pushnil(L); return; }
    Il2CppClass k = p_object_get_class(obj);
    const char* ns = p_class_get_namespace ? p_class_get_namespace(k) : "";
    const char* nm = p_class_get_name(k);
    char full[256];
    _snprintf_s(full, sizeof(full), _TRUNCATE, "%s%s%s", (ns && ns[0]) ? ns : "", (ns && ns[0]) ? "." : "", nm ? nm : "?");

    if (!strcmp(full, "System.Int32"))  { p_pushinteger(L, *(int*)p_object_unbox(obj)); return; }
    if (!strcmp(full, "System.Int64"))  { p_pushinteger(L, *(long long*)p_object_unbox(obj)); return; }
    if (!strcmp(full, "System.Boolean")){ p_pushboolean(L, *(unsigned char*)p_object_unbox(obj) ? 1 : 0); return; }
    if (!strcmp(full, "System.Single")) { p_pushnumber(L, *(float*)p_object_unbox(obj)); return; }
    if (!strcmp(full, "System.Double")) { p_pushnumber(L, *(double*)p_object_unbox(obj)); return; }
    if (!strcmp(full, "System.String")) {
        /* Il2CppString layout: klass, monitor, length(int32), chars[utf16] */
        int len = *(int*)((char*)obj + 16);
        const unsigned short* chars = (const unsigned short*)((char*)obj + 20);
        char* utf8 = (char*)malloc(len * 3 + 1);
        if (utf8) {
            int o = 0;
            for (int i = 0; i < len; i++) {
                unsigned int c = chars[i];
                if (c < 0x80) utf8[o++] = (char)c;
                else if (c < 0x800) { utf8[o++] = (char)(0xC0 | (c >> 6)); utf8[o++] = (char)(0x80 | (c & 0x3F)); }
                else { utf8[o++] = (char)(0xE0 | (c >> 12)); utf8[o++] = (char)(0x80 | ((c >> 6) & 0x3F)); utf8[o++] = (char)(0x80 | (c & 0x3F)); }
            }
            utf8[o] = 0;
            p_pushstring(L, utf8);
            free(utf8);
            return;
        }
    }
    p_pushlightud(L, obj);
}

/* marshal Lua value at stack index into argbuf[i]; returns pointer to pass as params[i] */
static void* marshal_arg(lua_State* L, int idx, const char* tname, void* slot /* 16 bytes */)
{
    int t = p_type(L, idx);
    if (t == LUA_TLIGHTUD) { *(void**)slot = p_touserdata(L, idx); return slot; }
    if (t == LUA_TSTRING) {
        size_t n = 0;
        const char* s = p_tolstring(L, idx, &n);
        *(void**)slot = p_string_new ? p_string_new(s) : NULL;
        return slot;
    }
    if (t == LUA_TBOOLEAN) { *(unsigned char*)slot = (unsigned char)p_toboolean(L, idx); return slot; }
    if (t == LUA_TNUMBER) {
        if (!strcmp(tname, "System.Single")) { *(float*)slot = (float)p_tonumberx(L, idx, NULL); return slot; }
        if (!strcmp(tname, "System.Double")) { *(double*)slot = p_tonumberx(L, idx, NULL); return slot; }
        if (!strcmp(tname, "System.Int64") || !strcmp(tname, "System.UInt64")) { *(long long*)slot = p_tointegerx(L, idx, NULL); return slot; }
        *(int*)slot = (int)p_tointegerx(L, idx, NULL); return slot;   /* int32 / enum */
    }
    *(void**)slot = NULL;
    return slot;
}

static void push_method_result(lua_State* L, MethodInfo m, Il2CppObject* ret)
{
    const char* rt = p_method_get_return_type ? tn(p_method_get_return_type(m)) : "?";
    if (!strcmp(rt, "System.Void")) return;
    push_value(L, ret);
}

/* Declared type name of parameter i, resolved so that a bogus Il2CppType can never
   take the whole call down (a fault here used to bubble up into invoke_common and
   turn every string-argument call into a silent nil). */
static const char* ap_arg_type_name(MethodInfo m, int i)
{
    const char* r = "?";
    if (!m || !p_method_get_param) return r;
    __try {
        r = tn(p_method_get_param(m, (unsigned int)i));
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        r = "?";
    }
    return r;
}

/* One marshaling entry for the generic invoke path.  marshal_arg is the only
   implementation (it builds the Il2CppString for LUA_TSTRING); this wrapper only
   guards it with SEH and reports "could not marshal" instead of returning nil. */
static void* ap_marshal_arg(lua_State* L, int idx, const char* tname, void* slot)
{
    void* r = NULL;
    if (!slot) return NULL;
    __try {
        int t = p_type ? p_type(L, idx) : LUA_TNIL_;
        if (t == LUA_TSTRING && !p_string_new) { r = NULL; }      /* no il2cpp_string_new */
        else { r = marshal_arg(L, idx, tname, slot); }
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        r = NULL;
    }
    return r;
}

/* ------------------------------------------------------------------ api */
static int L_class_impl(lua_State* L)
{
    size_t n = 0;
    const char* s = p_tolstring(L, 1, &n);
    Il2CppClass k = s ? find_class(s) : NULL;
    if (!k) { p_pushnil(L); return 1; }
    p_pushlightud(L, k);
    return 1;
}

static int L_find(lua_State* L)
{
    size_t n = 0;
    const char* s = p_tolstring(L, 1, &n);
    if (!s || !g_object_class) { p_pushnil(L); return 1; }
    Il2CppClass k = find_class(s);
    if (!k) { p_pushnil(L); return 1; }
    MethodInfo m = p_class_get_method_from_name(g_object_class, "FindObjectOfType", 1);
    if (!m) { p_pushnil(L); return 1; }

    Il2CppObject* typeObj = p_type_get_object(p_class_get_type(k));
    if (!typeObj) { p_pushnil(L); return 1; }

    void* args[1];
    args[0] = &typeObj;
    Il2CppObject* exc = NULL;
    Il2CppObject* res = p_runtime_invoke(m, NULL, args, &exc);
    if (exc || !res) { p_pushnil(L); return 1; }
    p_pushlightud(L, res);
    return 1;
}
static int L_name_impl(lua_State* L)
{
    void* h = p_touserdata(L, 1);
    if (!h) { p_pushstring(L, "(nil)"); return 1; }
    Il2CppClass k = class_of_handle(h);
    if (!k) { p_pushstring(L, "(not an object)"); return 1; }
    const char* ns = p_class_get_namespace ? p_class_get_namespace(k) : "";
    const char* nm = p_class_get_name(k);
    char full[256];
    _snprintf_s(full, sizeof(full), _TRUNCATE, "%s%s%s", (ns && ns[0]) ? ns : "", (ns && ns[0]) ? "." : "", nm ? nm : "?");
    p_pushstring(L, full);
    return 1;
}

static int invoke_common_impl(lua_State* L, int isStatic)
{
    void* h = p_touserdata(L, 1);
    size_t nl = 0;
    const char* mname = p_tolstring(L, 2, &nl);
    if (!h || !mname) { p_pushnil(L); return 1; }

    Il2CppClass k = isStatic ? (Il2CppClass)h : class_of_handle(h);
    if (!k) { p_pushnil(L); return 1; }

    int nargs = p_gettop(L) - 2;
    MethodInfo m = p_class_get_method_from_name(k, mname, nargs);
    if (!m) {
        /* previously this was a completely silent nil: log the overload miss */
        LNLOG("invoke %s/%d not found on %s", mname, nargs,
              (p_class_get_name && p_class_get_namespace) ?
              p_class_get_name(k) : "(class)");
        p_pushnil(L);
        return 1;
    }

    void* slots[16];
    void* params[16];
    char bufs[16][16];
    if (nargs > 16) nargs = 16;
    memset(bufs, 0, sizeof(bufs));
    memset(params, 0, sizeof(params));
    for (int i = 0; i < nargs; i++) {
        const char* pt = ap_arg_type_name(m, i);
        /* Lua type decides how the value is boxed (string -> il2cpp_string_new),
           the declared type only refines the numeric cases -- same rules as
           marshal_arg uses for fields. */
        void* slotVal = ap_marshal_arg(L, 3 + i, pt, bufs[i]);
        if (!slotVal) {
            char msg[600];
            _snprintf_s(msg, sizeof(msg), _TRUNCATE,
                        "marshal failed: arg %d (%s) of %s", i + 1, pt, mname);
            LNLOG("invoke_common: %s", msg);
            p_pushstring(L, msg);
            return 1;
        }
        params[i] = slotVal;
        slots[i] = slotVal;
        /* a LUA_TSTRING argument is the one case where marshaling can "succeed"
           while still handing IL2CPP a NULL -- record which it was */
        if (p_type && p_type(L, 3 + i) == LUA_TSTRING)
            LNLOG("invoke %s/%d arg%d: lua string -> il2cpp_string_new=%s (declared %s)",
                  mname, nargs, i + 1, (*(void**)slotVal) ? "ok" : "NULL", pt);
    }
    (void)slots;

    Il2CppObject* exc = NULL;
    Il2CppObject* res = p_runtime_invoke(m, isStatic ? NULL : (Il2CppObject)h, params, (void*)&exc);
    if (exc) {
        char msg[600];
        _snprintf_s(msg, sizeof(msg), _TRUNCATE, "C#EXC: %s", exception_text(exc));
        LNLOG("invoke_common: %s <- %s nargs=%d", msg, mname, nargs);
        p_pushstring(L, msg);
        return 1;
    }
    if (!res)
        LNLOG("invoke %s returned NULL (nargs=%d)", mname, nargs);
    int before = p_gettop(L);
    push_method_result(L, m, res);
    return p_gettop(L) - before;
}

static int invoke_common(lua_State* L, int isStatic)
{
    __try { return invoke_common_impl(L, isStatic); }
    __except (EXCEPTION_EXECUTE_HANDLER) { p_pushnil(L); return 1; }
}

static int L_call(lua_State* L)  { return invoke_common(L, 0); }
static int L_scall(lua_State* L) { return invoke_common(L, 1); }

static int field_common_impl(lua_State* L, int isStatic, int isSet)
{
    void* h = p_touserdata(L, 1);
    size_t nl = 0;
    const char* fname = p_tolstring(L, 2, &nl);
    if (!h || !fname) { p_pushnil(L); return 1; }
    Il2CppClass k = isStatic ? (Il2CppClass)h : class_of_handle(h);
    if (!k) { p_pushnil(L); return 1; }

    FieldInfo f = NULL;
    {
        Il2CppClass walk = k;
        for (int depth = 0; depth < 8 && walk && !f; depth++) {
            f = p_class_get_field_from_name ? p_class_get_field_from_name(walk, fname) : NULL;
            if (!f && p_class_get_parent) walk = p_class_get_parent(walk);
            else break;
        }
    }

    /* not a field? then it is probably a property (e.g. "Instance") -> call its getter */
    if (!f) {
        if (isSet) { p_pushnil(L); return 1; }
        PropertyInfo_ pr = p_class_get_property_from_name ? p_class_get_property_from_name(k, fname) : NULL;
        MethodInfo gm = (pr && p_property_get_get_method) ? p_property_get_get_method(pr) : NULL;
        if (!gm) { p_pushnil(L); return 1; }
        Il2CppObject* exc = NULL;
        Il2CppObject* res = p_runtime_invoke(gm, isStatic ? NULL : (Il2CppObject)h, NULL, &exc);
        if (exc) { p_pushnil(L); return 1; }
        int before = p_gettop(L);
        push_method_result(L, gm, res);
        int pushed = p_gettop(L) - before;
        if (pushed == 0) p_pushnil(L);
        return 1;
    }

    if (!isSet) {
        Il2CppObject* obj = p_field_get_value_object(f, isStatic ? NULL : (Il2CppObject)h);
        push_value(L, obj);
        return 1;
    }
    /* set */
    if (isStatic) {
        char buf[16] = { 0 };
        marshal_arg(L, 3, "?", buf);
        p_field_static_set_value(f, buf);
    } else {
        Il2CppObject* val = NULL;
        int t = p_type(L, 3);
        if (t == LUA_TLIGHTUD) {
            val = (Il2CppObject*)p_touserdata(L, 3);
            p_field_set_value((Il2CppObject)h, f, &val);
        } else {
            char buf[16] = { 0 };
            marshal_arg(L, 3, "?", buf);
            p_field_set_value((Il2CppObject)h, f, buf);
        }
    }
    return 0;
}

static int field_common(lua_State* L, int isStatic, int isSet)
{
    __try { return field_common_impl(L, isStatic, isSet); }
    __except (EXCEPTION_EXECUTE_HANDLER) { p_pushnil(L); return 1; }
}

static int L_get(lua_State* L)  { return field_common(L, 0, 0); }
static int L_set(lua_State* L)  { return field_common(L, 0, 1); }
static int L_sget(lua_State* L) { return field_common(L, 1, 0); }
static int L_sset(lua_State* L) { return field_common(L, 1, 1); }


/* managed exception -> message text (so failures stop being silent) */
static const char* exception_text(Il2CppObject* exc)
{
    static char buf[512];
    buf[0] = 0;
    if (!exc || !p_object_get_class || !p_class_get_method_from_name) return buf;
    Il2CppClass k = p_object_get_class(exc);
    MethodInfo gm = p_class_get_method_from_name(k, "get_Message", 0);
    if (!gm) gm = p_class_get_method_from_name(k, "ToString", 0);
    if (!gm) return buf;
    Il2CppObject* exc2 = NULL;
    Il2CppObject* msg = p_runtime_invoke(gm, exc, NULL, (void*)&exc2);
    if (!msg || exc2) return buf;
    __try {
        int len = *(int*)((char*)msg + 16);
        const unsigned short* chars = (const unsigned short*)((char*)msg + 20);
        int o = 0;
        for (int i = 0; i < len && o < (int)sizeof(buf) - 4; i++) {
            unsigned int c = chars[i];
            if (c < 0x80) buf[o++] = (char)c;
            else if (c < 0x800) { buf[o++] = (char)(0xC0 | (c >> 6)); buf[o++] = (char)(0x80 | (c & 0x3F)); }
            else { buf[o++] = (char)(0xE0 | (c >> 12)); buf[o++] = (char)(0x80 | ((c >> 6) & 0x3F)); buf[o++] = (char)(0x80 | (c & 0x3F)); }
        }
        buf[o] = 0;
    } __except (EXCEPTION_EXECUTE_HANDLER) { buf[0] = 0; }
    return buf;
}
/* ------------------------------------------------------------------ reflection-ish */
/* names of all fields (sequence table) */
static int L_fields_impl(lua_State* L)
{
    Il2CppClass k = (Il2CppClass)p_touserdata(L, 1);
    if (!k || !p_class_get_fields || !p_rawseti) { p_pushnil(L); return 1; }
    p_createtable(L, 16, 0);
    void* it = NULL;
    FieldInfo f;
    int i = 1;
    while ((f = p_class_get_fields(k, &it)) != NULL) {
        const char* nm = p_field_get_name ? p_field_get_name(f) : NULL;
        if (!nm) continue;
        p_pushstring(L, nm);
        p_rawseti(L, -2, i++);
    }
    return 1;
}

/* set of method names */
static int L_methods_impl(lua_State* L)
{
    Il2CppClass k = (Il2CppClass)p_touserdata(L, 1);
    if (!k || !p_class_get_methods) { p_pushnil(L); return 1; }
    p_createtable(L, 0, 32);
    void* it = NULL;
    MethodInfo m;
    while ((m = p_class_get_methods(k, &it)) != NULL) {
        const char* nm = p_method_get_name ? p_method_get_name(m) : NULL;
        if (nm) { p_pushboolean(L, 1); p_setfield(L, -2, nm); }
    }
    return 1;
}

/* set of property names */
static int L_props_impl(lua_State* L)
{
    Il2CppClass k = (Il2CppClass)p_touserdata(L, 1);
    if (!k || !p_class_get_properties) { p_pushnil(L); return 1; }
    p_createtable(L, 0, 16);
    void* it = NULL;
    PropertyInfo_ pr;
    while ((pr = p_class_get_properties(k, &it)) != NULL) {
        const char* nm = p_property_get_name ? p_property_get_name(pr) : NULL;
        if (nm) { p_pushboolean(L, 1); p_setfield(L, -2, nm); }
    }
    return 1;
}

/* enum members -> name = integer */
static int L_enum_impl(lua_State* L)
{
    Il2CppClass k = (Il2CppClass)p_touserdata(L, 1);
    if (!k || !p_class_get_fields || !p_field_static_get_value) { p_pushnil(L); return 1; }
    p_createtable(L, 0, 16);
    void* it = NULL;
    FieldInfo f;
    while ((f = p_class_get_fields(k, &it)) != NULL) {
        const char* nm = p_field_get_name ? p_field_get_name(f) : NULL;
        if (!nm) continue;
        int v = 0;
        p_field_static_get_value(f, &v);
        p_pushinteger(L, v);
        p_setfield(L, -2, nm);
    }
    return 1;
}

static int L_array_len(lua_State* L)
{
    Il2CppObject* a = (Il2CppObject*)p_touserdata(L, 1);
    if (!a || !p_array_length) { p_pushinteger(L, 0); return 1; }
    p_pushinteger(L, (long long)p_array_length(a));
    return 1;
}

/* Il2CppArray layout: klass(8) monitor(8) bounds(8) max_length(8) -> elements at +32 */
static void* array_element(Il2CppObject* a, long long i)
{
    if (!a || !p_array_length) return NULL;
    if (i < 0 || (size_t)i >= p_array_length(a)) return NULL;
    return *(void**)((char*)a + 32 + i * 8);
}

static int L_array_get(lua_State* L)
{
    void* e = array_element((Il2CppObject*)p_touserdata(L, 1), p_tointegerx(L, 2, NULL));
    if (!e) { p_pushnil(L); return 1; }
    p_pushlightud(L, e);
    return 1;
}

/* every live instance of a type (FindObjectsOfType) -> sequence of handles */
static int L_find_all_impl(lua_State* L)
{
    size_t n = 0;
    const char* s = p_tolstring(L, 1, &n);
    p_createtable(L, 8, 0);
    if (!s || !g_object_class || !p_rawseti) return 1;
    Il2CppClass k = find_class(s);
    if (!k) return 1;
    MethodInfo m = p_class_get_method_from_name(g_object_class, "FindObjectsOfType", 1);
    if (!m) return 1;
    Il2CppObject* typeObj = p_type_get_object(p_class_get_type(k));
    if (!typeObj) return 1;
    void* args[1];
    args[0] = &typeObj;
    Il2CppObject* exc = NULL;
    Il2CppObject* arr = p_runtime_invoke(m, NULL, args, &exc);
    if (exc || !arr || !p_array_length) return 1;
    size_t cnt = p_array_length(arr);
    int out = 1;
    for (size_t i = 0; i < cnt; i++) {
        void* e = array_element(arr, (long long)i);
        if (!e) continue;
        p_pushlightud(L, e);
        p_rawseti(L, -2, out++);
    }
    return 1;
}

static int L_find_all(lua_State* L)
{
    /* FindObjectsOfType allocates a managed array: never let a fault escape */
    __try { return L_find_all_impl(L); }
    __except (EXCEPTION_EXECUTE_HANDLER) { p_pushnil(L); return 1; }
}


/* --- SEH wrappers: a fault inside il2cpp must never take the game down --- */
static int L_class(lua_State* L)
{ __try { return L_class_impl(L); } __except (EXCEPTION_EXECUTE_HANDLER) { p_pushnil(L); return 1; } }
static int L_enum(lua_State* L)
{ __try { return L_enum_impl(L); } __except (EXCEPTION_EXECUTE_HANDLER) { p_pushnil(L); return 1; } }
static int L_methods(lua_State* L)
{ __try { return L_methods_impl(L); } __except (EXCEPTION_EXECUTE_HANDLER) { p_pushnil(L); return 1; } }
static int L_fields(lua_State* L)
{ __try { return L_fields_impl(L); } __except (EXCEPTION_EXECUTE_HANDLER) { p_pushnil(L); return 1; } }
static int L_props(lua_State* L)
{ __try { return L_props_impl(L); } __except (EXCEPTION_EXECUTE_HANDLER) { p_pushnil(L); return 1; } }
static int L_name(lua_State* L)
{ __try { return L_name_impl(L); } __except (EXCEPTION_EXECUTE_HANDLER) { p_pushstring(L, "(fault)"); return 1; } }

/* ------------------------------------------------------------------ patching */
/* return-value stub used by hook_const: x64 bool/int returns live in eax */
static volatile LONG g_stubValue;
static int stub_const(void* a, void* b, void* c, void* d)
{
    (void)a; (void)b; (void)c; (void)d;
    return (int)g_stubValue;
}

static int in_gameassembly(void* p)
{
    HMODULE ga = GetModuleHandleA("GameAssembly.dll");
    if (!ga || !p) return 0;
    const unsigned char* base = (const unsigned char*)ga;
    const unsigned char* pe = base + *(const unsigned int*)(base + 0x3C);
    unsigned int size = *(const unsigned int*)(pe + 0x50);   /* SizeOfImage */
    return (p >= (void*)base) && (p < (void*)(base + size));
}

/* N.hook_const("Ns.Type", "Method", argc, value) -> "ok" | error string
   Patches the method so it immediately returns `value` (bool/int). */
static int L_hook_const(lua_State* L)
{
    size_t nl = 0;
    const char* tn = p_tolstring(L, 1, &nl);
    size_t nl2 = 0;
    const char* mn = p_tolstring(L, 2, &nl2);
    int argc = (int)p_tointegerx(L, 3, NULL);
    int value = (int)p_tointegerx(L, 4, NULL);
    if (!tn || !mn) { p_pushstring(L, "bad args"); return 1; }

    Il2CppClass k = find_class(tn);
    if (!k) { p_pushstring(L, "class not found"); return 1; }
    MethodInfo m = p_class_get_method_from_name ? p_class_get_method_from_name(k, mn, argc) : NULL;
    if (!m) { p_pushstring(L, "method not found"); return 1; }

    void* fn = NULL;
    __try { fn = *(void**)m; }                  /* Il2CppMethodInfo.methodPointer @0 */
    __except (EXCEPTION_EXECUTE_HANDLER) { fn = NULL; }
    if (!fn) { p_pushstring(L, "no methodPointer"); return 1; }
    if (!in_gameassembly(fn)) { p_pushstring(L, "methodPointer outside GameAssembly"); return 1; }

    g_stubValue = value;
    void* tramp = xhook_install(fn, (void*)stub_const);
    if (!tramp) { p_pushstring(L, "inline hook refused"); return 1; }
    p_pushstring(L, "ok");
    return 1;
}

/* utilities used by apply_clothes */
static Il2CppObject* get_field_obj(Il2CppObject* obj, const char* field)
{
    if (!obj) return NULL;
    Il2CppClass k = p_object_get_class(obj);
    if (!k || !p_class_get_field_from_name) return NULL;
    FieldInfo f = p_class_get_field_from_name(k, field);
    if (!f) return NULL;
    return p_field_get_value_object(f, obj);
}

static Il2CppObject* static_property_obj(Il2CppClass k, const char* prop)
{
    if (!k || !p_class_get_property_from_name) return NULL;
    PropertyInfo_ pr = p_class_get_property_from_name(k, prop);
    MethodInfo gm = (pr && p_property_get_get_method) ? p_property_get_get_method(pr) : NULL;
    if (!gm) return NULL;
    Il2CppObject* exc = NULL;
    return p_runtime_invoke(gm, NULL, NULL, &exc);
}

static int call_int1(Il2CppObject* obj, const char* method, int arg, const char** errOut)
{
    if (!obj) { if (errOut) *errOut = "null target"; return 0; }
    Il2CppClass k = p_object_get_class(obj);
    MethodInfo m = (k && p_class_get_method_from_name) ? p_class_get_method_from_name(k, method, 1) : NULL;
    if (!m) { if (errOut) *errOut = method; return 0; }
    int v = arg;
    void* params[1];
    params[0] = &v;
    Il2CppObject* exc = NULL;
    p_runtime_invoke(m, obj, params, (void*)&exc);
    return exc ? 0 : 1;
}

static int call_obj1(Il2CppObject* obj, const char* method, Il2CppObject* arg, const char** errOut)
{
    if (!obj) { if (errOut) *errOut = "null target"; return 0; }
    Il2CppClass k = p_object_get_class(obj);
    MethodInfo m = (k && p_class_get_method_from_name) ? p_class_get_method_from_name(k, method, 1) : NULL;
    if (!m) { if (errOut) *errOut = method; return 0; }
    void* params[1];
    params[0] = &arg;
    Il2CppObject* exc = NULL;
    p_runtime_invoke(m, obj, params, (void*)&exc);
    return exc ? 0 : 1;
}

/* ------------------------------------------------------------------ local-save patch */
static int call_void0(Il2CppObject* obj, const char* method)
{
    if (!obj) return 0;
    Il2CppClass k = p_object_get_class(obj);
    MethodInfo m = (k && p_class_get_method_from_name) ? p_class_get_method_from_name(k, method, 0) : NULL;
    if (!m) return 0;
    Il2CppObject* exc = NULL;
    p_runtime_invoke(m, obj, NULL, (void*)&exc);
    return exc ? 0 : 1;
}

static void stub_void(void* a, void* b, void* c, void* d)
{
    (void)a; (void)b; (void)c; (void)d;
}

/* IL2CPP method entries are often tiny thunks:  E9 rel32   or   FF 25 rel32   or  48 FF 25 rel32.
   Follow them to the real body, otherwise the inline hooker refuses to relocate the jmp. */
static void* follow_thunk(void* p)
{
    for (int hop = 0; hop < 8 && p; hop++) {
        unsigned char* c = (unsigned char*)p;
        void* next = NULL;
        __try {
            if (c[0] == 0xE9) {
                next = (void*)(c + 5 + *(int*)(c + 1));
            } else if (c[0] == 0xFF && c[1] == 0x25) {
                void** slot = (void**)(c + 6 + *(int*)(c + 2));
                next = *slot;
            } else if (c[0] == 0x48 && c[1] == 0xFF && c[2] == 0x25) {
                void** slot = (void**)(c + 7 + *(int*)(c + 3));
                next = *slot;
            }
        } __except (EXCEPTION_EXECUTE_HANDLER) { next = NULL; }
        if (!next || next == p) break;
        p = next;
    }
    return p;
}

static void log_bytes(const char* tag, void* p, int n)
{
    unsigned char* c = (unsigned char*)p;
    char buf[64] = { 0 };
    int o = 0;
    __try {
        for (int i = 0; i < n && o < 50; i++)
            o += _snprintf_s(buf + o, sizeof(buf) - o, _TRUNCATE, "%02X ", c[i]);
    } __except (EXCEPTION_EXECUTE_HANDLER) { }
    LNLOG("%s @ %p: %s", tag, p, buf);
}

static void* install_stub(const char* typeName, const char* method, int argc, void* detour,
                          const char** errOut)
{
    Il2CppClass k = find_class(typeName);
    if (!k) { *errOut = "class not found"; return NULL; }
    MethodInfo m = p_class_get_method_from_name ? p_class_get_method_from_name(k, method, argc) : NULL;
    if (!m) { *errOut = "method not found"; return NULL; }
    void* fn = NULL;
    __try { fn = *(void**)m; } __except (EXCEPTION_EXECUTE_HANDLER) { fn = NULL; }
    if (!fn) { *errOut = "no methodPointer"; return NULL; }
    if (!in_gameassembly(fn)) { *errOut = "methodPointer outside GameAssembly"; return NULL; }
    void* body = follow_thunk(fn);
    if (body != fn) {
        LNLOG("%s.%s: followed thunk %p -> %p", typeName, method, fn, body);
        if (!in_gameassembly(body)) { *errOut = "thunk target outside GameAssembly"; return NULL; }
        fn = body;
    }
    void* tramp = xhook_install(fn, detour);
    if (!tramp) {
        log_bytes("hook refused, prologue", fn, 16);
        *errOut = "inline hook refused";
        return NULL;
    }
    *errOut = NULL;
    return tramp;
}

/* N.hook_void("Ns.Type", "Method", 0) -> "ok" | error : makes it a no-op */
static int L_hook_void(lua_State* L)
{
    size_t n1 = 0, n2 = 0;
    const char* tn = p_tolstring(L, 1, &n1);
    const char* mn = p_tolstring(L, 2, &n2);
    int argc = (int)p_tointegerx(L, 3, NULL);
    if (!tn || !mn) { p_pushstring(L, "bad args"); return 1; }
    const char* err = NULL;
    void* tramp = install_stub(tn, mn, argc, (void*)stub_void, &err);
    p_pushstring(L, tramp ? "ok" : (err ? err : "failed"));
    return 1;
}


/* ------------------------------------------------------------------ discovery */
/* N.scan_types("substring") -> sequence of "Namespace.Type" (case-insensitive substring) */
static int L_scan_types(lua_State* L)
{
    size_t n = 0;
    const char* pat = p_tolstring(L, 1, &n);
    p_createtable(L, 16, 0);
    if (!pat || !p_domain_get || !p_domain_get_assemblies || !p_image_get_class_count) return 1;

    char lowpat[128];
    size_t pl = strlen(pat);
    if (pl >= sizeof(lowpat)) pl = sizeof(lowpat) - 1;
    for (size_t i = 0; i < pl; i++) {
        char c = pat[i];
        lowpat[i] = (c >= 'A' && c <= 'Z') ? (char)(c - 'A' + 'a') : c;
    }
    lowpat[pl] = 0;

    void* dom = p_domain_get();
    size_t nAsm = 0;
    const void** asms = p_domain_get_assemblies(dom, &nAsm);
    if (!asms) return 1;

    int out = 1;
    __try {
        for (size_t a = 0; a < nAsm; a++) {
            void* img = p_assembly_get_image(asms[a]);
            if (!img) continue;
            size_t cnt = p_image_get_class_count(img);
            for (size_t c = 0; c < cnt; c++) {
                Il2CppClass k = p_image_get_class(img, c);
                if (!k) continue;
                const char* nm = p_class_get_name(k);
                const char* ns = p_class_get_namespace ? p_class_get_namespace(k) : "";
                if (!nm) continue;
                char full[512];
                if (ns && ns[0]) _snprintf_s(full, sizeof(full), _TRUNCATE, "%s.%s", ns, nm);
                else             _snprintf_s(full, sizeof(full), _TRUNCATE, "%s", nm);
                char low[512];
                size_t fl = strlen(full);
                if (fl >= sizeof(low)) fl = sizeof(low) - 1;
                for (size_t i = 0; i < fl; i++) {
                    char ch = full[i];
                    low[i] = (ch >= 'A' && ch <= 'Z') ? (char)(ch - 'A' + 'a') : ch;
                }
                low[fl] = 0;
                if (strstr(low, lowpat)) {
                    p_pushstring(L, full);
                    p_rawseti(L, -2, out++);
                    if (out > 400) return 1;
                }
            }
        }
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        return 1;
    }
    return 1;
}

/* N.diag_find("Ns.Type") -> human readable diagnosis of the FindObjectsOfType path */
static int L_diag_find_OLD(lua_State* L)
{
    size_t n = 0;
    const char* s = p_tolstring(L, 1, &n);
    char msg[512];
    if (!s) { p_pushstring(L, "no arg"); return 1; }
    Il2CppClass k = find_class(s);
    if (!k) { p_pushstring(L, "class not found"); return 1; }
    if (!g_object_class) { p_pushstring(L, "UnityEngine.Object class not found"); return 1; }
    MethodInfo m = p_class_get_method_from_name ? p_class_get_method_from_name(g_object_class, "FindObjectsOfType", 1) : NULL;
    if (!m) {
        MethodInfo m2 = p_class_get_method_from_name ? p_class_get_method_from_name(g_object_class, "FindObjectsOfType", 2) : NULL;
        _snprintf_s(msg, sizeof(msg), _TRUNCATE, "FindObjectsOfType(1)=NULL FindObjectsOfType(2)=%s", m2 ? "ok" : "NULL");
        p_pushstring(L, msg);
        return 1;
    }
    Il2CppObject* typeObj = NULL;
    __try { typeObj = p_type_get_object(p_class_get_type(k)); }
    __except (EXCEPTION_EXECUTE_HANDLER) { typeObj = NULL; }
    if (!typeObj) { p_pushstring(L, "type object NULL"); return 1; }

    void* args[1];
    args[0] = &typeObj;
    Il2CppObject* exc = NULL;
    Il2CppObject* arr = p_runtime_invoke(m, NULL, args, (void*)&exc);
    size_t len = (arr && p_array_length) ? p_array_length(arr) : 0;
    _snprintf_s(msg, sizeof(msg), _TRUNCATE, "method=ok exc=%s array=%s length=%zu",
                exc ? "yes" : "no", arr ? "yes" : "NULL", len);
    p_pushstring(L, msg);
    return 1;
}

/* N.patch_bytes("Ns.Type", "Method", argc, "B001C3") -> raw byte patch at the method entry.
   Used for trivially forced returns (mov al,1; ret) where an inline hook is impossible. */
static int L_patch_bytes(lua_State* L)
{
    size_t n = 0;
    const char* tn_ = p_tolstring(L, 1, &n);
    const char* mn_ = p_tolstring(L, 2, &n);
    int argc = (int)p_tointegerx(L, 3, NULL);
    const char* hex = p_tolstring(L, 4, &n);
    if (!tn_ || !mn_ || !hex) { p_pushstring(L, "bad args"); return 1; }

    Il2CppClass k = find_class(tn_);
    if (!k) { p_pushstring(L, "class not found"); return 1; }
    MethodInfo m = p_class_get_method_from_name ? p_class_get_method_from_name(k, mn_, argc) : NULL;
    if (!m) { p_pushstring(L, "method not found"); return 1; }
    void* fn = *(void**)m;
    if (!in_gameassembly(fn)) { p_pushstring(L, "methodPointer outside GameAssembly"); return 1; }
    void* body = follow_thunk(fn);

    int len = 0;
    unsigned char bytes[32];
    for (const char* h = hex; h[0] && h[1] && len < (int)sizeof(bytes); h += 2) {
        int hi = h[0] <= '9' ? h[0] - '0' : (h[0] | 32) - 'a' + 10;
        int lo = h[1] <= '9' ? h[1] - '0' : (h[1] | 32) - 'a' + 10;
        if (hi < 0 || hi > 15 || lo < 0 || lo > 15) { p_pushstring(L, "bad hex"); return 1; }
        bytes[len++] = (unsigned char)((hi << 4) | lo);
    }
    if (len == 0) { p_pushstring(L, "empty patch"); return 1; }

    DWORD old = 0;
    if (!VirtualProtect(body, (SIZE_T)(len < 16 ? 16 : len), PAGE_EXECUTE_READWRITE, &old)) {
        p_pushstring(L, "VirtualProtect failed"); return 1;
    }
    __try { memcpy(body, bytes, (size_t)len); } __except (EXCEPTION_EXECUTE_HANDLER) {
        VirtualProtect(body, (SIZE_T)(len < 16 ? 16 : len), old, &old);
        p_pushstring(L, "write fault");
        return 1;
    }
    VirtualProtect(body, (SIZE_T)(len < 16 ? 16 : len), old, &old);
    FlushInstructionCache(GetCurrentProcess(), body, (SIZE_T)len);

    LNLOG("patched %s.%s at %p with %d bytes", tn_, mn_, body, len);
    char msg[128];
    _snprintf_s(msg, sizeof(msg), _TRUNCATE, "ok %p %d bytes", body, len);
    p_pushstring(L, msg);
    return 1;
}

/* N.find_objects("Ns.Type", "nameSubstring") -> light userdata pointers of live components.
   Distinct from find_all: resolves the Type object and matches Component.get_name. */
static int L_find_objects_impl_UNUSED(lua_State* L)
{
    size_t n = 0;
    const char* tname = p_tolstring(L, 1, &n);
    const char* filter = p_tolstring(L, 2, &n);
    p_createtable(L, 8, 0);
    if (!tname || !g_object_class) return 1;

    Il2CppClass k = find_class(tname);
    if (!k) return 1;

    MethodInfo m = p_class_get_method_from_name ? p_class_get_method_from_name(g_object_class, "FindObjectsOfType", 1) : NULL;
    if (!m) return 1;

    Il2CppObject* typeObj = NULL;
    __try { typeObj = p_type_get_object(p_class_get_type(k)); } __except (EXCEPTION_EXECUTE_HANDLER) { return 1; }
    if (!typeObj) return 1;

    void* args[1];
    args[0] = &typeObj;
    Il2CppObject* exc = NULL;
    Il2CppObject* arr = p_runtime_invoke(m, NULL, args, (void*)&exc);
    if (!arr || exc) return 1;

    size_t len = p_array_length ? p_array_length(arr) : 0;
    int out = 1;
    for (size_t i = 0; i < len && out <= 400; i++) {
        Il2CppObject* obj = NULL;
        __try { obj = *(Il2CppObject**)((char*)arr + 32 + i * sizeof(void*)); } __except (EXCEPTION_EXECUTE_HANDLER) { break; }
        if (!obj) continue;
        {
            Il2CppClass chk = NULL;
            __try { chk = p_object_get_class(obj); } __except (EXCEPTION_EXECUTE_HANDLER) { chk = NULL; }
            if (!chk) continue;
        }
        if (filter && filter[0]) {
            Il2CppClass oc = p_object_get_class(obj);
            MethodInfo gn = p_class_get_method_from_name ? p_class_get_method_from_name(oc, "get_name", 0) : NULL;
            if (!gn) {
                /* name lives on UnityEngine.Object; look up through the parent chain */
                Il2CppClass walk = oc;
                for (int d = 0; d < 10 && walk && !gn; d++) {
                    gn = p_class_get_method_from_name ? p_class_get_method_from_name(walk, "get_name", 0) : NULL;
                    walk = (!gn && p_class_get_parent) ? p_class_get_parent(walk) : NULL;
                }
            }
            if (gn) {
                Il2CppObject* nmExc = NULL;
                Il2CppObject* nmObj = p_runtime_invoke(gn, obj, NULL, (void*)&nmExc);
                char nmb[256]; nmb[0] = 0;
                if (nmObj && !nmExc) {
                    __try {
                        int ln = *(int*)((char*)nmObj + 16);
                        int o = 0;
                        for (int c = 0; c < ln && o < (int)sizeof(nmb) - 2; c++) {
                            unsigned short ch = *(unsigned short*)((char*)nmObj + 20 + c * 2);
                            if (ch < 0x80) nmb[o++] = (char)ch;
                        }
                        nmb[o] = 0;
                    } __except (EXCEPTION_EXECUTE_HANDLER) { nmb[0] = 0; }
                }
                if (!strstr(nmb, filter)) continue;
            }
        }
        p_pushlightud(L, obj);
        p_rawseti(L, -2, out++);
    }
    return 1;
}

/* N.signature("Ns.Type", "Method", argc) -> "ret (p0, p1, ...)" so callers stop guessing */
static int L_signature_impl(lua_State* L)
{
    size_t n = 0;
    const char* tn_ = p_tolstring(L, 1, &n);
    const char* mn_ = p_tolstring(L, 2, &n);
    int argc = (int)p_tointegerx(L, 3, NULL);
    char buf[512] = { 0 };
    if (!tn_ || !mn_) { p_pushstring(L, "bad args"); return 1; }
    Il2CppClass k = find_class(tn_);
    if (!k) { p_pushstring(L, "class not found"); return 1; }
    Il2CppClass walk = k;
    MethodInfo m = NULL;
    for (int d = 0; d < 10 && walk && !m; d++) {
        m = p_class_get_method_from_name ? p_class_get_method_from_name(walk, mn_, argc) : NULL;
        if (!m && p_class_get_parent) walk = p_class_get_parent(walk);
    }
    if (!m) { p_pushstring(L, "method not found"); return 1; }
    int o = 0;
    if (p_method_get_return_type) {
        o += _snprintf_s(buf + o, sizeof(buf) - o, _TRUNCATE, "%s(", tn(p_method_get_return_type(m)));
    } else {
        o += _snprintf_s(buf + o, sizeof(buf) - o, _TRUNCATE, "?(");
    }
    for (int i = 0; i < argc; i++) {
        const void* pt = p_method_get_param ? p_method_get_param(m, (unsigned int)i) : NULL;
        const char* pn = pt ? tn(pt) : "?";
        o += _snprintf_s(buf + o, sizeof(buf) - o, _TRUNCATE, "%s%s", i ? ", " : "", pn);
    }
    _snprintf_s(buf + o, sizeof(buf) - o, _TRUNCATE, ")");
    p_pushstring(L, buf);
    return 1;
}

/* SEH shell: a fault inside must never take the process down */


static int L_signature(lua_State* L)
{
    __try { return L_signature_impl(L); }
    __except (EXCEPTION_EXECUTE_HANDLER) { p_pushstring(L, "fault in signature"); return 1; }
}
/* ------------------------------------------------------------------ DISABLED FOR SAFETY */
/* These three caused hard crashes in the shipping game. They now refuse to run. */
static int L_find_objects(lua_State* L)
{
    p_pushstring(L, "find_objects DISABLED for safety");
    return 1;
}

static int L_diag_find(lua_State* L)
{
    p_pushstring(L, "diag_find DISABLED for safety");
    return 1;
}

/* (public copy: the outfit, avatar-part and hero-spawn helpers of the private tree are left out) */
/* ------------------------------------------------------------------ init */
int luanative_init(HMODULE xlua, HMODULE ga)
{
    if (!xlua || !ga) return 0;
#define LR(v, n) v = (void*)GetProcAddress(xlua, n)
    LR(p_pushcclosure, "lua_pushcclosure");
    LR(p_createtable, "lua_createtable");
    LR(p_setfield, "lua_setfield");
    LR(p_setglobal, "lua_setglobal");
    LR(p_pushlightud, "lua_pushlightuserdata");
    LR(p_pushinteger, "lua_pushinteger");
    LR(p_pushnumber, "lua_pushnumber");
    LR(p_pushboolean, "lua_pushboolean");
    LR(p_pushstring, "lua_pushstring");
    LR(p_touserdata, "lua_touserdata");
    LR(p_tointegerx, "lua_tointegerx");
    LR(p_tonumberx, "lua_tonumberx");
    LR(p_toboolean, "lua_toboolean");
    LR(p_tolstring, "lua_tolstring");
    LR(p_type, "lua_type");
    LR(p_gettop, "lua_gettop");
    LR(p_settop, "lua_settop");
    LR(p_pushnil, "lua_pushnil");
    LR(p_rawseti, "lua_rawseti");
#undef LR
#define GR(v, n) do { v = (void*)GetProcAddress(ga, n); } while (0)
    GR(p_class_from_name, "il2cpp_class_from_name");
    GR(p_assembly_get_image, "il2cpp_assembly_get_image");
    GR(p_domain_get_assemblies, "il2cpp_domain_get_assemblies");
    GR(p_domain_get, "il2cpp_domain_get");
    GR(p_class_get_name, "il2cpp_class_get_name");
    GR(p_class_get_parent, "il2cpp_class_get_parent");
    GR(p_class_get_namespace, "il2cpp_class_get_namespace");
    GR(p_object_get_class, "il2cpp_object_get_class");
    GR(p_class_get_method_from_name, "il2cpp_class_get_method_from_name");
    GR(p_method_get_param_count, "il2cpp_method_get_param_count");
    GR(p_method_get_param, "il2cpp_method_get_param");
    GR(p_method_get_return_type, "il2cpp_method_get_return_type");
    GR(p_type_get_name, "il2cpp_type_get_name");
    GR(p_runtime_invoke, "il2cpp_runtime_invoke");
    GR(p_string_new, "il2cpp_string_new");
    GR(p_object_unbox, "il2cpp_object_unbox");
    GR(p_class_get_field_from_name, "il2cpp_class_get_field_from_name");
    GR(p_field_get_value_object, "il2cpp_field_get_value_object");
    GR(p_field_set_value, "il2cpp_field_set_value");
    GR(p_field_static_get_value, "il2cpp_field_static_get_value");
    GR(p_field_static_set_value, "il2cpp_field_static_set_value");
    GR(p_type_get_object, "il2cpp_type_get_object");
    GR(p_class_get_type, "il2cpp_class_get_type");
    GR(p_class_get_fields, "il2cpp_class_get_fields");
    GR(p_field_get_name, "il2cpp_field_get_name");
    GR(p_class_get_methods, "il2cpp_class_get_methods");
    GR(p_method_get_name, "il2cpp_method_get_name");
    GR(p_class_get_properties, "il2cpp_class_get_properties");
    GR(p_property_get_name, "il2cpp_property_get_name");
    GR(p_class_get_property_from_name, "il2cpp_class_get_property_from_name");
    GR(p_property_get_get_method, "il2cpp_property_get_get_method");
    GR(p_array_length, "il2cpp_array_length");
    GR(p_domain_assembly_open, "il2cpp_domain_assembly_open");
    GR(p_image_get_class_count, "il2cpp_image_get_class_count");
    GR(p_image_get_class, "il2cpp_image_get_class");
#undef GR
    if (p_class_from_name) g_object_class = find_class("UnityEngine.Object");
    return (p_pushcclosure && p_class_from_name) ? 1 : 0;
}

void luanative_register(lua_State* L)
{
    if (!p_createtable || !L) return;
    p_createtable(L, 0, 12);
#define REG(n, f) do { p_pushcclosure(L, f, 0); p_setfield(L, -2, n); } while (0)
    REG("class", L_class);
    REG("find", L_find);
    REG("name", L_name);
    REG("call", L_call);
    REG("scall", L_scall);
    REG("get", L_get);
    REG("set", L_set);
    REG("sget", L_sget);
    REG("sset", L_sset);
    REG("fields", L_fields);
    REG("methods", L_methods);
    REG("props", L_props);
    REG("enum", L_enum);
    REG("find_all", L_find_all);
    REG("array_len", L_array_len);
    REG("array_get", L_array_get);
    REG("hook_const", L_hook_const);
    REG("hook_void", L_hook_void);
    REG("scan_types", L_scan_types);
    REG("diag_find", L_diag_find);
    REG("patch_bytes", L_patch_bytes);
    REG("find_objects", L_find_objects);
    REG("signature", L_signature);
#undef REG
    p_setglobal(L, "LUAMOD_NATIVE");
}