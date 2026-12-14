/*
 * MacG3 Phase 1b: CPU platform hooks (cpu/cpu_platform.h) for the
 * bare-metal firmware on core #1: mailbox config, log ring, doorbell,
 * global timer. Single core, IRQs masked, so cpu_lock is a barrier.
 */
#include <stdlib.h>
#include "fw.h"
#include "system/types.h"
#include "cpu/cpu.h"
#include "cpu/cpu_platform.h"
#ifdef MACG3_JITC
#include "cpu/cpu_jitc_armv7/ppc_cpu.h"
extern PPC_CPU_State *gCPU;
#define GCPU (*gCPU)		/* the JIT core's state is a pointer */
#else
#include "cpu/cpu_generic/ppc_cpu.h"
#define GCPU gCPU
#endif

extern "C" uint32 gJitcHeatN __attribute__((weak));   /* jit/0174, jitc.cc */
extern "C" bool gJitcInterpAll __attribute__((weak));
extern "C" uint32 gJitcLsRangeLo __attribute__((weak)), gJitcLsRangeHi __attribute__((weak));   /* jit/0270 */
extern "C" uint32 gJitcLsRangeOnly __attribute__((weak)), gJitcLsCorrupt __attribute__((weak));
extern "C" uint32 gJitcOptOff __attribute__((weak));   /* jit/0271 */
static uint64_t gRunStart;
#ifdef MACG3_JIT_PROF
void prof_publish(uint64 ops);
void prof_report();
#endif

bool cpu_platform_load_config(CpuConfig &c)
{
	c.pvr = mb_read(G3MB_CFG_PVR);
	c.hid1 = mb_read(G3MB_CFG_HID1);
	c.timebase_host = mb_read(G3MB_CFG_TIMEBASE) == 1;
	/* jit/0174: interpret-first threshold (JIT builds only) */
	uint32 heat = mb_read(G3MB_CFG_JIT_HEAT);
	if (heat && &gJitcHeatN) {
		gJitcHeatN = (heat & 0x7fffffff) - 1;
		if ((heat >> 31) && &gJitcInterpAll) gJitcInterpAll = true;   /* test: every RAM page */
		fw_printf("[MacG3] JIT: new code on %s interpreted %u times first\n",
			  (heat >> 31) ? "every RAM page" : "SMC-hit pages", gJitcHeatN);
	}
	if (&gJitcOptOff) {   /* jit/0271..: A/B switches */
		gJitcOptOff = mb_read(G3MB_CFG_JIT_OPTOFF);
		if (gJitcOptOff) fw_printf("[MacG3] JIT: changes off %08x\n", gJitcOptOff);
	}
	if (&gJitcLsRangeLo) {   /* jit/0270: lock-step range, self-test */
		gJitcLsRangeLo = mb_read(G3MB_CFG_LS_RANGE_LO);
		gJitcLsRangeHi = mb_read(G3MB_CFG_LS_RANGE_HI);
		gJitcLsRangeOnly = mb_read(G3MB_CFG_LS_RANGE_ONLY);
		gJitcLsCorrupt = mb_read(G3MB_CFG_LS_CORRUPT);
		if (gJitcLsRangeLo < gJitcLsRangeHi)
			fw_printf("[MacG3] lock-step range %08x..%08x%s\n", gJitcLsRangeLo, gJitcLsRangeHi,
				  gJitcLsRangeOnly ? " (only blocks entered in it)" : "");
		if (gJitcLsCorrupt) fw_printf("[MacG3] lock-step self-test %08x\n", gJitcLsCorrupt);
	}
	return true;
}

void cpu_vlog(int level, const char *fmt, va_list ap) { fw_vprintf(fmt, ap); }

void cpu_log(int level, const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	fw_vprintf(fmt, ap);
	va_end(ap);
}

void cpu_lock() { __asm__ volatile("" ::: "memory"); }
void cpu_unlock() { __asm__ volatile("" ::: "memory"); }

void guest_snapshot()
{
	mb_write(G3MB_GUEST_PC, GCPU.pc);
	mb_write(G3MB_GUEST_MSR, GCPU.msr);
	for (int i = 0; i < 32; i++) mb_write(G3MB_GUEST_GPR + 4 * i, GCPU.gpr[i]);
	mb_write(G3MB_GUEST_LR, GCPU.lr);
	mb_write(G3MB_GUEST_CTR, GCPU.ctr);
	mb_write(G3MB_GUEST_CR, GCPU.cr);
	mb_write(G3MB_GUEST_XER, GCPU.xer);
	mb_write(G3MB_GUEST_SRR0, GCPU.srr[0]);
	mb_write(G3MB_GUEST_SRR1, GCPU.srr[1]);
	mb_write(G3MB_GUEST_DAR, GCPU.dar);
	mb_write(G3MB_GUEST_DSISR, GCPU.dsisr);
}

static void write_results(int code)
{
	uint64_t el = gt_read() - gRunStart;
	uint64_t ins = gCpuOps;
	mb_write(G3MB_EXIT_CODE, (uint32_t)code);
	mb_write(G3MB_INSTR_LO, (uint32_t)ins);
	mb_write(G3MB_INSTR_HI, (uint32_t)(ins >> 32));
	mb_write(G3MB_ELAPSED_LO, (uint32_t)el);
	mb_write(G3MB_ELAPSED_HI, (uint32_t)(el >> 32));
	/* MIPS*100 = ins / (el / 200e6) / 1e6 * 100 = ins * 20000 / el */
	uint32_t mips100 = el ? (uint32_t)(ins * 20000 / el) : 0;
	mb_write(G3MB_MIPS_X100, mips100);
	uint32_t ms = (uint32_t)(el / (A9_GT_HZ / 1000));
	fw_printf("[MacG3] %llu guest instructions in %u.%03u s = %u.%02u MIPS\n",
		  (unsigned long long)ins, ms / 1000, ms % 1000, mips100 / 100, mips100 % 100);
	guest_snapshot();
}

/* EXITED/FAULT: keep the core alive until the loader's STOP */
static void park(uint32_t state) __attribute__((noreturn));
static void park(uint32_t state)
{
	dsb();
	mb_write(G3MB_STATE, state);
	for (;;) {
		uint32_t db = fw_doorbell();
		if (db == G3DB_STOP) fw_stop(state);
		if (db != G3DB_NONE) fw_doorbell_ack();
		fw_heartbeat();
		gt_delay_us(1000);
	}
}

void cpu_platform_run_begin() { gRunStart = gt_read(); }
void cpu_platform_run_end() {}

void cpu_platform_poll(uint32 ops)
{
	/* every 65536 guest instructions (~10 ms at 6.8 MIPS) */
	fw_heartbeat();
	mb_write(G3MB_INSTR_LO, (uint32_t)gCpuOps);	/* live progress for 'g3core status' */
	mb_write(G3MB_INSTR_HI, (uint32_t)(gCpuOps >> 32));
#ifdef MACG3_JIT_PROF
	prof_publish(gCpuOps);
#endif
	uint32_t db = fw_doorbell();
	if (db == G3DB_NONE) return;
	switch (db) {
	case G3DB_STOP:
		write_results(-1);
		fw_printf("[MacG3] STOP at pc=%08x\n", GCPU.pc);
		fw_stop(G3ST_STOPPED);
	case G3DB_DUMP_STATE:
		guest_snapshot();
#ifdef MACG3_JIT_PROF
		prof_report();
#endif
		fw_doorbell_ack();
		break;
	case G3DB_PAUSE:
		fw_doorbell_ack();
		mb_write(G3MB_STATE, G3ST_PAUSED);
		guest_snapshot();
		for (;;) {
			uint32_t d = fw_doorbell();
			if (d == G3DB_RESUME) { fw_doorbell_ack(); break; }
			if (d == G3DB_STOP) fw_stop(G3ST_STOPPED);
			if (d != G3DB_NONE) fw_doorbell_ack();
			gt_delay_us(1000);
		}
		mb_write(G3MB_STATE, G3ST_RUNNING);
		break;
	default:
		fw_doorbell_ack();
		break;
	}
}

void cpu_platform_trace_tick() {}

void cpu_platform_debug_enter()
{
	guest_snapshot();
	fw_panic("guest singlestep/breakpoint at pc=%08x", GCPU.pc);
}

void cpu_platform_console_write(const char *s, uint32 len) { fw_log_write(s, len); }

void cpu_platform_exit(int code)
{
	write_results(code);
	park(G3ST_EXITED);
}

void cpu_platform_crash(int code)
{
	write_results(code);
	mb_write(G3MB_FAULT_TYPE, G3FAULT_PANIC);
	park(G3ST_FAULT);
}

void cpu_platform_abort(int code) { cpu_platform_crash(code); }

/*
 * ARMv7 JIT hooks (docs/jit_abi.md §8; PearPC jit/0110). The translation
 * cache is the G3_JIT carve-out (mapped RWX, cacheable, see mmu.c), handed
 * out once. Bookkeeping comes from the firmware heap. platform_sync_icache
 * is in mmu.c. The interpreter images never call these.
 */
void *cpu_platform_code_alloc(uint32 size)
{
	static bool taken = false;
	if (taken || size > G3_JIT_SIZE) return NULL;
	taken = true;
	return (void *)(uintptr_t)G3_JIT_BASE;
}

void *cpu_platform_alloc(uint32 size) { return malloc(size); }
