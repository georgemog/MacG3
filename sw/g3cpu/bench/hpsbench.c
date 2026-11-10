/*
 * MacG3 Phase 0 — HPS memory/MMIO access benchmarks on the MiSTer.
 *
 * Build: arm-linux-gnueabihf-gcc -O2 -marm -mcpu=cortex-a9 -o hpsbench hpsbench.c -lrt
 * Run:   taskset -c 0 ./hpsbench [ddr_phys=0x28000000]
 *
 * 1. Guest-RAM candidates: malloc (cached) vs /dev/mem window of FPGA-reserved
 *    DDR (with and without O_SYNC): stream read, stream write, dependent chase.
 * 2. Device-register read latency through the HPS L3/L4 interconnect, as a
 *    proxy for MMIO round trips: FPGA manager GPI (0xFF706014, the register
 *    Main_MiSTer polls; driven by fabric) and the reset manager status
 *    register (0xFFD05000). READ ONLY — never writes device registers.
 *    (The H2F / LW-H2F bridges are not instantiated by MiSTer's sys/, so they
 *    cannot be touched without a dedicated test core.)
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

#define CPU_MHZ 800.0

static double now_ns(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1e9 + t.tv_nsec;
}

static void *map_phys(unsigned long pa, size_t sz, int sync)
{
	int fd = open("/dev/mem", O_RDWR | (sync ? O_SYNC : 0));
	if (fd < 0) {
		perror("open /dev/mem");
		return NULL;
	}
	void *p = mmap(NULL, sz, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)pa);
	close(fd);
	if (p == MAP_FAILED) {
		perror("mmap");
		return NULL;
	}
	return p;
}

static void mem_tests(const char *name, uint32_t *buf, size_t bytes)
{
	size_t words = bytes / 4;
	volatile uint32_t *v = buf;
	/* stream read */
	double t0 = now_ns();
	uint32_t acc = 0;
	for (int r = 0; r < 4; r++)
		for (size_t i = 0; i < words; i += 4)
			acc += v[i] + v[i + 1] + v[i + 2] + v[i + 3];
	double t1 = now_ns();
	/* stream write */
	for (int r = 0; r < 4; r++)
		for (size_t i = 0; i < words; i += 4) {
			v[i] = i;
			v[i + 1] = i;
			v[i + 2] = i;
			v[i + 3] = i;
		}
	double t2 = now_ns();
	double rd = 4.0 * bytes / ((t1 - t0) / 1e9) / 1e6;
	double wr = 4.0 * bytes / ((t2 - t1) / 1e9) / 1e6;

	/* dependent chase over a random single cycle (Sattolo) in 1 MB */
	size_t cw = (1u << 20) / 4;
	if (cw > words)
		cw = words;
	uint32_t lcg = 7;
	for (size_t i = 0; i < cw; i++)
		v[i] = i;
	for (size_t i = cw - 1; i > 0; i--) {
		lcg = lcg * 1664525u + 1013904223u;
		size_t j = lcg % i;
		uint32_t t = v[i];
		v[i] = v[j];
		v[j] = t;
	}
	size_t steps = 1000000;
	uint32_t idx = 0;
	double t3 = now_ns();
	for (size_t s = 0; s < steps; s++)
		idx = v[idx];
	double t4 = now_ns();
	/* small working set (8 KB, L1-resident if cacheable) chase */
	size_t sw = 2048;
	for (size_t i = 0; i < sw; i++)
		v[i] = (i + 17) % sw;
	idx = 0;
	double t5 = now_ns();
	for (size_t s = 0; s < steps; s++)
		idx = v[idx];
	double t6 = now_ns();
	printf("  %-34s read %7.1f MB/s  write %7.1f MB/s  chase(1MB) %6.1f ns  chase(8KB) %6.1f ns  [%u %u]\n",
	       name, rd, wr, (t4 - t3) / steps, (t6 - t5) / steps, acc & 1, idx & 1);
}

static void reg_latency(const char *name, unsigned long pa)
{
	unsigned long page = pa & ~0xfffUL;
	volatile uint32_t *p = map_phys(page, 4096, 1);
	if (!p)
		return;
	volatile uint32_t *r = p + ((pa & 0xfff) / 4);
	int n = 1000000;
	uint32_t acc = 0;
	double t0 = now_ns();
	for (int i = 0; i < n; i++)
		acc += *r;
	double t1 = now_ns();
	printf("  %-34s read %6.1f ns (%5.1f cyc)  (val=%08x)\n", name,
	       (t1 - t0) / n, (t1 - t0) / n * CPU_MHZ / 1e3, *r);
	(void)acc;
	munmap((void *)p, 4096);
}

int main(int argc, char **argv)
{
	unsigned long ddr = argc > 1 ? strtoul(argv[1], NULL, 0) : 0x28000000UL;
	size_t sz = 16u << 20;
	printf("MacG3 hpsbench (DDR window PA 0x%08lx, %zu MB)\n", ddr, sz >> 20);
	printf("== guest RAM candidates ==\n");
	uint32_t *m;
	if (posix_memalign((void **)&m, 4096, sz) == 0) {
		memset(m, 0, sz);
		mem_tests("malloc (cacheable)", m, sz);
		free(m);
	}
	uint32_t *d = map_phys(ddr, sz, 0);
	if (d) {
		mem_tests("/dev/mem reserved DDR", d, sz);
		munmap(d, sz);
	}
	d = map_phys(ddr, sz, 1);
	if (d) {
		mem_tests("/dev/mem reserved DDR, O_SYNC", d, sz);
		munmap(d, sz);
	}
	printf("== device register read latency (L3/L4, read-only) ==\n");
	reg_latency("fpgamgr GPI 0xFF706014", 0xFF706014UL);
	reg_latency("rstmgr STAT 0xFFD05000", 0xFFD05000UL);
	reg_latency("fpgamgr STAT 0xFF706000", 0xFF706000UL);
	return 0;
}
