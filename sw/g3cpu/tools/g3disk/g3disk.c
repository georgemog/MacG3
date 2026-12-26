/*
 * g3disk - MacG3 Phase 3: serve disk images to the MiSTer core's block
 * devices (fpga/rtl/macg3_blk.v, docs/phase3.md section 6). Runs on Linux
 * (core #0) next to the CPU (bare-metal core #1 or the Linux process).
 *
 *   g3disk [options]
 *     -a, --ata IMG       ATA disk on IDE0          (unit 0)
 *     -s, --scsi IMG      SCSI disk, MESH ID 0      (unit 1)
 *     -c, --cd IMG        CD-ROM, MESH ID 3         (unit 2, 2048-byte image)
 *     --wp                SCSI disk write protected
 *     -w, --write         write guest writes through to the image files
 *                         (default: kept in memory, the files are opened
 *                         read only)
 *     --log FILE          one line per request: secs unit R|W lba count us
 *                         (us = PENDING seen -> ACK written, i.e. g3disk's
 *                         own part of the service time; +engine copy in DDR mode)
 *     --stats SEC         print counters every SEC seconds (default 30, 0 off)
 *     --poll-us N         sleep between polls when idle (default 100)
 *     --spin-us N         busy-poll this long after a request (default 3000;
 *                         100000 with --ddr, docs/disk_ddr.md phase 2)
 *     --exit-after SEC    stop after SEC seconds (default: run until a signal)
 *     --cd-slot FILE      follow the OSD's CD-ROM slot: FILE is Main_MiSTer's slot
 *                         file (config/MacG3.s2, rewritten at every mount or
 *                         unmount). When it changes, the CD image is closed and
 *                         the new one opened (or none: no disc); a new disc is
 *                         a media change for the drive (CFG bit 2, core with
 *                         macg3_blk's change pulse; an older core ignores it).
 *                         Without it the CD given with -c stays in for the run.
 *     --ddr[=PA]          move the sector data through the disk DDR buffer
 *                         (default PA 0x3A000000, G3_DISKBUF_BASE) instead of
 *                         the LW data window: the core copies it to/from the
 *                         drives through the ACP (seam >= v3.9, docs/disk_ddr.md
 *                         phase 2). Falls back to the LW window on an older core.
 *                         Implies --spin-us 100000 unless --spin-us is given:
 *                         the wake-up after a sleep-poll, not the copy, is the
 *                         cost (9.2.2 Finder 187 s with 3 ms, 180 s with 100 ms).
 *   g3disk --status       print what the drives see (hps_io mounts from the
 *                         Main_MiSTer OSD / MGL, or LW units) and exit
 *   g3disk --ata-read LBA[:N] > out.bin
 *                         board check without a guest CPU: release the
 *                         chipset reset, PIO READ SECTORS (LBA28) on IDE0
 *                         through the H2F bridge, sectors to stdout. Only
 *                         while no CPU host (g3core / ppc) is running.
 *
 * The images are raw (no VHD footer handling: a fixed VHD's footer is past
 * the last sector and harmless; convert dynamic VHDs with qemu-img first).
 * Start g3disk before the CPU, so the ROM sees the drives when it probes.
 * On exit the drives are removed (CFG = 0).
 *
 * Build: arm-linux-gnueabihf-gcc -O2 -static -o g3disk g3disk.c
 *        -I../../platform/baremetal
 */
#define _GNU_SOURCE
#define _FILE_OFFSET_BITS 64
#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <signal.h>
#include <time.h>
#include <getopt.h>
#include <sys/mman.h>
#include <sys/stat.h>

#include "seam.h"
#include "memmap.h"

static volatile uint32_t *lw;

static void die(const char *fmt, ...) __attribute__((noreturn, format(printf, 1, 2)));
static void die(const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	fprintf(stderr, "g3disk: ");
	vfprintf(stderr, fmt, ap);
	fprintf(stderr, "\n");
	va_end(ap);
	exit(1);
}

static volatile uint32_t *ddr;     /* disk DDR buffer (uncached /dev/mem mapping), NULL = LW window */

static inline void dsb(void) { __asm__ volatile("dsb sy" ::: "memory"); }

static inline uint32_t rd(uint32_t off) { return lw[off / 4]; }
static inline void wr(uint32_t off, uint32_t v) { lw[off / 4] = v; }

/* ---- copy-on-write overlay: sector -> 512 bytes ---- */
struct ovl { struct ovl *next; uint64_t lba; uint8_t d[512]; };
#define OVL_BUCKETS 65536
struct unit {
	const char *name, *path;
	int fd;
	uint64_t nsect;
	struct ovl **ovl;
	uint64_t novl;
	uint64_t rq, rs, wq, ws, oob;
	double svc;             /* seconds from PENDING seen to ACK written */
};
static struct unit units[G3BLK_UNITS] = {
	{ .name = "ata",  .fd = -1 },
	{ .name = "scsi", .fd = -1 },
	{ .name = "cd",   .fd = -1 },
};

static struct ovl *ovl_find(struct unit *u, uint64_t lba)
{
	if (!u->ovl) return NULL;
	for (struct ovl *o = u->ovl[lba % OVL_BUCKETS]; o; o = o->next)
		if (o->lba == lba) return o;
	return NULL;
}

static void ovl_put(struct unit *u, uint64_t lba, const uint8_t *p)
{
	if (!u->ovl && !(u->ovl = calloc(OVL_BUCKETS, sizeof *u->ovl))) die("out of memory");
	struct ovl *o = ovl_find(u, lba);
	if (!o) {
		if (!(o = malloc(sizeof *o))) die("out of memory");
		o->lba = lba;
		o->next = u->ovl[lba % OVL_BUCKETS];
		u->ovl[lba % OVL_BUCKETS] = o;
		u->novl++;
	}
	memcpy(o->d, p, 512);
}

static int write_through;
static FILE *logf;
static struct timespec t0;
static volatile sig_atomic_t stop;

static double now(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return (t.tv_sec - t0.tv_sec) + (t.tv_nsec - t0.tv_nsec) * 1e-9;
}

static void read_sectors(struct unit *u, uint64_t lba, unsigned n, uint8_t *buf)
{
	memset(buf, 0, (size_t)n * 512);
	uint64_t end = lba + n > u->nsect ? u->nsect : lba + n;
	if (lba < end) {
		size_t len = (size_t)(end - lba) * 512, got = 0;
		while (got < len) {
			ssize_t r = pread(u->fd, buf + got, len - got, (off_t)(lba * 512 + got));
			if (r <= 0) { fprintf(stderr, "g3disk: %s read lba %llu: %s\n", u->name,
					      (unsigned long long)lba, r ? strerror(errno) : "EOF"); break; }
			got += (size_t)r;
		}
	}
	if (lba + n > u->nsect) u->oob++;
	if (u->novl)
		for (unsigned k = 0; k < n; k++) {
			struct ovl *o = ovl_find(u, lba + k);
			if (o) memcpy(buf + 512 * k, o->d, 512);
		}
}

static void write_sectors(struct unit *u, uint64_t lba, unsigned n, const uint8_t *buf)
{
	if (write_through && lba + n <= u->nsect) {      /* one pwrite for the request */
		ssize_t w = pwrite(u->fd, buf, (size_t)n * 512, (off_t)(lba * 512));
		if (w == (ssize_t)n * 512) return;
		fprintf(stderr, "g3disk: %s write lba %llu x%u: %s\n", u->name, (unsigned long long)lba, n,
			w < 0 ? strerror(errno) : "short write");
	}
	for (unsigned k = 0; k < n; k++) {
		if (lba + k >= u->nsect) { u->oob++; continue; }
		if (write_through) {
			if (pwrite(u->fd, buf + 512 * k, 512, (off_t)((lba + k) * 512)) != 512)
				fprintf(stderr, "g3disk: %s write lba %llu: %s\n", u->name,
					(unsigned long long)(lba + k), strerror(errno));
		} else
			ovl_put(u, lba + k, buf + 512 * k);
	}
}

static void serve(int ui)
{
	struct unit *u = &units[ui];
	double t_in = now();
	static uint32_t buf32[16 * 128];
	uint8_t *buf = (uint8_t *)buf32;
	uint32_t req = rd(G3BLK_REG(ui, G3BLK_REQ));
	if (!(req & 0x80000000u)) return;               /* went away (chipset reset) */
	uint32_t lba = rd(G3BLK_REG(ui, G3BLK_LBA));
	unsigned n = req & 0x1f;
	if (n == 0) n = 1;
	if (n > 16) n = 16;
	unsigned words = n * 128;
	if (ddr) {
		/* DDR path: the slot is uncached (strongly ordered); word copies, dsb
		   before the LW ACK so the data is in DDR before the core reads it */
		volatile uint32_t *slot = ddr + ui * (G3BLK_DDR_SLOT / 4);
		if (req & 0x100) {
			dsb();                          /* the core wrote the slot before PENDING */
			for (unsigned k = 0; k < words; k++) buf32[k] = slot[k];
			write_sectors(u, lba, n, buf);
			wr(G3BLK_REG(ui, G3BLK_ACK), 1);
			u->wq++; u->ws += n;
		} else {
			read_sectors(u, lba, n, buf);
			for (unsigned k = 0; k < words; k++) slot[k] = buf32[k];
			dsb();
			wr(G3BLK_REG(ui, G3BLK_ACK), G3BLK_ACK_DDR);
			u->rq++; u->rs += n;
		}
		double dt = now() - t_in; u->svc += dt;
		if (logf) fprintf(logf, "%.6f %s %c %u %u %.0f\n", t_in, u->name, req & 0x100 ? 'W' : 'R', lba, n, dt * 1e6);
		return;
	}
	volatile uint32_t *win = lw + G3BLK_DATA(ui) / 4;
	if (req & 0x100) {
		for (unsigned k = 0; k < words; k++) buf32[k] = win[k];
		write_sectors(u, lba, n, buf);
		u->wq++; u->ws += n;
	} else {
		read_sectors(u, lba, n, buf);
		for (unsigned k = 0; k < words; k++) win[k] = buf32[k];
		u->rq++; u->rs += n;
	}
	wr(G3BLK_REG(ui, G3BLK_ACK), 1);
	double dt = now() - t_in; u->svc += dt;
	if (logf) fprintf(logf, "%.6f %s %c %u %u %.0f\n", t_in, u->name, req & 0x100 ? 'W' : 'R', lba, n, dt * 1e6);
}

static void stats(void)
{
	for (int i = 0; i < G3BLK_UNITS; i++) {
		struct unit *u = &units[i];
		if (u->fd < 0) continue;
		fprintf(stderr, "[g3disk %.1fs] %-4s R %llu req / %llu sect, W %llu req / %llu sect, overlay %llu, "
			"out of range %llu, fpga NREQ %u, svc %.2f s\n", now(), u->name,
			(unsigned long long)u->rq, (unsigned long long)u->rs, (unsigned long long)u->wq,
			(unsigned long long)u->ws, (unsigned long long)u->novl, (unsigned long long)u->oob,
			rd(G3BLK_REG(i, G3BLK_NREQ)), u->svc);
	}
	if (ddr) {
		uint32_t d = rd(G3BLK_DDRSTAT);
		fprintf(stderr, "[g3disk %.1fs] ddr engine copies %u (16-bit wrap), AXI errors %u\n", now(), d & 0xFFFF, d >> 16);
	}
	if (logf) fflush(logf);
}

static void on_sig(int s) { (void)s; stop = 1; }

/* IDE0 task file: guest PA 0xF3020000 + reg * 0x10, through H2F at PA - G3H2F_SHIFT */
static int ata_read(const char *arg)
{
	char *e;
	unsigned long lba = strtoul(arg, &e, 0), n = 1;
	if (*e == ':') n = strtoul(e + 1, NULL, 0);
	if (n < 1 || n > 256 || lba + n > (1ul << 28)) die("--ata-read LBA[:N], N 1..256");
	int m = open("/dev/mem", O_RDWR | O_SYNC);
	if (m < 0) die("/dev/mem: %s", strerror(errno));
	volatile uint8_t *tf = mmap(NULL, 0x1000, PROT_READ | PROT_WRITE, MAP_SHARED, m, 0xF3020000u - G3H2F_SHIFT);
	if (tf == MAP_FAILED) die("mmap IDE0: %s", strerror(errno));
	if (rd(G3SEAM_CTRL) & G3SEAM_CTRL_RESET) {
		wr(G3SEAM_CTRL, 0);                       /* chipset out of reset, DMA/IRQ off */
		usleep(10000);
	}
	if (!(rd(G3BLK_DRIVES) & 1)) die("no ATA drive present (mount an image on the ATA slot)");
	clock_gettime(CLOCK_MONOTONIC, &t0);
	tf[0x160] = 0x06;                                  /* SRST (+nIEN): drop any earlier command */
	usleep(1000);
	tf[0x160] = 0x02;
	usleep(1000);
	while ((tf[0x70] & 0x80) && now() < 2) ;
	uint32_t n0 = rd(G3BLK_REG(0, G3BLK_NREQ));
	tf[0x60] = 0xE0 | ((lba >> 24) & 0x0F);           /* device/head: LBA, master */
	tf[0x20] = (uint8_t)n;                             /* 256 = 0 */
	tf[0x30] = (uint8_t)lba;
	tf[0x40] = (uint8_t)(lba >> 8);
	tf[0x50] = (uint8_t)(lba >> 16);
	tf[0x70] = 0x20;                                   /* READ SECTORS */
	clock_gettime(CLOCK_MONOTONIC, &t0);
	for (unsigned long k = 0; k < n; k++) {
		uint8_t st;
		double ts = now();
		do { st = tf[0x70]; } while ((st & 0x80) && now() < ts + 120);
		if (now() - ts > 0.2)
			fprintf(stderr, "g3disk: sector %lu ready after %.3f s\n", lba + k, now() - ts);
		if (st & 0x01 || !(st & 0x08)) {
			fprintf(stderr, "g3disk: sector %lu: status %02x error %02x after %.3f s\n", lba + k, st, tf[0x10], now());
			return 1;
		}
		uint8_t sec[512];
		for (int i = 0; i < 256; i++) {
			uint16_t w = *(volatile uint16_t *)(tf + 0x00);
			sec[2 * i] = w >> 8;
			sec[2 * i + 1] = (uint8_t)w;
		}
		if (fwrite(sec, 1, 512, stdout) != 512) die("stdout: %s", strerror(errno));
	}
	fprintf(stderr, "g3disk: read %lu sectors from LBA %lu in %.3f s, status %02x, drive requests %u\n",
		n, lba, now(), tf[0x70], rd(G3BLK_REG(0, G3BLK_NREQ)) - n0);
	return 0;
}

static void status(void)
{
	uint32_t d = rd(G3BLK_DRIVES);
	for (int i = 0; i < G3BLK_UNITS; i++)
		printf("%-4s %s%s size %u sectors (%u MB), requests %u%s%s\n", units[i].name,
		       d >> i & 1 ? "present" : "absent ", d >> (4 + i) & 1 ? " [LW/g3disk]" : " [hps_io]  ",
		       rd(G3BLK_REG(i, G3BLK_DSIZE)), rd(G3BLK_REG(i, G3BLK_DSIZE)) / 2048,
		       rd(G3BLK_REG(i, G3BLK_NREQ)), d >> (12 + i) & 1 ? ", request pending" : "",
		       d >> (8 + i) & 1 ? " (hps_io busy)" : "");
}

/* --cd-slot: Main_MiSTer's slot file holds the image path relative to /media/fat (or absolute), NUL-padded */
static const char *cd_slot;
static struct timespec cd_slot_mtime;
static int cd_slot_known;
static char cd_path[1100];

static int cd_slot_read(char *out, size_t n)
{
	char b[1025];
	int fd = open(cd_slot, O_RDONLY);
	if (fd < 0) return -1;
	ssize_t r = read(fd, b, sizeof b - 1);
	close(fd);
	if (r < 0) return -1;
	b[r] = 0;
	char *q = b;
	while (*q == ' ') q++;
	if (!*q) { out[0] = 0; return 0; }
	if (*q == '/') snprintf(out, n, "%s", q);
	else snprintf(out, n, "/media/fat/%s", q);
	return 0;
}

/* the CD unit (2): open PATH and show it to the drive, or "" = no disc. A new disc is a media change: SIZE first,
   then CFG present + bit2 (macg3_blk: present low for one clock, so the drive sees a disc arrive even while the
   hps_io mount of the same slot keeps its present high). An older core ignores bit2: no media change there. */
static void cd_set(const char *path)
{
	struct unit *u = &units[2];
	if (u->fd >= 0) { close(u->fd); u->fd = -1; }
	u->nsect = 0;
	if (!path[0]) {
		wr(G3BLK_REG(2, G3BLK_CFG), 0);
		fprintf(stderr, "[g3disk %.1fs] cd: no disc (slot emptied)\n", now());
		return;
	}
	int fd = open(path, O_RDONLY);
	struct stat st;
	if (fd < 0 || fstat(fd, &st) < 0 || st.st_size < 2048) {
		wr(G3BLK_REG(2, G3BLK_CFG), 0);
		fprintf(stderr, "[g3disk %.1fs] cd: %s: %s, no disc\n", now(), path, fd < 0 ? strerror(errno) : "not an image");
		if (fd >= 0) close(fd);
		return;
	}
	u->fd = fd;
	u->path = path;
	u->nsect = (uint64_t)st.st_size / 512;
	if (u->nsect > 0xFFFFFFFFull) u->nsect = 0xFFFFFFFFull;
	wr(G3BLK_REG(2, G3BLK_SIZE), (uint32_t)u->nsect);
	wr(G3BLK_REG(2, G3BLK_CFG), 1 | G3BLK_CFG_CHANGE);
	fprintf(stderr, "[g3disk %.1fs] cd: disc changed to %s, %llu sectors (%llu MB)\n", now(), path,
		(unsigned long long)u->nsect, (unsigned long long)(u->nsect / 2048));
}

/* poll the slot file (about once a second, while unit 2 has no request in flight) */
static void cd_slot_poll(void)
{
	struct stat st;
	if (stat(cd_slot, &st) < 0) return;
	if (cd_slot_known && st.st_mtim.tv_sec == cd_slot_mtime.tv_sec && st.st_mtim.tv_nsec == cd_slot_mtime.tv_nsec)
		return;
	int first = !cd_slot_known;
	cd_slot_mtime = st.st_mtim; cd_slot_known = 1;
	if (first) return;                            /* the run's -c image came from this file */
	if (rd(G3BLK_PENDING) & 4) { cd_slot_known = 0; return; }   /* retry next time */
	char p[sizeof cd_path];
	if (cd_slot_read(p, sizeof p) < 0) return;
	memcpy(cd_path, p, sizeof cd_path);
	cd_set(cd_path);
}

static void usage(void)
{
	fprintf(stderr, "usage: g3disk [-a ATA.img] [-s SCSI.img] [-c CD.iso] [--wp] [-w] [--log FILE]\n"
			"              [--stats SEC] [--poll-us N] [--spin-us N] [--exit-after SEC] [--ddr[=PA]]\n"
			"              [--cd-slot FILE]\n");
	exit(2);
}

int main(int argc, char **argv)
{
	int wp = 0, stats_s = 30;
	long poll_us = 100, spin_us = 3000;
	int spin_set = 0;
	double exit_after = 0;
	const char *logpath = NULL;
	int want_status = 0;
	const char *ata_arg = NULL;
	unsigned long ddr_pa = 0;
	enum { O_WP = 256, O_LOG, O_STATS, O_POLL, O_SPIN, O_EXIT, O_STATUS, O_ATARD, O_DDR, O_CDSLOT };
	static const struct option lo[] = {
		{ "ata", 1, 0, 'a' }, { "scsi", 1, 0, 's' }, { "cd", 1, 0, 'c' }, { "write", 0, 0, 'w' },
		{ "wp", 0, 0, O_WP }, { "log", 1, 0, O_LOG }, { "stats", 1, 0, O_STATS },
		{ "poll-us", 1, 0, O_POLL }, { "spin-us", 1, 0, O_SPIN }, { "exit-after", 1, 0, O_EXIT }, { "status", 0, 0, O_STATUS }, { "ata-read", 1, 0, O_ATARD },
		{ "ddr", 2, 0, O_DDR }, { "cd-slot", 1, 0, O_CDSLOT },
		{ 0, 0, 0, 0 } };
	int c;
	while ((c = getopt_long(argc, argv, "a:s:c:wh", lo, NULL)) != -1) switch (c) {
	case 'a': units[0].path = optarg; break;
	case 's': units[1].path = optarg; break;
	case 'c': units[2].path = optarg; break;
	case 'w': write_through = 1; break;
	case O_WP: wp = 1; break;
	case O_LOG: logpath = optarg; break;
	case O_STATS: stats_s = atoi(optarg); break;
	case O_POLL: poll_us = atol(optarg); break;
	case O_SPIN: spin_us = atol(optarg); spin_set = 1; break;
	case O_EXIT: exit_after = atof(optarg); break;
	case O_STATUS: want_status = 1; break;
	case O_ATARD: ata_arg = optarg; break;
	case O_DDR: ddr_pa = optarg ? strtoul(optarg, NULL, 0) : G3_DISKBUF_BASE;
		if (!ddr_pa || (ddr_pa & 0xFFFF)) die("--ddr=PA: PA must be 64 KB aligned");
		break;
	case O_CDSLOT: cd_slot = optarg; break;
	default: usage();
	}
	if (optind != argc || (!want_status && !ata_arg && !units[0].path && !units[1].path && !units[2].path)) usage();

	int m = open("/dev/mem", O_RDWR | O_SYNC);
	if (m < 0) die("/dev/mem: %s", strerror(errno));
	void *p = mmap(NULL, G3BLK_MAP_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, m, G3SEAM_BASE);
	if (p == MAP_FAILED) die("mmap LW bridge: %s", strerror(errno));
	lw = p;
	if (rd(G3SEAM_ID) != G3SEAM_ID_VALUE) die("seam ID %08x: MacG3 core not loaded?", rd(G3SEAM_ID));
	if (rd(G3SEAM_VERSION) < G3SEAM_VERSION_BLK) die("seam version %08x has no block server", rd(G3SEAM_VERSION));
	if (rd(G3BLK_ID) != G3BLK_ID_VALUE) die("block server ID %08x", rd(G3BLK_ID));
	if (want_status) { status(); return 0; }
	if (ata_arg) return ata_read(ata_arg);

	/* DDR path before the units appear (the ROM probes them at reset) */
	wr(G3BLK_DDRBASE, 0);
	if (ddr_pa && rd(G3SEAM_VERSION) < G3SEAM_VERSION_DDRDISK)
		fprintf(stderr, "g3disk: seam %08x has no DDR disk path, using the LW data window\n", rd(G3SEAM_VERSION));
	else if (ddr_pa) {
		void *d = mmap(NULL, G3_DISKBUF_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, m, (off_t)ddr_pa);
		if (d == MAP_FAILED) die("mmap DDR buffer %#lx: %s", ddr_pa, strerror(errno));
		wr(G3BLK_DDRBASE, (uint32_t)ddr_pa | 1);
		if (rd(G3BLK_DDRBASE) != ((uint32_t)ddr_pa | 1)) {
			fprintf(stderr, "g3disk: DDRBASE reads %08x, using the LW data window\n", rd(G3BLK_DDRBASE));
			wr(G3BLK_DDRBASE, 0);
			munmap(d, G3_DISKBUF_SIZE);
		} else {
			ddr = d;
			if (!spin_set) spin_us = 100000;
			fprintf(stderr, "g3disk: sector data through the DDR buffer at %#lx, spin %ld us after a request\n",
				ddr_pa, spin_us);
		}
	}
	for (int i = 0; i < G3BLK_UNITS; i++) {
		struct unit *u = &units[i];
		wr(G3BLK_REG(i, G3BLK_CFG), 0);
		if (!u->path) continue;
		int ro = i == 2 || !write_through;
		u->fd = open(u->path, ro ? O_RDONLY : O_RDWR);
		if (u->fd < 0) die("%s: %s", u->path, strerror(errno));
		struct stat st;
		if (fstat(u->fd, &st) < 0) die("%s: %s", u->path, strerror(errno));
		u->nsect = (uint64_t)st.st_size / 512;
		if (!u->nsect) die("%s: empty", u->path);
		if (u->nsect > 0xFFFFFFFFull) u->nsect = 0xFFFFFFFFull;
		wr(G3BLK_REG(i, G3BLK_SIZE), (uint32_t)u->nsect);
		wr(G3BLK_REG(i, G3BLK_CFG), 1 | (i == 1 && wp ? 2 : 0));
		fprintf(stderr, "g3disk: %s = %s, %llu sectors (%llu MB)%s\n", u->name, u->path,
			(unsigned long long)u->nsect, (unsigned long long)(u->nsect / 2048),
			i == 2 ? ", read only" : write_through ? ", write-through" : ", writes kept in memory");
	}
	if (logpath && !(logf = fopen(logpath, "w"))) die("%s: %s", logpath, strerror(errno));

	signal(SIGINT, on_sig);
	signal(SIGTERM, on_sig);
	signal(SIGHUP, on_sig);
	clock_gettime(CLOCK_MONOTONIC, &t0);
	double last_act = -1, next_stats = stats_s, next_slot = 0;
	if (cd_slot) cd_slot_poll();                  /* remember the slot file as it is now */
	struct timespec nap = { 0, poll_us * 1000 };
	while (!stop) {
		uint32_t pend = rd(G3BLK_PENDING) & 7;
		double t = now();
		if (pend) {
			for (int i = 0; i < G3BLK_UNITS; i++)
				if (pend & (1u << i)) serve(i);
			last_act = t;
			continue;
		}
		if (stats_s > 0 && t >= next_stats) { stats(); next_stats = t + stats_s; }
		if (cd_slot && t >= next_slot) { cd_slot_poll(); next_slot = t + 1; }
		if (exit_after > 0 && t >= exit_after) break;
		if (last_act >= 0 && (t - last_act) * 1e6 < spin_us) continue;
		nanosleep(&nap, NULL);
	}
	for (int i = 0; i < G3BLK_UNITS; i++) wr(G3BLK_REG(i, G3BLK_CFG), 0);
	wr(G3BLK_DDRBASE, 0);
	stats();
	if (logf) fclose(logf);
	return 0;
}
