/*
 * MacG3 Phase 1b: BusBackend glue of the bare-metal firmware. Replaces
 * PearPC's io/bus/bus.cc + bus_platform_linux.cc on core #1: guest RAM is
 * the carve-out (mapped write-back cacheable by mmu.c), the ROM copy sits
 * at G3_ROM_BASE, the timebase is the A9 global timer.
 *
 * Backends (mailbox G3MB_CFG_BUS_BACKEND):
 *   null     reads return all-ones, writes are dropped (boot ROM watching)
 *   testmem  RAM only: any MMIO is a fatal error (test ELFs never do I/O)
 * The bus trace has the same format as the Linux build's bus_trace.
 */
#include "fw.h"
#include "system/types.h"
#include "io/bus/bus.h"
#include "cpu/cpu.h"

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
}

static inline void trace(char rw, uint32 pa, uint64 data, int size, int r)
{
	if (!gTraceLeft) return;
	if (gTraceLeft > 0) gTraceLeft--;
	fw_printf("[BUS] %c%d pa=%08x data=%0*llx pc=%08x%s\n", rw, size, pa, size * 2,
		  (unsigned long long)data, ppc_cpu_get_pc(0),
		  r == BUS_OK ? "" : (r == BUS_EXC ? " EXC" : " FATAL"));
}

int bus_read(uint32 pa, uint64 &data, int size)
{
	int r = gBus->read(pa, data, size);
	trace('R', pa, data, size, r);
	if (r == BUS_FATAL) fw_printf("[MacG3] testmem: MMIO read pa=%08x pc=%08x\n", pa, ppc_cpu_get_pc(0));
	return r;
}

int bus_write(uint32 pa, uint64 data, int size)
{
	int r = gBus->write(pa, data, size);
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
uint64 bus_platform_gt_read() { return gt_read(); }
