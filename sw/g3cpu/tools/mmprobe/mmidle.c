/*
 * mmidle.so -- LD_PRELOAD shim for the stock Main_MiSTer binary (docs/main_mister.md).
 *
 * Main_MiSTer's main loop never sleeps on a core: input_poll() calls poll() on its 33 input descriptors (30 evdev
 * slots + inotify + /dev/MiSTer_cmd + the LED monitor) with timeout 0 every pass (the Menu core gets 25 ms). With one
 * Linux CPU (maxcpus=1, core #1 runs the MacG3 guest) that loop spins on core #0 all the time and its cache/bus
 * traffic slows the guest. This shim gives that one poll() a timeout of MMIDLE_MS (default 20 ms) while
 * /tmp/CORENAME is MacG3, so core #0 sleeps in the kernel until input or the timeout, and an input event still wakes
 * Main_MiSTer at once. The drain call that follows a poll() that returned events keeps timeout 0. Everything else
 * (other cores, the Menu core, other poll() calls) is passed through unchanged.
 * hps_io disk/floppy service: Main_MiSTer serves one SD request per loop pass and seeks the image (fseeko64, via
 * FileSeek/FileSeekLBA) for each, so a seek keeps the loop at full speed (timeout 0) for MMIDLE_HOLD_MS (200 ms):
 * an image being read or written through hps_io (floppy, DISK=hps) is not slowed down.
 *
 * env: MMIDLE_MS (0 = off), MMIDLE_HOLD_MS (200), MMIDLE_NFDS (descriptor count of the input poll, default 33),
 *      MMIDLE_CORE (MacG3).
 * Use: LD_PRELOAD=/media/fat/macg3/mm/mmidle.so /media/fat/MiSTer   (the core-load re-exec keeps the environment)
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <stdio.h>
#include <sys/types.h>
#include <fcntl.h>
#include <poll.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

typedef int (*poll_fn)(struct pollfd *, nfds_t, int);
typedef int (*fseeko64_fn)(FILE *, off64_t, int);
static poll_fn real_poll;
static fseeko64_fn real_fseeko64;
static int ms = -1, hold_ms = 200, nfds_match = 33, active, last_rv;
static long long busy_until_ms;	/* CLOCK_MONOTONIC ms: an image seek was seen, run the loop flat out until then */

static long long now_ms(void)
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return t.tv_sec * 1000LL + t.tv_nsec / 1000000;
}
static char core[32] = "MacG3";
static time_t checked;

static void init(void)
{
	real_poll = (poll_fn)dlsym(RTLD_NEXT, "poll");
	const char *e = getenv("MMIDLE_MS");
	ms = e ? atoi(e) : 20;
	if ((e = getenv("MMIDLE_HOLD_MS"))) hold_ms = atoi(e);
	if ((e = getenv("MMIDLE_NFDS"))) nfds_match = atoi(e);
	if ((e = getenv("MMIDLE_CORE"))) { strncpy(core, e, sizeof core - 1); core[sizeof core - 1] = 0; }
}

static void check_core(void)	/* /tmp/CORENAME at most once a second */
{
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC_COARSE, &t);
	if (checked && t.tv_sec == checked) return;
	checked = t.tv_sec;
	char b[32] = { 0 };
	int fd = open("/tmp/CORENAME", O_RDONLY | O_CLOEXEC);
	if (fd < 0) { active = 0; return; }
	int n = read(fd, b, sizeof b - 1);
	close(fd);
	while (n > 0 && (b[n - 1] == '\n' || b[n - 1] == '\r')) b[--n] = 0;
	active = n > 0 && !strcmp(b, core);
}

int poll(struct pollfd *fds, nfds_t n, int timeout)
{
	if (!real_poll) init();
	if (timeout == 0 && ms > 0 && (int)n == nfds_match) {
		check_core();
		if (active && last_rv <= 0 && now_ms() >= busy_until_ms) timeout = ms;
		int rv = real_poll(fds, n, timeout);
		last_rv = rv;
		return rv;
	}
	return real_poll(fds, n, timeout);
}

int fseeko64(FILE *f, off64_t off, int whence)
{
	if (!real_fseeko64) real_fseeko64 = (fseeko64_fn)dlsym(RTLD_NEXT, "fseeko64");
	busy_until_ms = now_ms() + hold_ms;
	return real_fseeko64(f, off, whence);
}
