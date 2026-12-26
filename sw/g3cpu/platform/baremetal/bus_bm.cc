/*
 * MacG3 Phase 1b: BusBackend glue of the bare-metal firmware. Replaces
 * PearPC's io/bus/bus.cc + bus_platform_linux.cc on core #1: guest RAM is
 * the carve-out (mapped write-back cacheable by mmu.c), the ROM copy sits
 * at G3_ROM_BASE, the timebase is the A9 global timer.
 *
 * Backends (mailbox G3MB_CFG_BUS_BACKEND):
 *   null     reads return all-ones, writes are dropped (boot ROM watching)
 *   testmem  RAM only: any MMIO is a fatal error (test ELFs never do I/O)
 *   mister   Phase 3: the MacG3 MiSTer core. Guest MMIO PA >= 0xC4000000
 *            goes over the H2F bridge at PA - 0x04000000 (strongly
 *            ordered, sized); guest PCI memory 0x80000000-0x83FFFFFF
 *            (the Rage Pro BARs) at PA + 0x40000000, i.e. the first 64 MB
 *            of the H2F window (docs/phase5.md "Board"); other PCI
 *            memory reads all-ones. The seam registers on the LW-H2F bridge set
 *            up the DBDMA/ACP windows; the IRQ comes from the word the
 *            core mirrors into G3_CTRL_BASE over the ACP (docs/phase3.md).
 * The bus trace has the same format as the Linux build's bus_trace.
 */
#include "fw.h"
#include "system/types.h"
#include "io/bus/bus.h"
#include "cpu/cpu.h"
#include "seam.h"
#include "r3d_capture.h"
#ifdef MACG3_JITC
#include "cpu/cpu_jitc_armv7/ppc_cpu.h"
#include "cpu/cpu_jitc_armv7/ppc_mmu.h"
extern PPC_CPU_State *gCPU;
#endif

static volatile uint32 gIrqNever = 0;
static int gTraceLeft = 0;
static bool gTestmem = false;

static byte *bm_alloc_ram(uint32 size, uint64 &ram_pa)
{
	if (size > G3_RAM_SIZE_MAX) return NULL;
	ram_pa = G3_RAM_BASE;
	return (byte *)G3_RAM_BASE;
}

static int bm_read(uint32 pa, uint64 &data, int size)
{
	data = size == 8 ? ~0ULL : ((1ULL << (size * 8)) - 1);
	return gTestmem ? BUS_FATAL : BUS_OK;
}

static int bm_write(uint32 pa, uint64 data, int size)
{
	return gTestmem ? BUS_FATAL : BUS_OK;
}

static int bm_write_burst(uint32 pa, const byte *src, uint32 len)
{
	return gTestmem ? BUS_FATAL : BUS_OK;
}

static uint32 bm_poll_irq() { return 0; }

/* ---- mister backend ------------------------------------------------- */
/*
 * Value contract of the bridge: the value of a 1/2/4-byte access is the
 * little-endian integer in the byte lanes of that access. A BE8 build
 * swaps half-words and words (as the LE mailbox).
 */
static inline uint16 le16(uint16 v)
{
#ifdef __ARMEB__
	return __builtin_bswap16(v);
#else
	return v;
#endif
}
/* guest PCI memory window: guest 0x80000000-0x83FFFFFF = H2F offset 0-0x03FFFFFF
   (fpga/rtl/macg3_h2f.v) */
#define G3H2F_PCI_MIN		0x80000000u
#define G3H2F_PCI_END		0x84000000u
#define G3H2F_PCI_HOST		0xC0000000u
static inline bool h2f_ok(uint32 pa)
{
	return pa >= G3H2F_GUEST_MIN || (pa >= G3H2F_PCI_MIN && pa < G3H2F_PCI_END);
}
static inline uintptr_t h2f(uint32 pa)
{
	if (pa < G3H2F_GUEST_MIN) return (uintptr_t)(pa - G3H2F_PCI_MIN + G3H2F_PCI_HOST);
	return (uintptr_t)(pa - G3H2F_SHIFT);
}
static inline uint32 seam_rd(uint32 off) { return le32_read(G3SEAM_BASE + off); }
static inline void seam_wr(uint32 off, uint32 v) { le32_write(G3SEAM_BASE + off, v); }

static uint32 mister_rd(uint32 pa, int size)
{
	uintptr_t a = h2f(pa);
	switch (size) {
	case 1: return *(volatile uint8 *)a;
	case 2:
		if (pa & 1) return (mister_rd(pa, 1) << 8) | mister_rd(pa + 1, 1);
		return le16(*(volatile uint16 *)a);
	default:
		if (pa & 3) return (mister_rd(pa, 2) << 16) | mister_rd(pa + 2, 2);
		return le32_swap(*(volatile uint32 *)a);
	}
}

static void mister_wr(uint32 pa, uint32 v, int size)
{
	uintptr_t a = h2f(pa);
	switch (size) {
	case 1: *(volatile uint8 *)a = (uint8)v; break;
	case 2:
		if (pa & 1) { mister_wr(pa, v >> 8, 1); mister_wr(pa + 1, v & 0xff, 1); break; }
		*(volatile uint16 *)a = le16((uint16)v);
		break;
	default:
		if (pa & 3) { mister_wr(pa, v >> 16, 2); mister_wr(pa + 2, v & 0xffff, 2); break; }
		*(volatile uint32 *)a = le32_swap(v);
		break;
	}
}


/*
 * Device access ring (debug, 9.2.2 board stall): the guest's accesses to the
 * Heathrow PIC, VIA/Cuda, MESH and DBDMA channel 0, plus changes of the IRQ
 * word seen at those accesses, in uncached memory past the mailbox
 * (G3_RING_BASE, same 1 MB uncached section) for 'dd if=/dev/mem' from Linux.
 * A read is logged only when it returns a different value from the last
 * read of that register (a write to the register forgets it), so polling
 * loops do not wipe the history; writes are always logged. Entry (4 LE
 * words): info = [31] write, [30:24] kind (0 VIA reg, 1 PIC word, 2 IRQ
 * word, 3 MESH reg, 4 DBDMA ch0 word, 5 IDE1 reg (pa >> 4; data-register reads are
 * only counted in the fold), 6 DBDMA ch12 word; kinds 5/6 log the guest pc in the r24
 * word), [23:16] register, [15:0] reads
 * folded since the previous entry (saturating); data; global timer >> 8
 * (1.28 us); guest r24 (the 68k PC in the NanoKernel emulator).
 * Header at G3_RING_BASE: magic, entries written (free-running), size.
 * Off unless the loader sets G3MB_CFG_RING (g3core --cfg 0xa0=1; 0xa0=2: ring 2
 * gets IDE1 and DBDMA ch12 only, for a whole ATAPI CD history; 0xa0=3: as 2,
 * and in JIT builds the IDE1/ch12 entries hold the physical address of the
 * pc in the timer word and the guest LR in the last word, to find the driver
 * code in a RAM dump; docs/cdrom_boot.md, 9.2.2 hang): it cost
 * ~1.8 % of core #1 in the 9.2.2 boot (a global-timer read and uncached
 * stores per device access). The header is written either way.
 */
#define G3_RING_BASE	(G3_MBOX_BASE + 0x10000)
#define G3_RING_MAGIC	0x474E4952u	/* 'RING' */
struct Ring { volatile uint32 *mem; uint32 size, n, fold; };
/* 0: everything (4096); 1: Cuda only (VIA port B, SR, ACR, IER, DDRB, IFR
   SR-bit changes; 16384); 2: disk only (MESH, DBDMA ch0, IDE1, DBDMA ch12;
   16384). Each ring
   has its own 16-byte header (magic, entries written, size). */
static Ring gRings[4] = {
	{ (volatile uint32 *)(G3_RING_BASE), 4096, 0, 0 },
	{ (volatile uint32 *)(G3_RING_BASE + 0x10010), 16384, 0, 0 },
	{ (volatile uint32 *)(G3_RING_BASE + 0x50020), 16384, 0, 0 },
	{ (volatile uint32 *)(G3_RING_BASE + 0xE0000), 4000, 0, 0 },	/* 0x27FF0000: after G3_PROF_RING */
};
static uint32 gRingIrq = 2, gRingIfrSr = 2;
static bool gRingOn = false;
static bool gRingIde1 = false;	/* G3MB_CFG_RING = 2: ring 2 holds IDE1 and DBDMA ch12 only */
static bool gRingPhys = false;	/* G3MB_CFG_RING = 3: as 2, IDE1/ch12 entries hold the physical pc and LR (JIT) */
/* experiment (cfg G3MB_CFG_IDE_EMPTY): an IDE status read of 0 (the core's
   ata.v with no disk reads the task file as 0) returns 0x7F, what an empty
   IDE bus with the DD7 pull-down reads */
static bool gIdeEmpty = false;

/*
 * IDE1 (Heathrow +0x21000, the second ATA bus) has no model: the cell acks and
 * reads 0. Open Firmware 2.0f1's heathrow-ata driver runs probe-bus on both
 * buses when the boot path starts with "ide" (Mac OS X: ide0/disk@0:3): it
 * resets the bus (device control 0x0E, then 0x02) and polls identify-bus until
 * error = 1, sector count = 1, sector number <= 1 and (drive/head & 0x0F) = 0,
 * the post-reset diagnostic signature, or 30 000 ms. Only the timeout means "no
 * device", so the empty bus cost 30 s before `ok` (35.7 s vs 5.6 s; a real Beige
 * G3 has its CD-ROM there). So, as a device would: after a device control write
 * with SRST, error, sector count and sector number read 1 until the next task
 * file write. OF then sees an ATA signature (cylinder 0), makes an ide1/disk
 * node and does nothing more with it. Drivers that select a unit, write test
 * patterns or issue a command write the task file first and see the empty bus
 * as before. G3MB_CFG_IDE1_NOSIG = 1: off. docs/jit_j5.md section 16.
 */
static bool gIde1SigOn = true, gIde1Sig = false;

static inline void ide1_snoop(uint32 pa, uint32 v)
{
	uint32 off = pa - 0xF3021000u;
	if (off == 0x160) {
		if (v & 4) gIde1Sig = gIde1SigOn;	/* SRST */
	} else if (off < 0x80) {
		gIde1Sig = false;
	}
}

static uint32 gRingLast[7 * 64];
static uint8 gRingValid[7 * 64];

static inline void ring_wr(Ring &r, uint32 i, uint32 v) { r.mem[i] = le32_swap(v); }

static void ring_put(Ring &r, uint32 info, uint32 data, uint32 t, uint32 r24)
{
	uint32 i = 4 + 4 * (r.n % r.size);
	ring_wr(r, i, info | (r.fold > 0xffff ? 0xffff : r.fold));
	ring_wr(r, i + 1, data);
	ring_wr(r, i + 2, t);
	ring_wr(r, i + 3, r24);
	r.fold = 0;
	r.n++;
	ring_wr(r, 1, r.n);
}

static void ring_dev_log(uint32 pa, uint32 data, bool w);
static inline void ring_dev(uint32 pa, uint32 data, bool w)
{
	if (__builtin_expect(gRingOn, 0)) ring_dev_log(pa, data, w);
}

/*
 * Ring 3 (2026-11-24, 9.2.2 VBL interrupt switched off at the Finder): guest
 * WRITES to the Rage Pro control registers in register block 0 (the top
 * 1 KB of either aperture, (pa & 0x7FFC00) == 0x7FFC00 in PCI memory
 * 0x80000000-0x83FFFFFF): CRTC_INT_CNTL 0x18, CRTC_GEN_CNTL 0x1C,
 * BUS_CNTL 0xA0, GEN_TEST_CNTL 0xD0, CONFIG_CNTL 0xDC; and to the PCI
 * configuration ports (Grackle CF8 0xFEC00000, CFC 0xFEE00000).
 * A write equal to the previous one to the same register is not logged
 * (GEN_TEST_CNTL is rewritten for every cursor update), nor a
 * CRTC_INT_CNTL write that differs only in the status (ack) bits 2, 4, 8,
 * 10 (either byte order): the VBL handler acks 60 times a second.
 * Also every guest MMIO access that took longer than 5 ms (kind 8 read,
 * 9 write), e.g. an H2F timeout (~63 ms) while the card waits for its 2D
 * engine.
 * Entry: info = [30:24] kind (5 card reg, 6 CF8, 7 CFC, 8 slow read,
 * 9 slow write), [23:0] pa (kinds 8/9: the duration in 1.28 us units);
 * data (kinds 8/9: the full PA); guest pc (JIT: the block's pc); guest r24. At 0x27FF0000 (after
 * G3_PROF_RING), 4000 entries.
 */
static uint32 gCardLast[5] = { ~0u, ~0u, ~0u, ~0u, ~0u };
static void ring_card_log(uint32 pa, uint32 data)
{
	uint32 kind;
	if (pa - 0x80000000u < 0x04000000u && (pa & 0x7FFC00u) == 0x7FFC00u) {
		uint32 off = pa & 0x3FC, k;
		switch (off) {
		case 0x18: k = 0; data &= ~0x14050514u; break;
		case 0x1C: k = 1; break;
		case 0xA0: k = 2; break;
		case 0xD0: k = 3; break;
		case 0xDC: k = 4; break;
		default: return;
		}
		if (gCardLast[k] == data) return;
		gCardLast[k] = data;
		kind = 5;
	} else if ((pa & 0xFFFFF000u) == 0xFEC00000u) kind = 6;
	else if ((pa & 0xFFFFF000u) == 0xFEE00000u) kind = 7;
	else return;
	ring_put(gRings[3], (kind << 24) | (pa & 0xFFFFFF), data, ppc_cpu_get_pc(0), ppc_cpu_get_gpr(0, 24));
}

static void ring_dev_log(uint32 pa, uint32 data, bool w)
{
	uint32 kind, reg;
	if (w) ring_card_log(pa, data);
	if (pa - 0xF3016000u < 0x2000) { kind = 0; reg = (pa >> 9) & 15; }
	else if (pa - 0xF3000010u < 0x20) { kind = 1; reg = (pa >> 2) & 15; }
	else if (pa - 0xF3010000u < 0x100) { kind = 3; reg = (pa >> 4) & 15; }
	else if (pa - 0xF3008000u < 0x100) { kind = 4; reg = (pa >> 2) & 63; }
	else if (pa - 0xF3021000u < 0x1000) {	/* IDE1 (ATAPI CD) task file; data reads folded */
		if (!w && (pa & 0xfff) == 0) { gRings[2].fold++; return; }
		kind = 5; reg = (pa >> 4) & 63;
	}
	else if (pa - 0xF3008C00u < 0x100) { kind = 6; reg = (pa >> 2) & 63; }	/* DBDMA ch12 (IDE1) */
	else return;
	uint32 t = (uint32)(gt_read() >> 8), r24 = ppc_cpu_get_gpr(0, 24);
	if (kind >= 5) r24 = ppc_cpu_get_pc(0);	/* IDE1: the guest pc (block level) instead of r24 */
#ifdef MACG3_JITC
	if (kind >= 5 && gRingPhys) {	/* ring mode 3: word 2 = physical pc (0 if unmapped), word 3 = LR */
		uint32 ppa = 0;
		if (ppc_effective_to_physical(*gCPU, r24, PPC_MMU_READ | PPC_MMU_CODE | PPC_MMU_NO_EXC, ppa) != PPC_MMU_OK) ppa = 0;
		t = ppa; r24 = gCPU->lr;
	}
#endif
	uint32 irq = *gBusIrqWord != 0;
	if (irq != gRingIrq) { gRingIrq = irq; ring_put(gRings[0], 2u << 24, irq, t, r24); }
	uint32 info = (w ? 0x80000000u : 0) | (kind << 24) | (reg << 16);
	/* Cuda ring: port B / SR / ACR / IER / DDRB, IFR only when its SR bit changes */
	if (kind == 0) {
		bool cuda = reg == 0 || reg == 15 || reg == 2 || reg == 10 || reg == 11 || reg == 14;
		if (reg == 13 && !w) {
			uint32 sr = (data >> 2) & 1;
			if (sr != gRingIfrSr) { gRingIfrSr = sr; cuda = true; }
		} else if (reg == 13) cuda = true;
		if (cuda && (w || reg == 13 || !gRingValid[reg] || gRingLast[reg] != data))
			ring_put(gRings[1], info, data, t, r24);
		else if (cuda) gRings[1].fold++;
	} else if (kind >= 3 && (kind >= 5 || !gRingIde1)) {
		uint32 k = kind * 64 + reg;
		if (w || !gRingValid[k] || gRingLast[k] != data) ring_put(gRings[2], info, data, t, r24);
		else gRings[2].fold++;
	}
	uint32 k = kind * 64 + reg;
	if (w) {
		gRingValid[k] = 0;
	} else {
		if (gRingValid[k] && gRingLast[k] == data) { gRings[0].fold++; return; }
		gRingValid[k] = 1;
		gRingLast[k] = data;
	}
	ring_put(gRings[0], info, data, t, r24);
}

static void ring_init()
{
	gRingOn = mb_read(G3MB_CFG_RING) != 0;
	gRingIde1 = mb_read(G3MB_CFG_RING) >= 2;
	gRingPhys = mb_read(G3MB_CFG_RING) == 3;
	gIdeEmpty = mb_read(G3MB_CFG_IDE_EMPTY) != 0;
	gIde1SigOn = mb_read(G3MB_CFG_IDE1_NOSIG) == 0;
	gIde1Sig = false;
	for (int j = 0; j < 4; j++) {
		Ring &r = gRings[j];
		for (uint32 i = 0; i < 4 + 4 * r.size; i++) r.mem[i] = 0;
		ring_wr(r, 0, G3_RING_MAGIC);
		ring_wr(r, 2, r.size);
	}
}

#ifdef MACG3_JIT_PROF
/* profiling build: guest MMIO by 256-byte block of the Heathrow (PA
   0xF3000000-0xF30FFFFF); slot 4096 = anything else */
uint32 gProfMmio[4097];
static inline void prof_mmio(uint32 pa)
{
	gProfMmio[pa - 0xF3000000u < 0x100000 ? (pa - 0xF3000000u) >> 8 : 4096]++;
}
#else
static inline void prof_mmio(uint32) {}
#endif

static inline void ring_slow(uint32 pa, uint64 t0, bool w)
{
	if (__builtin_expect(gRingOn, 0)) {
		uint64 dt = gt_read() - t0;
		if (dt > 1000000u)	/* 5 ms at 200 MHz */
			ring_put(gRings[3], ((w ? 9u : 8u) << 24) | (dt >> 8 > 0xFFFFFF ? 0xFFFFFFu : (uint32)(dt >> 8)), pa,
				 ppc_cpu_get_pc(0), ppc_cpu_get_gpr(0, 24));
	}
}

/*
 * Rage Pro 3D on the HPS (docs/ragepro_3d.md §8.2, r3d_capture.h): the guest's
 * 3D register writes go into a DDR ring for the HPS engine as well as to the
 * card; while the ring is not drained, 2D triggers, page flips and
 * framebuffer accesses wait for it and GUI_STAT / FIFO_STAT read busy.
 * Nothing goes into the ring until an HPS consumer has acked (sim/ragepro/hps/
 * r3dd), so without one the cost is the PCI-window decode of card accesses.
 */
static_assert(r3dcap::RING_PA == G3_R3D_RING_BASE, "ring address");
struct R3dEnvBm {
	enum : uint64 { TICKS_PER_MS = A9_GT_HZ / 1000 };
	static uint32 ld(uint32 w) { return le32_read(G3_R3D_RING_BASE + 4 * w); }
	static void st(uint32 w, uint32 v) { le32_write(G3_R3D_RING_BASE + 4 * w, v); }
	static void mb() { dmb(); }
	static uint64 now() { return gt_read(); }
	static void idle() {}
};
static r3dcap::Capture<R3dEnvBm> gR3d;

static int bm_mister_read(uint32 pa, uint64 &data, int size)
{
	prof_mmio(pa);
	uint64 t0 = gRingOn ? gt_read() : 0;
	if (!h2f_ok(pa)) {
		/* PCI memory outside the window: nothing there */
		data = size == 8 ? ~0ULL : ((1ULL << (size * 8)) - 1);
		return BUS_OK;
	}
	bool pci = pa - G3H2F_PCI_MIN < G3H2F_PCI_END - G3H2F_PCI_MIN;
	if (pci) gR3d.before_read(pa);
	if (size == 8)
		data = ((uint64)mister_rd(pa, 4) << 32) | mister_rd(pa + 4, 4);
	else
		data = mister_rd(pa, size);
	if (pci && size == 4) {
		uint32 d = (uint32)data;
		gR3d.after_read(pa, 4, d);
		data = d;
	}
	if (__builtin_expect(gIdeEmpty, 0) && size == 1 && data == 0 &&
	    (pa & 0xFFFFE000u) == 0xF3020000u && ((pa & 0xfff) == 0x70 || (pa & 0xfff) == 0x160))
		data = 0x7F;
	if (__builtin_expect(gIde1Sig, 0) && size == 1 && (pa & ~0x30u) == 0xF3021000u && (pa & 0x30))
		data = 1;	/* IDE1 error / sector count / sector number after SRST */
	ring_slow(pa, t0, false);
	ring_dev(pa, (uint32)data, false);
	return BUS_OK;
}

/*
 * JIT: the chipset's DBDMA engine writes guest RAM through the ACP, which
 * the JIT never sees, so translated code in a disk buffer would go stale
 * (Mac OS 8.6 under the JIT bombed with a 68k illegal instruction after
 * ~1,900 disk reads; dropping every translation periodically got past it).
 * Snoop the guest's channel register writes (Heathrow +0x8000, 16 channels
 * of 0x100, rtl/dbdma.v): when a channel is set to RUN or WAKE, walk its
 * descriptor program from the last CommandPtr and drop the translations of
 * every INPUT_MORE/INPUT_LAST buffer (cmd 2/3) before the engine fills it,
 * following "branch always" descriptors, at most 1024 descriptors.
 * jitcInvalidatePA is weak: the interpreter firmware has no JIT.
 */
extern "C" void jitcInvalidatePA(uint32 pa) __attribute__((weak));
#define DBDMA_BASE 0xF3008000u
static uint32 gDbdmaCmdPtr[16];

static uint32 guest_le32(uint32 pa)
{
	const byte *p = (const byte *)(uintptr_t)(G3_RAM_BASE + pa);
	return p[0] | (p[1] << 8) | (p[2] << 16) | ((uint32)p[3] << 24);
}

static void dbdma_drop_inputs(uint32 cp)
{
	uint32 ram = mb_read(G3MB_CFG_RAM_SIZE);
	for (int n = 0; n < 1024; n++) {
		if ((cp & 15) || cp > ram - 16) return;
		uint32 w0 = guest_le32(cp), addr = guest_le32(cp + 4), dep = guest_le32(cp + 8);
		uint32 cmd = w0 >> 28, b = (w0 >> 18) & 3, count = w0 & 0xffff;
		if (cmd >= 7) return;			/* STOP, or DEAD */
		if ((cmd == 2 || cmd == 3) && count && addr < ram) {
			uint32 end = addr + count - 1 < ram ? addr + count - 1 : ram - 1;
			for (uint32 p = addr & ~0xfffu; p <= end; p += 4096) jitcInvalidatePA(p);
		}
		cp = b == 3 ? dep : cp + 16;
	}
}

static void dbdma_snoop(uint32 pa, uint32 v, int size)
{
	if (size != 4 || (pa & 3)) return;
	uint32 ch = (pa >> 8) & 15, reg = pa & 0xff;
	v = __builtin_bswap32(v);		/* the chip's register value (dbdma.v swaps) */
	if (reg == 0x0c) {
		gDbdmaCmdPtr[ch] = v;
	} else if (reg == 0x00) {
		uint32 mask = v >> 16, val = v & 0xffff;
		if (mask & val & 0x9000) dbdma_drop_inputs(gDbdmaCmdPtr[ch]);	/* RUN or WAKE set */
	}
}

/*
 * Writes into the boot ROM window (the CPU core reads ROM from the copy but
 * passes ROM writes to the backend) are dropped here. On a Beige G3 the
 * Grackle ignores them (PICR1 FLASH_WR_EN clear) within a bus cycle; nothing
 * in the FPGA answers that range, so sending them over H2F cost the 63 ms
 * bridge timeout each. Mac OS 9.2.2's Apple Menu Options INIT runs with
 * A5 = 0 and writes its globals to 0xFFFFFDxx-0xFFFFFFxx: 20-30 of these per
 * boot (docs/debug_922_crash.md section 15).
 */

static int bm_mister_write(uint32 pa, uint64 data, int size)
{
	prof_mmio(pa);
	if (!h2f_ok(pa) || pa - gBusRomPA < gBusRomSize) return BUS_OK;
	if (jitcInvalidatePA && pa - DBDMA_BASE < 0x1000) dbdma_snoop(pa, (uint32)data, size);
	if (pa - 0xF3021000u < 0x1000u) ide1_snoop(pa, (uint32)data);
	ring_dev(pa, (uint32)data, true);
	bool pci = pa - G3H2F_PCI_MIN < G3H2F_PCI_END - G3H2F_PCI_MIN;
	if (pci) gR3d.before_write(pa);
	uint64 t0 = gRingOn ? gt_read() : 0;
	if (size == 8) {
		mister_wr(pa, (uint32)(data >> 32), 4);
		mister_wr(pa + 4, (uint32)data, 4);
	} else
		mister_wr(pa, (uint32)data, size);
	ring_slow(pa, t0, true);
	if (pci) {
		if (size == 8) {
			gR3d.after_write(pa, (uint32)(data >> 32), 4);
			gR3d.after_write(pa + 4, (uint32)data, 4);
		} else
			gR3d.after_write(pa, (uint32)data, size);
	} else if (pa - 0xFEC00000u < 0x00300000u)	/* Grackle CONFIG_ADDR / CONFIG_DATA: BAR0 / BAR2 of the card */
		gR3d.cfg_write(pa, (uint32)data, size);
	return BUS_OK;
}

static int bm_mister_write_burst(uint32 pa, const byte *src, uint32 len)
{
	/* PPC byte order: big-endian words */
	for (uint32 i = 0; i + 4 <= len; i += 4)
		bm_mister_write(pa + i, ((uint32)src[i] << 24) | ((uint32)src[i + 1] << 16) |
				((uint32)src[i + 2] << 8) | src[i + 3], 4);
	return BUS_OK;
}

static volatile uint32 *gIrqMister = &gIrqNever;
static uint32 bm_mister_poll_irq() { return *gIrqMister; }

static void mister_init(uint32 rom_base, uint32 rom_size)
{
	uint32 id = seam_rd(G3SEAM_ID);
	if (id != G3SEAM_ID_VALUE) fw_panic("mister: seam ID %08x (want %08x)", id, G3SEAM_ID_VALUE);
	fw_printf("[MacG3] seam v%08x, MacG3 core\n", seam_rd(G3SEAM_VERSION));

	/* fresh chipset, DMA and IRQ mirror off while the windows change */
	seam_wr(G3SEAM_CTRL, G3SEAM_CTRL_RESET);
	gt_delay_us(10);
	seam_wr(G3SEAM_CTRL, 0);
	seam_wr(G3SEAM_RAM_BASE, G3_RAM_BASE);
	seam_wr(G3SEAM_RAM_SIZE, mb_read(G3MB_CFG_RAM_SIZE));
	seam_wr(G3SEAM_ROM_BASE, rom_base);
	seam_wr(G3SEAM_ROM_SIZE, rom_size);
	seam_wr(G3SEAM_IRQ_ADDR, G3_CTRL_BASE);
	ring_init();
	gR3d.init();
	fw_printf("[MacG3] Rage Pro 3D capture ring at %08x, epoch %u\n", G3_R3D_RING_BASE, gR3d.m_epoch);
	for (uint32 off = G3SEAM_MMIO_CNT; off <= G3SEAM_IRQ_WR; off += 4) seam_wr(off, 0);

	volatile uint32 *word = (volatile uint32 *)G3_CTRL_BASE;
	*word = 0;
	dsb();
	if (mb_read(G3MB_CFG_IRQ_MODE) == 1) {
		/*
		 * Fallback: poll the seam's IRQ register (one strongly-ordered
		 * LW load, ~330 ns, per poll). Not STATUS: its RX-ready and TX-
		 * empty bits make that word non-zero without an interrupt.
		 */
		if (seam_rd(G3SEAM_VERSION) < G3SEAM_VERSION_IRQREG)
			fw_panic("mister: IRQ poll mode needs seam v%08x (core has v%08x)",
				 G3SEAM_VERSION_IRQREG, seam_rd(G3SEAM_VERSION));
		gIrqMister = (volatile uint32 *)(G3SEAM_BASE + G3SEAM_IRQ);	/* bit 0 only, any byte order: != 0 */
		seam_wr(G3SEAM_CTRL, G3SEAM_CTRL_DMA);
		fw_printf("[MacG3] IRQ: polled seam IRQ register\n");
	} else {
		gIrqMister = word;
		seam_wr(G3SEAM_CTRL, G3SEAM_CTRL_DMA | G3SEAM_CTRL_IRQ);
		fw_printf("[MacG3] IRQ: ACP-mirrored word at %08x\n", G3_CTRL_BASE);
	}

	uint32 nv = mb_read(G3MB_CFG_NVRAM);
	if (nv) {
		const byte *p = (const byte *)(uintptr_t)nv;
		for (uint32 i = 0; i < G3_NVRAM_SIZE; i++) mister_wr(0xF3060000 + i * 16, p[i], 1);
		fw_printf("[MacG3] NVRAM: 8 KB image from %08x\n", nv);
	}
}

static BusBackend gBusBm = {
	"baremetal", NULL, NULL, NULL, bm_alloc_ram, bm_read, bm_write, bm_write_burst, bm_poll_irq,
	NULL, 0, 0, NULL, 0, 0, 0, &gIrqNever,
};

BusBackend *gBus = &gBusBm;
byte *gBusRom = NULL;
uint32 gBusRomPA = 0;
uint32 gBusRomSize = 0;
volatile uint32 *gBusIrqWord = &gIrqNever;

void bus_bm_init(uint32 backend, uint32 trace, uint32 rom_base, uint32 rom_size)
{
	gTestmem = backend == G3BUS_TESTMEM;
	gBusBm.name = gTestmem ? "testmem" : "null";
	if (backend == G3BUS_MISTER) {
		gBusBm.name = "mister";
		gBusBm.read = bm_mister_read;
		gBusBm.write = bm_mister_write;
		gBusBm.write_burst = bm_mister_write_burst;
		gBusBm.poll_irq = bm_mister_poll_irq;
	}
	gTraceLeft = (int)trace;
	if (rom_size) {
		gBusRom = (byte *)(uintptr_t)rom_base;
		gBusRomSize = rom_size;
		gBusRomPA = (uint32)(0x100000000ULL - rom_size);
		gBusBm.rom_ptr = gBusRom;
		gBusBm.rom_pa = gBusRomPA;
		gBusBm.rom_size = rom_size;
		gBusBm.rom_host_pa = rom_base;
		fw_printf("[MacG3] ROM: %u KB at PA %08x\n", rom_size >> 10, gBusRomPA);
	}
	fw_printf("[MacG3] bus backend: %s\n", gBusBm.name);
	if (backend == G3BUS_MISTER) {
		mister_init(rom_base, rom_size);
		gBusIrqWord = gIrqMister;
		gBusBm.irq_word = gIrqMister;
	}
}

static inline void trace(char rw, uint32 pa, uint64 data, int size, int r)
{
	if (!gTraceLeft) return;
	if (gTraceLeft > 0) gTraceLeft--;
	fw_printf("[BUS] %c%d pa=%08x data=%0*llx pc=%08x%s\n", rw, size, pa, size * 2,
		  (unsigned long long)data, ppc_cpu_get_pc(0),
		  r == BUS_OK ? "" : (r == BUS_EXC ? " EXC" : " FATAL"));
}

#ifdef MACG3_JIT_PROF
#include "cpu/cpu_jitc_armv7/jitc_prof.h"
#define PROF_T0() uint32 t0 = le32_read(A9_GT_CNT_LO)
#define PROF_T1(ev) do { JPROF(ev); JPROF_ADD(JP_BUS_TICKS, le32_read(A9_GT_CNT_LO) - t0); } while (0)
#else
#define PROF_T0() do {} while (0)
#define PROF_T1(ev) do {} while (0)
#endif

int bus_read(uint32 pa, uint64 &data, int size)
{
	PROF_T0();
	int r = gBus->read(pa, data, size);
	PROF_T1(JP_BUS_RD);
	trace('R', pa, data, size, r);
	if (r == BUS_FATAL) fw_printf("[MacG3] testmem: MMIO read pa=%08x pc=%08x\n", pa, ppc_cpu_get_pc(0));
	return r;
}

int bus_write(uint32 pa, uint64 data, int size)
{
	PROF_T0();
	int r = gBus->write(pa, data, size);
	PROF_T1(JP_BUS_WR);
	trace('W', pa, data, size, r);
	if (r == BUS_FATAL) fw_printf("[MacG3] testmem: MMIO write pa=%08x pc=%08x\n", pa, ppc_cpu_get_pc(0));
	return r;
}

int bus_write_burst(uint32 pa, const byte *src, uint32 len)
{
	if (gTraceLeft) {
		fw_printf("[BUS] B%u pa=%08x pc=%08x\n", len, pa, ppc_cpu_get_pc(0));
		if (gTraceLeft > 0) gTraceLeft--;
	}
	return gBus->write_burst(pa, src, len);
}

bool bus_platform_gt_init() { return true; }

/*
 * The CPU core's timer reads (the JIT dispatcher polls the DEC deadline on
 * every dispatch): one strongly-ordered load of the global timer's low
 * word, extended in software, instead of gt_read()'s three. The counter
 * wraps its low word every 21 s; the dispatcher runs at least every 4096
 * guest instructions, so no wrap is missed.
 */
uint64 bus_platform_gt_read()
{
	static uint32 hi, last;
	static bool init = false;
	if (__builtin_expect(!init, 0)) {
		uint64 t = gt_read();
		hi = (uint32)(t >> 32);
		last = (uint32)t;
		init = true;
		return t;
	}
	uint32 lo = le32_read(A9_GT_CNT_LO);
	if (lo < last) hi++;
	last = lo;
	return ((uint64)hi << 32) | lo;
}
