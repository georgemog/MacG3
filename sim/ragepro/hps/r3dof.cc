/*
 * MacG3 — end-to-end test of the Rage Pro 3D capture path from Open Firmware
 * (docs/ragepro_3d.md §8.2). sim/ragepro/hps/r3dof.cc
 *
 * The guest CPU (at the OF `ok` prompt) writes 3D registers with `l!`; the
 * core-1 firmware forwards them through the DDR ring; r3dd on the HPS draws.
 * This program prints the Forth to type at the prompt, and computes what the
 * HPS must have drawn (the same register stream into R3DEngine) to compare
 * with a dump of the target VRAM.
 *
 *   r3dof forth <regbase-hex>   the OF lines (regbase = BAR0 + 0x7FF800)
 *   r3dof ref <out.bin>         expected VRAM [0x400000, 0x440000)
 *   r3dof cmp <ref.bin> <dump>  compare (prints differing pixels)
 *
 * Target: VRAM offset 4 MB, 256 x 256 ARGB8888 (pitch 256), scissor 0..255,
 * Gouraud, no Z. One big triangle, then 1000 small ones (the `many` loop).
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>
#include "ragepro_3d_engine.h"

static uint32_t fbits(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }
static uint32_t xy(uint32_t x, uint32_t y) { return ((x << 2) << 16) | (y << 2); }
static const uint32_t OFF = 0x400000, LEN = 256 * 256 * 4, NMANY = 1000;
static float area(int x1, int y1, int x2, int y2, int x3, int y3)
{
    return 0.5f * (float)abs((x2 - x1) * (y3 - y1) - (x3 - x1) * (y2 - y1));
}
static const uint32_t OOA1 = fbits(1.0f / area(8, 8, 0xF0, 0x10, 0x18, 0xE8));
static const uint32_t OOA2 = fbits(1.0f / area(0, 0, 16, 4, 4, 18));

static void stream(R3DEngine &e)
{
    auto v = [&](uint32_t xyv, uint32_t argb, uint32_t b) { e.write(b + 0x10, 0); e.write(b + 0x14, argb); e.write(b + 0x18, xyv); };
    e.write(0x100, 0x08080000u);
    e.write(0x2D0, 6);
    e.write(0x2A8, 0x00FF0000u);
    e.write(0x2B4, 0x00FF0000u);
    e.write(0x14C, 0);
    e.write(0x1FC, 0);
    e.write(0x704, 0);
    v(xy(8, 8), 0xFFFF0000u, 0x640);
    v(xy(0xF0, 0x10), 0xFF00FF00u, 0x660);
    v(xy(0x18, 0xE8), 0xFF0000FFu, 0x680);
    e.write(0x700, OOA1);
    for (uint32_t i = 0; i < NMANY; i++) {
        uint32_t x = i * 7 % 0xE0, y = i * 0xD % 0xE0;
        v(xy(x, y), 0xFF000000u | i << 16, 0x640);
        v(xy(x + 0x10, y + 4), 0xFF00FF00u | i, 0x660);
        v(xy(x + 4, y + 0x12), 0xFFFFFFFFu, 0x680);
        e.write(0x700, OOA2);
    }
}

int main(int argc, char **argv)
{
    if (argc >= 3 && !strcmp(argv[1], "forth")) {
        const char *B = argv[2];
        /* OF has no translation for PCI memory: map the register page 1:1, cache-inhibited + guarded (WIMG 0101, PP 2) */
        printf("\" mmu\" \" /chosen\" find-package drop get-package-property drop decode-int nip nip constant mmuih\n");
        printf("%s 0fffff000 and dup 1000 2a \" map\" mmuih $call-method\n", B);
        printf("338 400 xor %s + l@ lbflip .\n", B);
        printf(": r! 400 xor %s + swap lbflip swap l! ;\n", B);
        printf(": v >r 0 r@ 10 + r! r@ 14 + r! r> 18 + r! ;\n");
        printf(": xy 2 lshift swap 2 lshift 10 lshift or ;\n");
        printf("8080000 100 r! 6 2d0 r! 0ff0000 2a8 r! 0ff0000 2b4 r! 0 14c r! 0 1fc r! 0 704 r!\n");
        printf("8 8 xy 0ffff0000 640 v 0f0 10 xy 0ff00ff00 660 v 18 0e8 xy 0ff0000ff 680 v 0%x 700 r!\n", OOA1);
        printf(": many 0 do i 7 * 0e0 mod i 0d * 0e0 mod 2dup xy 0ff000000 i 10 lshift or 640 v\n");   /* one definition, two lines */
        printf("2dup swap 10 + swap 4 + xy 0ff00ff00 i or 660 v swap 4 + swap 12 + xy 0ffffffff 680 v 0%x 700 r! loop ;\n", OOA2);
        printf("get-msecs %x many get-msecs swap - . 338 400 xor %s + l@ lbflip .\n", NMANY, B);
        printf("338 400 xor %s + l@ lbflip .\n", B);
        return 0;
    }
    if (argc >= 3 && !strcmp(argv[1], "ref")) {
        std::vector<uint8_t> vram(6u << 20);
        R3DEngine e(vram.data(), (uint32_t)vram.size(), 640);
        stream(e);
        FILE *f = fopen(argv[2], "wb");
        if (!f) { perror(argv[2]); return 1; }
        fwrite(vram.data() + OFF, 1, LEN, f);
        fclose(f);
        printf("ref: %llu tris, %llu px written\n", (unsigned long long)e.stats().tris, (unsigned long long)e.stats().written);
        return 0;
    }
    if (argc >= 4 && !strcmp(argv[1], "cmp")) {
        std::vector<uint8_t> a(LEN), b(LEN);
        FILE *fa = fopen(argv[2], "rb"), *fb = fopen(argv[3], "rb");
        if (!fa || !fb || fread(a.data(), 1, LEN, fa) != LEN || fread(b.data(), 1, LEN, fb) != LEN) { fprintf(stderr, "read\n"); return 1; }
        uint32_t diff = 0, nz = 0;
        for (uint32_t p = 0; p < LEN / 4; p++) {
            uint32_t ua, ub;
            memcpy(&ua, &a[p * 4], 4); memcpy(&ub, &b[p * 4], 4);
            if (ub) nz++;
            if (ua != ub && diff++ < 10) printf("(%u,%u) ref %08x got %08x\n", p % 256, p / 256, ua, ub);
        }
        printf("cmp: %u pixels differ, %u non-zero in the dump\n", diff, nz);
        return diff ? 1 : 0;
    }
    fprintf(stderr, "usage: r3dof forth <regbase> | ref <out> | cmp <ref> <dump>\n");
    return 2;
}
