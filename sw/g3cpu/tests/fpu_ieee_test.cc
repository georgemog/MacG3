/*
 * J3 host unit test (docs/jit_j3.md): the ARMv7 JIT core's FP interpreter
 * functions (cpu_jitc_armv7/ppc_fpu.cc + ppc_fpu_ieee.h, the JIT's
 * fallback and lock-step oracle) against ppc_fpu_model.py vectors.
 * Built and run by fpu_ieee_test.sh <patched-tree> (host g++/clang++, fenv
 * path of ppc_fpu_ieee.h; the ARM build uses the vmsr/vmrs path).
 */
#include "config.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include "ppc_cpu.h"
#include "ppc_fpu.h"
#include "ppc_opc.h"

void ppc_fatal(const char *m, ...) { va_list a; va_start(a, m); vfprintf(stderr, m, a); va_end(a); exit(3); }
static int gExc;
bool FASTCALL ppc_exception(PPC_CPU_State &, uint32 type, uint32 flags, uint32) { gExc = type | flags; return true; }

typedef int (*opf)(PPC_CPU_State &);
struct Op { const char *n; opf f; bool writes; };
static const Op ops[] = {
	{"fadd", ppc_opc_faddx, 1}, {"fsub", ppc_opc_fsubx, 1}, {"fmul", ppc_opc_fmulx, 1}, {"fdiv", ppc_opc_fdivx, 1},
	{"fmadd", ppc_opc_fmaddx, 1}, {"fmsub", ppc_opc_fmsubx, 1}, {"fnmadd", ppc_opc_fnmaddx, 1}, {"fnmsub", ppc_opc_fnmsubx, 1},
	{"fadds", ppc_opc_faddsx, 1}, {"fsubs", ppc_opc_fsubsx, 1}, {"fmuls", ppc_opc_fmulsx, 1}, {"fdivs", ppc_opc_fdivsx, 1},
	{"fmadds", ppc_opc_fmaddsx, 1}, {"fmsubs", ppc_opc_fmsubsx, 1}, {"fnmadds", ppc_opc_fnmaddsx, 1}, {"fnmsubs", ppc_opc_fnmsubsx, 1},
	{"frsp", ppc_opc_frspx, 1}, {"fctiw", ppc_opc_fctiwx, 1}, {"fctiwz", ppc_opc_fctiwzx, 1},
	{"fcmpu", ppc_opc_fcmpu, 0}, {"fcmpo", ppc_opc_fcmpo, 0},
	{"fmr", ppc_opc_fmrx, 1}, {"fneg", ppc_opc_fnegx, 1}, {"fabs", ppc_opc_fabsx, 1}, {"fnabs", ppc_opc_fnabsx, 1},
	{"fsel", ppc_opc_fselx, 1}, {"mffs", ppc_opc_mffsx, 1},
	{"mtfsf", ppc_opc_mtfsfx, 0}, {"mtfsfi", ppc_opc_mtfsfix, 0}, {"mtfsb0", ppc_opc_mtfsb0x, 0},
	{"mtfsb1", ppc_opc_mtfsb1x, 0}, {"mcrfs", ppc_opc_mcrfs, 0},
};

int main(int argc, char **argv)
{
	FILE *in = argc > 1 ? fopen(argv[1], "r") : stdin;
	if (!in) { perror(argv[1]); return 2; }
	static PPC_CPU_State cpu;
	char line[512], name[32];
	long n = 0, bad = 0;
	while (fgets(line, sizeof line, in)) {
		unsigned opc, fpscr, cr, fpscr2, cr2;
		int r[4];
		unsigned long long v[4], out;
		if (sscanf(line, "%31s %x %x %x %d %d %d %d %llx %llx %llx %llx -> %llx %x %x", name, &opc, &fpscr, &cr,
		           &r[0], &r[1], &r[2], &r[3], &v[0], &v[1], &v[2], &v[3], &out, &fpscr2, &cr2) != 15)
			continue;
		const Op *op = NULL;
		for (auto &o : ops) if (!strcmp(o.n, name)) op = &o;
		if (!op) { fprintf(stderr, "unknown op %s\n", name); return 2; }
		memset(&cpu, 0, sizeof cpu);
		for (int i = 3; i >= 0; i--) cpu.fpr[r[i]] = v[i];
		cpu.fpscr = fpscr; cpu.cr = cr; cpu.current_opc = opc; cpu.msr = MSR_FP;
		gExc = 0;
		op->f(cpu);
		n++;
		bool ok = cpu.fpscr == fpscr2 && cpu.cr == cr2 && (!op->writes || cpu.fpr[r[0]] == out) && !gExc;
		if (!ok) {
			if (++bad <= 30)
				printf("FAIL %s", line), printf("     got %016llx %08x %08x exc %x\n",
				       (unsigned long long)cpu.fpr[r[0]], cpu.fpscr, cpu.cr, gExc);
		}
	}
	printf("fpu_ieee_test: %ld vectors, %ld failures\n", n, bad);
	return bad ? 1 : 0;
}
