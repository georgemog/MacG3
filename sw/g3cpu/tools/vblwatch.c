/*
 * vblwatch.c -- watch the Rage Pro CRTC_INT_CNTL enable bits (VBLANK_INT_EN
 * bit 1, VLINE_INT_EN bit 3) of the guest running on core #1, from Linux,
 * and print every change with the guest's CurApName / Ticks, plus every
 * change of the seam's MMIO_TMO (H2F accesses that timed out). Used to find
 * when Mac OS 9.2.2 turns the VBL interrupt off (no VBL -> JCrsrTask never
 * runs -> the pointer does not move, docs/phase3.md section 7).
 *   vblwatch [secs] [ms]     defaults 1800 s, 10 ms
 * CRTC_INT_CNTL through the H2F window: guest BE aperture 0x827FFC18 ->
 * host 0xC27FFC18, value byte-swapped. Reading it has no side effects.
 * Build: arm-linux-gnueabihf-gcc -O2 -static -o vblwatch vblwatch.c
 */
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }

int main(int argc, char **argv)
{
	int secs = argc > 1 ? atoi(argv[1]) : 1800, ms = argc > 2 ? atoi(argv[2]) : 10;
	int fd = open("/dev/mem", O_RDWR | O_SYNC);
	if (fd < 0) { perror("/dev/mem"); return 1; }
	const volatile unsigned char *m = mmap(0, 4096, PROT_READ, MAP_SHARED, fd, 0x28000000);
	volatile unsigned *rp = mmap(0, 4096, PROT_READ, MAP_SHARED, fd, 0xC27FF000);
	volatile unsigned *seam = mmap(0, 4096, PROT_READ, MAP_SHARED, fd, 0xFF200000);
	if (m == MAP_FAILED || rp == MAP_FAILED || seam == MAP_FAILED) { perror("mmap"); return 1; }
	unsigned tmo_last = seam[0x28 / 4];
	double t0 = now();
	unsigned last = 0xFFFFFFFF, nchg = 0;
	double hb = 0;
	while (now() - t0 < secs) {
		unsigned v = __builtin_bswap32(rp[0xC18 / 4]);
		unsigned en = v & 0xA;
		double t = now() - t0;
		unsigned tmo = seam[0x28 / 4];
		if (tmo != tmo_last) {
			printf("%8.2f TMO %u (+%u)\n", t, tmo, tmo - tmo_last);
			fflush(stdout);
			tmo_last = tmo;
		}
		if (en != last || t - hb >= 30) {
			char app[32]; unsigned n = m[0x910]; if (n > 31) n = 0;
			for (unsigned i = 0; i < n; i++) { unsigned char c = m[0x911 + i]; app[i] = (c > 32 && c < 127) ? c : '_'; }
			app[n] = 0;
			unsigned ticks = (m[0x16A] << 24) | (m[0x16B] << 16) | (m[0x16C] << 8) | m[0x16D];
			printf("%8.2f %s INT_CNTL=%08x en=%x app=%s ticks=%u mouse=(%d,%d)\n", t, en != last ? "CHG" : "   ",
			       v, en, n ? app : "-", ticks, (short)((m[0x832] << 8) | m[0x833]), (short)((m[0x830] << 8) | m[0x831]));
			fflush(stdout);
			if (en != last) nchg++;
			last = en; hb = t;
		}
		usleep(ms * 1000);
	}
	return 0;
}
