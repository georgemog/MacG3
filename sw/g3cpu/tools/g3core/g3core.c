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
 *       --bus null|mister            bus backend for the rom flavour
 *                                    (mister needs the MacG3 core loaded)
 *       --nvram FILE                 8 KB Heathrow NVRAM image (mister)
 *       --irq-poll                   mister: poll seam STATUS, no ACP word
 *       --wait                       wait for EXITED/FAULT, print the log,
 *                                    stop; exit status = guest exit code
 *       --timeout SEC                for --wait (default 600)
 *   g3core stop                      STOP doorbell, then hold in reset
 *   g3core hold                      hold in reset now
 *   g3core status                    mailbox header, results, fault record
 *   g3core log [-f]                  print (and follow) the log ring
 *   g3core doorbell N                ring doorbell N (G3DB_*)
 *   g3core stress N FW.bin           N x (run, wait RUNNING, stop) (T1.4)
 *   g3core seam                      Phase 3: dump the MacG3 core's seam regs
 *   g3core console                   Phase 3: ESCC ch A console via the seam
 *                                    (stdin -> RX, TX tap -> stdout; ^] quits)
 *   g3core adb tap|down|up CODE...   Phase 3: ADB key to Cuda (seam >= 3.3);
 *                                    tap = down, 100 ms, up (codes hex/dec)
 *   g3core adb mouse DX DY [BTN]     relative mouse move / button
 *   g3core power                     Cuda power request (seam >= 3.5): prints
 *                                    none|power-down|restart; exit 0/10/11
 *   g3core powerwatch [SEC] [--pram FILE]  poll the request every 100 ms for SEC s
 *                                    (0 = for ever). power-down: stop core #1,
 *                                    hold the chipset in reset (HDMI blank),
 *                                    exit 10. restart: stop core #1, exit 11
 *                                    (re-run "g3core run": the firmware pulses
 *                                    the chipset reset). Timeout: exit 0.
 *                                    --pram FILE: save PRAM + RTC to FILE
 *                                    first (before the chipset reset)
 *   g3core pram save|load FILE       Cuda PRAM + RTC image, 260 bytes (seam
 *                                    >= 3.6; same format as the sim's
 *                                    --bus-pram-file). load takes the chipset
 *                                    out of reset if it is held
 *   g3core nvram save FILE           8 KB Heathrow NVRAM (Mac OS xPRAM + OF
 *                                    variables) through the H2F window, for
 *                                    "run --nvram FILE"; only with core #1
 *                                    stopped (takes the chipset out of reset)
 *   g3core rtc get|set [UNIX]        guest clock (local time, secs since 1904);
 *                                    set: from Linux local time or UNIX secs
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
#include <termios.h>
#include <poll.h>

#include "memmap.h"
#include "mailbox.h"
#include "seam.h"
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
	/* core #1 is held in reset now; a firmware that did not park left a
	   stale RUNNING/PAUSED (g3mem.ko before this fix does not rewrite it) */
	if (mb && (R(G3MB_STATE) == G3ST_RUNNING || R(G3MB_STATE) == G3ST_PAUSED))
		W(G3MB_STATE, G3ST_STOPPED);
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

/* ---- Phase 3: MacG3 core seam (LW-H2F) ---- */
static int macg3_core_loaded(void)
{
	char name[64] = "";
	FILE *f = fopen("/tmp/CORENAME", "r");
	if (!f) return 0;
	if (!fgets(name, sizeof name, f)) name[0] = 0;
	fclose(f);
	name[strcspn(name, "\r\n")] = 0;
	return !strcmp(name, "MacG3");
}

static volatile uint32_t *seam;

static void seam_open(void)
{
	if (!macg3_core_loaded()) die("the MacG3 core is not loaded (/tmp/CORENAME)");
	int m = open("/dev/mem", O_RDWR | O_SYNC);
	if (m < 0) die("/dev/mem: %s", strerror(errno));
	void *p = mmap(NULL, 0x1000, PROT_READ | PROT_WRITE, MAP_SHARED, m, G3SEAM_BASE);
	if (p == MAP_FAILED) die("mmap seam: %s", strerror(errno));
	seam = p;
	if (seam[G3SEAM_ID / 4] != G3SEAM_ID_VALUE) die("seam ID %08x, want %08x", seam[0], G3SEAM_ID_VALUE);
}

static void cmd_seam(void)
{
	static const char *n[] = { "ID", "VERSION", "CTRL", "STATUS", "RAM_BASE", "RAM_SIZE", "ROM_BASE",
				   "ROM_SIZE", "IRQ_ADDR", "MMIO_CNT", "MMIO_TMO", "DMA_CNT", "DMA_ERR",
				   "AUDIO_CNT", "IRQ_WR", "LAST_PA" };
	seam_open();
	for (int i = 0; i < 16; i++) printf("%-10s %08x\n", n[i], seam[i]);
	printf("%-10s %08x\n%-10s %08x\n", "CYCLES", seam[G3SEAM_CYCLES / 4], "SCRATCH", seam[G3SEAM_SCRATCH / 4]);
	if (seam[G3SEAM_VERSION / 4] >= G3SEAM_VERSION_IRQREG)
		printf("%-10s %08x\n%-10s %08x\n%-10s %08x\n%-10s %08x\n", "IRQ", seam[G3SEAM_IRQ / 4],
		       "DMA_ERR_PA", seam[G3SEAM_DMA_ERR_PA / 4], "DMA_ERR_IN", seam[G3SEAM_DMA_ERR_INFO / 4],
		       "DMA_ROMWR", seam[G3SEAM_DMA_ROMWR / 4]);
	if (seam[G3SEAM_VERSION / 4] >= G3SEAM_VERSION_IRQREG)
		printf("%-10s %08x\n%-10s %08x\n%-10s %08x\n", "UART_RX", seam[G3SEAM_UART_RX / 4],
		       "UART_OVR", seam[G3SEAM_UART_OVR / 4], "ESCC_RX", seam[G3SEAM_ESCC_RX / 4]);
	if (seam[G3SEAM_VERSION / 4] >= G3SEAM_VERSION_ATA)
		printf("%-10s %08x\n", "ATA_CNT", seam[G3SEAM_ATA_CNT / 4]);
	if (seam[G3SEAM_VERSION / 4] >= G3SEAM_VERSION_POWER)
		printf("%-10s %08x\n", "POWER", seam[G3SEAM_POWER / 4]);
	if (seam[G3SEAM_VERSION / 4] >= G3SEAM_VERSION_OSD) {
		uint32_t o = seam[G3SEAM_OSD / 4];
		static const char *ram[] = { "128 MB", "256 MB", "64 MB", "128 MB?" };
		printf("%-10s %08x  (boot %s, RAM %s, monitor %u, CD-ROM on %s)\n", "OSD", o,
		       (o & G3OSD_BOOT_CD) ? "CD-ROM" : "hard disk", ram[G3OSD_RAM(o)], (o >> 3) & 3,
		       (o & G3OSD_CD_ATAPI) ? "IDE1" : "SCSI");
	}
	if (seam[G3SEAM_VERSION / 4] >= G3SEAM_VERSION_CFG)
		printf("%-10s %08x  (CD-ROM on %s)\n", "CFG", seam[G3SEAM_CFG / 4],
		       (seam[G3SEAM_CFG / 4] & G3CFG_CD_ATAPI) ? "IDE1 (ATAPI)" : "SCSI ID 3 (unless OSD)");
}

static void cmd_console(void)
{
	seam_open();
	struct termios t0, t;
	int tty = isatty(0);
	if (tty) {
		tcgetattr(0, &t0);
		t = t0;
		cfmakeraw(&t);
		tcsetattr(0, TCSANOW, &t);
		fprintf(stderr, "[g3core console: ^] quits]\r\n");
	}
	for (;;) {
		uint32_t v;
		int any = 0;
		while ((v = seam[G3SEAM_CON_TX / 4]) & 0x100) { putchar(v & 0xff); any = 1; }
		if (any) fflush(stdout);
		struct pollfd p = { .fd = 0, .events = POLLIN };
		if (poll(&p, 1, any ? 0 : 10) > 0) {
			char c;
			if (read(0, &c, 1) != 1 || c == 0x1d) break;
			if (c == '\n') c = '\r';
			while (!(seam[G3SEAM_CON_RX / 4] & 1)) usleep(100);
			seam[G3SEAM_CON_RX / 4] = (uint8_t)c;
		}
	}
	if (tty) tcsetattr(0, TCSANOW, &t0);
}

static void cmd_adb(int argc, char **argv)
{
	if (argc < 2) die("adb tap|down|up CODE... | adb mouse DX DY [BTN]");
	seam_open();
	if (seam[G3SEAM_VERSION / 4] < G3SEAM_VERSION_BLK)
		die("seam version %08x has no ADB input", seam[G3SEAM_VERSION / 4]);
	if (!strcmp(argv[0], "mouse")) {
		if (argc < 3) die("adb mouse DX DY [BTN]");
		int dx = (int)strtol(argv[1], NULL, 0), dy = (int)strtol(argv[2], NULL, 0);
		int b = argc > 3 && strtol(argv[3], NULL, 0) != 0;
		seam[G3SEAM_ADB_MOUSE / 4] = (uint8_t)dx | (uint32_t)(uint8_t)dy << 8 | (uint32_t)b << 16;
		return;
	}
	for (int i = 1; i < argc; i++) {
		uint32_t k = (uint32_t)strtoul(argv[i], NULL, 0) & 0x7f;
		if (!strcmp(argv[0], "down")) seam[G3SEAM_ADB_KEY / 4] = k;
		else if (!strcmp(argv[0], "up")) seam[G3SEAM_ADB_KEY / 4] = k | 0x80;
		else if (!strcmp(argv[0], "tap")) {
			seam[G3SEAM_ADB_KEY / 4] = k;
			usleep(100000);
			seam[G3SEAM_ADB_KEY / 4] = k | 0x80;
			usleep(100000);
		} else die("adb: unknown %s", argv[0]);
	}
}

struct cfgword { uint32_t off, val; };

/* ---- Cuda power control (seam >= 3.5) ---- */
static uint32_t power_req(void)
{
	if (seam[G3SEAM_VERSION / 4] < G3SEAM_VERSION_POWER)
		die("seam version %08x has no POWER register (need %08x)", seam[G3SEAM_VERSION / 4],
		    G3SEAM_VERSION_POWER);
	return seam[G3SEAM_POWER / 4] & (G3SEAM_POWER_OFF | G3SEAM_POWER_RESTART);
}

static int power_code(uint32_t p)
{
	return (p & G3SEAM_POWER_OFF) ? 10 : (p & G3SEAM_POWER_RESTART) ? 11 : 0;
}

static int cmd_power(void)
{
	seam_open();
	uint32_t p = power_req();
	printf("%s\n", (p & G3SEAM_POWER_OFF) ? "power-down" : (p & G3SEAM_POWER_RESTART) ? "restart" : "none");
	return power_code(p);
}

/* ---- Cuda PRAM / RTC (seam >= 3.6) ---- */
static void pram_need(void)
{
	if (seam[G3SEAM_VERSION / 4] < G3SEAM_VERSION_PRAM)
		die("seam version %08x has no PRAM window (need %08x)", seam[G3SEAM_VERSION / 4],
		    G3SEAM_VERSION_PRAM);
}

static void pram_read(uint8_t *buf)
{
	seam[G3SEAM_PRAM_ADDR / 4] = 0;
	for (int i = 0; i < G3SEAM_PRAM_BYTES; i++) buf[i] = (uint8_t)seam[G3SEAM_PRAM_DATA / 4];
}

static void chip_out_of_reset(void)
{
	if (seam[G3SEAM_CTRL / 4] & G3SEAM_CTRL_RESET) {
		/* held by powerwatch after a Shut Down; core #1 must not be running */
		seam[G3SEAM_CTRL / 4] = seam[G3SEAM_CTRL / 4] & ~G3SEAM_CTRL_RESET;
		usleep(1000);
	}
}

static void pram_write(const uint8_t *buf, int first, int n)
{
	chip_out_of_reset();
	seam[G3SEAM_PRAM_ADDR / 4] = first;
	for (int i = 0; i < n; i++) seam[G3SEAM_PRAM_DATA / 4] = buf[i];
}

static int pram_save(const char *path)
{
	uint8_t buf[G3SEAM_PRAM_BYTES];
	pram_read(buf);
	char tmp[512];
	snprintf(tmp, sizeof tmp, "%s.tmp", path);
	FILE *f = fopen(tmp, "wb");
	if (!f || fwrite(buf, 1, sizeof buf, f) != sizeof buf || fclose(f)) {
		fprintf(stderr, "g3core: %s: %s\n", tmp, strerror(errno));
		return -1;
	}
	if (rename(tmp, path)) { fprintf(stderr, "g3core: rename %s: %s\n", path, strerror(errno)); return -1; }
	return 0;
}

/* Mac OS keeps local time in the RTC: secs since 1904-01-01 local */
static uint32_t mac_time(time_t t)
{
	struct tm lt;
	localtime_r(&t, &lt);
	return (uint32_t)(t + lt.tm_gmtoff + 2082844800u);
}

static int cmd_pram(int argc, char **argv)
{
	seam_open();
	pram_need();
	if (argc == 2 && !strcmp(argv[0], "save")) {
		if (pram_save(argv[1])) return 1;
		printf("PRAM + RTC saved to %s\n", argv[1]);
		return 0;
	}
	if (argc == 2 && !strcmp(argv[0], "load")) {
		size_t len;
		uint8_t *buf = read_file(argv[1], &len);
		if (len != G3SEAM_PRAM_BYTES) die("%s: %zu bytes, want %d", argv[1], len, G3SEAM_PRAM_BYTES);
		pram_write(buf, 0, len);
		uint8_t chk[G3SEAM_PRAM_BYTES];
		pram_read(chk);
		/* the RTC may have ticked meanwhile: compare PRAM only */
		if (memcmp(buf, chk, 256)) die("PRAM read-back differs (chipset in reset?)");
		printf("PRAM + RTC loaded from %s\n", argv[1]);
		free(buf);
		return 0;
	}
	die("usage: g3core pram save|load FILE");
}

/* Heathrow NVRAM: guest PA 0xF3060000 + byte * 16, read through the H2F bridge */
static int cmd_nvram(int argc, char **argv)
{
	if (argc != 2 || strcmp(argv[0], "save")) die("usage: g3core nvram save FILE");
	seam_open();
	open_dev();
	if (R(G3MB_STATE) == G3ST_RUNNING || R(G3MB_STATE) == G3ST_BOOTING)
		die("core #1 is running: stop it first (g3core stop)");
	chip_out_of_reset();
	int m = open("/dev/mem", O_RDWR | O_SYNC);
	if (m < 0) die("/dev/mem: %s", strerror(errno));
	uint32_t host = 0xF3060000u - G3H2F_SHIFT;
	volatile uint8_t *nv = mmap(NULL, G3_NVRAM_SIZE * 16, PROT_READ, MAP_SHARED, m, host);
	if (nv == MAP_FAILED) die("mmap NVRAM at %#x: %s", host, strerror(errno));
	uint8_t buf[G3_NVRAM_SIZE];
	for (int i = 0; i < G3_NVRAM_SIZE; i++) buf[i] = nv[i * 16];
	uint32_t tmo = seam[G3SEAM_MMIO_TMO / 4];
	char tmp[512];
	snprintf(tmp, sizeof tmp, "%s.tmp", argv[1]);
	FILE *f = fopen(tmp, "wb");
	if (!f || fwrite(buf, 1, sizeof buf, f) != sizeof buf || fclose(f) || rename(tmp, argv[1]))
		die("%s: %s", argv[1], strerror(errno));
	printf("NVRAM saved to %s (MMIO_TMO %u)\n", argv[1], tmo);
	return 0;
}

static int cmd_rtc(int argc, char **argv)
{
	seam_open();
	pram_need();
	if (argc >= 1 && !strcmp(argv[0], "set")) {
		time_t t = argc > 1 ? (time_t)strtoll(argv[1], NULL, 0) : time(NULL);
		uint32_t m = mac_time(t);
		uint8_t b[4] = { m >> 24, m >> 16, m >> 8, m };
		pram_write(b, 0x100, 4);
	} else if (!(argc == 0 || !strcmp(argv[0], "get")))
		die("usage: g3core rtc get|set [UNIX]");
	uint8_t buf[G3SEAM_PRAM_BYTES];
	pram_read(buf);
	uint32_t m = (uint32_t)buf[256] << 24 | buf[257] << 16 | buf[258] << 8 | buf[259];
	time_t t = (time_t)m - 2082844800u;		/* local wall time shown as if UTC */
	struct tm g;
	gmtime_r(&t, &g);
	char s[64];
	strftime(s, sizeof s, "%Y-%m-%d %H:%M:%S", &g);
	printf("guest RTC %08x = %s (local)\n", m, s);
	return 0;
}

static int cmd_powerwatch(double secs, const char *pram_file)
{
	seam_open();
	open_dev();
	double t0 = now_s();
	uint32_t p;
	for (;;) {
		/* a core change unmaps the seam: a LW access with no slave hangs the HPS */
		if (!macg3_core_loaded()) die("the MacG3 core is no longer loaded");
		p = power_req();
		if (p) break;
		if (secs > 0 && now_s() - t0 >= secs) return 0;
		usleep(100000);
	}
	stop(1);		/* core #1 first: no guest bridge access into a reset chipset */
	if (pram_file && seam[G3SEAM_VERSION / 4] >= G3SEAM_VERSION_PRAM) {
		if (pram_save(pram_file) == 0) printf("PRAM + RTC saved to %s\n", pram_file);
	}
	if (p & G3SEAM_POWER_OFF) {
		/* chipset held in reset: Rage Pro CRTC off (no video), audio, disks idle */
		seam[G3SEAM_CTRL / 4] = G3SEAM_CTRL_RESET;
		printf("power-down: core #1 stopped, chipset held in reset\n");
	} else
		printf("restart: core #1 stopped\n");
	fflush(stdout);
	return power_code(p);
}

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
	int bus_mister, irq_poll;
	const char *nvram;
	double timeout;
	FILE *logf;		/* log ring output (default stdout) */
};

static void cfg_set(struct runopts *o, uint32_t off, uint32_t val)
{
	if (o->ncfg == 32) die("too many --cfg");
	o->cfg[o->ncfg].off = off;
	o->cfg[o->ncfg].val = val;
	o->ncfg++;
}

/*
 * Guest image (tools/mk_guest_image.sh, patch 0017), little-endian words:
 *   header[16]: 'G3GI', version 1, state words, page count, ram size, 0...
 *   state words (cpu/cpu_state_image.h) -> G3_BOOTSTATE_BASE
 *   per page: guest PA, 4096 bytes -> guest RAM
 */
static void load_guest_image(struct runopts *o, uint32_t ram_size)
{
	size_t len;
	uint8_t *buf = read_file(o->image, &len);
	uint32_t *h = (uint32_t *)buf;
	if (len < 64 || h[0] != 0x49473347u || h[1] != 1) die("%s: not a guest image", o->image);
	uint32_t nw = h[2], np = h[3];
	if (64 + 4 * (size_t)nw + (size_t)np * 4100 != len || nw * 4 > G3_BOOTSTATE_SIZE || h[4] > ram_size)
		die("%s: bad sizes (file %zu, %u state words, %u pages, image RAM %u MB, run RAM %u MB)",
		    o->image, len, nw, np, h[4] >> 20, ram_size >> 20);
	/* clear guest RAM first (the PROM ran on zeroed memory) */
	static uint8_t zero[1 << 20];
	for (uint32_t a = 0; a < ram_size; a += sizeof zero) load(zero, sizeof zero, G3_RAM_BASE + a);
	load(buf + 64, 4 * nw, G3_BOOTSTATE_BASE);
	const uint8_t *p = buf + 64 + 4 * nw;
	for (uint32_t i = 0; i < np; i++, p += 4100) {
		uint32_t pa;
		memcpy(&pa, p, 4);
		if (pa >= ram_size) die("%s: page %#x outside RAM", o->image, pa);
		load(p + 4, 4096, G3_RAM_BASE + pa);
	}
	W(G3MB_CFG_BOOTSTATE, G3_BOOTSTATE_BASE);
	free(buf);
}

/* returns the guest exit code (with --wait), else 0 */
static int run(struct runopts *o)
{
	FILE *out = o->logf ? o->logf : stdout;
	uint32_t ram_size = o->ram_size ? o->ram_size : G3_RAM_SIZE_DEFAULT;
	if (o->image && !o->ram_size) {
		/* a guest image records the RAM size it was captured with */
		FILE *f = fopen(o->image, "rb");
		uint32_t h[5];
		if (f && fread(h, 4, 5, f) == 5 && h[0] == 0x49473347u && h[4] && h[4] <= G3_RAM_SIZE_MAX)
			ram_size = h[4];
		if (f) fclose(f);
	}
	struct g3core_info info;
	if (ioctl(fd, G3CORE_IOC_INFO, &info)) die("info: %s", strerror(errno));
	if (info.cpu1_online) die("cpu1 is online: echo 0 > /sys/devices/system/cpu/cpu1/online");
	if (o->bus_mister && !macg3_core_loaded())
		die("--bus mister needs the MacG3 core (/tmp/CORENAME); a bridge access with no slave hangs core #1");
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
	W(G3MB_CFG_BUS_BACKEND, o->flavour == G3FL_TESTELF ? G3BUS_TESTMEM :
				o->bus_mister ? G3BUS_MISTER : G3BUS_NULL);
	W(G3MB_CFG_IRQ_MODE, o->irq_poll);

	load_file(o->fw, G3_FW_BASE);
	for (int i = 0; i < o->nloads; i++) load_file(o->loads[i].path, o->loads[i].pa);
	if (o->rom) {
		size_t len;
		void *buf = read_file(o->rom, &len);
		if (!len || len > G3_ROM_SIZE || (len & 0xfff)) die("%s: ROM size", o->rom);
		/* as the Linux loader: window = size rounded up to 1 MB, image at
		   its top (ends at guest 0xffffffff), padding 0xff */
		uint32_t win = (len + 0xfffff) & ~0xfffffu;
		if (win > len) {
			void *pad = malloc(win - len);
			memset(pad, 0xff, win - len);
			load(pad, win - len, G3_ROM_BASE);
			free(pad);
		}
		load(buf, len, G3_ROM_BASE + win - len);
		W(G3MB_CFG_ROM_BASE, G3_ROM_BASE);
		W(G3MB_CFG_ROM_SIZE, win);
		free(buf);
	}
	if (o->image) load_guest_image(o, ram_size);
	if (o->nvram) {
		size_t len;
		void *buf = read_file(o->nvram, &len);
		if (len != G3_NVRAM_SIZE) die("%s: NVRAM image must be %u bytes", o->nvram, G3_NVRAM_SIZE);
		load(buf, len, G3_NVRAM_BASE);
		W(G3MB_CFG_NVRAM, G3_NVRAM_BASE);
		free(buf);
	}
	for (int i = 0; i < o->ncfg; i++) W(o->cfg[i].off, o->cfg[i].val);
	W(G3MB_MAGIC_OFF, G3MB_MAGIC);
	log_tail = 0;

	struct g3core_start s = { .entry = G3_FW_BASE, .timeout_ms = 200 };
	if (ioctl(fd, G3CORE_IOC_START, &s)) {
		log_drain(out);
		die("start: %s (state %s after %u us)", strerror(errno), state_name(s.state), s.elapsed_us);
	}
	if (!o->quiet) printf("started: state %s after %u us\n", state_name(s.state), s.elapsed_us);
	if (!o->wait) return 0;

	double t0 = now_s(), lim = o->timeout > 0 ? o->timeout : 600;
	uint32_t st;
	for (;;) {
		log_drain(out);
		st = R(G3MB_STATE);
		if (st == G3ST_EXITED || st == G3ST_FAULT || st == G3ST_STOPPED) break;
		if (now_s() - t0 > lim) { fprintf(stderr, "g3core: timeout\n"); break; }
		usleep(20000);
	}
	log_drain(out);
	int code = (int)R(G3MB_EXIT_CODE);
	if (st == G3ST_EXITED && R(G3MB_MIPS_X100))
		fprintf(out, "[g3core] exit %d, %.2f MIPS\n", code, R(G3MB_MIPS_X100) / 100.0);
	if (st == G3ST_FAULT) { cmd_status(); code = 128; }
	if (st != G3ST_EXITED && st != G3ST_FAULT) code = 124;
	stop(o->quiet);
	return code;
}

static int doorbell_wait(uint32_t cmd, double timeout)
{
	uint32_t seq = R(G3MB_DOORBELL_SEQ) + 1;
	W(G3MB_DOORBELL, cmd);
	W(G3MB_DOORBELL_SEQ, seq);
	double t0 = now_s();
	while (R(G3MB_ACK_SEQ) != seq)
		if (now_s() - t0 > timeout) return -1;
	return 0;
}

/* M2 self-tests (T2.1-T2.5), see platform/baremetal/selftest.cc */
static int cmd_selftest(const char *fw)
{
	int bad = 0;
	struct runopts o = { 0 };
	o.fw = fw;
	o.flavour = G3FL_SELFTEST;
	cfg_set(&o, G3MB_CFG_TEST, 1);
	run(&o);
	double t0 = now_s();
	while (R(G3MB_TEST_RESULT + 4 * 7) == 0 && R(G3MB_STATE) == G3ST_RUNNING && now_s() - t0 < 20) {
		log_drain(stdout);
		usleep(10000);
	}
	usleep(100000);
	log_drain(stdout);
	if (R(G3MB_STATE) != G3ST_RUNNING) { cmd_status(); stop(0); return 1; }
	if (R(G3MB_TEST_RESULT + 4 * 6) != 1 || R(G3MB_TEST_RESULT + 4 * 7) != 1) bad++;

	/* T2.2(a) coherency, no cache maintenance anywhere: CPU0 writes 1 MB
	   through a cacheable mapping, core #1 checksums it; core #1 fills
	   1 MB, CPU0 reads it back through the cacheable mapping */
	const uint32_t pa = G3_RAM_BASE + (48u << 20);
	uint32_t *m = mmap(NULL, 1 << 20, PROT_READ | PROT_WRITE, MAP_SHARED, fd, pa - G3_CARVE_BASE);
	if (m == MAP_FAILED) die("mmap test area: %s", strerror(errno));
	for (int round = 0; round < 8; round++) {
		uint32_t seed = 0x1234567u * (round + 1), s = 0;
		for (uint32_t i = 0; i < (1u << 20) / 4; i++) m[i] = seed ^ (i * 40503u);
		for (uint32_t i = 0; i < (1u << 20) / 4; i++) s = s * 31 + m[i];
		W(G3MB_CFG_TEST_ARG, pa);
		if (doorbell_wait(G3DB_TEST_SUM, 2) || R(G3MB_TEST_RESULT + 4 * 8) != s) {
			printf("T2.2a round %d: CPU0->core1 checksum MISMATCH (%08x vs %08x)\n", round,
			       R(G3MB_TEST_RESULT + 4 * 8), s);
			bad++;
		}
		W(G3MB_TEST_RESULT + 4 * 9, seed);
		if (doorbell_wait(G3DB_TEST_FILL, 2)) { bad++; continue; }
		uint32_t errs = 0;
		for (uint32_t i = 0; i < (1u << 20) / 4; i++) errs += m[i] != seed + i * 2654435761u;
		if (errs) { printf("T2.2a round %d: core1->CPU0 %u words wrong\n", round, errs); bad++; }
	}
	printf("T2.2a coherency (8 x 1 MB each way, no flushes): %s\n", bad ? "FAIL" : "PASS");
	munmap(m, 1 << 20);

	/* T2.2(b) mailbox round trip */
	const int N = 2000;
	double best = 1e9, sum = 0;
	for (int i = 0; i < N; i++) {
		double a = now_s();
		if (doorbell_wait(G3DB_TEST_PING, 1)) { bad++; break; }
		double d = now_s() - a;
		sum += d; if (d < best) best = d;
	}
	printf("T2.2b mailbox round trip: avg %.2f us, min %.2f us (%d pings)\n", sum / N * 1e6, best * 1e6, N);
	stop(0);

	/* T2.2(c) / T2.3 faults */
	static const struct { uint32_t test, type; const char *what; } ft[] = {
		{ 2, G3FAULT_DABT, "data abort (Linux RAM 0x00100000)" },
		{ 3, G3FAULT_UNDEF, "undefined instruction" },
		{ 4, G3FAULT_PABT, "prefetch abort (0x10000000)" },
	};
	for (int k = 0; k < 3; k++) {
		struct runopts f = { 0 };
		f.fw = fw;
		f.flavour = G3FL_SELFTEST;
		f.quiet = 1;
		cfg_set(&f, G3MB_CFG_TEST, ft[k].test);
		run(&f);
		double t1 = now_s();
		while (R(G3MB_STATE) != G3ST_FAULT && now_s() - t1 < 2) usleep(1000);
		log_drain(stdout);
		uint32_t type = R(G3MB_FAULT_TYPE);
		int ok = R(G3MB_STATE) == G3ST_FAULT && type == ft[k].type;
		if (ft[k].type == G3FAULT_DABT) ok = ok && R(G3MB_FAULT_DFAR) == 0x00100000;
		if (ft[k].type == G3FAULT_PABT) ok = ok && R(G3MB_FAULT_IFAR) == 0x10000000;
		printf("T2.3 %-36s: type %u dfsr %08x dfar %08x ifsr %08x ifar %08x pc %08x -> %s\n", ft[k].what,
		       type, R(G3MB_FAULT_DFSR), R(G3MB_FAULT_DFAR), R(G3MB_FAULT_IFSR), R(G3MB_FAULT_IFAR),
		       R(G3MB_FAULT_R + 60), ok ? "PASS" : "FAIL");
		bad += !ok;
		stop(1);
	}
	printf("selftest: %s\n", bad ? "FAIL" : "PASS");
	return bad ? 1 : 0;
}

/* T4.3: all guest images in a directory, expected exit 0 */
static int cmd_run_tests(const char *fw, const char *dir, const char *only)
{
	static const char *tests[] = { "test_loop", "test_alu", "test_mem", "test_dsi", "test_branch_loop",
		"test_fpu_exc", "test_fpu_arith", "test_altivec", "test_crlogical", "test_defflags",
		"test_mid_block" };
	int pass = 0, fail = 0;
	for (unsigned k = 0; k < sizeof tests / sizeof tests[0]; k++) {
		if (only && strcmp(only, tests[k])) continue;
		char img[512], logname[600];
		snprintf(img, sizeof img, "%s/%s.g3gi", dir, tests[k]);
		snprintf(logname, sizeof logname, "%s/%s.log", dir, tests[k]);
		struct runopts o = { 0 };
		o.fw = fw;
		o.flavour = G3FL_TESTELF;
		o.image = img;
		o.wait = 1;
		o.quiet = 1;
		o.timeout = 60;
		o.pvr = 0x000c0201;
		o.hid1 = 0x80000000;
		o.logf = fopen(logname, "w");
		if (!o.logf) die("%s: %s", logname, strerror(errno));
		int code = run(&o);
		fclose(o.logf);
		printf("%-24s %s (exit %d)\n", tests[k], code == 0 ? "PASS" : "FAIL", code);
		if (code == 0) pass++; else fail++;
	}
	printf("\n=== bare-metal results: %d passed, %d failed ===\n", pass, fail);
	return fail ? 1 : 0;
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
		else if (!strcmp(a, "--bus") && v) {
			i++;
			if (!strcmp(v, "mister")) o->bus_mister = 1;
			else if (strcmp(v, "null")) die("bus %s", v);
		}
		else if (!strcmp(a, "--nvram") && v) { i++; o->nvram = v; }
		else if (!strcmp(a, "--irq-poll")) o->irq_poll = 1;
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
		fprintf(stderr, "usage: g3core info|run|stop|hold|status|log [-f]|doorbell N|stress N FW|seam|console|adb|power|powerwatch [SEC] [--pram F]|pram save|load F|nvram save F|rtc get|set\n");
		return 2;
	}
	const char *c = argv[1];
	if (!strcmp(c, "seam")) { cmd_seam(); return 0; }
	if (!strcmp(c, "console")) { cmd_console(); return 0; }
	if (!strcmp(c, "adb")) { cmd_adb(argc - 2, argv + 2); return 0; }
	if (!strcmp(c, "power")) return cmd_power();
	if (!strcmp(c, "powerwatch")) {
		double secs = 0;
		const char *pf = NULL;
		for (int i = 2; i < argc; i++) {
			if (!strcmp(argv[i], "--pram") && i + 1 < argc) pf = argv[++i];
			else secs = atof(argv[i]);
		}
		return cmd_powerwatch(secs, pf);
	}
	if (!strcmp(c, "pram")) return cmd_pram(argc - 2, argv + 2);
	if (!strcmp(c, "rtc")) return cmd_rtc(argc - 2, argv + 2);
	if (!strcmp(c, "nvram")) return cmd_nvram(argc - 2, argv + 2);
	open_dev();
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
	} else if (!strcmp(c, "selftest") && argc > 2) {
		return cmd_selftest(argv[2]);
	} else if (!strcmp(c, "run-tests") && argc > 3) {
		return cmd_run_tests(argv[2], argv[3], argc > 4 ? argv[4] : NULL);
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
