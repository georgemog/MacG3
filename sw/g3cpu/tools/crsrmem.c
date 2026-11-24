/*
 * crsrmem.c -- print the Mac OS cursor / mouse low-memory globals of the guest
 * running on core #1 (guest RAM at host PA 0x28000000, big-endian), to see
 * whether ADB mouse motion reaches the guest.
 *   crsrmem        -> one line: MTemp RawMouse Mouse CrsrPin CrsrNew/Couple/Busy MBState Ticks
 *   crsrmem N MS   -> N lines, MS ms apart
 * Build: arm-linux-gnueabihf-gcc -O2 -static -o crsrmem crsrmem.c
 */
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

static const volatile unsigned char *m;
static int s16(unsigned a) { return (short)((m[a] << 8) | m[a + 1]); }
static unsigned u32(unsigned a) { return (m[a] << 24) | (m[a + 1] << 16) | (m[a + 2] << 8) | m[a + 3]; }

int main(int argc, char **argv)
{
	int fd = open("/dev/mem", O_RDONLY | O_SYNC);
	if (fd < 0) { perror("/dev/mem"); return 1; }
	m = mmap(0, 4096, PROT_READ, MAP_SHARED, fd, 0x28000000);
	if (m == MAP_FAILED) { perror("mmap"); return 1; }
	int n = argc > 1 ? atoi(argv[1]) : 1, ms = argc > 2 ? atoi(argv[2]) : 500;
	for (int i = 0; i < n; i++) {
		printf("MTemp=(%d,%d) Raw=(%d,%d) Mouse=(%d,%d) Pin=(%d,%d,%d,%d) new=%02x couple=%02x busy=%02x "
		       "vis=%02x obs=%02x MBState=%02x Ticks=%u jCrsr=%08x\n",
		       s16(0x82A), s16(0x828), s16(0x82E), s16(0x82C), s16(0x832), s16(0x830),
		       s16(0x834), s16(0x836), s16(0x838), s16(0x83A),
		       m[0x8CE], m[0x8CF], m[0x8CD], m[0x8CC], m[0x8D2], m[0x172], u32(0x16A), u32(0x8EE));
		fflush(stdout);
		if (i + 1 < n) usleep(ms * 1000);
	}
	return 0;
}
