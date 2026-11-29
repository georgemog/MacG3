/*
 * dsamp.c -- disk-path sampler for the MacG3 boot timeline (Linux, core #0).
 *
 * Polls, from Linux, what the drives ask their block host (hps_io or g3disk)
 * through the LW block server's status registers (fpga/rtl/macg3_blk.v):
 * DRIVES [14:12] = each unit's blk_req (held from the drive's request until
 * the host's ack), the unit's LBA / sector count / write bit while it is up,
 * NREQ per unit; plus the seam counters (MMIO_CNT, DMA_CNT, DMA_ERR, ATA_CNT),
 * the firmware's retired-instruction count (mailbox 0x028) and Mac OS low
 * memory (Ticks 0x16A, CurApName 0x910, MBarHeight 0xBAA) from guest RAM.
 *
 *   dsamp PREFIX SECS [POLL_US]
 *     PREFIX.req  one line per block request: t_ms unit R|W lba count svc_us
 *                 (svc_us = time blk_req was seen up: the host's service
 *                 time, +- one poll interval)
 *     PREFIX.sec  one line per second: t_s, requests, sectors, svc_ms (sum of
 *                 the request times that ended in that second), mmio, dma,
 *                 derr, ata (deltas), MIPS, guest Ticks delta, app, mbar
 *
 * POLL_US (default 50) is a nanosleep between polls: Main_MiSTer busy-loops
 * on the only Linux CPU and serves hps_io, so a spinning sampler would slow
 * the very path it measures. Expect a few % of core #0.
 * Build: arm-linux-gnueabihf-gcc -O2 -static -o dsamp dsamp.c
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

#define LW_PA     0xFF200000u
#define LW_LEN    0x20000u
#define MB_PA     0x27F00000u
#define RAM_PA    0x28000000u

static volatile uint32_t *lw;
static volatile uint32_t *mb;
static volatile uint8_t *ram;

static inline uint32_t lwr(uint32_t off) { return lw[off >> 2]; }

static uint64_t now_us(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return (uint64_t)ts.tv_sec * 1000000u + ts.tv_nsec / 1000;
}

int main(int argc, char **argv)
{
	if (argc < 3) { fprintf(stderr, "usage: dsamp PREFIX SECS [POLL_US]\n"); return 1; }
	const char *pfx = argv[1];
	unsigned secs = atoi(argv[2]);
	unsigned poll = argc > 3 ? atoi(argv[3]) : 50;
	int fd = open("/dev/mem", O_RDWR | O_SYNC);
	if (fd < 0) { perror("/dev/mem"); return 1; }
	lw = mmap(0, LW_LEN, PROT_READ, MAP_SHARED, fd, LW_PA);
	mb = mmap(0, 4096, PROT_READ, MAP_SHARED, fd, MB_PA);
	ram = mmap(0, 4096, PROT_READ, MAP_SHARED, fd, RAM_PA);
	if (lw == MAP_FAILED || mb == MAP_FAILED || ram == MAP_FAILED) { perror("mmap"); return 1; }
	if (lwr(0x18060) != 0x424C4B31u) { fprintf(stderr, "no block server at LW 0x18060\n"); return 1; }
	char fn[256];
	snprintf(fn, sizeof fn, "%s.req", pfx);
	FILE *fr = fopen(fn, "w");
	snprintf(fn, sizeof fn, "%s.sec", pfx);
	FILE *fs = fopen(fn, "w");
	if (!fr || !fs) { perror("fopen"); return 1; }
	fprintf(fs, "# t_s reqs sectors svc_ms mmio dma derr ata mips ticks app mbar polls\n");

	uint64_t t0 = now_us(), tsec = t0 + 1000000u;
	uint64_t rq_t[3] = {0, 0, 0};
	uint32_t rq_lba[3], rq_cnt[3], rq_wr[3];
	unsigned up = 0;
	unsigned s_req = 0, s_sec = 0, polls = 0;
	uint64_t s_svc = 0;
	uint32_t p_mmio = lwr(0x24), p_dma = lwr(0x2C), p_derr = lwr(0x30), p_ata = lwr(0x74);
	uint64_t p_ins = ((uint64_t)mb[0x2C >> 2] << 32) | mb[0x28 >> 2];
	unsigned p_ticks = (ram[0x16A] << 24) | (ram[0x16B] << 16) | (ram[0x16C] << 8) | ram[0x16D];
	struct timespec ts = { 0, (long)poll * 1000 };

	for (;;) {
		uint32_t dr = lwr(0x18068);
		uint64_t t = now_us();
		polls++;
		unsigned req = (dr >> 12) & 7;
		for (unsigned u = 0; u < 3; u++) {
			unsigned b = 1u << u;
			if ((req & b) && !(up & b)) {
				uint32_t base = 0x18000 + u * 0x20;
				rq_t[u] = t;
				rq_lba[u] = lwr(base + 0x0C);
				uint32_t r = lwr(base + 0x08);
				rq_cnt[u] = r & 0x1F;
				rq_wr[u] = (r >> 8) & 1;
				up |= b;
			} else if (!(req & b) && (up & b)) {
				uint64_t d = t - rq_t[u];
				unsigned n = rq_cnt[u] ? rq_cnt[u] : 32;	/* 5-bit count, 0 = 32 */
				fprintf(fr, "%llu %u %c %u %u %llu\n", (unsigned long long)((rq_t[u] - t0) / 1000), u,
					rq_wr[u] ? 'W' : 'R', rq_lba[u], n, (unsigned long long)d);
				s_req++; s_sec += n; s_svc += d;
				up &= ~b;
			}
		}
		if (t >= tsec) {
			uint32_t mmio = lwr(0x24), dma = lwr(0x2C), derr = lwr(0x30), ata = lwr(0x74);
			uint64_t ins = ((uint64_t)mb[0x2C >> 2] << 32) | mb[0x28 >> 2];
			unsigned ticks = (ram[0x16A] << 24) | (ram[0x16B] << 16) | (ram[0x16C] << 8) | ram[0x16D];
			char app[32];
			unsigned n = ram[0x910];
			if (n > 31) n = 0;
			for (unsigned i = 0; i < n; i++) { unsigned char c = ram[0x911 + i]; app[i] = (c > 32 && c < 127) ? c : '_'; }
			app[n] = 0;
			fprintf(fs, "%llu %u %u %.1f %u %u %u %u %.2f %u %s %u %u\n",
				(unsigned long long)((t - t0) / 1000000u), s_req, s_sec, s_svc / 1000.0,
				mmio - p_mmio, dma - p_dma, derr - p_derr, ata - p_ata,
				(double)(ins - p_ins) / 1e6, ticks - p_ticks, n ? app : "-",
				(ram[0xBAA] << 8) | ram[0xBAB], polls);
			fflush(fs); fflush(fr);
			p_mmio = mmio; p_dma = dma; p_derr = derr; p_ata = ata; p_ins = ins; p_ticks = ticks;
			s_req = 0; s_sec = 0; s_svc = 0; polls = 0;
			tsec += 1000000u;
			if (t - t0 >= (uint64_t)secs * 1000000u) break;
		}
		if (poll) nanosleep(&ts, 0);
	}
	fclose(fr); fclose(fs);
	return 0;
}
