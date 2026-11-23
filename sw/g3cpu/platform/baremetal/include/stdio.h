/*
 * MacG3 bare-metal: the few stdio calls of the JIT lock-step validator
 * (jitc_lockstep.cc, g3cpu_fw_jitromls.bin). Output goes to the firmware
 * log ring; there are no files.
 */
#ifndef MACG3_BM_STDIO_H
#define MACG3_BM_STDIO_H
#include <stdarg.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct macg3_bm_file FILE;
#define stderr ((FILE *)0)
#define stdout ((FILE *)0)
int fw_vprintf(const char *fmt, va_list ap);
int vsnprintf(char *buf, size_t size, const char *fmt, va_list ap);
int snprintf(char *buf, size_t size, const char *fmt, ...);
static inline int vfprintf(FILE *f, const char *fmt, va_list ap) { (void)f; return fw_vprintf(fmt, ap); }
static inline int fprintf(FILE *f, const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	int r = fw_vprintf(fmt, ap);
	va_end(ap);
	(void)f;
	return r;
}
static inline int sprintf(char *buf, const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	int r = vsnprintf(buf, 0x10000, fmt, ap);
	va_end(ap);
	return r;
}
#ifdef __cplusplus
}
#endif
#endif
