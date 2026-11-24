/*
 * lowmem.c -- print Mac OS low-memory globals of the guest running on core #1
 * (guest RAM at host PA 0x28000000, big-endian): CurApName (0x910),
 * MBarHeight (0xBAA), DSErrCode (0xAF0). Used to time the boot to the Finder.
 *   lowmem    ->  app=<CurApName> mbar=<n> dserr=<n>
 * Build: arm-linux-gnueabihf-gcc -O2 -static -o lowmem lowmem.c
 */
#include <fcntl.h>
#include <stdio.h>
#include <sys/mman.h>
#include <unistd.h>

int main(void)
{
	int fd = open("/dev/mem", O_RDONLY | O_SYNC);
	if (fd < 0) { perror("/dev/mem"); return 1; }
	const volatile unsigned char *m = mmap(0, 4096, PROT_READ, MAP_SHARED, fd, 0x28000000);
	if (m == MAP_FAILED) { perror("mmap"); return 1; }
	char app[32];
	unsigned n = m[0x910];
	if (n > 31) n = 0;
	for (unsigned i = 0; i < n; i++) { unsigned char c = m[0x911 + i]; app[i] = (c > 32 && c < 127) ? c : '_'; }
	app[n] = 0;
	printf("app=%s mbar=%u dserr=%d\n", n ? app : "-", (m[0xBAA] << 8) | m[0xBAB],
	       (short)((m[0xAF0] << 8) | m[0xAF1]));
	return 0;
}
