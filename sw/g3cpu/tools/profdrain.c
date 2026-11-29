/*
 * profdrain.c -- Linux-side reader for the profiling firmware
 * (g3cpu_fw_jitromprof.bin, platform/baremetal/prof.cc; docs/jit_j5.md).
 *
 *   profdrain <out-prefix> <seconds>
 *
 * Every 100 ms copies new samples from the uncached sample ring to
 * <out-prefix>.smp (16-byte little-endian records: host pc, guest page |
 * segment offset or 1, guest r24, guest MSR), and once a second appends a
 * line to <out-prefix>.cnt: wall ms, samples, lost samples, guest
 * instructions, seam MMIO/DMA counters, then the 80 jitc_prof counters
 * (JP_NUM; exceptions by vector from index 48).
 * Normal priority, sleeps between polls (never a busy loop on the board).
 * Build: arm-linux-gnueabihf-gcc -O2 -static -o profdrain profdrain.c -I../platform/baremetal
 */
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include "memmap.h"

#define SECTION 0x27F00000u
#define LW_BASE 0xFF200000u

static uint64_t now_ms(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return (uint64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
}

int main(int argc, char **argv)
{
	if (argc != 3) { fprintf(stderr, "usage: %s <out-prefix> <seconds>\n", argv[0]); return 1; }
	int secs = atoi(argv[2]);
	int fd = open("/dev/mem", O_RDWR | O_SYNC);
	if (fd < 0) { perror("/dev/mem"); return 1; }
	volatile uint8_t *sec = mmap(0, 0x100000, PROT_READ, MAP_SHARED, fd, SECTION);
	volatile uint32_t *lw = mmap(0, 0x1000, PROT_READ, MAP_SHARED, fd, LW_BASE);
	if (sec == MAP_FAILED || lw == MAP_FAILED) { perror("mmap"); return 1; }
	volatile uint32_t *ring = (volatile uint32_t *)(sec + (G3_PROF_RING - SECTION));
	volatile uint32_t *cnt = (volatile uint32_t *)(sec + (G3_PROF_CNT - SECTION));
	char name[512];
	snprintf(name, sizeof name, "%s.smp", argv[1]);
	FILE *fs = fopen(name, "wb");
	snprintf(name, sizeof name, "%s.cnt", argv[1]);
	FILE *fc = fopen(name, "w");
	if (!fs || !fc) { perror("fopen"); return 1; }
	if (ring[0] != G3_PROF_MAGIC) fprintf(stderr, "warning: ring magic %08x\n", ring[0]);
	/* the header's magic and size have been seen zeroed on MiSTer1 (2026-11-29, s2f
	   profiling fw, run_main.sh) while the head kept counting: fall back to the
	   firmware's constant instead of counting every sample as lost */
	uint32_t size = ring[2] ? ring[2] : G3_PROF_ENTRIES, tail = ring[1];
	uint64_t lost = 0, t0 = now_ms(), next = t0;
	uint32_t buf[4 * 1024];
	while (now_ms() - t0 < (uint64_t)secs * 1000) {
		uint32_t head = ring[1];
		if (head - tail > size) { lost += head - tail - size; tail = head - size; }
		while (tail != head) {
			uint32_t n = 0;
			while (tail != head && n < 1024) {
				uint32_t i = 4 + 4 * (tail % size);
				buf[4 * n] = ring[i]; buf[4 * n + 1] = ring[i + 1];
				buf[4 * n + 2] = ring[i + 2]; buf[4 * n + 3] = ring[i + 3];
				n++; tail++;
			}
			fwrite(buf, 16, n, fs);
		}
		uint64_t t = now_ms();
		if (t >= next) {
			next += 1000;
			uint64_t ops = cnt[1] | ((uint64_t)cnt[2] << 32);
			fprintf(fc, "%llu %u %llu %llu %u %u", (unsigned long long)(t - t0), head,
				(unsigned long long)lost, (unsigned long long)ops, lw[0x24 / 4], lw[0x2C / 4]);
			for (int k = 0; k < 80; k++) fprintf(fc, " %u", cnt[8 + k]);   /* JP_NUM */
			fputc('\n', fc);
			fflush(fc);
			fflush(fs);
		}
		usleep(100000);
	}
	fclose(fs);
	fclose(fc);
	return 0;
}
