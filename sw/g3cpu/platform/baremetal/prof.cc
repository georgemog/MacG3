/*
 * MacG3: sampling profiler for the JIT firmware on core #1 (profiling
 * build g3cpu_fw_jitromprof.bin, -DMACG3_JIT_PROF; docs/jit_j5.md).
 *
 * The A9 private timer of core #1 (PPI 29, banked, unused by Linux, which
 * has core #1 offline) interrupts at G3MB_CFG_PROF_HZ. The IRQ handler
 * (start.S vec_irq in this build) records one 16-byte sample into an
 * uncached ring that a Linux reader (tools/profdrain.c) drains:
 *
 *   w0  interrupted host PC
 *   w1  guest page being run (gCPU->current_code_base) | low 12 bits:
 *       host PC in the translation cache: the running segment's page
 *       offset (r8, jit/0121); otherwise 1 (C code: helper, dispatcher,
 *       interpreter fallback, bus access)
 *   w2  guest r24 (the 68k PC inside the Mac OS ROM 68k emulator)
 *   w3  guest MSR
 *
 * Ring header (16 bytes): magic 'PROF', samples written (free-running),
 * size (entries), rate. Counters (jitc_prof.h gJitProf[], JP_NUM words) are
 * copied to G3_PROF_CNT from cpu_platform_poll (every 2^20 guest
 * instructions) with the instruction count and global timer.
 *
 * The handler runs in IRQ mode on its own stack, touches only r0-r3, r12,
 * lr (saved by the vector) and no VFP register (this file is built with
 * -mgeneral-regs-only), so translated code and helpers are unaffected.
 */
#include <stddef.h>
#include "fw.h"
#include "system/types.h"
#include "cpu/cpu.h"
#include "cpu/cpu_platform.h"
#include "cpu/cpu_jitc_armv7/ppc_cpu.h"
#include "cpu/cpu_jitc_armv7/jitc_prof.h"

extern PPC_CPU_State *gCPU;
extern "C" uint32 gJpSpr[2][1024];   /* jit/0219, jitc.cc */
extern "C" uint32 gJpIfC[4] __attribute__((weak));       /* jit/0256, ppc_cpu.cc */
extern "C" uint32 gJpFpSlow[20] __attribute__((weak));   /* jit/0281, ppc_fpu.cc: FP slow paths by reason */
extern "C" uint32 gJitcIfChk[4] __attribute__((weak));   /* jit/0256, MACG3_JIT_IFCHECK builds */

#define GICD_ISENABLER0	(A9_GICD_BASE + 0x100)
#define GICD_IPRIORITY	(A9_GICD_BASE + 0x400)
#define GICC_CTLR	(A9_GIC_CPU_BASE + 0x00)
#define GICC_PMR	(A9_GIC_CPU_BASE + 0x04)
#define GICC_IAR	(A9_GIC_CPU_BASE + 0x0C)
#define GICC_EOIR	(A9_GIC_CPU_BASE + 0x10)
#define PT_LOAD		(A9_PTIMER_BASE + 0x00)
#define PT_CTRL		(A9_PTIMER_BASE + 0x08)
#define PT_ISR		(A9_PTIMER_BASE + 0x0C)
#define PPI_PTIMER	29

static volatile uint32 *const gRing = (volatile uint32 *)G3_PROF_RING;
static uint32 gProfN;

static inline void dev_wr(uintptr_t a, uint32 v) { le32_write(a, v); }
static inline uint32 dev_rd(uintptr_t a) { return le32_read(a); }
static inline void ring_wr(uint32 i, uint32 v) { gRing[i] = le32_swap(v); }

extern "C" void prof_sample(uint32 host_pc, uint32 r8)
{
	uint32 iar = dev_rd(GICC_IAR);
	if ((iar & 0x3ff) == PPI_PTIMER) {
		dev_wr(PT_ISR, 1);
		PPC_CPU_State *c = gCPU;
		uint32 w1 = c ? c->current_code_base : 0;
		if (host_pc - G3_JIT_BASE < G3_JIT_SIZE) w1 |= r8 & 0xffc;
		else w1 |= 1;
		uint32 i = 4 + 4 * (gProfN % G3_PROF_ENTRIES);
		ring_wr(i, host_pc);
		ring_wr(i + 1, w1);
		ring_wr(i + 2, c ? c->gpr[24] : 0);
		ring_wr(i + 3, c ? c->msr : 0);
		gProfN++;
		ring_wr(1, gProfN);
	}
	if ((iar & 0x3ff) < 1020) dev_wr(GICC_EOIR, iar);
}

void prof_init(uint32 hz)
{
	ring_wr(0, G3_PROF_MAGIC);
	ring_wr(1, 0);
	ring_wr(2, G3_PROF_ENTRIES);
	ring_wr(3, hz);
	/* counters left by an earlier run would look like this run's */
	volatile uint32 *cnt = (volatile uint32 *)G3_PROF_CNT;
	for (int i = 0; i < 8 + JP_NUM; i++) cnt[i] = 0;
	if (!hz) return;
	/* banked for this core: PPI 29 enable + priority, CPU interface on */
	/* word access (a byte store to the distributor takes an external abort here) */
	uintptr_t pr = GICD_IPRIORITY + (PPI_PTIMER & ~3);
	uint32 sh = 8 * (PPI_PTIMER & 3);
	dev_wr(pr, (dev_rd(pr) & ~(0xffu << sh)) | (0x80u << sh));
	dev_wr(GICD_ISENABLER0, 1u << PPI_PTIMER);
	dev_wr(GICC_PMR, 0xF0);
	dev_wr(GICC_CTLR, 0x7);			/* group 0 + 1 as IRQ, AckCtl */
	dev_wr(PT_CTRL, 0);
	dev_wr(PT_ISR, 1);
	dev_wr(PT_LOAD, A9_GT_HZ / hz - 1);	/* PERIPHCLK = the global timer's 200 MHz */
	dev_wr(PT_CTRL, 0x7);			/* enable, auto-reload, IRQ */
	dsb();
	__asm__ volatile("cpsie i" ::: "memory");
	fw_printf("[MacG3] profiler: %u Hz, ring %u samples at %08x\n", hz, G3_PROF_ENTRIES, G3_PROF_RING);
}

/* counters for the Linux reader (from cpu_platform_poll) */
void prof_publish(uint64 ops)
{
	volatile uint32 *p = (volatile uint32 *)G3_PROF_CNT;
	uint64 t = gt_read();
	p[0] = le32_swap(G3_PROF_MAGIC);
	p[1] = le32_swap((uint32)ops);
	p[2] = le32_swap((uint32)(ops >> 32));
	p[3] = le32_swap((uint32)t);
	p[4] = le32_swap((uint32)(t >> 32));
	for (int i = 0; i < JP_NUM; i++) p[8 + i] = le32_swap(gJitProf[i]);
	dmb();
	p[5] = le32_swap(p[5] + 1);	/* sequence, last */
}

static const char *const gJpNames[JP_NUM_EVENTS] = {
	"dispatch", "disp_link", "disp_ext", "disp_dec", "xlate_entry", "xlate_insns",
	"page_create", "page_destroy", "smc_drop", "smc_data", "inv_pa", "icbi_drop",
	"tlb_flush", "tlbf_exc", "tlbf_msr", "ib_flush", "ld_slow", "st_slow", "interp",
	"evict", "bus_rd", "bus_wr", "bus_ticks", "mmu_code", "tlbie", "mtsr", "mtsr_same",
	"bat_sdr1", "ib_hit", "ib_conflict", "ib_empty", "tlb_fill", "tlb_conflict",
	"tlbie_page", "emit_words", "emit_gpr_ld", "emit_gpr_st", "emit_rc_mov",
	"as_hit", "sr_change", "icbi_same", "smc_same", "xlate_re", "drop_words",
	"part_drop", "part_words",   /* jit/0166 (names were missing) */
#ifdef JP_LS_OPS
	"ls_fast_io", "ls_fast_code",
#endif
};

#ifdef JP_LS_OPS
/* jit/0167: gen_ls slow-path reasons. Cumulative (not cleared): per
 * opcode every non-zero pre/out pair, the top 40 guest PCs (with the last
 * EA and reason), the top 16 non-RAM PA MBs */
static void prof_report_ls()
{
	static const char *const pre[JP_LSPRE_N] = { "xpage", "nulltab", "stale", "empty", "other", "same" };
	static const char *const out[JP_LSOUT_N] = { "none", "ram", "rom", "io", "codew", "fio", "fcode" };
	jprof_ls_finish();
	for (int k = 0; k < JP_LS_OPS; k++) {
		uint32 key = gJitProfLsKey[k];
		if (!key) break;
		key--;
		for (int r = 0; r < JP_LSPRE_N * JP_LSOUT_N; r++)
			if (gJitProfLs[k][r])
				fw_printf("[PROF] ls op %2u xo %4u %s/%s: %u\n", key >> 10, key & 0x3ff,
					  pre[r / JP_LSOUT_N], out[r % JP_LSOUT_N], gJitProfLs[k][r]);
	}
	static uint32 used[40];
	for (int k = 0; k < 40; k++) {
		uint32 best = 0, bi = 0;
		for (uint32 i = 0; i < JP_LS_PCS; i++) {
			bool taken = false;
			for (int j = 0; j < k; j++) if (used[j] == i) taken = true;
			if (!taken && gJitProfLsPc[4 * i + 1] > best) { best = gJitProfLsPc[4 * i + 1]; bi = i; }
		}
		if (!best) break;
		used[k] = bi;
		const uint32 *s = &gJitProfLsPc[4 * bi];
		fw_printf("[PROF] ls pc %08x: %u ea %08x %s/%s\n", s[0], best, s[2],
			  pre[(s[3] >> 4) % JP_LSPRE_N], out[(s[3] & 15) % JP_LSOUT_N]);
	}
	static uint32 iused[16];
	for (int k = 0; k < 16; k++) {
		uint32 best = 0, bi = 0;
		for (uint32 i = 0; i < JP_LS_IO; i++) {
			bool taken = false;
			for (int j = 0; j < k; j++) if (iused[j] == i) taken = true;
			if (!taken && gJitProfLsIo[i] > best) { best = gJitProfLsIo[i]; bi = i; }
		}
		if (!best) break;
		iused[k] = bi;
		fw_printf("[PROF] ls io %08x: %u\n", bi << 20, best);
	}
}
#endif

/* doorbell DUMP_STATE in this build: counters + top fallbacks/dispatch EAs to the log */
void prof_report()
{
	fw_printf("[PROF] ops %llu\n", (unsigned long long)gCpuOps);
	for (int i = 0; i < JP_NUM_EVENTS; i++) fw_printf("[PROF] %-12s %u\n", gJpNames[i], gJitProf[i]);
	for (int v = 0; v < 32; v++)
		if (gJitProf[JP_EXC_BASE + v]) fw_printf("[PROF] exc %04x %u\n", v << 8, gJitProf[JP_EXC_BASE + v]);
#ifdef JP_RUN_KILL
	/* jit/0173: killed runs by entries (bucket b = bit length), recurrence */
	for (int b = 0; b < JP_RUN_KILL; b++)
		if (gJpRunKill[0][b]) fw_printf("[PROF] runkill b%u runs %u words %u\n", b, gJpRunKill[0][b], gJpRunKill[1][b]);
	fw_printf("[PROF] recur words %u addr %u content %u runs %u addr %u content %u\n", gJpRecur[0], gJpRecur[1],
		  gJpRecur[2], gJpRecur[3], gJpRecur[4], gJpRecur[5]);
#endif
#ifdef JP_INTERP_FIRST
	/* jit/0226: fast = blocks that skipped the dispatcher's lookups */
	fw_printf("[PROF] interp_first blocks %u insns %u fast %u\n", gJpInterp[0], gJpInterp[1], gJpInterp[2]);
#endif
#ifdef JP_IFT
	{
		/* jit/0256: inline ops, handler calls, decodes, inline ops the soft-TLB sent to the handler;
		 * MACG3_JIT_IFCHECK builds: inline ops checked against their handler, mismatches, skipped */
		if (gJpIfC) fw_printf("[PROF] ifast inline %u handler %u decodes %u tlb_miss %u\n", gJpIfC[0], gJpIfC[1], gJpIfC[2], gJpIfC[3]);
		if (gJitcIfChk) fw_printf("[PROF] ifcheck checked %u mismatches %u skipped %u\n", gJitcIfChk[0], gJitcIfChk[1], gJitcIfChk[2]);
	}
	/* jit/0254: dispatcher and interpret-first time (global timer, 200 MHz), interpreted-first ops */
	fw_printf("[PROF] ift dispatcher_ticks %llu interp_block_ticks %llu interp_blocks %llu\n",
		  (unsigned long long)gJpIfT[0], (unsigned long long)gJpIfT[1], (unsigned long long)gJpIfT[2]);
	{
		static uint32 iu[48];
		for (int k = 0; k < 48; k++) {
			uint32 best = 0, bi = 0;
			for (uint32 i = 0; i < JP_OPS_KEYS; i++) {
				bool taken = false;
				for (int j = 0; j < k; j++) if (iu[j] == i) taken = true;
				if (!taken && gJpIfOps[i] > best) { best = gJpIfOps[i]; bi = i; }
			}
			if (!best) break;
			iu[k] = bi;
			fw_printf("[PROF] ifop %2u xo %4u: %u\n", bi >> 10, bi & 0x3ff, best);
		}
	}
#endif
#ifdef JP_AS_LOG
	/* jit/0177: context table resets from the fill log / whole table */
	fw_printf("[PROF] as_reset ib log %u all %u tlb log %u all %u\n", gJpAsLog[0], gJpAsLog[1], gJpAsLog[2], gJpAsLog[3]);
#endif
#ifdef JP_EXIT
	/* jit/0179: IB hash exits by kind: hits, slow paths (miss or link limit) */
	{
		static const char *const kn[8] = { "other", "xpage", "pageend", "blr", "bctr", "isync", "npc", "abs" };
		for (int k = 0; k < 8; k++)
			if (gJpExit[k] || gJpExit[8 + k] || gJpExit[16 + k])
				fw_printf("[PROF] exit %-7s hit %u slow %u link %u\n", kn[k], gJpExit[k], gJpExit[8 + k], gJpExit[16 + k]);
	}
#endif
	/* jit/0259: traces */
	fw_printf("[PROF] trace made %u parts %u refused %u killed_foreign %u killed_page %u jumps %u in_page_direct %u fwd_resolved %u\n",
		  gJpTrace[0], gJpTrace[1], gJpTrace[2], gJpTrace[3], gJpTrace[4], gJpTrace[5], gJpTrace[6], gJpTrace[7]);   /* jit/0260: static */
	if (gJpFpSlow)   /* jit/0281: reason all/+-0 result */
		fw_printf("[PROF] r17 fpslow enable %u flags %u res_s %u/%u res_d %u/%u sopnd %u prod %u ssum %u ctiw %u cmp %u trap %u\n",
			  gJpFpSlow[0], gJpFpSlow[2], gJpFpSlow[4], gJpFpSlow[5], gJpFpSlow[6], gJpFpSlow[7], gJpFpSlow[8],
			  gJpFpSlow[10], gJpFpSlow[12], gJpFpSlow[14], gJpFpSlow[16], gJpFpSlow[18]);
#ifdef JP_TR
	/* jit/0258: Phase 5 bounds: direct exits by kind (all / traceable / in a trace / EA not constant),
	 * the return stack model, traces by pages and words */
	{
		static const char *const tn[4] = { "b", "bl", "bc", "pageend" };
		for (int k = 0; k < 4; k++)
			fw_printf("[PROF] trx %-7s all %u same_map %u in_trace %u var_ea %u\n", tn[k], gJpTr[JP_TR_X + 4 * k],
				  gJpTr[JP_TR_X + 4 * k + 1], gJpTr[JP_TR_X + 4 * k + 2], gJpTr[JP_TR_X + 4 * k + 3]);
		fw_printf("[PROF] trx in_trace by mapping real %u ibat %u segment %u\n", gJpTr[JP_TR_K], gJpTr[JP_TR_K + 1],
			  gJpTr[JP_TR_K + 2]);
		const uint32 *r = &gJpTr[JP_TR_R];
		fw_printf("[PROF] trret push_bl %u push_other %u pops %u hit %u miss %u empty %u hit_bl %u cond_pops %u cond_hit %u bctr %u\n",
			  r[0], r[1], r[2], r[3], r[4], r[5], r[6], r[7], r[8], r[9]);
		fw_printf("[PROF] trlen pages %u %u %u %u words %u %u %u %u %u %u sum %llu traces %u\n", gJpTr[JP_TR_P],
			  gJpTr[JP_TR_P + 1], gJpTr[JP_TR_P + 2], gJpTr[JP_TR_P + 3], gJpTr[JP_TR_W], gJpTr[JP_TR_W + 1],
			  gJpTr[JP_TR_W + 2], gJpTr[JP_TR_W + 3], gJpTr[JP_TR_W + 4], gJpTr[JP_TR_W + 5], (unsigned long long)gJpTrSum,
			  gJpTr[JP_TR_S + 1]);
	}
#endif
#ifdef JP_CBL
	/* jit/0230: conditional bclr (0) / bcctr (1) sites: executions by taken-ratio tenth (weighted by
	 * executions), taken totals, and the 8 busiest sites */
	for (int kind = 0; kind < 2; kind++) {
		uint32 ex[11] = {0}, tk[11] = {0}, sites = 0;
		for (int i = 0; i < JP_CBL_SITES; i++) {
			const uint32 *c = &gJpCbl[3 * i];
			if (!c[0] || (int)(c[2] >> 31) != kind) continue;
			uint32 b = c[0] >= 10 ? c[1] / (c[0] / 10) : c[1] * 10 / c[0];
			if (b > 10) b = 10;
			ex[b] += c[0]; tk[b] += c[1]; sites++;
		}
		fw_printf("[PROF] cbl%d sites %u (handed out %u) exec/taken by tenth:", kind, sites, gJpCblN);
		for (int b = 0; b <= 10; b++) fw_printf(" %u/%u", ex[b], tk[b]);
		fw_printf("\n");
	}
	{
		uint32 top[8] = {0};
		for (int i = 0; i < JP_CBL_SITES; i++)
			for (int t = 0; t < 8; t++) {
				if (top[t] && gJpCbl[3 * (top[t] - 1)] >= gJpCbl[3 * i]) continue;
				for (int u = 7; u > t; u--) top[u] = top[u - 1];
				top[t] = i + 1;
				break;
			}
		for (int t = 0; t < 8 && top[t]; t++) {
			const uint32 *c = &gJpCbl[3 * (top[t] - 1)];
			fw_printf("[PROF] cbl top key %08x exec %u taken %u\n", c[2], c[0], c[1]);
		}
	}
#endif
#ifdef JP_FRAG
	/* jit/0231: fragment switches by the emitAssure size (<= 8, <= 64, <= 160, more): executed far B, emitted far B, adjacent */
	fw_printf("[PROF] frag far exec %u %u %u %u emitted %u %u %u %u adjacent %u %u %u %u\n", gJpFrag[0], gJpFrag[1],
		gJpFrag[2], gJpFrag[3], gJpFrag[4], gJpFrag[5], gJpFrag[6], gJpFrag[7], gJpFrag[8], gJpFrag[9], gJpFrag[10], gJpFrag[11]);
#endif
#ifdef JP_DISPR
	/* jit/0234: dispatcher entries by reason (ppc_cpu.cc) */
	fw_printf("[PROF] dispr budget %u segment %u link %u program %u c_ib_hit %u newpc %u interp_blocks %u irq %u\n",
		gJpDispR[0], gJpDispR[1], gJpDispR[2], gJpDispR[3], gJpDispR[4], gJpDispR[5], gJpDispR[6], gJpDispR[7]);
#endif
#ifdef JP_BAT
	fw_printf("[PROF] bat_changed ibat %u dbat %u\n", gJpBat[0], gJpBat[1]);   /* jit/0185 */
#endif
#ifdef JP_CTX
	/* jit/0190: contexts, IB misses another context could have served, tlbie, BAT values */
	fw_printf("[PROF] ctx ib_empty %u share %u ib_conflict %u share %u\n", gJpCtx[JP_CTX_EMPTY],
		  gJpCtx[JP_CTX_EMPTY_SHARE], gJpCtx[JP_CTX_CONFL], gJpCtx[JP_CTX_CONFL_SHARE]);
	fw_printf("[PROF] ctx miss new %u seen %u (sets %u) ibflush %u ibgen_reset %u tlbie scans %u hit %u\n",
		  gJpCtx[JP_CTX_MISS_NEW], gJpCtx[JP_CTX_MISS_SEEN], gJpCtx[JP_CTX_SEEN_SETS], gJpCtx[JP_CTX_IBFLUSH],
		  gJpCtx[JP_CTX_IBGEN_RESET], gJpCtx[JP_CTX_TLBIE_SCAN], gJpCtx[JP_CTX_TLBIE_HIT]);
	fw_printf("[PROF] ctx retarget %u ib %u\n", gJpCtx[JP_CTX_RETARGET], gJpCtx[JP_CTX_RETARGET_IB]);   /* jit/0194 */
	fw_printf("[PROF] ctx tlbie class walks %u drops %u, class list evictions %u, TLB class drops %u\n",
		  gJpCtx[JP_CTX_CL_WALK], gJpCtx[JP_CTX_CL_DROP], gJpCtx[JP_CTX_CL_EVICT], gJpCtx[JP_CTX_CL_TLB]);   /* jit/0199 */
	fw_printf("[PROF] ctx miss same-SR hist");
	for (int i = 0; i <= 16; i++) fw_printf(" %u", gJpCtx[JP_CTX_HIST + i]);
	fw_printf("\n");
	for (int n = 0; n < 64; n++) {
		uint32 sr[16];
		if (!jprof_as_sr(n, sr)) { if (n >= 8) break; continue; }
		fw_printf("[PROF] ctx %u sr", n);
		for (int i = 0; i < 16; i++) fw_printf(" %x", sr[i]);
		fw_printf("\n");
	}
	for (int i = 0; i < JP_BATV && gJpBatV[i][2]; i++)
		fw_printf("[PROF] batv %c%u%c %08x: %u\n", (gJpBatV[i][0] & 16) ? 'D' : 'I', (gJpBatV[i][0] >> 1) & 7,
			  (gJpBatV[i][0] & 1) ? 'L' : 'U', gJpBatV[i][1], gJpBatV[i][2]);
#endif
#ifdef JP_R16
	/* jit/0269: round 16 measurements (jitc_prof.h) */
	{
		const uint32 *r = gJpR16;
		fw_printf("[PROF] r16 icbi %u tlbhit %u samepg %u nopa %u noram %u nocp %u noxl %u noline %u line %u samepg_xl %u\n",
			  r[JR_ICBI], r[JR_ICBI_TLBHIT], r[JR_ICBI_SAMEPG], r[JR_ICBI_NOPA], r[JR_ICBI_NORAM], r[JR_ICBI_NOCP],
			  r[JR_ICBI_NOXL], r[JR_ICBI_NOLINE], r[JR_ICBI_LINE], r[JR_ICBI_SAMEPG_XL]);
		fw_printf("[PROF] r16 ticks icbi %llu icbi_page %llu interp_op %llu\n", (unsigned long long)gJpR16T[0],
			  (unsigned long long)gJpR16T[2], (unsigned long long)gJpR16T[1]);
		fw_printf("[PROF] r16 batu dbat_small %u dbat_large %u dbat_invalid %u ibat %u\n", r[JR_DBAT_SMALL],
			  r[JR_DBAT_LARGE], r[JR_DBAT_INVALID], r[JR_IBATU]);
		fw_printf("[PROF] r16 ctxmiss %u small_dbat_save %u bat_only %u after_dbat %u\n", r[JR_CTXM],
			  r[JR_CTXM_DBAT_SAVE], r[JR_CTXM_BATONLY], r[JR_CTXM_AFTER_DBAT]);
		static const char *const rn[4] = { "runs", "callouts", "sup", "rom" };
		for (int k = 0; k < 4; k++)
			fw_printf("[PROF] r16 run %-8s 1:%u 2:%u 3-4:%u 5-8:%u 9-16:%u 17-32:%u 33+:%u\n", rn[k], gJpR16Run[k][0],
				  gJpR16Run[k][1], gJpR16Run[k][2], gJpR16Run[k][3], gJpR16Run[k][4], gJpR16Run[k][5], gJpR16Run[k][6]);
		fw_printf("[PROF] r16 run gap_words %u\n", r[JR_RUN_GAP]);
		fw_printf("[PROF] r16 batch runs %u insns %u\n", r[JR_BATCH_RUNS], r[JR_BATCH_INSNS]);   /* jit/0275 */
		for (int k = 0; k < 2; k++) {
			fw_printf("[PROF] r16 fill%c", k ? 'w' : 'r');
			for (int i = 0; i < 17; i++) fw_printf(" %u", gJpR16Seg[k][i]);
			fw_printf("\n");
		}
	}
#endif
#ifdef JP_OPCNT
	/* jit/0253: operand traffic tables for tools/opcnt.py (memdump of the
	 * region after this report): header, exits to C, PPC_CPU_State offsets */
	if (gOpcnt) {
		uint32 *h = gOpcnt, nr = h[1], ne = h[2];
		fw_printf("[OPCNT] hdr pa %08x records %u entries %u maxrec %u maxent %u lost %u rec_ofs %u ent_ofs %u\n",
			  h[6], nr, ne, h[3], h[4], h[5], h[7], h[8]);
		fw_printf("[OPCNT] exits new_pc %u new_pc_rel %u program %u no_fpu %u link %u callmap %u\n",
			  gJpOpExit[0], gJpOpExit[1], gJpOpExit[2], gJpOpExit[3], gJpOpExit[4], gJpOpExit[5]);
#define OFS(f) fw_printf("[OPCNT] ofs %s %u\n", #f, (unsigned)offsetof(PPC_CPU_State, f))
		OFS(gpr); OFS(fpr); OFS(cr); OFS(fpscr); OFS(xer); OFS(xer_ca); OFS(lr); OFS(ctr); OFS(msr);
		OFS(sr); OFS(dar); OFS(dsisr); OFS(sprg); OFS(srr); OFS(dec); OFS(tb); OFS(hid); OFS(pc); OFS(npc);
		OFS(current_opc); OFS(reserve); OFS(have_reservation); OFS(temp); OFS(temp2); OFS(pc_ofs);
		OFS(current_code_base); OFS(jit_ib_hash); OFS(jit_link_limit); OFS(jit_ib_tag); OFS(vscr);
		OFS(vrsave); OFS(vr); OFS(stubs);
#undef OFS
		fw_printf("[OPCNT] sizeof %u\n", (unsigned)sizeof(PPC_CPU_State));
		byte *b = (byte *)h;
		dcache_clean_range(b, 64);
		for (int k = 0; k < 4; k++) dcache_clean_range(b + h[7] + 4 * k * h[3], 4 * nr);
		dcache_clean_range(b + h[8], 4 * ne);
	}
#endif
	/* top 64 fallback opcodes (selection, the table is 64K; jit-speed12: 64, AltiVec keys) */
	static uint32 used[64];
	for (int k = 0; k < 64; k++) {
		uint32 best = 0, bi = 0;
		for (uint32 i = 0; i < JP_OPS_KEYS; i++) {
			bool taken = false;
			for (int j = 0; j < k; j++) if (used[j] == i) taken = true;
			if (!taken && gJitProfOps[i] > best) { best = gJitProfOps[i]; bi = i; }
		}
		if (!best) break;
		used[k] = bi;
		fw_printf("[PROF] interp op %2u xo %4u: %u\n", bi >> 10, bi & 0x3ff, best);
	}
#ifdef JP_LS_OPS
	prof_report_ls();
#endif
	{
		/* jit/0219: interpreted mfspr / mtspr by SPR (top 8 each) */

		for (int k = 0; k < 2; k++) {
			static uint32 sused[2][8];
			for (int n = 0; n < 8; n++) {
				uint32 best = 0, bi = 0;
				for (uint32 i = 0; i < 1024; i++) {
					bool taken = false;
					for (int j = 0; j < n; j++) if (sused[k][j] == i) taken = true;
					if (!taken && gJpSpr[k][i] > best) { best = gJpSpr[k][i]; bi = i; }
				}
				if (!best) break;
				sused[k][n] = bi;
				fw_printf("[PROF] interp %s spr %4u: %u\n", k ? "mtspr" : "mfspr", bi, best);
			}
		}
	}
	for (int k = 0; k < 24; k++) {
		uint32 best = 0, bi = 0;
		for (uint32 i = 0; i < JP_PRG_SLOTS; i++)
			if (gJitProfPrg[2 * i + 1] > best) { best = gJitProfPrg[2 * i + 1]; bi = i; }
		if (!best) break;
		fw_printf("[PROF] program exc opcode %08x: %u\n", gJitProfPrg[2 * bi], best);
		gJitProfPrg[2 * bi + 1] = 0;	/* report once */
	}
	extern uint32 gProfMmio[4097];
	for (int k = 0; k < 24; k++) {
		uint32 best = 0, bi = 0;
		for (uint32 i = 0; i < 4097; i++) if (gProfMmio[i] > best) { best = gProfMmio[i]; bi = i; }
		if (!best) break;
		if (bi == 4096) fw_printf("[PROF] mmio other: %u\n", best);
		else fw_printf("[PROF] mmio %08x: %u\n", 0xF3000000u + (bi << 8), best);
		gProfMmio[bi] = 0;	/* report once: the next report shows what came after */
	}
	static uint32 dused[32];
	for (int k = 0; k < 32; k++) {
		uint32 best = 0, bi = 0;
		for (uint32 i = 0; i < JP_DISP_SLOTS; i++) {
			bool taken = false;
			for (int j = 0; j < k; j++) if (dused[j] == i) taken = true;
			if (!taken && gJitProfDisp[2 * i + 1] > best) { best = gJitProfDisp[2 * i + 1]; bi = i; }
		}
		if (!best) break;
		dused[k] = bi;
		fw_printf("[PROF] dispatch %08x: %u\n", gJitProfDisp[2 * bi], best);
	}
}
