/*
 * fpseq.c (jit-speed17): cost on the Cortex-A9 of the JIT's per-instruction FP sequence (jit/0142, exact mode)
 * and of the round 17 variants. Runs on the HPS Linux (core 0), same core type as the JIT's core #1.
 *
 *   fpseq [iterations]   (default 2,000,000 x 8 dependent ops = 16 M ops per variant)
 *
 * Each variant runs a chain of 8 dependent double ops (add, mul alternating: x = x + c; x = x * m; ...),
 * with the operands and results in a fake gCPU (r11) as the JIT does, or in d8-d15 (FPR cache):
 *   A  exact today: ldr FPSCR, ldr RMode, tst enables, vmsr, 2 vldr, op, vmrs, vmov, flags/class checks,
 *      FPRF/FI/XX/FX update, str FPSCR, vstr
 *   B  A without the per-op RMode load + vmsr (item 4, set-up once per block)
 *   C  B with the operands/result in d8-d15 (item 2, FPR cache; the class check still vmovs the result)
 *   D  lazy FPSCR, FPRs in memory: 2 vldr, op, vstr (item 3 without 2; checks folded into one test per block)
 *   E  lazy FPSCR + FPR cache: the op alone (floor)
 *   F  C without the vmrs (flags read once per block), class check kept (FPRF eager, FI/XX lazy)
 * ns per op is printed; 1 op of A is the unit for the bound arithmetic.
 */
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <time.h>

struct cpu { double fpr[32]; uint32_t fpscr, rmode, cr, pad; };
static struct cpu c;

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }

#define O_FPSCR "256"
#define O_RMODE "260"

/* operands: f0 = x (chain), f1 = c (add const), f2 = m (mul const) */
#define A_OP(op, b) \
	"ldr r0, [r11, #" O_FPSCR "]\n ldr r2, [r11, #" O_RMODE "]\n tst r0, #0xf8\n bne 9f\n vmsr fpscr, r2\n" \
	"vldr d0, [r11, #0]\n vldr d1, [r11, #" b "]\n " op " d2, d0, d1\n" \
	"vmrs r2, fpscr\n vmov r1, r3, d2\n tst r2, #0x0f\n bne 9f\n" \
	"lsl r1, r3, #1\n sub r1, r1, #0x00200000\n cmn r1, #0x00400000\n bcs 9f\n" \
	"bic r0, r0, #0x0007f000\n tst r3, #0x80000000\n orrne r0, r0, #0x8000\n orreq r0, r0, #0x4000\n" \
	"tst r2, #0x10\n beq 1f\n tst r0, #0x02000000\n orreq r0, r0, #0x80000000\n orr r0, r0, #0x02000000\n orr r0, r0, #0x00020000\n1:\n" \
	"str r0, [r11, #" O_FPSCR "]\n vstr d2, [r11, #0]\n"
#define B_OP(op, b) \
	"ldr r0, [r11, #" O_FPSCR "]\n tst r0, #0xf8\n bne 9f\n" \
	"vldr d0, [r11, #0]\n vldr d1, [r11, #" b "]\n " op " d2, d0, d1\n" \
	"vmrs r2, fpscr\n vmov r1, r3, d2\n tst r2, #0x0f\n bne 9f\n" \
	"lsl r1, r3, #1\n sub r1, r1, #0x00200000\n cmn r1, #0x00400000\n bcs 9f\n" \
	"bic r0, r0, #0x0007f000\n tst r3, #0x80000000\n orrne r0, r0, #0x8000\n orreq r0, r0, #0x4000\n" \
	"tst r2, #0x10\n beq 1f\n tst r0, #0x02000000\n orreq r0, r0, #0x80000000\n orr r0, r0, #0x02000000\n orr r0, r0, #0x00020000\n1:\n" \
	"str r0, [r11, #" O_FPSCR "]\n vstr d2, [r11, #0]\n"
#define C_OP(op, b) \
	"ldr r0, [r11, #" O_FPSCR "]\n tst r0, #0xf8\n bne 9f\n" \
	op " d8, d8, " b "\n" \
	"vmrs r2, fpscr\n vmov r1, r3, d8\n tst r2, #0x0f\n bne 9f\n" \
	"lsl r1, r3, #1\n sub r1, r1, #0x00200000\n cmn r1, #0x00400000\n bcs 9f\n" \
	"bic r0, r0, #0x0007f000\n tst r3, #0x80000000\n orrne r0, r0, #0x8000\n orreq r0, r0, #0x4000\n" \
	"tst r2, #0x10\n beq 1f\n tst r0, #0x02000000\n orreq r0, r0, #0x80000000\n orr r0, r0, #0x02000000\n orr r0, r0, #0x00020000\n1:\n" \
	"str r0, [r11, #" O_FPSCR "]\n"
#define D_OP(op, b) "vldr d0, [r11, #0]\n vldr d1, [r11, #" b "]\n " op " d2, d0, d1\n vstr d2, [r11, #0]\n"
#define E_OP(op, b) op " d8, d8, " b "\n"
#define F_OP(op, b) \
	op " d8, d8, " b "\n vmov r1, r3, d8\n" \
	"lsl r1, r3, #1\n sub r1, r1, #0x00200000\n cmn r1, #0x00400000\n bcs 9f\n" \
	"bic r0, r0, #0x0007f000\n tst r3, #0x80000000\n orrne r0, r0, #0x8000\n orreq r0, r0, #0x4000\n"

/* G: FPR cache, no status registers per op: class check on the result, exactness from the error term
 * (add: TwoSum, mul: Dekker with the split constant in d11), error words or-ed into r0 (FI of the last op) */
#define G_ADD(b) "vadd.f64 d2, d8, " b "\n vsub.f64 d3, d2, d8\n vsub.f64 d4, d2, d3\n vsub.f64 d4, d8, d4\n vsub.f64 d3, " b ", d3\n vadd.f64 d4, d4, d3\n" \
	"vmov.f64 d8, d2\n vmov r1, r3, d4\n orr r0, r1, r3, lsl #1\n vmov r1, r3, d8\n lsl r1, r3, #1\n sub r1, r1, #0x00200000\n cmn r1, #0x00400000\n bcs 9f\n"
#define G_MUL(b) "vmul.f64 d2, d8, " b "\n vmul.f64 d3, d8, d11\n vsub.f64 d4, d3, d8\n vsub.f64 d3, d3, d4\n vsub.f64 d4, d8, d3\n" \
	"vmul.f64 d5, " b ", d11\n vsub.f64 d6, d5, " b "\n vsub.f64 d5, d5, d6\n vsub.f64 d6, " b ", d5\n" \
	"vmul.f64 d7, d3, d5\n vsub.f64 d7, d7, d2\n vmla.f64 d7, d3, d6\n vmla.f64 d7, d4, d5\n vmla.f64 d7, d4, d6\n" \
	"vmov.f64 d8, d2\n vmov r1, r3, d7\n orr r0, r1, r3, lsl #1\n vmov r1, r3, d8\n lsl r1, r3, #1\n sub r1, r1, #0x00200000\n cmn r1, #0x00400000\n bcs 9f\n"
#define GCHAIN(b1, b2) G_ADD(b1) G_MUL(b2) G_ADD(b1) G_MUL(b2) G_ADD(b1) G_MUL(b2) G_ADD(b1) G_MUL(b2)
/* H: vmsr alone per op (flags clear), I: vmrs alone per op, on top of E */
#define H_OP(op, b) "vmsr fpscr, r2\n" op " d8, d8, " b "\n"
#define I_OP(op, b) op " d8, d8, " b "\n vmrs r1, fpscr\n"

#define CHAIN(M, b1, b2) M("vadd.f64", b1) M("vmul.f64", b2) M("vadd.f64", b1) M("vmul.f64", b2) \
                         M("vadd.f64", b1) M("vmul.f64", b2) M("vadd.f64", b1) M("vmul.f64", b2)

#define RUN(name, PRE, BODY, POST) \
static int name(long n) { int slow = 0; \
	asm volatile("mov r11, %1\n mov r12, %2\n" PRE \
	  "0:\n" BODY "subs r12, r12, #1\n bne 0b\n" POST " b 8f\n 9: mov %0, #1\n 8:\n" \
	  : "+r"(slow) : "r"(&c), "r"(n) : "r0","r1","r2","r3","r11","r12","d0","d1","d2","d3","d4","d5","d6","d7","d8","d9","d10","d11","cc","memory"); \
	return slow; }

RUN(runA, "", CHAIN(A_OP, "8", "16"), "")
RUN(runB, "ldr r2, [r11, #" O_RMODE "]\n vmsr fpscr, r2\n", CHAIN(B_OP, "8", "16"), "")
RUN(runC, "ldr r2, [r11, #" O_RMODE "]\n vmsr fpscr, r2\n vldr d8, [r11, #0]\n vldr d9, [r11, #8]\n vldr d10, [r11, #16]\n",
    CHAIN(C_OP, "d9", "d10"), "vstr d8, [r11, #0]\n")
RUN(runD, "ldr r2, [r11, #" O_RMODE "]\n vmsr fpscr, r2\n", CHAIN(D_OP, "8", "16") "vmrs r2, fpscr\n tst r2, #0x0f\n bne 9f\n", "")
RUN(runE, "ldr r2, [r11, #" O_RMODE "]\n vmsr fpscr, r2\n vldr d8, [r11, #0]\n vldr d9, [r11, #8]\n vldr d10, [r11, #16]\n",
    CHAIN(E_OP, "d9", "d10") "vmrs r2, fpscr\n tst r2, #0x0f\n bne 9f\n", "vstr d8, [r11, #0]\n")
RUN(runF, "ldr r2, [r11, #" O_RMODE "]\n vmsr fpscr, r2\n vldr d8, [r11, #0]\n vldr d9, [r11, #8]\n vldr d10, [r11, #16]\n",
    "ldr r0, [r11, #" O_FPSCR "]\n tst r0, #0xf8\n bne 9f\n" CHAIN(F_OP, "d9", "d10")
    "vmrs r2, fpscr\n tst r2, #0x0f\n bne 9f\n str r0, [r11, #" O_FPSCR "]\n", "vstr d8, [r11, #0]\n")

RUN(runG, "ldr r2, [r11, #" O_RMODE "]\n vmsr fpscr, r2\n vldr d8, [r11, #0]\n vldr d9, [r11, #8]\n vldr d10, [r11, #16]\n vldr d11, [r11, #24]\n",
    GCHAIN("d9", "d10") "str r0, [r11, #" O_FPSCR "]\n", "vstr d8, [r11, #0]\n")
RUN(runH, "ldr r2, [r11, #" O_RMODE "]\n vmsr fpscr, r2\n vldr d8, [r11, #0]\n vldr d9, [r11, #8]\n vldr d10, [r11, #16]\n",
    CHAIN(H_OP, "d9", "d10"), "vstr d8, [r11, #0]\n")
RUN(runI, "ldr r2, [r11, #" O_RMODE "]\n vmsr fpscr, r2\n vldr d8, [r11, #0]\n vldr d9, [r11, #8]\n vldr d10, [r11, #16]\n",
    CHAIN(I_OP, "d9", "d10"), "vstr d8, [r11, #0]\n")

int main(int argc, char **argv)
{
	long n = argc > 1 ? atol(argv[1]) : 2000000;
	struct { const char *name; int (*f)(long); } v[] = {
		{"A exact today", runA}, {"B no vmsr", runB}, {"C B + FPR cache", runC},
		{"D lazy, FPRs in memory", runD}, {"E lazy + cache (floor)", runE}, {"F cache, FPRF eager, no vmrs", runF},
		{"G cache, exact by error terms", runG}, {"H E + vmsr per op", runH}, {"I E + vmrs per op", runI}};
	double base = 0, best[16];
	for (unsigned i = 0; i < sizeof v / sizeof v[0]; i++) best[i] = 1e9;
	for (int rep = 0; rep < 7; rep++)
	for (unsigned i = 0; i < sizeof v / sizeof v[0]; i++) {
		c.fpr[0] = 1.0; c.fpr[1] = 1e-9; c.fpr[2] = 1.0000001; c.fpr[3] = 134217729.0; c.fpscr = 0; c.rmode = 0;
		double t0 = now();
		int slow = v[i].f(n);
		double ns = (now() - t0) * 1e9 / (n * 8.0);
		if (ns < best[i]) best[i] = ns;
		if (slow) printf("%s: SLOW\n", v[i].name);
	}
	base = best[0];
	for (unsigned i = 0; i < sizeof v / sizeof v[0]; i++)
		printf("%-32s %7.2f ns/op (min of 7)  %5.1f %%\n", v[i].name, best[i], 100 * best[i] / base);
	return 0;
}
