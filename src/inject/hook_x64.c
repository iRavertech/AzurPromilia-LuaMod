/* hook_x64.c -- minimal safe-ish x64 inline hooker (see hook_x64.h).
 *
 * Only the prologue instructions actually needed by MSVC/x64 function entries are
 * decoded (push/mov/sub/lea/xor/test/nop/...).  Anything we cannot relocate makes
 * xhook_install fail cleanly instead of producing a corrupted function.
 */
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdint.h>
#include <string.h>
#include "hook_x64.h"

#define MAX_PROLOGUE 48
#define PATCH_LEN    12            /* mov rax, imm64 ; jmp rax */

typedef struct {
    void*         target;
    unsigned char saved[MAX_PROLOGUE];
    size_t        copied;          /* bytes occupied by relocated instructions */
    void*         trampoline;
} hookrec_t;

#define MAX_HOOKS 32
static hookrec_t g_hooks[MAX_HOOKS];
static int       g_hookCount;

/* ------------------------------------------------------------------ decoder */
static int is_prefix(unsigned char b)
{
    switch (b) {
    case 0x66: case 0x67: case 0xF0: case 0xF2: case 0xF3:
    case 0x2E: case 0x36: case 0x3E: case 0x26: case 0x64: case 0x65:
        return 1;
    default: return 0;
    }
}

static int has_modrm(unsigned char op)
{
    /* return 0 for opcodes that carry no ModRM byte */
    if (op >= 0x40 && op <= 0x5F) return 0;                  /* REX / push / pop */
    switch (op) {
    case 0x04: case 0x05: case 0x0C: case 0x0D:
    case 0x14: case 0x15: case 0x1C: case 0x1D:
    case 0x24: case 0x25: case 0x2C: case 0x2D:
    case 0x34: case 0x35: case 0x3C: case 0x3D:
    case 0x06: case 0x07: case 0x0E: case 0x16: case 0x17: case 0x1E: case 0x1F:
    case 0x27: case 0x2F: case 0x37: case 0x3F:
    case 0x60: case 0x61: case 0x68: case 0x6A:
    case 0x70: case 0x71: case 0x72: case 0x73: case 0x74: case 0x75: case 0x76: case 0x77:
    case 0x78: case 0x79: case 0x7A: case 0x7B: case 0x7C: case 0x7D: case 0x7E: case 0x7F:
    case 0x90: case 0x98: case 0x99: case 0x9A: case 0x9B: case 0x9C: case 0x9D: case 0x9E: case 0x9F:
    case 0xA4: case 0xA5: case 0xA6: case 0xA7: case 0xAA: case 0xAB: case 0xAC: case 0xAD:
    case 0xAE: case 0xAF:
    case 0xC2: case 0xC3: case 0xC8: case 0xC9: case 0xCA: case 0xCB: case 0xCC:
    case 0xCD: case 0xCE: case 0xCF:
    case 0xD4: case 0xD5: case 0xD7:
    case 0xE0: case 0xE1: case 0xE2: case 0xE3: case 0xE4: case 0xE5: case 0xE6: case 0xE7:
    case 0xE8: case 0xE9: case 0xEA: case 0xEB:
    case 0xEC: case 0xED: case 0xEE: case 0xEF:
    case 0xF1: case 0xF4: case 0xF5:
    case 0xF8: case 0xF9: case 0xFA: case 0xFB: case 0xFC: case 0xFD:
    case 0xB0: case 0xB1: case 0xB2: case 0xB3: case 0xB4: case 0xB5: case 0xB6: case 0xB7:
    case 0xB8: case 0xB9: case 0xBA: case 0xBB: case 0xBC: case 0xBD: case 0xBE: case 0xBF:
        return 0;
    default:
        return 1;
    }
}

/* returns instruction length, or -1 if unsupported/needs relocation.
 * *rip_rel is set when the instruction encodes a relative/RIP-relative operand. */
static int insn_len(const unsigned char* p, int* rip_rel)
{
    int i = 0, opsize = 0, rex = 0;
    *rip_rel = 0;

    for (;;) {
        unsigned char b = p[i];
        if (b == 0x66 || b == 0x67 || is_prefix(b)) { i++; continue; }
        break;
    }
    /* REX */
    if (p[i] >= 0x40 && p[i] <= 0x4F) { rex = p[i]; i++; }

    unsigned char op = p[i++];

    if (op == 0x0F) {
        unsigned char op2 = p[i++];
        if (op2 >= 0x80 && op2 <= 0x8F) { *rip_rel = 1; return i + 4; }   /* jcc rel32 */
        if (op2 == 0x05 || op2 == 0x0B || op2 == 0x31 || op2 == 0xA2 || op2 == 0xC9) return i;
        goto modrm;
    }

    /* no-ModRM opcodes */
    if (op >= 0x50 && op <= 0x5F) return i;                 /* push/pop r64 */
    switch (op) {
    case 0x90: case 0x98: case 0x99: case 0x9B: case 0x9C: case 0x9D:
    case 0xC3: case 0xCB: case 0xCC: case 0xF4: case 0xF5:
    case 0xF8: case 0xF9: case 0xFA: case 0xFB: case 0xFC: case 0xFD:
        return i;
    case 0xC2: return i + 2;                                /* ret imm16 */
    case 0x68: return i + 4;                                /* push imm32 */
    case 0x6A: return i + 1;                                /* push imm8  */
    case 0xB0: case 0xB1: case 0xB2: case 0xB3:
    case 0xB4: case 0xB5: case 0xB6: case 0xB7: return i + 1;
    case 0xB8: case 0xB9: case 0xBA: case 0xBB:
    case 0xBC: case 0xBD: case 0xBE: case 0xBF:
        return i + (rex ? 8 : (opsize ? 2 : 4));
    case 0xE8: case 0xE9: *rip_rel = 1; return i + 4;        /* call/jmp rel32 */
    case 0xEB: case 0xE0: case 0xE1: case 0xE2: case 0xE3:
    case 0x70: case 0x71: case 0x72: case 0x73: case 0x74: case 0x75: case 0x76: case 0x77:
    case 0x78: case 0x79: case 0x7A: case 0x7B: case 0x7C: case 0x7D: case 0x7E: case 0x7F:
        *rip_rel = 1; return i + 1;                          /* short branches */
    default:
        break;
    }

modrm:
    {
        int imm = 0;
        if (has_modrm(op) == 0) return -1;                    /* unexpected */

        unsigned char m = p[i++];
        int mod = m >> 6, rm = m & 7;

        if (mod != 3) {
            int disp = 0;
            if (rm == 4) {                                    /* SIB */
                unsigned char sib = p[i++];
                int base = sib & 7;
                if (mod == 0 && base == 5) disp = 4;
            }
            if (mod == 0) {
                if (rm == 5) { disp = 4; *rip_rel = 1; }       /* RIP-relative disp32 */
            } else if (mod == 1) {
                disp = 1;
            } else {
                disp = 4;
            }
            i += disp;
        }

        /* immediates */
        if (op >= 0x00 && op <= 0x3D && (op & 7) <= 5 && (op & 7) >= 4) {
            imm = ((op & 7) == 4) ? 1 : (opsize ? 2 : 4);
        } else if (op >= 0x80 && op <= 0x83) {
            imm = (op == 0x81) ? (opsize ? 2 : 4) : 1;
        } else if (op == 0x69) {
            imm = opsize ? 2 : 4;
        } else if (op == 0x6B) {
            imm = 1;
        } else if (op == 0xC0 || op == 0xC1 || op == 0xC6) {
            imm = 1;
        } else if (op == 0xC7) {
            imm = opsize ? 2 : 4;
        } else if (op == 0xF6) {
            int reg = (m >> 3) & 7;
            if (reg == 0 || reg == 1) imm = 1;
        } else if (op == 0xF7) {
            int reg = (m >> 3) & 7;
            if (reg == 0 || reg == 1) imm = opsize ? 2 : 4;
        }
        return i + imm;
    }
}

/* ------------------------------------------------------------------ helpers */
static int make_writable(void* addr, size_t len, DWORD* old)
{
    return VirtualProtect(addr, len, PAGE_EXECUTE_READWRITE, old) != 0;
}

/* ------------------------------------------------------------------ api */
void* xhook_install(void* target, void* detour)
{
    if (!target || !detour) return NULL;
    if (g_hookCount >= MAX_HOOKS) return NULL;
    for (int i = 0; i < g_hookCount; i++)
        if (g_hooks[i].target == target) return g_hooks[i].trampoline;

    const unsigned char* code = (const unsigned char*)target;
    size_t copied = 0;
    while (copied < PATCH_LEN) {
        int rr = 0;
        int n = insn_len(code + copied, &rr);
        if (n < 0) return NULL;
        if (rr) return NULL;                     /* needs relocation -> refuse */
        copied += (size_t)n;
        if (copied > MAX_PROLOGUE) return NULL;
    }

    unsigned char* tramp = (unsigned char*)VirtualAlloc(NULL, copied + PATCH_LEN + 16,
                                                        MEM_COMMIT | MEM_RESERVE,
                                                        PAGE_EXECUTE_READWRITE);
    if (!tramp) return NULL;

    memcpy(tramp, code, copied);
    /* mov rax, <target + copied> ; jmp rax */
    uint64_t back = (uint64_t)((const unsigned char*)target + copied);
    unsigned char stub[PATCH_LEN] = { 0x48, 0xB8 };
    memcpy(stub + 2, &back, 8);
    stub[10] = 0xFF; stub[11] = 0xE0;
    memcpy(tramp + copied, stub, PATCH_LEN);

    hookrec_t* rec = &g_hooks[g_hookCount];
    rec->target = target;
    rec->copied = copied;
    rec->trampoline = tramp;
    memcpy(rec->saved, code, copied);

    DWORD old = 0;
    if (!make_writable(target, PATCH_LEN, &old)) { VirtualFree(tramp, 0, MEM_RELEASE); return NULL; }

    uint64_t to = (uint64_t)detour;
    unsigned char patch[PATCH_LEN] = { 0x48, 0xB8 };
    memcpy(patch + 2, &to, 8);
    patch[10] = 0xFF; patch[11] = 0xE0;
    memcpy(target, patch, PATCH_LEN);
    /* NOP-fill the rest of the displaced bytes so a stale jump can't land mid-instruction */
    if (copied > PATCH_LEN) memset((unsigned char*)target + PATCH_LEN, 0x90, copied - PATCH_LEN);

    DWORD tmp = 0;
    VirtualProtect(target, PATCH_LEN, old, &tmp);
    FlushInstructionCache(GetCurrentProcess(), target, copied);

    g_hookCount++;
    return tramp;
}

int xhook_remove(void* target)
{
    for (int i = 0; i < g_hookCount; i++) {
        hookrec_t* rec = &g_hooks[i];
        if (rec->target != target) continue;
        DWORD old = 0;
        if (!make_writable(target, rec->copied, &old)) return 0;
        memcpy(target, rec->saved, rec->copied);
        DWORD tmp = 0;
        VirtualProtect(target, rec->copied, old, &tmp);
        FlushInstructionCache(GetCurrentProcess(), target, rec->copied);
        VirtualFree(rec->trampoline, 0, MEM_RELEASE);
        rec->target = NULL;
        rec->trampoline = NULL;
        return 1;
    }
    return 0;
}
