/* MacG3 Phase 1b: the few libm functions the PearPC core uses (AltiVec
 * estimate/rounding instructions). Implemented in rt/math.c. */
#ifndef MACG3_BM_MATH_H
#define MACG3_BM_MATH_H
#ifdef __cplusplus
extern "C" {
#endif
double sqrt(double x);
float sqrtf(float x);
double log(double x);
double exp2(double x);
double log2(double x);
double pow(double x, double y);
double rint(double x);
float rintf(float x);
float ceilf(float x);
float floorf(float x);
float truncf(float x);
double fabs(double x);
#ifdef __cplusplus
}
#endif
#endif
