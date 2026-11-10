/*
 * MacG3 Phase 0 — ARMv7 JIT feasibility micro-benchmarks for the MiSTer HPS
 * (Cortex-A9 @ 800 MHz).
 *
 * Build: arm-linux-gnueabihf-gcc -O2 -marm -mcpu=cortex-a9 -mfpu=vfpv3 \
 *        -mfloat-abi=hard -o jitbench jitbench.c -lrt
 * Run:   taskset -c 0 ./jitbench
 *
 * Measures:
 *   1. executable anonymous mmap (RWX, and W^X via mprotect flip cost)
 *   2. __builtin___clear_cache cost vs emitted size
 *   3. call/return into generated code; dispatcher-style indirect chain
 *   4. LDR+REV / REV+STR byte-swapped load/store throughput (L1, L2, DDR)
 *   5. VFP double mul/add throughput and latency
 */
#define _GNU_SOURCE
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#define CPU_MHZ 800.0

static double now_ns(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1e9 + t.tv_nsec;
}

/* ARM (A32) encodings */
#define A32_NOP     0xe320f000u /* nop (hint) */
#define A32_BX_LR   0xe12fff1eu
#define A32_ADD_R0_R0_1 0xe2800001u

typedef uint32_t (*fn0_t)(uint32_t);

/* ---------------------------------------------------------------- 1 */
static uint32_t *exec_buf;
static size_t exec_size = 4 << 20;

static void test_exec_mmap(void)
{
	printf("== 1. executable anonymous mmap ==\n");
	void *p = mmap(NULL, exec_size, PROT_READ | PROT_WRITE | PROT_EXEC,
		       MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
	if (p == MAP_FAILED) {
		perror("  RWX mmap");
	} else {
		uint32_t *c = p;
		c[0] = A32_ADD_R0_R0_1;
		c[1] = A32_BX_LR;
		__builtin___clear_cache((char *)c, (char *)(c + 2));
		uint32_t r = ((fn0_t)c)(41);
		printf("  RWX mmap: OK, generated code returned %u (expect 42)\n", r);
		exec_buf = c;
	}

	/* W^X: map RW, write, flip to RX, run, flip back. Cost of the flips. */
	size_t sz = 64 << 10;
	uint32_t *w = mmap(NULL, sz, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
	if (w == MAP_FAILED) {
		perror("  RW mmap");
		return;
	}
	int n = 2000;
	double t0 = now_ns();
	uint32_t acc = 0;
	for (int i = 0; i < n; i++) {
		mprotect(w, sz, PROT_READ | PROT_WRITE);
		w[0] = A32_ADD_R0_R0_1;
		w[1] = A32_BX_LR;
		__builtin___clear_cache((char *)w, (char *)(w + 2));
		if (mprotect(w, sz, PROT_READ | PROT_EXEC)) {
			perror("  mprotect RX");
			return;
		}
		acc += ((fn0_t)w)(i);
	}
	double t1 = now_ns();
	printf("  W^X flip (RW->write->RX->call, 64 KB region): %.2f us per cycle (acc=%u)\n",
	       (t1 - t0) / n / 1e3, acc);
	munmap(w, sz);
}

/* ---------------------------------------------------------------- 2 */
static void test_clear_cache(void)
{
	printf("== 2. __clear_cache cost (code freshly written each time) ==\n");
	if (!exec_buf)
		return;
	static const size_t sizes[] = {64, 256, 1024, 4096, 16384, 65536, 262144, 1048576};
	for (unsigned s = 0; s < sizeof sizes / sizeof sizes[0]; s++) {
		size_t bytes = sizes[s];
		size_t words = bytes / 4;
		int reps = bytes >= 262144 ? 50 : (bytes >= 16384 ? 500 : 20000);
		double flush = 0, write = 0;
		for (int r = 0; r < reps; r++) {
			/* emit: fill with nops ending in bx lr (rotate region so lines are dirty) */
			uint32_t *c = exec_buf + ((r & 1) ? (exec_size / 8) : 0);
			double a = now_ns();
			for (size_t i = 0; i + 1 < words; i++)
				c[i] = A32_NOP;
			c[words - 1] = A32_BX_LR;
			double b = now_ns();
			__builtin___clear_cache((char *)c, (char *)(c + words));
			double d = now_ns();
			((fn0_t)c)(0); /* run the emitted block once */
			write += b - a;
			flush += d - b;
		}
		double us = flush / reps / 1e3;
		printf("  %7zu B: clear_cache %8.2f us  (%6.2f us/KB, %5.1f cyc/line)  [emit-store %.2f us]\n",
		       bytes, us, us / (bytes / 1024.0), us * 1e3 * CPU_MHZ / 1e3 / (bytes / 32.0),
		       write / reps / 1e3);
	}
}

/* ---------------------------------------------------------------- 3 */
static void test_call_return(void)
{
	printf("== 3. call/return into generated code ==\n");
	if (!exec_buf)
		return;
	uint32_t *c = exec_buf;
	c[0] = A32_ADD_R0_R0_1;
	c[1] = A32_BX_LR;
	__builtin___clear_cache((char *)c, (char *)(c + 2));
	fn0_t f = (fn0_t)c;
	int n = 20000000;
	uint32_t v = 0;
	double t0 = now_ns();
	for (int i = 0; i < n; i++)
		v = f(v);
	double t1 = now_ns();
	printf("  blx -> add; bx lr round trip: %.2f ns = %.1f cycles (v=%u)\n",
	       (t1 - t0) / n, (t1 - t0) / n * CPU_MHZ / 1e3, v);

	/* Baseline loop with the call replaced by an inline add (C compiler barrier) */
	v = 0;
	t0 = now_ns();
	for (int i = 0; i < n; i++) {
		__asm__ volatile("add %0, %0, #1" : "+r"(v));
	}
	t1 = now_ns();
	printf("  baseline loop (inline add):    %.2f ns = %.1f cycles\n",
	       (t1 - t0) / n, (t1 - t0) / n * CPU_MHZ / 1e3);

	/*
	 * Dispatcher model: 256 generated "blocks", each does a little work and
	 * returns the index of the next block in r0; C loop looks it up in a table
	 * and calls it (indirect, unpredictable-ish target sequence).
	 */
	enum { NB = 256, BW = 16 };
	uint32_t *blk = exec_buf + 4096;
	fn0_t tab[NB];
	uint32_t lcg = 12345;
	for (int b = 0; b < NB; b++) {
		uint32_t *p = blk + b * BW;
		lcg = lcg * 1103515245u + 12345u;
		uint32_t next = (lcg >> 16) & (NB - 1);
		/* mov r0, #next (imm8 fits since NB=256) ; 4 nops ; bx lr */
		p[0] = 0xe3a00000u | next;
		for (int k = 1; k < 5; k++)
			p[k] = A32_NOP;
		p[5] = A32_BX_LR;
		tab[b] = (fn0_t)p;
	}
	__builtin___clear_cache((char *)blk, (char *)(blk + NB * BW));
	uint32_t idx = 0;
	t0 = now_ns();
	for (int i = 0; i < n; i++)
		idx = tab[idx](idx);
	t1 = now_ns();
	printf("  dispatcher loop, 256 blocks, table lookup + blx: %.2f ns = %.1f cycles/block (idx=%u)\n",
	       (t1 - t0) / n, (t1 - t0) / n * CPU_MHZ / 1e3, idx);

	/* Direct-linked chain: each block ends with an unconditional B to the next. */
	uint32_t *ch = exec_buf + 16384;
	enum { NCH = 1024 };
	for (int b = 0; b < NCH; b++) {
		uint32_t *p = ch + b * 4;
		p[0] = A32_ADD_R0_R0_1;
		p[1] = A32_NOP;
		p[2] = A32_NOP;
		if (b == NCH - 1) {
			p[3] = A32_BX_LR;
		} else {
			/* B to next block: offset = (target - (pc+8)) / 4 */
			int32_t off = ((int32_t)((uintptr_t)(p + 4) - ((uintptr_t)(p + 3) + 8))) >> 2;
			p[3] = 0xea000000u | (off & 0x00ffffff);
		}
	}
	__builtin___clear_cache((char *)ch, (char *)(ch + NCH * 4));
	int m = 20000;
	v = 0;
	t0 = now_ns();
	for (int i = 0; i < m; i++)
		v = ((fn0_t)ch)(v);
	t1 = now_ns();
	printf("  direct-linked chain (4-insn blocks, B to next): %.2f ns = %.1f cycles/block (v=%u)\n",
	       (t1 - t0) / ((double)m * NCH), (t1 - t0) / ((double)m * NCH) * CPU_MHZ / 1e3, v);
}

/* ---------------------------------------------------------------- 4 */
static uint32_t ld_native(const uint32_t *p, size_t words, int reps)
{
	uint32_t acc = 0;
	for (int r = 0; r < reps; r++) {
		const uint32_t *q = p, *e = p + words;
		while (q < e) {
			uint32_t a, b, c, d;
			__asm__ volatile(
				"ldr %0, [%4]\n\t"
				"ldr %1, [%4, #4]\n\t"
				"ldr %2, [%4, #8]\n\t"
				"ldr %3, [%4, #12]\n\t"
				: "=&r"(a), "=&r"(b), "=&r"(c), "=&r"(d) : "r"(q));
			acc += a + b + c + d;
			q += 4;
		}
	}
	return acc;
}

static uint32_t ld_rev(const uint32_t *p, size_t words, int reps)
{
	uint32_t acc = 0;
	for (int r = 0; r < reps; r++) {
		const uint32_t *q = p, *e = p + words;
		while (q < e) {
			uint32_t a, b, c, d;
			__asm__ volatile(
				"ldr %0, [%4]\n\t"
				"ldr %1, [%4, #4]\n\t"
				"ldr %2, [%4, #8]\n\t"
				"ldr %3, [%4, #12]\n\t"
				"rev %0, %0\n\t"
				"rev %1, %1\n\t"
				"rev %2, %2\n\t"
				"rev %3, %3\n\t"
				: "=&r"(a), "=&r"(b), "=&r"(c), "=&r"(d) : "r"(q));
			acc += a + b + c + d;
			q += 4;
		}
	}
	return acc;
}

/* dependent LDR+REV: pointer chasing through big-endian links (load-use latency) */
static uint32_t chase_rev(const uint32_t *base, size_t steps)
{
	uint32_t i = 0;
	for (size_t s = 0; s < steps; s++) {
		uint32_t v;
		__asm__ volatile("ldr %0, [%1, %2, lsl #2]\n\trev %0, %0" : "=&r"(v) : "r"(base), "r"(i));
		i = v;
	}
	return i;
}
static uint32_t chase_native(const uint32_t *base, size_t steps)
{
	uint32_t i = 0;
	for (size_t s = 0; s < steps; s++) {
		uint32_t v;
		__asm__ volatile("ldr %0, [%1, %2, lsl #2]" : "=&r"(v) : "r"(base), "r"(i));
		i = v;
	}
	return i;
}

static void st_native(uint32_t *p, size_t words, int reps, uint32_t v)
{
	for (int r = 0; r < reps; r++) {
		uint32_t *q = p, *e = p + words;
		while (q < e) {
			__asm__ volatile(
				"str %1, [%0]\n\t"
				"str %1, [%0, #4]\n\t"
				"str %1, [%0, #8]\n\t"
				"str %1, [%0, #12]\n\t"
				: : "r"(q), "r"(v + (uint32_t)(uintptr_t)q) : "memory");
			q += 4;
		}
	}
}

static void st_rev(uint32_t *p, size_t words, int reps, uint32_t v)
{
	for (int r = 0; r < reps; r++) {
		uint32_t *q = p, *e = p + words;
		while (q < e) {
			uint32_t t0, t1, t2, t3, x = v + (uint32_t)(uintptr_t)q;
			__asm__ volatile(
				"rev %0, %4\n\t"
				"add %1, %4, #1\n\t"
				"add %2, %4, #2\n\t"
				"add %3, %4, #3\n\t"
				"rev %1, %1\n\t"
				"rev %2, %2\n\t"
				"rev %3, %3\n\t"
				"str %0, [%5]\n\t"
				"str %1, [%5, #4]\n\t"
				"str %2, [%5, #8]\n\t"
				"str %3, [%5, #12]\n\t"
				: "=&r"(t0), "=&r"(t1), "=&r"(t2), "=&r"(t3) : "r"(x), "r"(q) : "memory");
			q += 4;
		}
	}
}

static void st_rev_plain(uint32_t *p, size_t words, int reps, uint32_t v)
{
	/* same ALU work as st_rev but no REV: isolates REV cost on the store side */
	for (int r = 0; r < reps; r++) {
		uint32_t *q = p, *e = p + words;
		while (q < e) {
			uint32_t t0, t1, t2, t3, x = v + (uint32_t)(uintptr_t)q;
			__asm__ volatile(
				"mov %0, %4\n\t"
				"add %1, %4, #1\n\t"
				"add %2, %4, #2\n\t"
				"add %3, %4, #3\n\t"
				"str %0, [%5]\n\t"
				"str %1, [%5, #4]\n\t"
				"str %2, [%5, #8]\n\t"
				"str %3, [%5, #12]\n\t"
				: "=&r"(t0), "=&r"(t1), "=&r"(t2), "=&r"(t3) : "r"(x), "r"(q) : "memory");
			q += 4;
		}
	}
}

static void test_byteswap(void)
{
	printf("== 4. byte-swapped load/store throughput (ns per 32-bit access) ==\n");
	static const size_t sizes[] = {16 << 10, 256 << 10, 16 << 20};
	static const char *names[] = {"16 KB (L1)", "256 KB (L2)", "16 MB (DDR)"};
	size_t maxsz = 16 << 20;
	uint32_t *buf;
	if (posix_memalign((void **)&buf, 4096, maxsz))
		return;
	memset(buf, 1, maxsz);
	for (unsigned s = 0; s < 3; s++) {
		size_t words = sizes[s] / 4;
		int reps = (int)((64u << 20) / sizes[s]);
		if (reps < 4)
			reps = 4;
		double n = (double)words * reps;
		volatile uint32_t sink;
		double t0 = now_ns();
		sink = ld_native(buf, words, reps);
		double t1 = now_ns();
		sink = ld_rev(buf, words, reps);
		double t2 = now_ns();
		st_native(buf, words, reps, 7);
		double t3 = now_ns();
		st_rev_plain(buf, words, reps, 7);
		double t4 = now_ns();
		st_rev(buf, words, reps, 7);
		double t5 = now_ns();
		(void)sink;
		printf("  %-12s LDR %.3f  LDR+REV %.3f  | STR %.3f  STR(+add) %.3f  REV+STR %.3f\n", names[s],
		       (t1 - t0) / n, (t2 - t1) / n, (t3 - t2) / n, (t4 - t3) / n, (t5 - t4) / n);
	}

	/* load-use latency via pointer chase */
	for (unsigned s = 0; s < 3; s++) {
		size_t words = sizes[s] / 4;
		/* random cyclic permutation, stored both native and big-endian */
		uint32_t *perm = malloc(words * 4);
		for (size_t i = 0; i < words; i++)
			perm[i] = i;
		uint32_t lcg = 1;
		for (size_t i = words - 1; i > 0; i--) {
			lcg = lcg * 1664525u + 1013904223u;
			size_t j = lcg % i; /* Sattolo: single cycle */
			uint32_t t = perm[i];
			perm[i] = perm[j];
			perm[j] = t;
		}
		size_t steps = 4000000;
		for (size_t i = 0; i < words; i++)
			buf[i] = perm[i];
		double t0 = now_ns();
		volatile uint32_t r1 = chase_native(buf, steps);
		double t1 = now_ns();
		for (size_t i = 0; i < words; i++)
			buf[i] = __builtin_bswap32(perm[i]);
		double t2 = now_ns();
		volatile uint32_t r2 = chase_rev(buf, steps);
		double t3 = now_ns();
		(void)r1;
		(void)r2;
		printf("  chase %-12s LDR %.2f ns (%.1f cyc)  LDR+REV %.2f ns (%.1f cyc)\n", names[s],
		       (t1 - t0) / steps, (t1 - t0) / steps * CPU_MHZ / 1e3,
		       (t3 - t2) / steps, (t3 - t2) / steps * CPU_MHZ / 1e3);
		free(perm);
	}
	free(buf);
}

/* ---------------------------------------------------------------- 5 */
static void test_vfp(void)
{
	printf("== 5. VFP double throughput / latency ==\n");
	int n = 10000000;
	double t0, t1;
	double r[8];

	/* 8 independent vmul.f64 chains */
	t0 = now_ns();
	__asm__ volatile(
		"vmov.f64 d0, #1.0\n\t"
		"vmov.f64 d1, #1.0\n\t"
		"vmov.f64 d2, #1.0\n\t"
		"vmov.f64 d3, #1.0\n\t"
		"vmov.f64 d4, #1.0\n\t"
		"vmov.f64 d5, #1.0\n\t"
		"vmov.f64 d6, #1.0\n\t"
		"vmov.f64 d7, #1.0\n\t"
		"vmov.f64 d8, #1.0\n\t"
		"mov r0, %1\n"
		"1:\n\t"
		"vmul.f64 d0, d0, d8\n\t"
		"vmul.f64 d1, d1, d8\n\t"
		"vmul.f64 d2, d2, d8\n\t"
		"vmul.f64 d3, d3, d8\n\t"
		"vmul.f64 d4, d4, d8\n\t"
		"vmul.f64 d5, d5, d8\n\t"
		"vmul.f64 d6, d6, d8\n\t"
		"vmul.f64 d7, d7, d8\n\t"
		"subs r0, r0, #1\n\t"
		"bne 1b\n\t"
		"vstr d0, [%0]\n\t"
		: : "r"(r), "r"(n) : "r0", "d0", "d1", "d2", "d3", "d4", "d5", "d6", "d7", "d8", "memory", "cc");
	t1 = now_ns();
	printf("  vmul.f64 throughput (8 indep): %.2f cycles/op = %.0f MFLOPS\n",
	       (t1 - t0) * CPU_MHZ / 1e3 / (8.0 * n), 8.0 * n / ((t1 - t0) / 1e3));

	t0 = now_ns();
	__asm__ volatile(
		"vmov.f64 d0, #1.0\n\t"
		"vmov.f64 d1, #1.0\n\t"
		"vmov.f64 d2, #1.0\n\t"
		"vmov.f64 d3, #1.0\n\t"
		"vmov.f64 d4, #1.0\n\t"
		"vmov.f64 d5, #1.0\n\t"
		"vmov.f64 d6, #1.0\n\t"
		"vmov.f64 d7, #1.0\n\t"
		"vmov.f64 d8, #0.5\n\t"
		"mov r0, %1\n"
		"1:\n\t"
		"vadd.f64 d0, d0, d8\n\t"
		"vadd.f64 d1, d1, d8\n\t"
		"vadd.f64 d2, d2, d8\n\t"
		"vadd.f64 d3, d3, d8\n\t"
		"vadd.f64 d4, d4, d8\n\t"
		"vadd.f64 d5, d5, d8\n\t"
		"vadd.f64 d6, d6, d8\n\t"
		"vadd.f64 d7, d7, d8\n\t"
		"subs r0, r0, #1\n\t"
		"bne 1b\n\t"
		"vstr d0, [%0]\n\t"
		: : "r"(r), "r"(n) : "r0", "d0", "d1", "d2", "d3", "d4", "d5", "d6", "d7", "d8", "memory", "cc");
	t1 = now_ns();
	printf("  vadd.f64 throughput (8 indep): %.2f cycles/op = %.0f MFLOPS\n",
	       (t1 - t0) * CPU_MHZ / 1e3 / (8.0 * n), 8.0 * n / ((t1 - t0) / 1e3));

	/* interleaved mul+add (fmadd emulation, 4 independent pairs) */
	t0 = now_ns();
	__asm__ volatile(
		"vmov.f64 d0, #1.0\n\t"
		"vmov.f64 d1, #1.0\n\t"
		"vmov.f64 d2, #1.0\n\t"
		"vmov.f64 d3, #1.0\n\t"
		"vmov.f64 d8, #1.0\n\t"
		"vmov.f64 d9, #0.5\n\t"
		"mov r0, %1\n"
		"1:\n\t"
		"vmul.f64 d4, d0, d8\n\t"
		"vmul.f64 d5, d1, d8\n\t"
		"vmul.f64 d6, d2, d8\n\t"
		"vmul.f64 d7, d3, d8\n\t"
		"vadd.f64 d0, d4, d9\n\t"
		"vadd.f64 d1, d5, d9\n\t"
		"vadd.f64 d2, d6, d9\n\t"
		"vadd.f64 d3, d7, d9\n\t"
		"subs r0, r0, #1\n\t"
		"bne 1b\n\t"
		"vstr d0, [%0]\n\t"
		: : "r"(r), "r"(n) : "r0", "d0", "d1", "d2", "d3", "d4", "d5", "d6", "d7", "d8", "d9", "memory", "cc");
	t1 = now_ns();
	printf("  fmadd as vmul+vadd (4 indep pairs): %.2f cycles/fmadd\n",
	       (t1 - t0) * CPU_MHZ / 1e3 / (4.0 * n));

	/* vmla.f64 (non-fused multiply-accumulate), 4 independent accumulators */
	t0 = now_ns();
	__asm__ volatile(
		"vmov.f64 d0, #1.0\n\t"
		"vmov.f64 d1, #1.0\n\t"
		"vmov.f64 d2, #1.0\n\t"
		"vmov.f64 d3, #1.0\n\t"
		"vmov.f64 d8, #1.0\n\t"
		"vmov.f64 d9, #0.5\n\t"
		"mov r0, %1\n"
		"1:\n\t"
		"vmla.f64 d0, d8, d9\n\t"
		"vmla.f64 d1, d8, d9\n\t"
		"vmla.f64 d2, d8, d9\n\t"
		"vmla.f64 d3, d8, d9\n\t"
		"subs r0, r0, #1\n\t"
		"bne 1b\n\t"
		"vstr d0, [%0]\n\t"
		: : "r"(r), "r"(n) : "r0", "d0", "d1", "d2", "d3", "d8", "d9", "memory", "cc");
	t1 = now_ns();
	printf("  vmla.f64 (4 indep accumulators): %.2f cycles/op\n",
	       (t1 - t0) * CPU_MHZ / 1e3 / (4.0 * n));

	/* dependent chains: latency */
	t0 = now_ns();
	__asm__ volatile(
		"vmov.f64 d0, #1.0\n\t"
		"vmov.f64 d8, #1.0\n\t"
		"mov r0, %1\n"
		"1:\n\t"
		"vmul.f64 d0, d0, d8\n\t"
		"vmul.f64 d0, d0, d8\n\t"
		"vmul.f64 d0, d0, d8\n\t"
		"vmul.f64 d0, d0, d8\n\t"
		"subs r0, r0, #1\n\t"
		"bne 1b\n\t"
		"vstr d0, [%0]\n\t"
		: : "r"(r), "r"(n) : "r0", "d0", "d8", "memory", "cc");
	t1 = now_ns();
	printf("  vmul.f64 latency (dependent): %.2f cycles\n", (t1 - t0) * CPU_MHZ / 1e3 / (4.0 * n));

	t0 = now_ns();
	__asm__ volatile(
		"vmov.f64 d0, #1.0\n\t"
		"vmov.f64 d8, #0.5\n\t"
		"mov r0, %1\n"
		"1:\n\t"
		"vadd.f64 d0, d0, d8\n\t"
		"vadd.f64 d0, d0, d8\n\t"
		"vadd.f64 d0, d0, d8\n\t"
		"vadd.f64 d0, d0, d8\n\t"
		"subs r0, r0, #1\n\t"
		"bne 1b\n\t"
		"vstr d0, [%0]\n\t"
		: : "r"(r), "r"(n) : "r0", "d0", "d8", "memory", "cc");
	t1 = now_ns();
	printf("  vadd.f64 latency (dependent): %.2f cycles\n", (t1 - t0) * CPU_MHZ / 1e3 / (4.0 * n));

	/* FPSCR read/write cost (rounding-mode mirroring, lazy flags) */
	t0 = now_ns();
	__asm__ volatile(
		"mov r0, %0\n"
		"1:\n\t"
		"vmrs r1, fpscr\n\t"
		"vmsr fpscr, r1\n\t"
		"subs r0, r0, #1\n\t"
		"bne 1b\n\t"
		: : "r"(n) : "r0", "r1", "cc");
	t1 = now_ns();
	printf("  vmrs+vmsr fpscr pair: %.2f cycles\n", (t1 - t0) * CPU_MHZ / 1e3 / n);
}

int main(int argc, char **argv)
{
	printf("MacG3 jitbench (CPU_MHZ assumed %.0f)\n", CPU_MHZ);
	test_exec_mmap();
	test_clear_cache();
	test_call_return();
	test_byteswap();
	test_vfp();
	return 0;
}
