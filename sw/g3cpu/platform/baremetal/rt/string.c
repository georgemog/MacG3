/* MacG3 Phase 1b: freestanding string/memory functions (compiled with
 * -fno-builtin -fno-tree-loop-distribute-patterns so GCC does not turn
 * the loops back into calls to themselves). Word-at-a-time when aligned. */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

void *memcpy(void *d, const void *s, size_t n)
{
	uint8_t *dp = d;
	const uint8_t *sp = s;
	if ((((uintptr_t)dp | (uintptr_t)sp) & 3) == 0) {
		uint32_t *dw = (uint32_t *)dp;
		const uint32_t *sw = (const uint32_t *)sp;
		while (n >= 32) {
			uint32_t a = sw[0], b = sw[1], c = sw[2], e = sw[3];
			uint32_t f = sw[4], g = sw[5], h = sw[6], i = sw[7];
			dw[0] = a; dw[1] = b; dw[2] = c; dw[3] = e;
			dw[4] = f; dw[5] = g; dw[6] = h; dw[7] = i;
			dw += 8; sw += 8; n -= 32;
		}
		while (n >= 4) { *dw++ = *sw++; n -= 4; }
		dp = (uint8_t *)dw; sp = (const uint8_t *)sw;
	}
	while (n--) *dp++ = *sp++;
	return d;
}

void *memmove(void *d, const void *s, size_t n)
{
	uint8_t *dp = d;
	const uint8_t *sp = s;
	if (dp == sp || n == 0) return d;
	if (dp < sp || dp >= sp + n) return memcpy(d, s, n);
	dp += n; sp += n;
	while (n--) *--dp = *--sp;
	return d;
}

void *memset(void *d, int c, size_t n)
{
	uint8_t *dp = d;
	uint8_t b = (uint8_t)c;
	while (n && ((uintptr_t)dp & 3)) { *dp++ = b; n--; }
	uint32_t w = b * 0x01010101u;
	uint32_t *dw = (uint32_t *)dp;
	while (n >= 16) { dw[0] = w; dw[1] = w; dw[2] = w; dw[3] = w; dw += 4; n -= 16; }
	while (n >= 4) { *dw++ = w; n -= 4; }
	dp = (uint8_t *)dw;
	while (n--) *dp++ = b;
	return d;
}

int memcmp(const void *a, const void *b, size_t n)
{
	const uint8_t *x = a, *y = b;
	for (; n; n--, x++, y++)
		if (*x != *y) return *x - *y;
	return 0;
}

size_t strlen(const char *s)
{
	const char *p = s;
	while (*p) p++;
	return p - s;
}

int strcmp(const char *a, const char *b)
{
	while (*a && *a == *b) { a++; b++; }
	return (unsigned char)*a - (unsigned char)*b;
}

int strncmp(const char *a, const char *b, size_t n)
{
	for (; n; n--, a++, b++) {
		if (*a != *b) return (unsigned char)*a - (unsigned char)*b;
		if (!*a) return 0;
	}
	return 0;
}

char *strncpy(char *d, const char *s, size_t n)
{
	size_t i = 0;
	for (; i < n && s[i]; i++) d[i] = s[i];
	for (; i < n; i++) d[i] = 0;
	return d;
}
