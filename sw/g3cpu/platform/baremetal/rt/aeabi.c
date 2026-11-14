/* MacG3 Phase 1b: run-time helpers GCC calls on ARMv7-A without libgcc
 * (the Arm GNU Linux toolchain has no big-endian libgcc, so both firmware
 * byte orders use these, for a like-for-like comparison). Cortex-A9 has
 * no hardware divide. Wrappers with multi-register returns are in
 * aeabi_s.S. */
#include <stdint.h>

unsigned __aeabi_uidiv(unsigned n, unsigned d)
{
	if (d == 0) return 0xffffffffu;
	if (n < d) return 0;
	int shift = __builtin_clz(d) - __builtin_clz(n);
	d <<= shift;
	unsigned q = 0;
	for (int i = 0; i <= shift; i++) {
		q <<= 1;
		if (n >= d) { n -= d; q |= 1; }
		d >>= 1;
	}
	return q;
}

int __aeabi_idiv(int n, int d)
{
	unsigned un = n < 0 ? -(unsigned)n : (unsigned)n;
	unsigned ud = d < 0 ? -(unsigned)d : (unsigned)d;
	unsigned q = __aeabi_uidiv(un, ud);
	return ((n ^ d) < 0) ? -(int)q : (int)q;
}

uint64_t __macg3_udivmod64(uint64_t n, uint64_t d, uint64_t *rem)
{
	if (d == 0) { if (rem) *rem = n; return ~0ull; }
	if (n < d) { if (rem) *rem = n; return 0; }
	if ((d >> 32) == 0 && (n >> 32) == 0) {
		unsigned q = __aeabi_uidiv((unsigned)n, (unsigned)d);
		if (rem) *rem = (unsigned)n - q * (unsigned)d;
		return q;
	}
	int shift = __builtin_clzll(d) - __builtin_clzll(n);
	d <<= shift;
	uint64_t q = 0;
	for (int i = 0; i <= shift; i++) {
		q <<= 1;
		if (n >= d) { n -= d; q |= 1; }
		d >>= 1;
	}
	if (rem) *rem = n;
	return q;
}

int64_t __macg3_divmod64(int64_t n, int64_t d, int64_t *rem)
{
	uint64_t un = n < 0 ? -(uint64_t)n : (uint64_t)n;
	uint64_t ud = d < 0 ? -(uint64_t)d : (uint64_t)d;
	uint64_t ur;
	uint64_t q = __macg3_udivmod64(un, ud, &ur);
	if (rem) *rem = n < 0 ? -(int64_t)ur : (int64_t)ur;
	return ((n ^ d) < 0) ? -(int64_t)q : (int64_t)q;
}

/* 64-bit integer <-> floating point (VFPv3 converts only 32-bit) */
double __aeabi_ul2d(uint64_t v)
{
	return (double)(uint32_t)(v >> 32) * 4294967296.0 + (double)(uint32_t)v;
}

double __aeabi_l2d(int64_t v)
{
	return v < 0 ? -__aeabi_ul2d(-(uint64_t)v) : __aeabi_ul2d((uint64_t)v);
}

float __aeabi_ul2f(uint64_t v)
{
	return (float)__aeabi_ul2d(v);	/* may double-round; not on any hot path */
}

float __aeabi_l2f(int64_t v)
{
	return (float)__aeabi_l2d(v);
}

uint64_t __aeabi_d2ulz(double x)
{
	if (!(x > 0)) return 0;
	if (x >= 18446744073709551616.0) return ~0ull;
	uint32_t hi = (uint32_t)(x / 4294967296.0);
	double rem = x - (double)hi * 4294967296.0;
	return ((uint64_t)hi << 32) | (uint32_t)rem;
}

int64_t __aeabi_d2lz(double x)
{
	if (x < 0) {
		if (x <= -9223372036854775808.0) return (int64_t)0x8000000000000000ull;
		return -(int64_t)__aeabi_d2ulz(-x);
	}
	if (x >= 9223372036854775808.0) return 0x7fffffffffffffffll;
	return (int64_t)__aeabi_d2ulz(x);
}

uint64_t __aeabi_f2ulz(float x) { return __aeabi_d2ulz(x); }
int64_t __aeabi_f2lz(float x) { return __aeabi_d2lz(x); }
