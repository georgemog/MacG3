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
#ifdef __cplusplus
}
#endif
#endif
