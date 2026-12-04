/*
 * mmprobe -- what does Main_MiSTer's busy loop cost core #1? (docs/main_mister.md)
 *
 *   mmprobe pmu <pid> <secs>        count PMU events of <pid> (user + kernel) for <secs>
 *   mmprobe load alu <secs>         synthetic core-0 load: register-only spin
 *   mmprobe load gpi <secs>         spin reading the FPGA manager GPI (0xFF706014, uncached L4),
 *                                   the register Main_MiSTer's hps_io SPI polls
 *   mmprobe load mem<KB> <secs>     spin streaming over a <KB> KB cached buffer (read + write)
 *   mmprobe load sys <secs>         spin on cheap syscalls (getppid)
 *   mmprobe throttle <pid> <run_ms> <stop_ms> <secs>
 *                                   SIGCONT <pid>, sleep run_ms, SIGSTOP, sleep stop_ms, ... ; SIGCONT at exit
 *                                   (sleeps only, never a busy loop; always leaves <pid> running)
 *
 * Loads are plain SCHED_OTHER loops that end after <secs>; never real time.
 * Build (armhf, static): see Makefile.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/perf_event.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>

static double now_s(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec + t.tv_nsec * 1e-9;
}

static long pe_open(struct perf_event_attr *a, pid_t pid, int group)
{
	return syscall(__NR_perf_event_open, a, pid, -1, group, 0);
}

/* Cortex-A9 PMU: 6 counters + cycle counter. Raw ARMv7 / A9 event numbers. */
static const struct { const char *name; uint32_t type; uint64_t cfg; } ev[] = {
	{ "cycles",        PERF_TYPE_HARDWARE, PERF_COUNT_HW_CPU_CYCLES },
	{ "instr",         PERF_TYPE_RAW, 0x68 },	/* A9: instructions out of rename (0x08 not on A9) */
	{ "l1d_refill",    PERF_TYPE_RAW, 0x03 },
	{ "l1d_access",    PERF_TYPE_RAW, 0x04 },
	{ "l1i_refill",    PERF_TYPE_RAW, 0x01 },
	{ "dmb_stall",     PERF_TYPE_RAW, 0x86 },	/* A9: cycles stalled on a DMB (strongly-ordered/device) */
	{ "ext_mem_req",   PERF_TYPE_RAW, 0xA4 },	/* A9 0xA4? fallback below if unsupported */
};
#define NEV (sizeof ev / sizeof ev[0])

static int cmd_pmu(pid_t pid, double secs)
{
	int fds[NEV];
	for (unsigned i = 0; i < NEV; i++) {
		struct perf_event_attr a;
		memset(&a, 0, sizeof a);
		a.size = sizeof a;
		a.type = ev[i].type;
		a.config = ev[i].cfg;
		a.disabled = 1;
		a.inherit = 0;
		fds[i] = pe_open(&a, pid, -1);
		if (fds[i] < 0) fprintf(stderr, "%s: %s\n", ev[i].name, strerror(errno));
	}
	for (unsigned i = 0; i < NEV; i++) if (fds[i] >= 0) ioctl(fds[i], PERF_EVENT_IOC_ENABLE, 0);
	double t0 = now_s();
	usleep((useconds_t)(secs * 1e6));
	double dt = now_s() - t0;
	for (unsigned i = 0; i < NEV; i++) if (fds[i] >= 0) ioctl(fds[i], PERF_EVENT_IOC_DISABLE, 0);
	printf("pid %d over %.2f s (per second):", pid, dt);
	for (unsigned i = 0; i < NEV; i++) {
		uint64_t v = 0;
		if (fds[i] < 0 || read(fds[i], &v, sizeof v) != sizeof v) { printf(" %s=n/a", ev[i].name); continue; }
		printf(" %s=%.3gM", ev[i].name, v / dt / 1e6);
	}
	printf("\n");
	return 0;
}

static volatile uint32_t sink;

static int cmd_load(const char *mode, double secs)
{
	double t_end = now_s() + secs;
	uint64_t n = 0;
	if (!strcmp(mode, "alu")) {
		uint32_t x = 1;
		while (now_s() < t_end) {
			for (int i = 0; i < 100000; i++) x = x * 1664525u + 1013904223u;
			n += 100000;
		}
		sink = x;
	} else if (!strcmp(mode, "gpi")) {
		int fd = open("/dev/mem", O_RDONLY | O_SYNC);
		if (fd < 0) { perror("/dev/mem"); return 1; }
		volatile uint32_t *p = mmap(NULL, 4096, PROT_READ, MAP_SHARED, fd, 0xFF706000);
		if (p == MAP_FAILED) { perror("mmap"); return 1; }
		uint32_t s = 0;
		while (now_s() < t_end) {
			for (int i = 0; i < 10000; i++) s += p[0x14 / 4];
			n += 10000;
		}
		sink = s;
	} else if (!strcmp(mode, "sys")) {
		while (now_s() < t_end) {
			for (int i = 0; i < 1000; i++) sink += getppid();
			n += 1000;
		}
	} else if (!strncmp(mode, "mem", 3)) {
		size_t kb = strtoul(mode + 3, NULL, 0), words = kb * 256;
		uint32_t *b = malloc(kb * 1024);
		if (!b) return 1;
		memset(b, 1, kb * 1024);
		while (now_s() < t_end) {
			for (size_t i = 0; i < words; i += 8) b[i] += 1;	/* one word per 32-byte line */
			n += words / 8;
		}
	} else {
		fprintf(stderr, "load: alu|gpi|sys|mem<KB>\n");
		return 1;
	}
	printf("load %s: %.3g ops/s\n", mode, n / secs);
	return 0;
}

static pid_t tpid;
static void cont_exit(int sig) { kill(tpid, SIGCONT); _exit(128 + sig); }

static int cmd_throttle(pid_t pid, int run_ms, int stop_ms, double secs)
{
	tpid = pid;
	signal(SIGINT, cont_exit);
	signal(SIGTERM, cont_exit);
	signal(SIGHUP, cont_exit);
	double t_end = now_s() + secs;
	unsigned long cycles = 0;
	while (now_s() < t_end) {
		if (kill(pid, SIGCONT)) break;
		usleep(run_ms * 1000);
		if (stop_ms > 0) { kill(pid, SIGSTOP); usleep(stop_ms * 1000); }
		cycles++;
	}
	kill(pid, SIGCONT);
	printf("throttle pid %d: %lu cycles of %d/%d ms\n", pid, cycles, run_ms, stop_ms);
	return 0;
}

int main(int argc, char **argv)
{
	if (argc >= 4 && !strcmp(argv[1], "pmu")) return cmd_pmu(atoi(argv[2]), atof(argv[3]));
	if (argc >= 4 && !strcmp(argv[1], "load")) return cmd_load(argv[2], atof(argv[3]));
	if (argc >= 6 && !strcmp(argv[1], "throttle"))
		return cmd_throttle(atoi(argv[2]), atoi(argv[3]), atoi(argv[4]), atof(argv[5]));
	fprintf(stderr, "usage: see the header of mmprobe.c\n");
	return 1;
}
