#ifndef MACG3_BM_STDLIB_H
#define MACG3_BM_STDLIB_H
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
void *malloc(size_t n);
void *memalign(size_t align, size_t n);
void free(void *p);
void abort(void) __attribute__((noreturn));
/* no environment, no exit handlers (the JIT lock-step validator asks) */
static inline char *getenv(const char *name) { (void)name; return NULL; }
static inline int atexit(void (*fn)(void)) { (void)fn; return 0; }
#ifdef __cplusplus
}
#endif
#endif
