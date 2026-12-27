/*
 * MacG3 Phase 1b: physical memory map of the bare-metal g3cpu firmware on
 * Cortex-A9 core #1 (docs/phase1b_plan.md section 2, frozen by task T0.3).
 *
 * Shared by the firmware, the g3core loader (kernel module) and the g3core
 * CLI. Plain C, no includes: usable from assembly (.S), C, C++ and the kernel.
 *
 * Linux owns PA 0x00000000-0x1FEFFFFF (mem=511M memmap=513M$511M).
 * Core-independent users of the reserved DDR (checked against Main_MiSTer):
 *   0x20000000-0x21FFFFFF  ascal scaler / core frame buffer (32 MB)
 *   0x22000000-0x237BAFFF  Main's menu frame buffer (3 x 1920x1080x4)
 * Core-specific users (minimig 0x27800000/0x27FF4000, BigMig 0x27FF3000-
 * 0x27FF5FFF, n64/x86/c64/... at 0x30000000+, savestates 0x3E000000) only
 * exist while those cores run, never together with MacG3.
 */
#ifndef MACG3_BAREMETAL_MEMMAP_H
#define MACG3_BAREMETAL_MEMMAP_H

#define G3_MB(x)		((x) * 0x100000)

/* Carve-out (all of it inside the Linux-reserved DDR) */
#define G3_FW_BASE		0x24000000	/* firmware text/data/bss, entry */
#define G3_FW_SIZE		G3_MB(4)
#define G3_PT_BASE		0x24400000	/* page tables (16 KB L1 + L2) */
#define G3_PT_SIZE		G3_MB(1)
#define G3_HEAP_BASE		0x24500000	/* stacks + heap */
#define G3_HEAP_SIZE		G3_MB(43)	/* jit/0176: 27 MB + the old 16 MB JIT cache */
#define G3_ROM_BASE		0x27000000	/* boot ROM copy (4 MB in 8 MB) */
#define G3_ROM_SIZE		G3_MB(8)
#define G3_CTRL_BASE		0x27800000	/* control page: IRQ word (FPGA) */
#define G3_CTRL_SIZE		0x1000
#define G3_BOOTSTATE_BASE	0x27801000	/* guest start state (cpu_state_image.h) */
#define G3_BOOTSTATE_SIZE	0x1000
#define G3_NVRAM_BASE		0x27802000	/* Heathrow NVRAM image (8 KB), Phase 3 */
#define G3_NVRAM_SIZE		0x2000
#define G3_MBOX_BASE		0x27F00000	/* mailbox, uncached, LE */
#define G3_MBOX_SIZE		0x10000
/* profiling firmware (prof.cc): counters + sample ring, same uncached
   1 MB section as the mailbox, after the device rings (bus_bm.cc) */
#define G3_PROF_CNT		0x27FA1000
#define G3_PROF_RING		0x27FB0000	/* 16-byte header + entries */
#define G3_PROF_ENTRIES		16383
#define G3_PROF_MAGIC		0x464F5250u	/* 'PROF' */
#define G3_RAM_BASE		0x28000000	/* guest RAM (same as g3mem) */
#define G3_RAM_SIZE_DEFAULT	G3_MB(64)
#define G3_RAM_SIZE_MAX		G3_MB(256)
/*
 * JIT translation cache (Track C). jit/0176: 32 MB right after the largest
 * guest RAM (was 16 MB at 0x26000000). Free DDR with the MacG3 core: only
 * other cores use 0x30000000-0x3BFFFFFF, Rage Pro VRAM is at 0x3C000000.
 * At most 32 MB, so that every branch inside the cache (fragment links,
 * patched block links) stays within B's +-32 MB.
 */
#define G3_JIT_BASE		0x38000000
#define G3_JIT_SIZE		G3_MB(32)

/*
 * Disk DDR buffer (docs/disk_ddr.md phase 2): g3disk --ddr copies sector data
 * here (through /dev/mem, uncached) and the core moves it to/from the drives
 * through the ACP (macg3_blk engine). 3 x 8 KB slots in 64 KB, right after
 * the carve-out, below the Rage Pro VRAM (0x3C000000). Not mapped by the
 * firmware or Linux.
 */
#define G3_DISKBUF_BASE		0x3A000000
#define G3_DISKBUF_SIZE		0x10000

/*
 * Rage Pro 3D capture ring (docs/ragepro_3d.md §8.2, r3d_capture.h): the
 * firmware forwards the guest's 3D register writes here for the HPS engine.
 * 1 MB, Normal non-cacheable in the firmware (mmu.c), /dev/mem on Linux.
 */
#define G3_R3D_RING_BASE	0x3A100000
#define G3_R3D_RING_SIZE	G3_MB(1)

#define G3_CARVE_BASE		G3_FW_BASE
#define G3_CARVE_END		(G3_JIT_BASE + G3_JIT_SIZE)	/* 0x3A000000 */

/* HPS registers (Cyclone V TRM; confirmed on the board by T0.2) */
#define HPS_RSTMGR_BASE		0xFFD05000
#define HPS_RSTMGR_MPUMODRST	0xFFD05010	/* bit 1 = CPU1 in reset */
#define HPS_MPUMODRST_CPU1	(1u << 1)
#define HPS_SYSMGR_BASE		0xFFD08000
#define HPS_SYSMGR_CPU1START	0xFFD080C4	/* romcodegrp cpu1startaddr */
#define HPS_UART0_BASE		0xFFC02000	/* Linux console ttyS0 */
#define HPS_UART1_BASE		0xFFC03000	/* ttyS1, unused (tx 0) */
#define A9_PERIPH_BASE		0xFFFEC000	/* SCU */
#define A9_SCU_CTRL		0xFFFEC000
#define A9_GT_BASE		0xFFFEC200	/* global timer, 200 MHz */
#define A9_GT_CNT_LO		0xFFFEC200
#define A9_GT_CNT_HI		0xFFFEC204
#define A9_GT_CTRL		0xFFFEC208
#define A9_GIC_CPU_BASE		0xFFFEC100
#define A9_PTIMER_BASE		0xFFFEC600	/* private timer (banked) */
#define A9_GICD_BASE		0xFFFED000
#define A9_PL310_BASE		0xFFFEF000
#define A9_GT_HZ		200000000u

/* 1 MB sections the firmware maps (everything else faults) */
#define G3_DEV_SECTION_HPS	0xFFC00000	/* UART, rstmgr, sysmgr, ... */
#define G3_DEV_SECTION_MPCORE	0xFFF00000	/* SCU/GIC/timers 0xFFFEC000, PL310 */
#define G3_DEV_LWH2F_BASE	0xFF200000	/* LW H2F bridge (Phase 3) */
#define G3_H2F_BASE		0xC0000000	/* H2F bridge (Phase 3), SO, XN */
#define G3_H2F_SIZE		0x3C000000

#endif
