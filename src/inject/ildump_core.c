/*
 * ildump_core.c -- runtime IL2CPP metadata dump (type/method/field/property names).
 *
 * The game's IL2CPP build strips managed reflection metadata, so
 * System.Type.GetMethods()/GetFields() return empty arrays (also through xLua).
 * GameAssembly.dll however exports the whole il2cpp_* API, and IL2CPP's runtime
 * metadata is decrypted in memory, so names are available there.
 *
 * This file is linked into the loader (ap_luamod.dll) and also into the standalone
 * ildump.dll; it only needs a module dir to write its output.
 */
#define WIN32_LEAN_AND_MEAN
#define _CRT_SECURE_NO_WARNINGS
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdarg.h>
#include <string.h>
#include <time.h>
#include "ildump_core.h"

typedef void* Il2CppDomain;
typedef void* Il2CppImage;
typedef void* Il2CppClass;
typedef void* MethodInfo;
typedef void* FieldInfo;
typedef void* PropertyInfo;
typedef void* Il2CppType;

static Il2CppDomain   (*p_domain_get)(void);
static void*          (*p_thread_attach)(Il2CppDomain);
static const void**   (*p_domain_get_assemblies)(Il2CppDomain, size_t*);
static Il2CppImage    (*p_assembly_get_image)(const void*);
static const char*    (*p_image_get_name)(Il2CppImage);
static size_t         (*p_image_get_class_count)(Il2CppImage);
static Il2CppClass    (*p_image_get_class)(Il2CppImage, size_t);
static const char*    (*p_class_get_name)(Il2CppClass);
static const char*    (*p_class_get_namespace)(Il2CppClass);
static Il2CppClass    (*p_class_get_parent)(Il2CppClass);
static MethodInfo     (*p_class_get_methods)(Il2CppClass, void**);
static const char*    (*p_method_get_name)(MethodInfo);
static unsigned int   (*p_method_get_param_count)(MethodInfo);
static Il2CppType     (*p_method_get_param)(MethodInfo, unsigned int);
static Il2CppType     (*p_method_get_return_type)(MethodInfo);
static char*          (*p_type_get_name)(Il2CppType);
static FieldInfo      (*p_class_get_fields)(Il2CppClass, void**);
static const char*    (*p_field_get_name)(FieldInfo);
static Il2CppType     (*p_field_get_type)(FieldInfo);
static PropertyInfo   (*p_class_get_properties)(Il2CppClass, void**);
static const char*    (*p_property_get_name)(PropertyInfo);
static Il2CppType     (*p_property_get_type)(PropertyInfo);

static char  g_log[MAX_PATH];
static FILE* g_out;
static int   g_all;                       /* 1 = dump every class */

static const char* KEYWORDS[] = {
    "costume", "wardrobe", "dress", "clothes", "cloth", "skin", "hair",
    "avatar", "outfit", "appearance", "modelpart", "bodypart", "garment",
};
#define NKEY (sizeof(KEYWORDS)/sizeof(KEYWORDS[0]))

static void logf_(const char* fmt, ...)
{
    char buf[2048];
    va_list ap;
    va_start(ap, fmt);
    _vsnprintf_s(buf, sizeof(buf), _TRUNCATE, fmt, ap);
    va_end(ap);
    FILE* f = fopen(g_log, "a");
    if (!f) return;
    time_t t = time(NULL);
    struct tm lt;
    localtime_s(&lt, &t);
    fprintf(f, "[%02d:%02d:%02d] %s\n", lt.tm_hour, lt.tm_min, lt.tm_sec, buf);
    fclose(f);
}

static int name_matches(const char* s)
{
    if (g_all) return 1;
    if (!s) return 0;
    char low[512];
    size_t n = strlen(s);
    if (n >= sizeof(low)) n = sizeof(low) - 1;
    for (size_t i = 0; i < n; i++) {
        char c = s[i];
        low[i] = (c >= 'A' && c <= 'Z') ? (char)(c - 'A' + 'a') : c;
    }
    low[n] = 0;
    for (size_t k = 0; k < NKEY; k++)
        if (strstr(low, KEYWORDS[k])) return 1;
    return 0;
}

static const char* tname(Il2CppType t)
{
    if (!t || !p_type_get_name) return "?";
    char* s = p_type_get_name(t);
    return s ? s : "?";
}

static int resolve(HMODULE ga)
{
    int missing = 0;
#define R(v, n) do { v = (void*)GetProcAddress(ga, n); if (!v) { logf_("missing export: %s", n); missing++; } } while (0)
    R(p_domain_get, "il2cpp_domain_get");
    R(p_thread_attach, "il2cpp_thread_attach");
    R(p_domain_get_assemblies, "il2cpp_domain_get_assemblies");
    R(p_assembly_get_image, "il2cpp_assembly_get_image");
    R(p_image_get_name, "il2cpp_image_get_name");
    R(p_image_get_class_count, "il2cpp_image_get_class_count");
    R(p_image_get_class, "il2cpp_image_get_class");
    R(p_class_get_name, "il2cpp_class_get_name");
    R(p_class_get_namespace, "il2cpp_class_get_namespace");
    R(p_class_get_parent, "il2cpp_class_get_parent");
    R(p_class_get_methods, "il2cpp_class_get_methods");
    R(p_method_get_name, "il2cpp_method_get_name");
    R(p_method_get_param_count, "il2cpp_method_get_param_count");
    R(p_method_get_param, "il2cpp_method_get_param");
    R(p_method_get_return_type, "il2cpp_method_get_return_type");
    R(p_type_get_name, "il2cpp_type_get_name");
    R(p_class_get_fields, "il2cpp_class_get_fields");
    R(p_field_get_name, "il2cpp_field_get_name");
    R(p_field_get_type, "il2cpp_field_get_type");
    R(p_class_get_properties, "il2cpp_class_get_properties");
    R(p_property_get_name, "il2cpp_property_get_name");
    R(p_property_get_type, "il2cpp_property_get_type");
#undef R
    return missing;
}

int ildump_run(const char* modDir)
{
    _snprintf_s(g_log, MAX_PATH, _TRUNCATE, "%s\\ildump.log", modDir);

    HMODULE ga = NULL;
    for (int i = 0; i < 600 && !ga; i++) { ga = GetModuleHandleA("GameAssembly.dll"); if (!ga) Sleep(100); }
    if (!ga) { logf_("GameAssembly.dll not loaded"); return -1; }

    int missing = resolve(ga);
    logf_("=== ildump: GameAssembly @ %p, %d exports missing ===", (void*)ga, missing);
    if (missing > 2) { logf_("too many missing exports, abort"); return -1; }

    Il2CppDomain dom = NULL;
    for (int i = 0; i < 600 && !dom; i++) { dom = p_domain_get ? p_domain_get() : NULL; if (!dom) Sleep(100); }
    if (!dom) { logf_("il2cpp_domain_get kept returning NULL, abort"); return -1; }
    if (p_thread_attach) p_thread_attach(dom);
    logf_("domain ok @ %p", dom);

    char dumpPath[MAX_PATH];
    _snprintf_s(dumpPath, MAX_PATH, _TRUNCATE, "%s\\il2cpp_api.txt", modDir);
    g_out = fopen(dumpPath, "w");
    if (!g_out) { logf_("cannot open %s", dumpPath); return -1; }

    char env[8] = { 0 };
    if (GetEnvironmentVariableA("ILD_DUMP_ALL", env, sizeof(env)) > 0 && env[0] == '1') {
        g_all = 1; logf_("mode: ALL classes");
    } else {
        g_all = 0; logf_("mode: keyword filter");
    }

    fprintf(g_out, "# runtime IL2CPP metadata dump via il2cpp_* API (managed reflection is stripped in this build)\n");
    fprintf(g_out, "# format:  ### <Namespace.Type> [assembly] / M method(params) / F field : type / P property : type\n");

    size_t nAsm = 0;
    const void** asms = p_domain_get_assemblies(dom, &nAsm);
    logf_("assemblies: %zu", nAsm);

    size_t classes = 0, dumped = 0;
    /* il2cpp is walked from a foreign thread at boot time: if anything faults we must
       log it instead of taking the game down with us. */
    __try {
    for (size_t a = 0; a < nAsm; a++) {
        Il2CppImage img = p_assembly_get_image(asms[a]);
        if (!img) continue;
        const char* imgName = p_image_get_name ? p_image_get_name(img) : "?";
        size_t nClass = p_image_get_class_count ? p_image_get_class_count(img) : 0;
        for (size_t c = 0; c < nClass; c++) {
            Il2CppClass k = p_image_get_class(img, c);
            if (!k) continue;
            classes++;
            const char* nm = p_class_get_name(k);
            if (!nm) continue;
            const char* ns = p_class_get_namespace ? p_class_get_namespace(k) : "";
            char full[512];
            if (ns && ns[0]) _snprintf_s(full, sizeof(full), _TRUNCATE, "%s.%s", ns, nm);
            else             _snprintf_s(full, sizeof(full), _TRUNCATE, "%s", nm);
            if ((classes % 5000) == 0) logf_("progress: %zu classes scanned, %zu matched", classes, dumped);
            if (!name_matches(full)) continue;

            dumped++;
            fprintf(g_out, "\n### %s   [%s]\n", full, imgName ? imgName : "?");
            if (p_class_get_parent) {
                Il2CppClass par = p_class_get_parent(k);
                if (par) {
                    const char* pn = p_class_get_name(par);
                    const char* pns = p_class_get_namespace(par);
                    fprintf(g_out, "# base: %s%s%s\n",
                            (pns && pns[0]) ? pns : "", (pns && pns[0]) ? "." : "", pn ? pn : "?");
                }
            }

            void* it = NULL;
            MethodInfo m;
            while ((m = p_class_get_methods(k, &it)) != NULL) {
                fprintf(g_out, "  M %s(", p_method_get_name(m) ? p_method_get_name(m) : "?");
                unsigned int pc = p_method_get_param_count ? p_method_get_param_count(m) : 0;
                for (unsigned int i = 0; i < pc; i++)
                    fprintf(g_out, "%s%s", i ? ", " : "", tname(p_method_get_param(m, i)));
                fprintf(g_out, ") -> %s\n", p_method_get_return_type ? tname(p_method_get_return_type(m)) : "?");
            }

            it = NULL;
            FieldInfo fld;
            while ((fld = p_class_get_fields(k, &it)) != NULL)
                fprintf(g_out, "  F %s : %s\n", p_field_get_name(fld) ? p_field_get_name(fld) : "?", tname(p_field_get_type(fld)));

            it = NULL;
            PropertyInfo pr;
            while ((pr = p_class_get_properties(k, &it)) != NULL)
                fprintf(g_out, "  P %s : %s\n", p_property_get_name(pr) ? p_property_get_name(pr) : "?",
                        p_property_get_type ? tname(p_property_get_type(pr)) : "(type unavailable)");
        }
    }
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        logf_("FAULT while walking il2cpp metadata (code 0x%08lx) after %zu classes / %zu matched",
             GetExceptionCode(), classes, dumped);
    }
    fclose(g_out);
    g_out = NULL;
    logf_("done: %zu classes scanned, %zu matched -> %s", classes, dumped, dumpPath);
    return (int)dumped;
}
