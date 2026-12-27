/*
 * r3dbench.cc -- HPS (ARM) benchmark of the Rage Pro software rasteriser
 * (sim/ragepro/ragepro_3d_draw.cc), docs/ragepro_3d.md section 8.
 *
 *   r3dbench MODE FMT ZB SIZE N [OFF [PITCH]]
 *     MODE  mem  : a malloc'd (cached) 6 MB buffer
 *           vram : /dev/mem at VRAM_PA (0x3C000000, the DDR behind the card's VRAM; MacG3 core
 *                  loaded, no guest running), O_SYNC (uncached, as Linux maps non-RAM)
 *           demo : like vram, draws a fixed Gouraud scene at OFF for a screenshot
 *     FMT   4 = RGB565, 6 = ARGB8888
 *     ZB    0 = no Z, 1 = 16-bit Z read + write (bench: test ALWAYS; demo: LESS)
 *     SIZE  triangle leg in pixels (right triangles, area SIZE^2/2)
 *     N     triangles
 *     OFF   destination byte offset in VRAM (default 4 MB, off-screen at 640x480..1152x870)
 *     PITCH destination pitch in pixels, a multiple of 8 (default 256; the screen's for an on-screen demo)
 *
 * Prints triangles/s and Mpixel/s (pixels written).
 *
 * Build (Linaro 6.5): arm-linux-gnueabihf-g++ -O3 -mcpu=cortex-a9 -mfpu=neon -mfloat-abi=hard
 *   -static -I.. -o r3dbench r3dbench.cc ../ragepro_3d_draw.cc
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#include "ragepro_3d_draw.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

static const uint32_t VRAM_PA = 0x3C000000u, VRAM_SZ = 6u * 1024u * 1024u;

static double now()
{
    timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return ts.tv_sec + ts.tv_nsec * 1e-9;
}

int main(int argc, char **argv)
{
    if (argc < 6) { fprintf(stderr, "usage: r3dbench mem|vram|demo FMT ZB SIZE N [OFF [PITCH]]\n"); return 2; }
    const char *mode = argv[1];
    const uint32_t fmt = atoi(argv[2]), zb = atoi(argv[3]), size = atoi(argv[4]), n = atoi(argv[5]);
    const uint32_t off = argc > 6 ? strtoul(argv[6], 0, 0) : 4u * 1024u * 1024u;
    uint8_t *vram;
    if (!strcmp(mode, "mem")) {
        vram = (uint8_t *)malloc(VRAM_SZ);
        memset(vram, 0, VRAM_SZ);
    } else {
        int fd = open("/dev/mem", O_RDWR | O_SYNC);
        if (fd < 0) { perror("/dev/mem"); return 1; }
        vram = (uint8_t *)mmap(0, VRAM_SZ, PROT_READ | PROT_WRITE, MAP_SHARED, fd, VRAM_PA);
        if (vram == MAP_FAILED) { perror("mmap"); return 1; }
    }
    const uint32_t W = argc > 7 ? strtoul(argv[7], 0, 0) : 256, pitch8 = W / 8;
    /* 256-line target, Z buffer (pitch W) 4 MB + 1 MB into VRAM, clear of the screen */
    const uint32_t zoff = 5u * 1024u * 1024u;

    Tri3D t;
    memset(&t, 0, sizeof t);
    t.st.dp_pix_width = fmt;
    t.st.dst_off_pitch = pitch8 << 22 | (off / 8);
    t.st.sc_left_right = 255u << 16;
    t.st.sc_top_bottom = 255u << 16;
    if (zb) {
        /* demo: LESS; bench: ALWAYS (same Z read + write traffic, every pixel written) */
        t.st.z_cntl = Z3_EN | ((strcmp(mode, "demo") ? 7u : 1u) << 4) | Z3_MASK_EN;
        t.st.z_off_pitch = pitch8 << 22 | (zoff / 8);
    }

    if (!strcmp(mode, "demo")) {
        /* a Gouraud quad and two interpenetrating Z-tested triangles in a 256x256 box */
        if (zb) memset(vram + zoff, 0xFF, W * 256 * 2);
        struct { int x[3], y[3]; uint32_t c[3]; uint32_t z; } s[4] = {
            { { 0, 255, 255 }, { 0, 0, 255 }, { 0xFF202040, 0xFF2040A0, 0xFF60A0E0 }, 0xF000 },
            { { 0, 255, 0 },   { 0, 255, 255 }, { 0xFF202040, 0xFF60A0E0, 0xFF101020 }, 0xF000 },
            { { 30, 220, 60 }, { 40, 90, 230 }, { 0xFFFF0000, 0xFFFFFF00, 0xFF00FF00 }, 0x4000 },
            { { 200, 40, 230 }, { 30, 140, 220 }, { 0xFF0000FF, 0xFFFF00FF, 0xFF00FFFF }, 0x3000 },
        };
        R3DStats st = {};
        for (int k = 0; k < 4; k++) {
            for (int i = 0; i < 3; i++) {
                t.v[i].x4 = 4 * s[k].x[i] + 2; t.v[i].y4 = 4 * s[k].y[i] + 2;
                t.v[i].a = s[k].c[i] >> 24; t.v[i].r = s[k].c[i] >> 16; t.v[i].g = s[k].c[i] >> 8; t.v[i].b = s[k].c[i];
                /* triangle 3 tilts in Z so it cuts through triangle 4 */
                t.v[i].z = (k == 2 ? s[k].z + i * 0x2000 : s[k].z) << 15;
            }
            r3d_draw_tri(t, vram, VRAM_SZ, W, &st);
        }
        printf("demo: %llu pixels written at offset 0x%x, pitch %u, fmt %u\n",
               (unsigned long long)st.written, off, W, fmt);
        return 0;
    }

    if (zb) memset(vram + zoff, 0xFF, W * 256 * 2);
    R3DStats st = {};
    uint32_t seed = 1;
    const double t0 = now();
    for (uint32_t k = 0; k < n; k++) {
        seed = seed * 1103515245u + 12345u;
        const int bx = (seed >> 8) % (256 - size), by = (seed >> 20) % (256 - size);
        const int32_t xs[3] = { bx, (int)(bx + size), bx }, ys[3] = { by, by, (int)(by + size) };
        for (int i = 0; i < 3; i++) {
            t.v[i].x4 = 4 * xs[i] + 1; t.v[i].y4 = 4 * ys[i] + 3;
            t.v[i].a = 0xFF; t.v[i].r = (uint8_t)(seed >> (i * 3)); t.v[i].g = (uint8_t)(k + i * 80); t.v[i].b = (uint8_t)(i * 120);
            t.v[i].z = ((0xFFFFu - (k & 0x7FFF) - i * 3) & 0xFFFF) << 15;      /* each new triangle nearer */
        }
        r3d_draw_tri(t, vram, VRAM_SZ, W, &st);
    }
    const double dt = now() - t0;
    printf("%s fmt %u Z %u size %u: %u tris in %.3f s = %.0f tris/s, %.2f Mpix/s written (%.2f covered), %.1f px/tri\n",
           mode, fmt, zb, size, n, dt, n / dt, st.written / dt / 1e6, st.covered / dt / 1e6,
           (double)st.written / n);
    return 0;
}
