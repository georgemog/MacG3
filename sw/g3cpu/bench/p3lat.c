/*
 * MacG3 Phase 3 - HPS bridge latency with the MacG3 core loaded (Phase 0
 * carry-over "H2F / LW-H2F read and write latency").
 *
 * Build: arm-linux-gnueabihf-gcc -O2 -marm -mcpu=cortex-a9 -o p3lat p3lat.c -lrt
 * Run:   taskset -c 0 ./p3lat [iterations=200000]
 *
 * Needs the MacG3 core (seam ID 'S3GM' at 0xFF200000). Both bridges are
 * mapped through /dev/mem, which on ARM gives strongly-ordered memory for
 * non-RAM addresses: the same memory type the bare-metal firmware uses
 * for H2F/LW (ldr/str SO). Every access is therefore non-posted from the
 * CPU's point of view: a SO store waits for the AXI write response.
 * "back-to-back" measures throughput of repeated accesses, "+ dmb"/"+dsb"
 * the cost with an explicit barrier after each.
 *
 * Accesses (all side-effect free):
 *   LW  seam SCRATCH (0x4C) read / write, seam ID read
 *   H2F machine ID  (guest 0xFF000004 -> host 0xFB000004), 16-bit read
 *   H2F Grackle CONFIG_ADDR (guest 0xFEC00000 -> host 0xFAC00000), 32-bit
 *       read / write (address latch only)
 *   H2F MacIO ESCC ch A control (guest 0xF3013020): 8-bit read (RR0)
 *   H2F unmapped PCI space (guest 0xC8000000): master-abort timeout path
 * Also: FPGA clk_sys cycles per access from the seam CYCLES counter, and
 * the seam MMIO_CNT / MMIO_TMO counters as a cross-check.
 *
 * The chipset is taken out of reset for the H2F part with DMA and IRQ
 * mirror off (CTRL = 0); CTRL is restored at exit.
 */
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#define SEAM_PA 0xFF200000UL
#define H2F_PA  0xC0000000UL
#define CLK_SYS_MHZ 66.67

static volatile uint32_t *seam;
static volatile uint8_t *h2f_fb, *h2f_fa, *h2f_ef, *h2f_c4;

static double now_ns(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC_RAW, &t);
	return t.tv_sec * 1e9 + t.tv_nsec;
}

static void *map_phys(int fd, unsigned long pa, size_t sz)
{
	void *p = mmap(NULL, sz, PROT_READ | PROT_WRITE, MAP_SHARED, fd, pa);
	if (p == MAP_FAILED) {
		fprintf(stderr, "mmap %08lx: ", pa);
		perror("");
		exit(1);
	}
	return p;
}

#define dmb() __asm__ volatile("dmb" ::: "memory")
#define dsb() __asm__ volatile("dsb" ::: "memory")

enum kind { RD8, RD16, RD32, WR32, WR32_DMB, WR32_DSB, WRRD32 };

struct res { double ns; double clk; };

static struct res run(const char *name, volatile void *a, enum kind k, long n)
{
	/* batches of 1000; report the best batch (least disturbed by Linux) */
	const long B = 1000;
	double best = 1e30, best_clk = 0;
	volatile uint32_t sink = 0;
	for (long done = 0; done < n; done += B) {
		uint32_t c0 = seam[0x48 / 4];
		double t0 = now_ns();
		for (long i = 0; i < B; i++) {
			switch (k) {
			case RD8: sink += *(volatile uint8_t *)a; break;
			case RD16: sink += *(volatile uint16_t *)a; break;
			case RD32: sink += *(volatile uint32_t *)a; break;
			case WR32: *(volatile uint32_t *)a = (uint32_t)i; break;
			case WR32_DMB: *(volatile uint32_t *)a = (uint32_t)i; dmb(); break;
			case WR32_DSB: *(volatile uint32_t *)a = (uint32_t)i; dsb(); break;
			case WRRD32: *(volatile uint32_t *)a = (uint32_t)i; sink += *(volatile uint32_t *)a; break;
			}
		}
		double t = (now_ns() - t0) / B;
		uint32_t c1 = seam[0x48 / 4];
		if (t < best) {
			best = t;
			/* the two CYCLES reads are LW accesses themselves: small bias */
			best_clk = (double)(uint32_t)(c1 - c0) / B;
		}
	}
	printf("  %-44s %8.1f ns  %6.1f clk_sys\n", name, best, best_clk);
	(void)sink;
	struct res r = { best, best_clk };
	return r;
}

int main(int argc, char **argv)
{
	long n = argc > 1 ? strtol(argv[1], NULL, 0) : 200000;
	int fd = open("/dev/mem", O_RDWR | O_SYNC);
	if (fd < 0) { perror("/dev/mem"); return 1; }
	seam = map_phys(fd, SEAM_PA, 4096);
	if (seam[0] != 0x4D473353u) {
		fprintf(stderr, "seam ID %08x: MacG3 core not loaded\n", seam[0]);
		return 1;
	}
	h2f_fb = map_phys(fd, H2F_PA + 0x3B000000UL, 4096);	/* guest FF000000 */
	h2f_fa = map_phys(fd, H2F_PA + 0x3AC00000UL, 4096);	/* guest FEC00000 */
	h2f_ef = map_phys(fd, H2F_PA + 0x2F013000UL, 4096);	/* guest F3013000 */
	h2f_c4 = map_phys(fd, H2F_PA + 0x04000000UL, 4096);	/* guest C8000000 */

	uint32_t ctrl0 = seam[0x08 / 4];
	printf("seam ID %08x version %08x, CTRL was %08x, %ld accesses per test\n",
	       seam[0], seam[1], ctrl0, n);
	printf("clk_sys %.2f MHz = %.1f ns/clk\n\n", CLK_SYS_MHZ, 1000.0 / CLK_SYS_MHZ);

	printf("LW-H2F (seam registers, no chipset involved)\n");
	run("read  ID (0x00)", &seam[0], RD32, n);
	run("read  SCRATCH (0x4C)", &seam[0x4C / 4], RD32, n);
	run("write SCRATCH back-to-back", &seam[0x4C / 4], WR32, n);
	run("write SCRATCH + dmb", &seam[0x4C / 4], WR32_DMB, n);
	run("write SCRATCH + dsb", &seam[0x4C / 4], WR32_DSB, n);
	run("write + read SCRATCH", &seam[0x4C / 4], WRRD32, n);

	seam[0x08 / 4] = 0;		/* chipset running, DMA/IRQ mirror off */
	usleep(1000);
	seam[0x24 / 4] = 0;		/* MMIO_CNT */
	seam[0x28 / 4] = 0;		/* MMIO_TMO */
	uint32_t mid = *(volatile uint16_t *)(h2f_fb + 4);
	uint32_t cfg0 = *(volatile uint32_t *)h2f_fa;
	printf("\nH2F (macg3_h2f -> macg3_top CPU bus); machine ID %04x, Grackle CONFIG_ADDR %08x\n", mid, cfg0);
	run("read16 machine ID FF000004", h2f_fb + 4, RD16, n);
	run("read32 Grackle CONFIG_ADDR FEC00000", h2f_fa, RD32, n);
	run("write32 Grackle CONFIG_ADDR back-to-back", h2f_fa, WR32, n);
	run("write32 Grackle CONFIG_ADDR + dsb", h2f_fa, WR32_DSB, n);
	run("write32 + read32 Grackle CONFIG_ADDR", h2f_fa, WRRD32, n);
	run("read8 ESCC ch A control F3013020 (RR0)", h2f_ef + 0x20, RD8, n);
	*(volatile uint32_t *)h2f_fa = cfg0;
	uint32_t cnt = seam[0x24 / 4], tmo0 = seam[0x28 / 4];
	run("read32 unmapped C8000000 (64-clk timeout)", h2f_c4, RD32, n / 10);
	uint32_t tmo1 = seam[0x28 / 4];
	printf("\nseam MMIO_CNT %u before the timeout test (expected %ld), MMIO_TMO %u -> %u\n",
	       cnt, 7 * n + 3 /* 2 probes + restore; write+read counts 2 */, tmo0, tmo1);

	seam[0x08 / 4] = ctrl0;
	return 0;
}
