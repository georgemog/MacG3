/*
 * macg3_net - bridge the MacG3 core's BMac Ethernet to the MiSTer's eth0
 *
 * The guest's on-board Ethernet (rtl/bmac.v) hands frames to the HPS
 * through a window of frame slots on the LW bridge (LW 0x20000-0x2FFFF,
 * seam v3.8). This daemon runs on Linux (core #0) and moves them between
 * that window and a host interface, so the guest appears on the LAN with its
 * own MAC address (DHCP, ping, AppleShare ...). Modes, as Minimig's A2065
 * (OSD Ethernet eth0 / eth1 / tun, docs/osd_menu.md):
 *   eth0, eth1   a raw packet socket on that wired NIC (eth1: a second, USB
 *                NIC, brought up if it is down); the guest shares the wire
 *   tap*         a tap device (e.g. tap0) created by the daemon: a point-to-
 *                point link to the MiSTer itself; routing / NAT / DHCP for it
 *                is up to the host (ip addr add 10.0.3.1/24 dev tap0, ...)
 *
 *   macg3_net [options]
 *     -i, --iface IF      host interface (default eth0; must be wired:
 *                         Wi-Fi drops frames from a second MAC), or tapN
 *     -m, --mac MAC       guest station address (default: Apple's OUI
 *                         00:05:02 + the last three bytes of IF's MAC, as
 *                         Minimig uses Commodore's OUI + the host NIC's low
 *                         bytes; a tap device gets the MAC 02:00:00 + eth0's
 *                         last three bytes, so the guest's stays the same
 *                         from run to run)
 *     --set-mac           write the MAC (link down, host detached) and exit:
 *                         run before the guest boots so OF and the drivers
 *                         read it from the SROM
 *     --status            print the window registers and exit
 *     --poll-us N         sleep between polls of the guest's tx ring when idle (default 10000; frames
 *                         from the wire wake the daemon at once, through ppoll on the socket)
 *     --spin-us N         poll every 50 us this long after the guest sent a frame (default 20000)
 *   Cost (2026-12-02, MiSTer1 9.2.2, the Linux CPU is 100 % busy with Main_MiSTer serving the disk):
 *   1 ms polling + spinning after every received frame made the boot 11 s and the Shut Down 10 s slower
 *   (171 -> 182 s, 26 -> 36 s); 10 ms polling and spinning only after guest tx cost nothing measurable.
 *     --stats SEC         print counters every SEC seconds (default 60, 0 off)
 *     --log FILE          one line per frame: secs dir len dst src type
 *     --log-bytes N       and the first N payload bytes in hex (default 0)
 *     --exit-after SEC    stop after SEC seconds (default: run until a signal)
 *     --inject SEC        test: every SEC s post a frame to the guest MAC, ethertype 88B5,
 *                         payload "MACG3NET" + counter + bytes i & 0xFF (length --inject-len,
 *                         default 200), to find it in guest RAM and check how it landed
 *
 * Frames for the guest: unicast to its MAC (MADD, or --mac before the
 * driver sets MADD), broadcast, multicast while the guest has any hash bit
 * set (Apple's and Linux's drivers number the hash bits differently, and
 * the guest stack drops groups it has not joined), or everything when the
 * guest sets promiscuous mode. The NIC is asked to
 * accept the guest's unicast address (PACKET_MR_UNICAST; the kernel falls
 * back to promiscuous mode if the NIC has no unicast filter) and all
 * multicast.
 *
 * Limitation: frames on a packet socket go to the wire, not to the local
 * stack, so the guest cannot reach the MiSTer itself (and vice versa);
 * everything else on the LAN works.
 *
 * Safety: the LW bridge is only touched while /tmp/CORENAME is MacG3 (a
 * core change unmaps it and an access then hangs the board); the daemon
 * checks it every 100 ms and exits without touching the bridge when the
 * core changes. On a normal exit it sets the link down / host detached.
 *
 * Build (static armhf, like the other board tools): make (on the build box)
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
#include <signal.h>
#include <time.h>
#include <poll.h>
#include <getopt.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/ioctl.h>
#include <net/if.h>
#include <arpa/inet.h>
#include <linux/if_packet.h>
#include <linux/if_ether.h>
#include <linux/if_tun.h>

#include "seam.h"

static volatile uint32_t *lw;
static volatile sig_atomic_t stop;
static FILE *logf;
static double t0;
static unsigned log_bytes;      /* --log-bytes: hex of the first N bytes after the header */

static void die(const char *fmt, ...) __attribute__((noreturn, format(printf, 1, 2)));
static void die(const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	fprintf(stderr, "macg3_net: ");
	vfprintf(stderr, fmt, ap);
	fprintf(stderr, "\n");
	va_end(ap);
	exit(1);
}

static inline uint32_t rd(uint32_t off) { return lw[off / 4]; }
static inline void wr(uint32_t off, uint32_t v) { lw[off / 4] = v; }

static double now(void)
{
	struct timespec ts;
	clock_gettime(CLOCK_MONOTONIC, &ts);
	return ts.tv_sec + ts.tv_nsec * 1e-9;
}

/* the LW bridge may only be read while the MacG3 core is loaded */
static int core_ok(void)
{
	char b[32] = "";
	int fd = open("/tmp/CORENAME", O_RDONLY);
	if (fd < 0) return 0;
	ssize_t n = read(fd, b, sizeof b - 1);
	close(fd);
	if (n <= 0) return 0;
	b[n] = 0;
	b[strcspn(b, "\r\n")] = 0;
	return strcmp(b, "MacG3") == 0;
}

static void on_signal(int s) { (void)s; stop = 1; }

static int parse_mac(const char *s, uint8_t m[6])
{
	unsigned v[6];
	if (sscanf(s, "%x:%x:%x:%x:%x:%x", &v[0], &v[1], &v[2], &v[3], &v[4], &v[5]) != 6) return -1;
	for (int i = 0; i < 6; i++) { if (v[i] > 255) return -1; m[i] = (uint8_t)v[i]; }
	return 0;
}

static void set_mac(const uint8_t m[6])
{
	wr(G3NET_MAC_HI, (uint32_t)m[0] << 8 | m[1]);
	wr(G3NET_MAC_LO, (uint32_t)m[2] << 24 | (uint32_t)m[3] << 16 | (uint32_t)m[4] << 8 | m[5]);
}

/* the station address the guest driver programmed (MADD0..2), or 0 */
static int guest_madd(uint8_t m[6])
{
	uint32_t a = rd(G3NET_MADD01), b = rd(G3NET_MADD2);
	m[0] = a >> 8; m[1] = a; m[2] = a >> 24; m[3] = a >> 16; m[4] = b >> 8; m[5] = b;
	return (a | (b & 0xFFFF)) != 0;
}

static int link_carrier(const char *ifname)
{
	char p[128], c = '0';
	snprintf(p, sizeof p, "/sys/class/net/%s/carrier", ifname);
	int fd = open(p, O_RDONLY);
	if (fd < 0) return 0;
	if (read(fd, &c, 1) != 1) c = '0';
	close(fd);
	return c == '1';
}

static void logframe(const char *dir, const uint8_t *f, unsigned len)
{
	if (!logf || len < 14) return;
	fprintf(logf, "%.3f %s %4u %02x:%02x:%02x:%02x:%02x:%02x %02x:%02x:%02x:%02x:%02x:%02x %02x%02x\n",
		now() - t0, dir, len, f[0], f[1], f[2], f[3], f[4], f[5], f[6], f[7], f[8], f[9], f[10], f[11],
		f[12], f[13]);
	if (log_bytes) {
		unsigned n = len - 14 < log_bytes ? len - 14 : log_bytes;
		fprintf(logf, "   ");
		for (unsigned i = 0; i < n; i++) fprintf(logf, "%02x%s", f[14 + i], (i & 3) == 3 ? " " : "");
		fprintf(logf, "\n");
	}
}

static void status(void)
{
	uint8_t m[6];
	printf("net ID %08x CTRL %x  MAC %04x%08x\n", rd(G3NET_ID), rd(G3NET_CTRL), rd(G3NET_MAC_HI), rd(G3NET_MAC_LO));
	printf("guest RXCFG %04x TXCFG %04x  MADD %s", rd(G3NET_RXCFG), rd(G3NET_TXCFG), guest_madd(m) ? "" : "(unset) ");
	printf("%02x:%02x:%02x:%02x:%02x:%02x  hash %08x%08x  STAT/INTDIS %08x\n", m[0], m[1], m[2], m[3], m[4], m[5],
	       rd(G3NET_HASH_HI), rd(G3NET_HASH_LO), rd(G3NET_STATE));
	printf("tx put %u get %u len %u %u   rx put %u get %u\n", rd(G3NET_TX_PUT), rd(G3NET_TX_GET),
	       rd(G3NET_TXLEN(0)), rd(G3NET_TXLEN(1)), rd(G3NET_RX_PUT), rd(G3NET_RX_GET));
	printf("frames: tx %u (dropped %u)  rx %u (dropped %u)\n", rd(G3NET_TX_FRAMES), rd(G3NET_TX_DROP),
	       rd(G3NET_RX_FRAMES), rd(G3NET_RX_DROP));
}

/* ifname's MAC through any socket; 0 on failure */
static int iface_mac(int sk, const char *ifname, uint8_t m[6])
{
	struct ifreq ifr;
	memset(&ifr, 0, sizeof ifr);
	snprintf(ifr.ifr_name, sizeof ifr.ifr_name, "%s", ifname);
	if (ioctl(sk, SIOCGIFHWADDR, &ifr) < 0) return 0;
	memcpy(m, ifr.ifr_hwaddr.sa_data, 6);
	return 1;
}

/* bring ifname up if it is down (a second USB NIC usually is) */
static void iface_up(int sk, const char *ifname)
{
	struct ifreq ifr;
	memset(&ifr, 0, sizeof ifr);
	snprintf(ifr.ifr_name, sizeof ifr.ifr_name, "%s", ifname);
	if (ioctl(sk, SIOCGIFFLAGS, &ifr) < 0 || (ifr.ifr_flags & IFF_UP)) return;
	ifr.ifr_flags |= IFF_UP;
	if (ioctl(sk, SIOCSIFFLAGS, &ifr) < 0) fprintf(stderr, "macg3_net: %s up: %s\n", ifname, strerror(errno));
	else fprintf(stderr, "macg3_net: %s brought up\n", ifname);
}

/* tap mode: create ifname (non-persistent: gone when the daemon exits) with MAC tapmac, up; returns its fd */
static int open_tap(int sk, const char *ifname, const uint8_t tapmac[6])
{
	int fd = open("/dev/net/tun", O_RDWR | O_CLOEXEC);
	if (fd < 0) die("/dev/net/tun: %s", strerror(errno));
	struct ifreq ifr;
	memset(&ifr, 0, sizeof ifr);
	ifr.ifr_flags = IFF_TAP | IFF_NO_PI;
	snprintf(ifr.ifr_name, sizeof ifr.ifr_name, "%s", ifname);
	if (ioctl(fd, TUNSETIFF, &ifr) < 0) die("TUNSETIFF %s: %s", ifname, strerror(errno));
	memset(&ifr, 0, sizeof ifr);
	snprintf(ifr.ifr_name, sizeof ifr.ifr_name, "%s", ifname);
	ifr.ifr_hwaddr.sa_family = 1;   /* ARPHRD_ETHER */
	memcpy(ifr.ifr_hwaddr.sa_data, tapmac, 6);
	if (ioctl(sk, SIOCSIFHWADDR, &ifr) < 0) fprintf(stderr, "macg3_net: %s MAC: %s\n", ifname, strerror(errno));
	iface_up(sk, ifname);
	return fd;
}

static void usage(void)
{
	fprintf(stderr, "usage: macg3_net [-i IF] [-m MAC] [--set-mac | --status] [--poll-us N] [--spin-us N]\n"
			"                 [--stats SEC] [--log FILE [--log-bytes N]] [--exit-after SEC]\n");
	exit(2);
}

/* frames the packet socket dropped (receive buffer full) since the last call, which resets the kernel counter;
   these never reach the eth0 counters */
static unsigned long sock_drops(int sk, int tap)
{
	struct tpacket_stats st;
	socklen_t l = sizeof st;
	if (tap || getsockopt(sk, SOL_PACKET, PACKET_STATISTICS, &st, &l) < 0) return 0;
	return st.tp_drops;
}

int main(int argc, char **argv)
{
	enum { O_SETMAC = 256, O_STATUS, O_POLL, O_SPIN, O_STATS, O_LOG, O_EXIT, O_LOGB, O_INJ, O_INJL, O_RCVBUF };
	static const struct option lo[] = {
		{ "iface", 1, 0, 'i' }, { "mac", 1, 0, 'm' }, { "set-mac", 0, 0, O_SETMAC },
		{ "status", 0, 0, O_STATUS }, { "poll-us", 1, 0, O_POLL }, { "spin-us", 1, 0, O_SPIN },
		{ "stats", 1, 0, O_STATS }, { "log", 1, 0, O_LOG }, { "exit-after", 1, 0, O_EXIT }, { "log-bytes", 1, 0, O_LOGB }, { "inject", 1, 0, O_INJ }, { "inject-len", 1, 0, O_INJL }, { "rcvbuf", 1, 0, O_RCVBUF }, { 0, 0, 0, 0 }
	};
	const char *ifname = "eth0", *macarg = NULL, *logpath = NULL;
	int want_setmac = 0, want_status = 0, stats_s = 60, rcvbuf = 0;
	long poll_us = 10000, spin_us = 20000;
	double exit_after = 0, inject_s = 0;
	unsigned inject_len = 200, n_inj = 0;
	int c;
	while ((c = getopt_long(argc, argv, "i:m:", lo, NULL)) != -1) switch (c) {
	case 'i': ifname = optarg; break;
	case 'm': macarg = optarg; break;
	case O_SETMAC: want_setmac = 1; break;
	case O_STATUS: want_status = 1; break;
	case O_POLL: poll_us = atol(optarg); break;
	case O_SPIN: spin_us = atol(optarg); break;
	case O_STATS: stats_s = atoi(optarg); break;
	case O_LOG: logpath = optarg; break;
	case O_EXIT: exit_after = atof(optarg); break;
	case O_LOGB: log_bytes = (unsigned)atoi(optarg); break;
	case O_INJ: inject_s = atof(optarg); break;
	case O_INJL: inject_len = (unsigned)atoi(optarg); break;
	case O_RCVBUF: rcvbuf = atoi(optarg); break;
	default: usage();
	}
	if (optind != argc) usage();

	if (!core_ok()) die("/tmp/CORENAME is not MacG3: not touching the LW bridge");
	int m = open("/dev/mem", O_RDWR | O_SYNC);
	if (m < 0) die("/dev/mem: %s", strerror(errno));
	void *p = mmap(NULL, G3NET_MAP_SIZE, PROT_READ | PROT_WRITE, MAP_SHARED, m, G3SEAM_BASE);
	if (p == MAP_FAILED) die("mmap LW bridge: %s", strerror(errno));
	lw = p;
	if (rd(G3SEAM_ID) != G3SEAM_ID_VALUE) die("seam ID %08x: MacG3 core not loaded?", rd(G3SEAM_ID));
	if (rd(G3SEAM_VERSION) < G3SEAM_VERSION_NET) die("seam version %08x has no BMac window", rd(G3SEAM_VERSION));
	if (rd(G3NET_ID) != G3NET_ID_VALUE) die("BMac window ID %08x", rd(G3NET_ID));
	if (want_status) { status(); return 0; }

	/* host interface */
	int tap = !strncmp(ifname, "tap", 3);
	int sk = tap ? socket(AF_INET, SOCK_DGRAM, 0) : socket(AF_PACKET, SOCK_RAW, htons(ETH_P_ALL));
	if (sk < 0) die("socket: %s", strerror(errno));
	struct ifreq ifr;
	uint8_t hostmac[6], mac[6], e0[6] = { 0 };
	int ifindex = 0;
	if (tap) {   /* the tap device's MAC: 02:00:00 + eth0's low bytes (stable; created below) */
		iface_mac(sk, "eth0", e0);
		hostmac[0] = 0x02; hostmac[1] = 0; hostmac[2] = 0; memcpy(hostmac + 3, e0 + 3, 3);
	} else {
		memset(&ifr, 0, sizeof ifr);
		snprintf(ifr.ifr_name, sizeof ifr.ifr_name, "%s", ifname);
		if (ioctl(sk, SIOCGIFINDEX, &ifr) < 0) die("%s: %s", ifname, strerror(errno));
		ifindex = ifr.ifr_ifindex;
		if (!iface_mac(sk, ifname, hostmac)) die("%s hwaddr: %s", ifname, strerror(errno));
	}
	if (macarg) {
		if (parse_mac(macarg, mac) < 0) die("bad MAC %s", macarg);
	} else {   /* Apple's OUI (the BMac of a Power Mac G3/G4) + the host interface's last three bytes */
		mac[0] = 0x00; mac[1] = 0x05; mac[2] = 0x02;
		memcpy(mac + 3, hostmac + 3, 3);
		if (!(mac[3] | mac[4] | mac[5]) && iface_mac(sk, "eth0", e0)) memcpy(mac + 3, e0 + 3, 3);   /* no MAC: eth0's */
	}
	if (!memcmp(mac, hostmac, 6) || (mac[0] & 1)) die("guest MAC must be unicast and differ from %s's", ifname);

	if (want_setmac) {
		wr(G3NET_CTRL, 0);
		set_mac(mac);
		printf("macg3_net: guest MAC %02x:%02x:%02x:%02x:%02x:%02x\n", mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
		return 0;
	}

	int io = sk;   /* frames: the packet socket, or the tap fd */
	if (tap) {
		io = open_tap(sk, ifname, hostmac);
		goto bound;
	}
	iface_up(sk, ifname);
	struct sockaddr_ll sll;
	memset(&sll, 0, sizeof sll);
	sll.sll_family = AF_PACKET;
	sll.sll_protocol = htons(ETH_P_ALL);
	sll.sll_ifindex = ifindex;
	if (bind(sk, (struct sockaddr *)&sll, sizeof sll) < 0) die("bind %s: %s", ifname, strerror(errno));
	if (rcvbuf > 0 && setsockopt(sk, SOL_SOCKET, SO_RCVBUFFORCE, &rcvbuf, sizeof rcvbuf) < 0)   /* tests: socket drops */
		fprintf(stderr, "macg3_net: SO_RCVBUFFORCE %d: %s\n", rcvbuf, strerror(errno));
	struct packet_mreq mr;
	memset(&mr, 0, sizeof mr);
	mr.mr_ifindex = ifindex;
	mr.mr_type = PACKET_MR_UNICAST;
	mr.mr_alen = 6;
	memcpy(mr.mr_address, mac, 6);
	if (setsockopt(sk, SOL_PACKET, PACKET_ADD_MEMBERSHIP, &mr, sizeof mr) < 0) {
		fprintf(stderr, "macg3_net: unicast filter: %s; using promiscuous mode\n", strerror(errno));
		mr.mr_type = PACKET_MR_PROMISC;
		mr.mr_alen = 0;
		if (setsockopt(sk, SOL_PACKET, PACKET_ADD_MEMBERSHIP, &mr, sizeof mr) < 0)
			die("promiscuous mode: %s", strerror(errno));
	}
	memset(&mr, 0, sizeof mr);
	mr.mr_ifindex = ifindex;
	mr.mr_type = PACKET_MR_ALLMULTI;
	if (setsockopt(sk, SOL_PACKET, PACKET_ADD_MEMBERSHIP, &mr, sizeof mr) < 0)
		fprintf(stderr, "macg3_net: all-multicast: %s\n", strerror(errno));
bound:
	fcntl(io, F_SETFL, fcntl(io, F_GETFL) | O_NONBLOCK);

	if (logpath && !(logf = fopen(logpath, "w"))) die("%s: %s", logpath, strerror(errno));
	if (logf) setvbuf(logf, NULL, _IOLBF, 0);
	signal(SIGINT, on_signal);
	signal(SIGTERM, on_signal);
	signal(SIGHUP, on_signal);

	set_mac(mac);
	int carrier = link_carrier(ifname);
	wr(G3NET_CTRL, (carrier ? 1u : 0) | 2u);
	unsigned tx_get = rd(G3NET_TX_PUT) & 15;          /* frames committed before we attached: skip */
	wr(G3NET_TX_GET, tx_get);
	unsigned rx_put = rd(G3NET_RX_GET) & 15;
	wr(G3NET_RX_PUT, rx_put);
	fprintf(stderr, "macg3_net: %s (%02x:%02x:%02x:%02x:%02x:%02x, link %s) <-> guest %02x:%02x:%02x:%02x:%02x:%02x\n",
		ifname, hostmac[0], hostmac[1], hostmac[2], hostmac[3], hostmac[4], hostmac[5], carrier ? "up" : "down",
		mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);

	uint8_t buf[2048];
	uint32_t wbuf[512];
	unsigned long n_tx = 0, n_rx = 0, n_rx_full = 0, n_rx_filt = 0, n_tx_err = 0, n_sock_drop = 0;
	t0 = now();
	double t_core = t0, t_stat = t0, t_busy = 0, t_link = t0, t_inj = t0;
	int core_gone = 0;

	while (!stop) {
		double t = now();
		if (exit_after > 0 && t - t0 >= exit_after) break;
		if (t - t_core >= 0.1) {
			t_core = t;
			if (!core_ok()) { core_gone = 1; break; }
		}
		if (t - t_link >= 1.0) {
			t_link = t;
			int cr = link_carrier(ifname);
			if (cr != carrier) {
				carrier = cr;
				wr(G3NET_CTRL, (carrier ? 1u : 0) | 2u);
				fprintf(stderr, "macg3_net: %s link %s\n", ifname, carrier ? "up" : "down");
			}
		}
		int busy = 0;

		/* guest -> wire */
		unsigned tx_put = rd(G3NET_TX_PUT) & 15;
		while (tx_get != tx_put) {
			unsigned s = tx_get & 1, len = rd(G3NET_TXLEN(s)) & 0xFFF;
			if (len > 2048) len = 2048;
			for (unsigned i = 0; i < (len + 3) / 4; i++) wbuf[i] = rd(G3NET_TX_SLOT(s) + 4 * i);
			memcpy(buf, wbuf, len);
			tx_get = (tx_get + 1) & 15;
			wr(G3NET_TX_GET, tx_get);
			if (len >= 14 && len <= 1514) {
				if ((tap ? write(io, buf, len) : send(io, buf, len, 0)) < 0) n_tx_err++;
				else n_tx++;
				logframe("tx", buf, len);
			} else
				n_tx_err++;
			busy = 1;
		}

		/* test frames */
		if (inject_s > 0 && t - t_inj >= inject_s && (rd(G3NET_RXCFG) & 1)) {
			t_inj = t;
			unsigned rx_get = rd(G3NET_RX_GET) & 15, len = inject_len < 60 ? 60 : inject_len > 1514 ? 1514 : inject_len;
			if (((rx_put - rx_get) & 15) < G3NET_RX_SLOTS) {
				uint8_t gm[6];
				if (!guest_madd(gm)) memcpy(gm, mac, 6);
				memcpy(buf, gm, 6); memcpy(buf + 6, hostmac, 6); buf[12] = 0x88; buf[13] = 0xB5;
				for (unsigned i = 14; i < len; i++) buf[i] = (uint8_t)i;
				memcpy(buf + 14, "MACG3NET", 8);
				buf[22] = n_inj >> 8; buf[23] = n_inj;
				unsigned s = rx_put & 3;
				memcpy(wbuf, buf, len);
				for (unsigned i = 0; i < (len + 3) / 4; i++) wr(G3NET_RX_SLOT(s) + 4 * i, wbuf[i]);
				wr(G3NET_RXLEN(s), len);
				rx_put = (rx_put + 1) & 15;
				wr(G3NET_RX_PUT, rx_put);
				logframe("inj", buf, len);
				n_inj++;
			}
		}

		/* wire -> guest */
		for (;;) {
			struct sockaddr_ll from;
			socklen_t fl = sizeof from;
			from.sll_pkttype = 0;
			ssize_t n = tap ? read(io, buf, sizeof buf) : recvfrom(io, buf, sizeof buf, 0, (struct sockaddr *)&from, &fl);
			if (n < 0) break;
			if (from.sll_pkttype == PACKET_OUTGOING || n < 14 || n > 1514) continue;
			uint32_t rxcfg = rd(G3NET_RXCFG);
			if (!(rxcfg & 1)) { n_rx_filt++; continue; }    /* receiver off */
			uint8_t gm[6];
			if (!guest_madd(gm)) memcpy(gm, mac, 6);
			int want;
			if (rxcfg & 0x40) want = 1;                      /* promiscuous */
			else if (!memcmp(buf, gm, 6)) want = 1;
			else if (buf[0] & 1) {
				static const uint8_t bc[6] = { 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF };
				if (!memcmp(buf, bc, 6)) want = 1;
				else    /* the drivers disagree on the hash bit order: any bit set = all multicast */
					want = (rd(G3NET_HASH_LO) | rd(G3NET_HASH_HI)) != 0;
			} else
				want = 0;
			if (want && (rxcfg & 0x200) && !memcmp(buf + 6, gm, 6)) want = 0;   /* reject own */
			if (!want) { n_rx_filt++; continue; }
			unsigned rx_get = rd(G3NET_RX_GET) & 15;
			if (((rx_put - rx_get) & 15) >= G3NET_RX_SLOTS) { n_rx_full++; continue; }
			unsigned len = (unsigned)n;
			if (len < 60) { memset(buf + len, 0, 60 - len); len = 60; }
			unsigned s = rx_put & 3;
			memcpy(wbuf, buf, len);
			for (unsigned i = 0; i < (len + 3) / 4; i++) wr(G3NET_RX_SLOT(s) + 4 * i, wbuf[i]);
			wr(G3NET_RXLEN(s), len);
			rx_put = (rx_put + 1) & 15;
			wr(G3NET_RX_PUT, rx_put);
			n_rx++;
			logframe("rx", buf, len);
		}

		if (busy) t_busy = t;
		if (stats_s > 0 && t - t_stat >= stats_s) {
			t_stat = t;
			fprintf(stderr, "macg3_net: %.0f s: tx %lu (err %lu, core drop %u)  rx %lu (filtered %lu, ring full %lu, "
				"core drop %u, sock drop %lu)\n", t - t0, n_tx, n_tx_err, rd(G3NET_TX_DROP), n_rx, n_rx_filt, n_rx_full,
				rd(G3NET_RX_DROP), n_sock_drop += sock_drops(sk, tap));
		}
		long nap = (t - t_busy) * 1e6 < spin_us ? 50 : poll_us;
		struct pollfd pfd = { io, POLLIN, 0 };
		struct timespec ts = { nap / 1000000, (nap % 1000000) * 1000 };
		ppoll(&pfd, 1, &ts, NULL);
	}

	if (!core_gone && core_ok()) wr(G3NET_CTRL, 0);
	n_sock_drop += sock_drops(sk, tap);
	fprintf(stderr, "macg3_net: %s after %.0f s: tx %lu (err %lu)  rx %lu (filtered %lu, ring full %lu, sock drop %lu)\n",
		core_gone ? "core changed, stopped" : "stopped", now() - t0, n_tx, n_tx_err, n_rx, n_rx_filt, n_rx_full, n_sock_drop);
	return core_gone ? 3 : 0;
}
