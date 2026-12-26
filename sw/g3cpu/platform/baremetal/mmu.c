/*
 * MacG3 Phase 1b: core #1 page tables and caches (plan section 1.5 steps
 * 6-7). Short descriptors, 1 MB sections, TTBCR = 0, all domains client.
 * Runs before the MMU is on (called from start.S), so: plain aligned word
 * stores only.
 */
#include "fw.h"

/* section descriptor bits (TEX remap off, access flag off) */
#define SEC		0x00002u
#define SEC_B		(1u << 2)
#define SEC_C		(1u << 3)
#define SEC_XN		(1u << 4)
#define SEC_AP_RW	(3u << 10)
#define SEC_TEX(x)	((uint32_t)(x) << 12)
#define SEC_S		(1u << 16)

/* Normal, inner + outer write-back write-allocate, shareable */
#define MEM_WBWA	(SEC | SEC_TEX(1) | SEC_C | SEC_B | SEC_AP_RW | SEC_S)
/* Normal, non-cacheable, shareable (mailbox: shared with LE Linux, uncached) */
#define MEM_NC		(SEC | SEC_TEX(1) | SEC_AP_RW | SEC_S | SEC_XN)
/* Device (shareable) and strongly ordered */
#define MEM_DEV		(SEC | SEC_B | SEC_AP_RW | SEC_XN)
#define MEM_SO		(SEC | SEC_AP_RW | SEC_XN)

/* TTBR0 walk attributes as Linux SMP: IRGN WBWA, S, NOS, RGN WBWA */
#define TTB_FLAGS	0x6Au

/*
 * jit/0285 (round 18.1): TTBR0 values (table | walk attributes) for C code (host) and for translated code (shadow,
 * docs/arm_mmu_design.md section 3.1). The shadow is a copy of the host table for now: the JIT switches between
 * them at every exit and re-entry (jitc_mmu.S ttbr_to) with no change in what is mapped.
 */
uint32_t gJitcTtbrHost, gJitcTtbrShadow;
#define G3_PT_SHADOW	(G3_PT_BASE + 0x8000)	/* 16 KB aligned, after the host L1 and its L2 */

static void map(uint32_t *l1, uint32_t pa, uint32_t size, uint32_t attr)
{
	for (uint32_t a = pa; a - pa < size; a += 0x100000)
		l1[a >> 20] = (a & 0xFFF00000u) | attr;
}

void mmu_enable(void)
{
	uint32_t *l1 = (uint32_t *)G3_PT_BASE;		/* 16 KB aligned */
	for (int i = 0; i < 4096; i++) l1[i] = 0;		/* fault: Linux RAM and the rest */

	/* carve-out: firmware, page tables, heap, JIT cache, ROM, control page */
	map(l1, G3_FW_BASE, G3_MBOX_BASE - G3_FW_BASE, MEM_WBWA);
	map(l1, G3_MBOX_BASE & 0xFFF00000u, 0x100000, MEM_NC);
	map(l1, G3_RAM_BASE, G3_RAM_SIZE_MAX, MEM_WBWA | SEC_XN);
	map(l1, G3_JIT_BASE, G3_JIT_SIZE, MEM_WBWA);	/* jit/0176: RWX */
	map(l1, G3_R3D_RING_BASE, G3_R3D_RING_SIZE, MEM_NC);	/* Rage Pro 3D capture ring (r3d_capture.h) */
	/*
	 * Devices: only the MPCore private page 0xFFFEC000 (SCU, GIC CPU
	 * interface, global timer, private timer/watchdog), privileged
	 * read-only, through a 4 KB-page table. Core #1 only reads the global
	 * timer (plan section 1.6); everything Linux owns - reset and system
	 * manager, UARTs, PL310, GIC distributor - stays unmapped so a wild
	 * core #1 cannot reset or reconfigure the board.
	 */
	uint32_t *l2 = (uint32_t *)(G3_PT_BASE + 0x4000);	/* 1 KB aligned */
	for (int i = 0; i < 256; i++) l2[i] = 0;
	l2[(A9_PERIPH_BASE >> 12) & 0xff] = (A9_PERIPH_BASE & 0xFFFFF000u) |
		(1u << 9) | (1u << 4) |		/* AP2:AP = 101: privileged read-only */
		(1u << 2) |			/* B, TEX 000: shareable device */
		0x2 | 0x1;			/* small page, XN */
#ifdef MACG3_JIT_PROF
	/*
	 * Profiling firmware (prof.cc) only: the private page read/write (GIC
	 * CPU interface, private timer, both banked per core) and the GIC
	 * distributor page, of which it writes only core #1's banked PPI enable
	 * and priority words.
	 */
	l2[(A9_PERIPH_BASE >> 12) & 0xff] = (A9_PERIPH_BASE & 0xFFFFF000u) |
		(3u << 4) | (1u << 2) | 0x2 | 0x1;	/* AP = 011: read/write */
	l2[(A9_GICD_BASE >> 12) & 0xff] = (A9_GICD_BASE & 0xFFFFF000u) |
		(3u << 4) | (1u << 2) | 0x2 | 0x1;
#endif
	l1[A9_PERIPH_BASE >> 20] = (uint32_t)l2 | 0x1;		/* page table, domain 0 */

	/*
	 * Phase 3: FPGA bridges, strongly ordered, never executable. H2F
	 * (0xC0000000, 960 MB) carries guest MMIO, the LW-H2F section holds the
	 * seam registers. Only touched by the mister bus backend, which checks
	 * the seam ID first; g3core starts it only with the MacG3 core loaded
	 * (an access with no slave behind the bridge would hang core #1).
	 */
	map(l1, G3_H2F_BASE, G3_H2F_SIZE, MEM_SO);
	map(l1, G3_DEV_LWH2F_BASE, 0x100000, MEM_SO);

	uint32_t *sh = (uint32_t *)G3_PT_SHADOW;
	for (int i = 0; i < 4096; i++) sh[i] = l1[i];
	gJitcTtbrHost = (uint32_t)l1 | TTB_FLAGS;
	gJitcTtbrShadow = (uint32_t)sh | TTB_FLAGS;

	dsb();
	uint32_t zero = 0;
	__asm__ volatile("mcr p15, 0, %0, c2, c0, 2" :: "r"(zero));		/* TTBCR = 0 */
	__asm__ volatile("mcr p15, 0, %0, c2, c0, 0" :: "r"((uint32_t)l1 | TTB_FLAGS));	/* TTBR0 */
	__asm__ volatile("mcr p15, 0, %0, c3, c0, 0" :: "r"(0x55555555u));	/* DACR: client */
	__asm__ volatile("mcr p15, 0, %0, c13, c0, 1" :: "r"(zero));		/* CONTEXTIDR */
	__asm__ volatile("mcr p15, 0, %0, c8, c7, 0" :: "r"(zero));		/* TLBIALL */
	__asm__ volatile("mcr p15, 0, %0, c7, c5, 0" :: "r"(zero));		/* ICIALLU */
	__asm__ volatile("mcr p15, 0, %0, c7, c5, 6" :: "r"(zero));		/* BPIALL */
	dsb();
	isb();
	uint32_t sctlr;
	__asm__ volatile("mrc p15, 0, %0, c1, c0, 0" : "=r"(sctlr));
	sctlr |= (1u << 0) | (1u << 2) | (1u << 11) | (1u << 12);		/* M, C, Z, I */
	sctlr &= ~(1u << 1);							/* A: unaligned OK */
	__asm__ volatile("mcr p15, 0, %0, c1, c0, 0" :: "r"(sctlr) : "memory");
	isb();
}

/* JIT ABI (docs/jit_abi.md, plan section 7): make freshly written code
 * visible to instruction fetch. To the point of unification only: no L2
 * operations (the L2 is unified and shared). Erratum 764369: DSB first. */
void platform_sync_icache(void *addr, uint32_t len)
{
	uintptr_t a = (uintptr_t)addr & ~31u, end = (uintptr_t)addr + len;
	dsb();
	for (uintptr_t p = a; p < end; p += 32)
		__asm__ volatile("mcr p15, 0, %0, c7, c11, 1" :: "r"(p));	/* DCCMVAU */
	dsb();
	for (uintptr_t p = a; p < end; p += 32)
		__asm__ volatile("mcr p15, 0, %0, c7, c5, 1" :: "r"(p));	/* ICIMVAU */
	__asm__ volatile("mcr p15, 0, %0, c7, c5, 6" :: "r"(0));		/* BPIALL */
	dsb();
	isb();
}

void dcache_clean_range(void *addr, uint32_t len)
{
	uintptr_t a = (uintptr_t)addr & ~31u, end = (uintptr_t)addr + len;
	dsb();
	for (uintptr_t p = a; p < end; p += 32)
		__asm__ volatile("mcr p15, 0, %0, c7, c10, 1" :: "r"(p));	/* DCCMVAC */
	dsb();
}
