// MacG3 Phase 1b: minimal C++ runtime (no exceptions, no RTTI).
#include <stddef.h>
#include <stdlib.h>

void *operator new(size_t n) { void *p = malloc(n); if (!p) abort(); return p; }
void *operator new[](size_t n) { void *p = malloc(n); if (!p) abort(); return p; }
void operator delete(void *p) noexcept { free(p); }
void operator delete[](void *p) noexcept { free(p); }
void operator delete(void *p, size_t) noexcept { free(p); }
void operator delete[](void *p, size_t) noexcept { free(p); }

extern "C" {
void *__dso_handle = 0;
int __aeabi_atexit(void *, void (*)(void *), void *) { return 0; }	// never exits: no dtors
int __cxa_atexit(void (*)(void *), void *, void *) { return 0; }
void __cxa_pure_virtual() { abort(); }
}
