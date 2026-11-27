/* hook_x64.h -- minimal, self-contained x64 inline hook.
 *
 *   void* orig = xhook_install(target, detour);
 *   if (orig) -> call ((fn)orig)(args...) to run the original code.
 *
 * Strategy: copy whole instructions from the target prologue into a RWX trampoline,
 * then append `mov rax,<target+len>; jmp rax`.  The target itself gets
 * `mov rax,<detour>; jmp rax` (12 bytes) with the leftover bytes NOP-filled.
 *
 * Instructions that would need relocation (relative jumps/calls, RIP-relative
 * operands) are rejected instead of patched, so we never silently corrupt code.
 */
#ifndef HOOK_X64_H
#define HOOK_X64_H

#ifdef __cplusplus
extern "C" {
#endif

/* returns a pointer to a callable copy of the original prologue, or NULL */
void* xhook_install(void* target, void* detour);

/* optional: remove a hook installed by xhook_install (restores prologue) */
int xhook_remove(void* target);

#ifdef __cplusplus
}
#endif

#endif
