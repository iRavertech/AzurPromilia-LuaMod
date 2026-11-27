/* ildump_core.h -- run inside an already-injected loader (no remote memory needed) */
#ifndef ILDUMP_CORE_H
#define ILDUMP_CORE_H

#ifdef __cplusplus
extern "C" {
#endif

/* Dump runtime IL2CPP metadata for costume/wardrobe related classes into
 * <modDir>\il2cpp_api.txt and log to <modDir>\ildump.log.
 * Returns the number of classes dumped, or -1 on failure. */
int ildump_run(const char* modDir);

#ifdef __cplusplus
}
#endif

#endif
