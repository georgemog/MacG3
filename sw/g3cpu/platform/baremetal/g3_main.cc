/*
 * MacG3 Phase 1b: entry of the PearPC firmware on core #1 (testelf and
 * rom flavours, chosen at build time like the Linux --enable-macg3).
 */
#include "fw.h"
#include "system/types.h"
#include "cpu/cpu.h"
#include "cpu/mem.h"
#include "cpu/cpu_platform.h"
#include "cpu/cpu_state_image.h"
#include "cpu/cpu_generic/ppc_cpu.h"
#include "cpu/cpu_generic/ppc_mmu.h"

extern "C" void fw_mailbox_init(void);
extern char __heap_start[], __heap_end[];
void bus_bm_init(uint32 backend, uint32 trace, uint32 rom_base, uint32 rom_size);
void ppc_cpu_reset_750();

extern "C" void fw_main(void)
{
	fw_mailbox_init();
	heap_init(__heap_start, __heap_end - __heap_start);
#ifdef MACG3_ROM_BOOT
	const uint32 want = G3FL_ROM;
	mb_write(G3MB_FW_INFO, fw_build_flags | G3FW_PEARPC | G3FW_ROMFLAVOUR);
#else
	const uint32 want = G3FL_TESTELF;
	mb_write(G3MB_FW_INFO, fw_build_flags | G3FW_PEARPC);
#endif
	fw_printf("[MacG3] g3cpu bare-metal, core #1, %s, %s flavour\n",
		  (fw_build_flags & G3FW_BE8) ? "BE8" : "LE", want == G3FL_ROM ? "rom" : "testelf");
	if (mb_read(G3MB_CFG_FLAVOUR) != want)
		fw_panic("mailbox flavour %u does not match this image (%u)", mb_read(G3MB_CFG_FLAVOUR), want);

	bus_bm_init(mb_read(G3MB_CFG_BUS_BACKEND), mb_read(G3MB_CFG_BUS_TRACE),
		    mb_read(G3MB_CFG_ROM_BASE), mb_read(G3MB_CFG_ROM_SIZE));
	uint32 ram = mb_read(G3MB_CFG_RAM_SIZE);
	if (mb_read(G3MB_CFG_RAM_BASE) != G3_RAM_BASE || !ppc_init_physical_memory(ram))
		fw_panic("guest RAM %u bytes at %08x", ram, mb_read(G3MB_CFG_RAM_BASE));
	if (!ppc_cpu_init()) fw_panic("ppc_cpu_init");
	fw_printf("CPU: PVR=%08x\n%u MiB RAM\n", gCPU.pvr, ram >> 20);

#ifdef MACG3_ROM_BOOT
	ppc_cpu_reset_750();
#else
	uint32 bs = mb_read(G3MB_CFG_BOOTSTATE);
	if (bs) {
		/* start state words, little-endian in memory (tools/mk_guest_image.sh) */
		static uint32 w[CS_NUM_WORDS];
		for (int i = 0; i < CS_NUM_WORDS; i++) w[i] = le32_swap(((const uint32 *)(uintptr_t)bs)[i]);
		if (!ppc_cpu_restore_state(w)) fw_panic("bad guest start state at %08x", bs);
	} else {
		gCPU.pc = mb_read(G3MB_CFG_ENTRY_PC);
		gCPU.msr = mb_read(G3MB_CFG_ENTRY_MSR);
		gCPU.gpr[1] = mb_read(G3MB_CFG_ENTRY_SP);
		gCPU.gpr[3] = mb_read(G3MB_CFG_ENTRY_R3);
		gCPU.gpr[4] = mb_read(G3MB_CFG_ENTRY_R4);
		gCPU.gpr[5] = mb_read(G3MB_CFG_ENTRY_R5);
		if (mb_read(G3MB_CFG_ENTRY_SDR1)) ppc_mmu_set_sdr1(mb_read(G3MB_CFG_ENTRY_SDR1), false);
	}
#endif
	fw_printf("[DBG] starting client PC=%08x...\n", gCPU.pc);
	dsb();
	mb_write(G3MB_STATE, G3ST_RUNNING);
	ppc_cpu_run();
	cpu_platform_exit(0);	/* ppc_cpu_run() returns only after ppc_cpu_stop() */
}
