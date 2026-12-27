/*
 * MacG3 — Rage Pro 3D on the HPS: the consumer daemon (docs/ragepro_3d.md §8.2).
 * sim/ragepro/hps/r3dd.cc
 *
 * Maps the firmware's 3D capture ring (r3d_capture.h, PA 0x3A100000) and the
 * card's VRAM (PA 0x3C000000) through /dev/mem, acks the firmware's epoch and
 * feeds every forwarded register write to R3DEngine, which draws the started
 * triangles into VRAM. Runs on HPS core 0 under Linux next to MiSTer main and
 * g3disk; polls while there is work, sleeps (100 us .. 2 ms) when idle.
 *
 * usage: r3dd [-s secs] [-v] [-q] [-z off:len]
 *   -s secs  exit after secs (default: run until SIGINT / SIGTERM)
 *   -v       a stats line every 5 s
 *   -q       on exit leave the ack in place (default: clear it, so the
 *            firmware stops forwarding at once instead of after its timeout)
 *   -z o:l   zero VRAM bytes [o, o + l) at start (tests; hex)
 *
 * Build (box): arm-linux-gnueabihf-g++ -std=c++14 -O3 -mcpu=cortex-a9 -mfpu=neon
 *   -mfloat-abi=hard -static -I.. -I../../../sw/g3cpu/platform/baremetal
 *   -o r3dd r3dd.cc ../ragepro_3d.cc ../ragepro_3d_draw.cc ../ragepro_3d_engine.cc
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <csignal>
#include <ctime>
#include <fcntl.h>
#include <sys/mman.h>
#include <unistd.h>
#include "ragepro_3d_engine.h"
#include "r3d_capture.h"

static volatile uint32_t *g_ring;

struct HpsEnv {
    static uint32_t ld(uint32_t w) { return g_ring[w]; }
    static void st(uint32_t w, uint32_t v) { g_ring[w] = v; }
    static void mb() { __asm__ volatile("dsb" ::: "memory"); }
};

static volatile sig_atomic_t g_stop;
static void on_sig(int) { g_stop = 1; }

static double now_s()
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec * 1e-9;
}

static void *map(int fd, off_t pa, size_t len)
{
    void *p = mmap(nullptr, len, PROT_READ | PROT_WRITE, MAP_SHARED, fd, pa);
    if (p == MAP_FAILED) { perror("mmap"); exit(1); }
    return p;
}

int main(int argc, char **argv)
{
    double secs = 0;
    bool verbose = false, keep = false;
    uint32_t zoff = 0, zlen = 0;
    int c;
    while ((c = getopt(argc, argv, "s:vqz:")) != -1) {
        switch (c) {
        case 's': secs = atof(optarg); break;
        case 'v': verbose = true; break;
        case 'q': keep = true; break;
        case 'z': {
            char *e;
            zoff = (uint32_t)strtoul(optarg, &e, 16);
            zlen = *e == ':' ? (uint32_t)strtoul(e + 1, nullptr, 16) : 0;
            break;
        }
        default: fprintf(stderr, "usage: r3dd [-s secs] [-v] [-q] [-z off:len]\n"); return 2;
        }
    }
    const uint32_t VRAM_PA = 0x3C000000u, VRAM_SZ = 6u << 20;
    int fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (fd < 0) { perror("/dev/mem"); return 1; }
    g_ring = (volatile uint32_t *)map(fd, r3dcap::RING_PA, r3dcap::RING_BYTES);
    uint8_t *vram = (uint8_t *)map(fd, VRAM_PA, VRAM_SZ);
    if (zlen && zoff < VRAM_SZ) {
        if (zlen > VRAM_SZ - zoff) zlen = VRAM_SZ - zoff;
        static uint8_t zero[65536];
        for (uint32_t o = 0; o < zlen; o += sizeof zero)
            memcpy(vram + zoff + o, zero, zlen - o < sizeof zero ? zlen - o : sizeof zero);
    }
    signal(SIGINT, on_sig);
    signal(SIGTERM, on_sig);

    static R3DEngine eng(vram, VRAM_SZ, 640);
    r3dcap::Consumer<HpsEnv, R3DEngine> cons;
    cons.init();
    printf("r3dd: ring %08x (firmware magic %s, epoch %u), VRAM %08x %u MB\n", r3dcap::RING_PA,
           HpsEnv::ld(r3dcap::W_FW_MAGIC) == r3dcap::FW_MAGIC ? "ok" : "absent",
           HpsEnv::ld(r3dcap::W_FW_EPOCH), VRAM_PA, VRAM_SZ >> 20);
    fflush(stdout);

    const double t0 = now_s();
    double tlast = t0, tbeat = t0, busy = 0;
    uint64_t entries = 0, e_last = 0, t_last = 0, p_last = 0;
    uint32_t idle = 0, heart = 0, epoch = 0;
    while (!g_stop) {
        double ta = now_s();
        uint32_t n = cons.run(eng, 4096);
        if (cons.m_epoch != epoch) {
            epoch = cons.m_epoch;
            printf("r3dd: %.1f s: acked firmware epoch %u\n", ta - t0, epoch);
            fflush(stdout);
        }
        if (n) {
            entries += n;
            idle = 0;
            busy += now_s() - ta;
        } else if (++idle > 64) {
            usleep(idle > 2000 ? 2000 : 100);	/* ~2 ms poll once idle for a while */
        }
        double t = now_s();
        if (t - tbeat > 0.1) {
            HpsEnv::st(r3dcap::W_HEART, ++heart);
            HpsEnv::st(r3dcap::W_HPS_TRIS, (uint32_t)eng.stats().tris);
            HpsEnv::st(r3dcap::W_HPS_PIX, (uint32_t)eng.stats().written);
            tbeat = t;
        }
        if (verbose && t - tlast >= 5.0) {
            const R3DStats &s = eng.stats();
            printf("r3dd: %.0f s: %llu entries (+%llu), %llu tris (+%llu), %llu px (+%llu), busy %.1f%%, fw wr %u drops %u waits %u busy-reads %u\n",
                   t - t0, (unsigned long long)entries, (unsigned long long)(entries - e_last),
                   (unsigned long long)s.tris, (unsigned long long)(s.tris - t_last),
                   (unsigned long long)s.written, (unsigned long long)(s.written - p_last),
                   100.0 * busy / (t - tlast), HpsEnv::ld(r3dcap::W_WR), HpsEnv::ld(r3dcap::W_DROPS),
                   HpsEnv::ld(r3dcap::W_WAITS), HpsEnv::ld(r3dcap::W_BUSY));
            fflush(stdout);
            e_last = entries; t_last = s.tris; p_last = s.written; tlast = t; busy = 0;
        }
        if (secs > 0 && t - t0 >= secs) break;
    }
    if (!keep) cons.quit();
    const R3DStats &s = eng.stats();
    printf("r3dd: exit after %.1f s: %llu entries, %llu tris, %llu px covered, %llu written; fw wr %u drops %u waits %u busy-reads %u\n",
           now_s() - t0, (unsigned long long)entries, (unsigned long long)s.tris, (unsigned long long)s.covered,
           (unsigned long long)s.written, HpsEnv::ld(r3dcap::W_WR), HpsEnv::ld(r3dcap::W_DROPS),
           HpsEnv::ld(r3dcap::W_WAITS), HpsEnv::ld(r3dcap::W_BUSY));
    return 0;
}
