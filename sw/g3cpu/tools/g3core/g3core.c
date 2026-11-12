/*
 * g3core - MacG3 Phase 1b CLI for the bare-metal firmware on core #1
 * (docs/phase1b_plan.md T1.6). Talks to /dev/g3core (g3mem.ko).
 *
 *   g3core info                      core #1 / loader state
 *   g3core run FW.bin [opts]         hold, init mailbox, load, start
 *       --flavour hello|testelf|rom|selftest   (default hello)
 *       --load FILE@PA               extra image (repeatable)
 *       --cfg OFF=VAL                raw mailbox config word (repeatable)
 *       --image GUEST.img            guest image from mk_guest_image (RAM +
 *                                    entry state; see tools/mk_guest_image.py)
 *       --rom FILE                   boot ROM, loaded at G3_ROM_BASE
 *       --timebase icount|host  --pvr N  --bus-trace N  --ram-size N
 *       --wait                       wait for EXITED/FAULT, print the log,
 *                                    stop; exit status = guest exit code
 *       --timeout SEC                for --wait (default 600)
 *   g3core stop                      STOP doorbell, then hold in reset
 *   g3core hold                      hold in reset now
 *   g3core status                    mailbox header, results, fault record
 *   g3core log [-f]                  print (and follow) the log ring
 *   g3core doorbell N                ring doorbell N (G3DB_*)
 *   g3core stress N FW.bin           N x (run, wait RUNNING, stop) (T1.4)
 *
 * Build: arm-linux-gnueabihf-gcc -O2 -static -o g3core g3core.c
 *        -I../../platform/baremetal -I../../../kernel/g3mem
 */
#define _GNU_SOURCE
#include <stdio.h>
#include <stdarg.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <unistd.h>
#include <time.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>

#include "memmap.h"
#include "mailbox.h"
#include "g3core_uapi.h"

static int fd = -1;
static volatile uint32_t *mb;

static void die(const char *fmt, ...) __attribute__((noreturn, format(printf, 1, 2)));
static void die(const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	fprintf(stderr, "g3core: ");
	vfprintf(stderr, fmt, ap);
	fprintf(stderr, "\n");
	va_end(ap);
	exit(2);
}

static uint32_t R(uint32_t off) { __sync_synchronize(); return mb[off / 4]; }
static void W(uint32_t off, uint32_t v) { mb[off / 4] = v; __sync_synchronize(); }

static double now_s(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec + t.tv_nsec * 1e-9;
}

static void open_dev(void)
{
	fd = open(G3CORE_DEVICE, O_RDWR);
	if (fd < 0) die("%s: %s (insmod g3mem.ko)", G3CORE_DEVICE, strerror(errno));
	void *p = mmap(NULL, G3_MBOX_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, fd,
		       G3_MBOX_BASE - G3_CARVE_BASE);
	if (p == MAP_FAILED) die("mmap mailbox: %s", strerror(errno));
	mb = p;
}

static void *read_file(const char *path, size_t *len)
{
	FILE *f = fopen(path, "rb");
	if (!f) die("%s: %s", path, strerror(errno));
	fseek(f, 0, SEEK_END);
	long n = ftell(f);
	fseek(f, 0, SEEK_SET);
	void *buf = malloc(n ? n : 1);
	if (!buf || fread(buf, 1, n, f) != (size_t)n) die("%s: read failed", path);
	fclose(f);
	*len = n;
	return buf;
}

static void load(const void *buf, size_t len, uint32_t pa)
{
	struct g3core_load l = { .pa = pa, .len = len, .data = (uintptr_t)buf };
	if (ioctl(fd, G3CORE_IOC_LOAD, &l)) die("load %zu bytes at %#x: %s", len, pa, strerror(errno));
}

static void load_file(const char *path, uint32_t pa)
{
	size_t len;
	void *buf = read_file(path, &len);
	load(buf, len, pa);
	free(buf);
}

static uint32_t log_tail;

static void log_drain(FILE *out)
{
	uint32_t head = R(G3MB_LOG_HEAD);
	if (head - log_tail > G3MB_LOG_SIZE) {
		fprintf(out, "[g3core: log overrun, %u bytes lost]\n", head - log_tail - G3MB_LOG_SIZE);
		log_tail = head - G3MB_LOG_SIZE;
	}
	const volatile uint8_t *ring = (const volatile uint8_t *)mb + G3MB_LOG_DATA;
	while (log_tail != head) {
		fputc(ring[log_tail % G3MB_LOG_SIZE], out);
		log_tail++;
	}
	W(G3MB_LOG_TAIL, log_tail);
	fflush(out);
}

static const char *state_name(uint32_t s)
{
	static const char *n[] = { "BOOTING", "RUNNING", "PAUSED", "STOPPED", "EXITED", "FAULT" };
	return s < 6 ? n[s] : "?";
}

static void stop(int quiet)
{
	struct g3core_stop s = { .timeout_ms = 500 };
	if (ioctl(fd, G3CORE_IOC_STOP, &s)) die("stop: %s", strerror(errno));
	if (!quiet)
		printf("stopped: state %s%s, %u us\n", state_name(s.state), s.forced ? " (forced reset)" : "",
		       s.elapsed_us);
}

static void cmd_info(void)
{
	struct g3core_info i;
	if (ioctl(fd, G3CORE_IOC_INFO, &i)) die("info: %s", strerror(errno));
	printf("carve-out     %#010x + %#x\n", i.carve_base, i.carve_size);
	printf("mailbox       %#010x + %#x\n", i.mbox_base, i.mbox_size);
	printf("cpu1 online   %u%s\n", i.cpu1_online, i.cpu1_online ? "  (loader refuses to start)" : "");
	printf("MPUMODRST     %#010x  (cpu1 %s)\n", i.mpumodrst, i.mpumodrst & 2 ? "held in reset" : "running");
	printf("CPU1STARTADDR %#010x\n", i.cpu1startaddr);
	printf("ACTLR cpu0    %#010x\n", i.actlr_cpu0);
	printf("started       %u\n", i.started);
	FILE *g = fopen("/sys/devices/system/cpu/cpu0/cpufreq/scaling_governor", "r");
	char gov[32] = "?";
	if (g) { if (fscanf(g, "%31s", gov) != 1) strcpy(gov, "?"); fclose(g); }
	printf("governor      %s%s\n", gov, strcmp(gov, "performance") ? "  (WARNING: must be performance)" : "");
}

static void cmd_status(void)
{
	printf("magic %#010x version %u state %s heartbeat %u fw_info %#x\n", R(G3MB_MAGIC_OFF),
	       R(G3MB_VERSION_OFF), state_name(R(G3MB_STATE)), R(G3MB_HEARTBEAT), R(G3MB_FW_INFO));
	printf("doorbell %u seq %u ack %u\n", R(G3MB_DOORBELL), R(G3MB_DOORBELL_SEQ), R(G3MB_ACK_SEQ));
	uint64_t ins = ((uint64_t)R(G3MB_INSTR_HI) << 32) | R(G3MB_INSTR_LO);
	uint64_t gt = ((uint64_t)R(G3MB_ELAPSED_HI) << 32) | R(G3MB_ELAPSED_LO);
	printf("exit %d instructions %llu elapsed %.3f s mips %.2f\n", (int)R(G3MB_EXIT_CODE),
	       (unsigned long long)ins, gt / 200e6, R(G3MB_MIPS_X100) / 100.0);
	printf("guest pc %08x msr %08x lr %08x ctr %08x cr %08x srr0 %08x srr1 %08x dar %08x\n",
	       R(G3MB_GUEST_PC), R(G3MB_GUEST_MSR), R(G3MB_GUEST_LR), R(G3MB_GUEST_CTR), R(G3MB_GUEST_CR),
	       R(G3MB_GUEST_SRR0), R(G3MB_GUEST_SRR1), R(G3MB_GUEST_DAR));
	if (R(G3MB_FAULT_TYPE)) {
		printf("FAULT type %u dfsr %08x dfar %08x ifsr %08x ifar %08x cpsr %08x spsr %08x\n",
		       R(G3MB_FAULT_TYPE), R(G3MB_FAULT_DFSR), R(G3MB_FAULT_DFAR), R(G3MB_FAULT_IFSR),
		       R(G3MB_FAULT_IFAR), R(G3MB_FAULT_CPSR), R(G3MB_FAULT_SPSR));
		for (int i = 0; i < 16; i++)
			printf("  r%-2d %08x%s", i, R(G3MB_FAULT_R + 4 * i), (i & 3) == 3 ? "\n" : "");
	}
	printf("self-test words:");
	for (int i = 0; i < 16; i++) printf(" %08x", R(G3MB_TEST_RESULT + 4 * i));
	printf("\n");
}

struct cfgword { uint32_t off, val; };

struct runopts {
	const char *fw;
	uint32_t flavour;
	struct { const char *path; uint32_t pa; } loads[16];
	int nloads;
	struct cfgword cfg[32];
	int ncfg;
	const char *image, *rom;
	int timebase, wait, quiet;
	uint32_t pvr, bus_trace, ram_size, hid1;
	double timeout;
};

static void cfg_set(struct runopts *o, uint32_t off, uint32_t val)
{
	if (o->ncfg == 32) die("too many --cfg");
	o->cfg[o->ncfg].off = off;
	o->cfg[o->ncfg].val = val;
	o->ncfg++;
}

/*
 * Guest image (tools/mk_guest_image.py): header of 16 LE words
 *   'G3GI', version, ram_offset_of_data, data_len, entry_pc, entry_msr,
 *   entry_sdr1, entry_sp, r3, r4, r5, ram_size_min, 0...
 * followed by data_len bytes placed at guest PA ram_offset_of_data.
 */
static void load_guest_image(struct runopts *o, uint32_t ram_size)
{
	size_t len;
	uint8_t *buf = read_file(o->image, &len);
	uint32_t *h = (uint32_t *)buf;
	if (len < 64 || h[0] != 0x49473347u) die("%s: not a guest image", o->image);
	uint32_t off = h[2], dlen = h[3];
	if (64 + (size_t)dlen > len || off + dlen > ram_size) die("%s: bad sizes", o->image);
	/* clear guest RAM first (the HLE PROM ran on zeroed memory) */
	static uint8_t zero[1 << 20];
	for (uint32_t a = 0; a < ram_size; a += sizeof zero) load(zero, sizeof zero, G3_RAM_BASE + a);
	load(buf + 64, dlen, G3_RAM_BASE + off);
	W(G3MB_CFG_ENTRY_PC, h[4]);
	W(G3MB_CFG_ENTRY_MSR, h[5]);
	W(G3MB_CFG_ENTRY_SDR1, h[6]);
	W(G3MB_CFG_ENTRY_SP, h[7]);
	W(G3MB_CFG_ENTRY_R3, h[8]);
	W(G3MB_CFG_ENTRY_R4, h[9]);
	W(G3MB_CFG_ENTRY_R5, h[10]);
	free(buf);
}

/* returns the guest exit code (with --wait), else 0 */
static int run(struct runopts *o)
{
	uint32_t ram_size = o->ram_size ? o->ram_size : G3_RAM_SIZE_DEFAULT;
	struct g3core_info info;
	if (ioctl(fd, G3CORE_IOC_INFO, &info)) die("info: %s", strerror(errno));
	if (info.cpu1_online) die("cpu1 is online: echo 0 > /sys/devices/system/cpu/cpu1/online");
	stop(1);		/* hold core #1 (no-op doorbell if not started) */

	/* mailbox: header + config */
	for (uint32_t off = 0; off < G3MB_LOG_DATA; off += 4) W(off, 0);
	W(G3MB_VERSION_OFF, G3MB_VERSION);
	W(G3MB_STATE, G3ST_BOOTING);
	W(G3MB_CFG_FLAVOUR, o->flavour);
	W(G3MB_CFG_TIMEBASE, o->timebase);
	W(G3MB_CFG_RAM_BASE, G3_RAM_BASE);
	W(G3MB_CFG_RAM_SIZE, ram_size);
	W(G3MB_CFG_PVR, o->pvr);
	W(G3MB_CFG_HID1, o->hid1);
	W(G3MB_CFG_BUS_TRACE, o->bus_trace);
	W(G3MB_CFG_BUS_BACKEND, G3BUS_NULL);

	load_file(o->fw, G3_FW_BASE);
	for (int i = 0; i < o->nloads; i++) load_file(o->loads[i].path, o->loads[i].pa);
	if (o->rom) {
		size_t len;
		void *buf = read_file(o->rom, &len);
		if (len > G3_ROM_SIZE || (len & 0xfff)) die("%s: ROM size", o->rom);
		load(buf, len, G3_ROM_BASE);
		W(G3MB_CFG_ROM_BASE, G3_ROM_BASE);
		W(G3MB_CFG_ROM_SIZE, len);
		free(buf);
	}
	if (o->image) load_guest_image(o, ram_size);
	for (int i = 0; i < o->ncfg; i++) W(o->cfg[i].off, o->cfg[i].val);
	W(G3MB_MAGIC_OFF, G3MB_MAGIC);
	log_tail = 0;

	struct g3core_start s = { .entry = G3_FW_BASE, .timeout_ms = 200 };
	if (ioctl(fd, G3CORE_IOC_START, &s)) {
		log_drain(stdout);
		die("start: %s (state %s after %u us)", strerror(errno), state_name(s.state), s.elapsed_us);
	}
	if (!o->quiet) printf("started: state %s after %u us\n", state_name(s.state), s.elapsed_us);
	if (!o->wait) return 0;

	double t0 = now_s(), lim = o->timeout > 0 ? o->timeout : 600;
	uint32_t st;
	for (;;) {
		log_drain(stdout);
		st = R(G3MB_STATE);
		if (st == G3ST_EXITED || st == G3ST_FAULT || st == G3ST_STOPPED) break;
		if (now_s() - t0 > lim) { fprintf(stderr, "g3core: timeout\n"); break; }
		usleep(20000);
	}
	log_drain(stdout);
	int code = (int)R(G3MB_EXIT_CODE);
	if (st == G3ST_EXITED && R(G3MB_MIPS_X100))
		printf("[g3core] exit %d, %.2f MIPS\n", code, R(G3MB_MIPS_X100) / 100.0);
	if (st == G3ST_FAULT) { cmd_status(); code = 128; }
	if (st != G3ST_EXITED && st != G3ST_FAULT) code = 124;
	stop(o->quiet);
	return code;
}

static uint32_t num(const char *s)
{
	char *e;
	unsigned long long v = strtoull(s, &e, 0);
	if (*e == 'M' || *e == 'm') v <<= 20;
	else if (*e == 'K' || *e == 'k') v <<= 10;
	else if (*e) die("bad number '%s'", s);
	return (uint32_t)v;
}

static int parse_run(int argc, char **argv, struct runopts *o)
{
	int i = 0;
	for (; i < argc; i++) {
		const char *a = argv[i];
		const char *v = i + 1 < argc ? argv[i + 1] : NULL;
		if (!strcmp(a, "--flavour") && v) {
			i++;
			if (!strcmp(v, "hello")) o->flavour = G3FL_HELLO;
			else if (!strcmp(v, "testelf")) o->flavour = G3FL_TESTELF;
			else if (!strcmp(v, "rom")) o->flavour = G3FL_ROM;
			else if (!strcmp(v, "selftest")) o->flavour = G3FL_SELFTEST;
			else die("flavour %s", v);
		} else if (!strcmp(a, "--load") && v) {
			i++;
			const char *at = strrchr(v, '@');
			if (!at || o->nloads == 16) die("--load FILE@PA");
			o->loads[o->nloads].path = strndup(v, at - v);
			o->loads[o->nloads].pa = num(at + 1);
			o->nloads++;
		} else if (!strcmp(a, "--cfg") && v) {
			i++;
			const char *eq = strchr(v, '=');
			if (!eq) die("--cfg OFF=VAL");
			cfg_set(o, num(strndup(v, eq - v)), num(eq + 1));
		} else if (!strcmp(a, "--image") && v) { i++; o->image = v; }
		else if (!strcmp(a, "--rom") && v) { i++; o->rom = v; }
		else if (!strcmp(a, "--timebase") && v) { i++; o->timebase = !strcmp(v, "host"); }
		else if (!strcmp(a, "--pvr") && v) { i++; o->pvr = num(v); }
		else if (!strcmp(a, "--hid1") && v) { i++; o->hid1 = num(v); }
		else if (!strcmp(a, "--bus-trace") && v) { i++; o->bus_trace = num(v); }
		else if (!strcmp(a, "--ram-size") && v) { i++; o->ram_size = num(v); }
		else if (!strcmp(a, "--timeout") && v) { i++; o->timeout = atof(v); }
		else if (!strcmp(a, "--wait")) o->wait = 1;
		else if (!strcmp(a, "--quiet")) o->quiet = 1;
		else if (a[0] == '-') die("unknown option %s", a);
		else if (!o->fw) o->fw = a;
		else die("extra argument %s", a);
	}
	if (!o->fw) die("run: firmware image missing");
	return 0;
}

int main(int argc, char **argv)
{
	if (argc < 2) {
		fprintf(stderr, "usage: g3core info|run|stop|hold|status|log [-f]|doorbell N|stress N FW\n");
		return 2;
	}
	open_dev();
	const char *c = argv[1];
	if (!strcmp(c, "info")) cmd_info();
	else if (!strcmp(c, "status")) cmd_status();
	else if (!strcmp(c, "stop")) stop(0);
	else if (!strcmp(c, "hold")) { if (ioctl(fd, G3CORE_IOC_HOLD)) die("hold: %s", strerror(errno)); }
	else if (!strcmp(c, "log")) {
		log_tail = R(G3MB_LOG_TAIL);
		if (argc > 2 && !strcmp(argv[2], "-a")) log_tail = 0;
		int follow = argc > 2 && !strcmp(argv[2], "-f");
		do { log_drain(stdout); if (follow) usleep(50000); } while (follow);
	} else if (!strcmp(c, "doorbell") && argc > 2) {
		W(G3MB_DOORBELL, num(argv[2]));
		W(G3MB_DOORBELL_SEQ, R(G3MB_DOORBELL_SEQ) + 1);
	} else if (!strcmp(c, "run")) {
		struct runopts o = { 0 };
		o.pvr = 0x000c0201;
		o.hid1 = 0x80000000;
		parse_run(argc - 2, argv + 2, &o);
		return run(&o);
	} else if (!strcmp(c, "stress") && argc > 3) {
		int n = num(argv[2]), bad = 0;
		double tmin = 1e9, tmax = 0, tsum = 0;
		for (int k = 0; k < n; k++) {
			struct runopts o = { 0 };
			o.fw = argv[3];
			o.quiet = 1;
			double t0 = now_s();
			run(&o);
			double hb_deadline = now_s() + 1.0;
			uint32_t hb0 = R(G3MB_HEARTBEAT);
			while (R(G3MB_HEARTBEAT) == hb0 && now_s() < hb_deadline) usleep(1000);
			int ok = R(G3MB_STATE) == G3ST_RUNNING && R(G3MB_HEARTBEAT) != hb0;
			struct g3core_stop s = { .timeout_ms = 500 };
			if (ioctl(fd, G3CORE_IOC_STOP, &s)) die("stop: %s", strerror(errno));
			ok = ok && s.state == G3ST_STOPPED && !s.forced;
			double dt = now_s() - t0;
			tsum += dt; if (dt < tmin) tmin = dt; if (dt > tmax) tmax = dt;
			if (!ok) { bad++; printf("cycle %d: FAIL (state %s, forced %u)\n", k, state_name(s.state), s.forced); }
		}
		printf("stress: %d/%d clean, cycle %.1f/%.1f/%.1f ms (min/avg/max)\n", n - bad, n,
		       tmin * 1e3, tsum / n * 1e3, tmax * 1e3);
		return bad ? 1 : 0;
	} else {
		die("unknown command %s", c);
	}
	return 0;
}
