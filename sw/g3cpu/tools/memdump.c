/*
 * memdump.c -- copy a physical memory range to a file through /dev/mem
 * mmap (read() on /dev/mem fails above lowmem, e.g. the Rage Pro VRAM at
 * DDR PA 0x3C000000). Board tool for docs/phase5.md "Board".
 *   memdump <pa-hex> <bytes-hex> <out-file>
 * Build: arm-none-linux-gnueabihf-gcc -O2 -static -o memdump memdump.c
 */
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/mman.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    if (argc != 4) { fprintf(stderr, "usage: %s <pa> <bytes> <out>\n", argv[0]); return 1; }
    unsigned long pa = strtoul(argv[1], 0, 16), n = strtoul(argv[2], 0, 16);
    int fd = open("/dev/mem", O_RDONLY | O_SYNC);
    if (fd < 0) { perror("/dev/mem"); return 1; }
    void *p = mmap(0, n, PROT_READ, MAP_SHARED, fd, (off_t)pa);
    if (p == MAP_FAILED) { perror("mmap"); return 1; }
    FILE *f = fopen(argv[3], "wb");
    if (!f) { perror(argv[3]); return 1; }
    if (fwrite(p, 1, n, f) != n) { perror("write"); return 1; }
    fclose(f);
    return 0;
}
