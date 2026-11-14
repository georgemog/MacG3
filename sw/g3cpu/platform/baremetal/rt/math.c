/* MacG3 Phase 1b: the libm subset the PearPC core uses (own code).
 * Only AltiVec estimate/rounding instructions call these, and their
 * results are rounded to float, so ~1 ulp double accuracy is plenty.
 * rint/rintf honour the current FPSCR rounding mode like libm. */
#include <stdint.h>
#include <math.h>

static inline uint64_t d2u(double d) { union { double d; uint64_t u; } v = { d }; return v.u; }
static inline double u2d(uint64_t u) { union { uint64_t u; double d; } v = { u }; return v.d; }
static inline uint32_t f2u(float f) { union { float f; uint32_t u; } v = { f }; return v.u; }
static inline float u2f(uint32_t u) { union { uint32_t u; float f; } v = { u }; return v.f; }

double fabs(double x) { return u2d(d2u(x) & ~(1ull << 63)); }

double sqrt(double x) { double r; __asm__("vsqrt.f64 %P0, %P1" : "=w"(r) : "w"(x)); return r; }
float sqrtf(float x) { float r; __asm__("vsqrt.f32 %0, %1" : "=t"(r) : "t"(x)); return r; }

double rint(double x)
{
	uint64_t u = d2u(x);
	int e = (int)((u >> 52) & 0x7ff) - 1023;
	if (e >= 52) return x;			/* integral, inf or NaN */
	volatile double t = (u >> 63) ? -4503599627370496.0 : 4503599627370496.0;
	volatile double y = x + t;
	y = y - t;
	if (y == 0) return u2d(u & (1ull << 63));	/* keep the sign of zero */
	return y;
}

float rintf(float x)
{
	uint32_t u = f2u(x);
	int e = (int)((u >> 23) & 0xff) - 127;
	if (e >= 23) return x;
	volatile float t = (u >> 31) ? -8388608.0f : 8388608.0f;
	volatile float y = x + t;
	y = y - t;
	if (y == 0) return u2f(u & 0x80000000u);
	return y;
}

float truncf(float x)
{
	uint32_t u = f2u(x);
	int e = (int)((u >> 23) & 0xff) - 127;
	if (e >= 23) return x;
	if (e < 0) return u2f(u & 0x80000000u);
	return u2f(u & ~(0x007fffffu >> e));
}

float floorf(float x)
{
	float t = truncf(x);
	return t > x ? t - 1.0f : t;
}

float ceilf(float x)
{
	float t = truncf(x);
	return t < x ? t + 1.0f : t;
}

static const double LN2_HI = 6.93147180369123816490e-01;	/* 0x3fe62e42fee00000 */
static const double LN2_LO = 1.90821492927058770002e-10;
static const double LN2 = 0.69314718055994530942;

double log(double x)
{
	uint64_t u = d2u(x);
	if (x != x) return x;
	if (u >> 63) return x == 0 ? -1.0 / 0.0 : (x - x) / 0.0;	/* -0 -> -inf, <0 -> NaN */
	if (x == 0) return -1.0 / 0.0;
	if (((u >> 52) & 0x7ff) == 0x7ff) return x;			/* +inf */
	int k = 0;
	if (((u >> 52) & 0x7ff) == 0) {					/* subnormal */
		x *= 18014398509481984.0;				/* 2^54 */
		u = d2u(x);
		k = -54;
	}
	k += (int)((u >> 52) & 0x7ff) - 1023;
	double m = u2d((u & 0x000fffffffffffffull) | 0x3ff0000000000000ull);	/* [1,2) */
	if (m > 1.41421356237309504880) { m *= 0.5; k++; }		/* [sqrt(1/2), sqrt(2)) */
	double s = (m - 1.0) / (m + 1.0);
	double s2 = s * s;
	/* log(m) = 2 atanh(s) = 2 (s + s^3/3 + s^5/5 + ...), |s| < 0.1716 */
	double p = 1.0 / 23;
	for (int i = 21; i >= 3; i -= 2) p = p * s2 + 1.0 / i;
	p = p * s2;
	double lm = 2.0 * s + 2.0 * s * p;
	return (double)k * LN2_HI + ((double)k * LN2_LO + lm);
}

double log2(double x) { return log(x) / LN2; }

static double scalb_int(double r, int n)
{
	/* r * 2^n, n in about [-1100, 1100], via up to three exact scalings */
	while (n > 1000) { r *= u2d((uint64_t)(1023 + 1000) << 52); n -= 1000; }
	while (n < -1000) { r *= u2d((uint64_t)(1023 - 1000) << 52); n += 1000; }
	return r * u2d((uint64_t)(1023 + n) << 52);
}

double exp2(double x)
{
	if (x != x) return x;
	if (x > 1024) return 1.0 / 0.0;
	if (x < -1080) return 0;
	double n = rint(x);			/* nearest integer (default RN) */
	double f = x - n;			/* [-0.5, 0.5] */
	double r = f * LN2;			/* |r| <= 0.347 */
	/* e^r, Taylor to r^16 (error < 1e-19) */
	double t = 1.0 / 20922789888000.0;	/* 1/16! */
	for (int i = 15; i >= 1; i--) {
		double inv = 1.0;
		for (int j = 2; j <= i; j++) inv *= j;
		t = t * r + 1.0 / inv;
	}
	t = t * r + 1.0;
	return scalb_int(t, (int)n);
}

double pow(double x, double y)
{
	if (y == 0) return 1.0;
	if (x == 1.0) return 1.0;
	if (x != x || y != y) return x + y;
	if (x == 2.0) return exp2(y);
	if (x == 0) return y < 0 ? 1.0 / 0.0 : 0.0;
	if (x < 0) {
		double yi = rint(y);
		if (yi != y) return (x - x) / 0.0;	/* NaN */
		double r = exp2(y * log2(-x));
		int odd = fabs(yi) < 9007199254740992.0 && ((int64_t)yi & 1);
		return odd ? -r : r;
	}
	return exp2(y * log2(x));
}
