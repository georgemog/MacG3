/*
 * sim/ragepro/test_ragepro.cc
 *
 * Test harness for the ATI 3D Rage Pro software model.
 *
 * Replays the register write sequence that the Mac OS ATI driver issues during
 * Power Mac G3 (Gossamer) boot, then verifies key register reads match expected
 * values and dumps the framebuffer to ragepro_fb.ppm.
 *
 * Exit code: 0 = all checks passed, 1 = one or more failures.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */

#include "ragepro.h"
#include "ragepro_3d_draw.h"
#include "ragepro_3d_engine.h"
#include "r3d_capture.h"
#include <cstdio>
#include <cstring>

static int g_pass = 0;
static int g_fail = 0;

static void check(const char *name, uint32_t got, uint32_t want)
{
    if (got == want) {
        printf("  PASS  %-40s  0x%08X\n", name, got);
        g_pass++;
    } else {
        printf("  FAIL  %-40s  got 0x%08X  want 0x%08X\n", name, got, want);
        g_fail++;
    }
}

/*
 * Minimal PCI config BAR setup: assign base addresses the ROM would write.
 * BAR0 = 0x81000000 (16 MB linear aperture)
 * BAR1 = 0x0001 (I/O, base 0x1000 — not used in test)
 * BAR2 = 0x82000000 (register MMIO)
 */
static uint32_t RagePro_bswap(uint32_t x) { return (x >> 24) | ((x >> 8) & 0xFF00u) | ((x << 8) & 0xFF0000u) | (x << 24); }

static void setup_bars(RagePro &rp)
{
    rp.pci_write(0x10, 0x81000000u, 4);  /* BAR0 */
    rp.pci_write(0x14, 0x00001001u, 4);  /* BAR1 (I/O) */
    rp.pci_write(0x18, 0x82000000u, 4);  /* BAR2 */
    rp.pci_write(0x04, 0x0007u,     2);  /* Command: mem+io+busmaster */
}

/*
 * Driver init sequence — derived from mach64 Linux driver and
 * ATI documentation (register names from mach64.h).
 *
 * Sets up 1024×768×8bpp at ~75 Hz.
 */
static void driver_init(RagePro &rp)
{
    /* Reset via GEN_TEST_CNTL */
    rp.reg_write(R_GEN_TEST_CNTL, 0x100u);  /* soft reset */
    rp.reg_write(R_GEN_TEST_CNTL, 0x100u);  /* clear reset */

    /* BUS_CNTL: enable FIFO, coherency */
    rp.reg_write(R_BUS_CNTL, 0x7F0000F7u);

    /* CRTC: 1024×768 (LE aperture, 8bpp)
     * Horizontal uses character-clock units (8 pixels each):
     *   H_DISP[23:16] = disp_chars - 1 = 1024/8 - 1 = 127
     *   H_TOTAL[7:0]  = total_chars - 1 = 1344/8 - 1 = 167
     * Vertical uses line units:
     *   V_DISP[26:16] = disp_lines - 1 = 767
     *   V_TOTAL[10:0] = total_lines - 1 = 805
     */
    rp.reg_write(R_CRTC_H_TOTAL_DISP, (127u << 16) | 167u);
    rp.reg_write(R_CRTC_V_TOTAL_DISP, (767u << 16) | 805u);
    /* Offset/pitch: pitch=16 (16×64=1024 pixels), offset=0 */
    rp.reg_write(R_CRTC_OFF_PITCH, (128u << 22) | 0u);
    /* CRTC_GEN_CNTL: 8bpp, enable */
    rp.reg_write(R_CRTC_GEN_CNTL, CRTC_PIX_WIDTH_8BPP | CRTC_EN);

    /* Scissors = full screen */
    rp.reg_write(R_SC_LEFT,   0u);
    rp.reg_write(R_SC_RIGHT,  1023u);
    rp.reg_write(R_SC_TOP,    0u);
    rp.reg_write(R_SC_BOTTOM, 767u);

    /* DST/SRC pitch/offset (same as CRTC) */
    rp.reg_write(R_DST_OFF_PITCH, (128u << 22) | 0u);
    rp.reg_write(R_SRC_OFF_PITCH, (128u << 22) | 0u);

    /* DP: 8bpp, copy mix, solid fill source */
    rp.reg_write(R_DP_PIX_WIDTH,  0x00000002u);  /* 8bpp dst+src */
    rp.reg_write(R_DP_MIX,        0x00070007u);  /* src copy */
    rp.reg_write(R_DP_WRITE_MASK, 0xFFFFFFFFu);
    rp.reg_write(R_DST_CNTL,      3u);           /* left to right, top to bottom */

    /* DAC: set up a simple greyscale palette */
    rp.reg_write(R_DAC_W_INDEX, 0u);  /* start at entry 0 */
    for (uint32_t i = 0; i < 256; i++) {
        uint32_t v = (uint8_t)i;
        /* Write R, G, B via byte writes to DAC_DATA */
        rp.reg_write(R_DAC_DATA, v);
        rp.reg_write(R_DAC_DATA, v);
        rp.reg_write(R_DAC_DATA, v);
    }
}

/*
 * Paint a 640×480 grey rectangle at (192, 144) — approximate "happy Mac" border.
 * Then paint a 32×32 dark-grey box at (496, 352) for the icon area.
 */
static void paint_screen(RagePro &rp)
{
    /* Fill entire screen black first */
    rp.reg_write(R_DP_SRC,      (DP_SRC_FRGD_CLR << 8) | DP_SRC_BKGD_CLR);
    rp.reg_write(R_DP_FRGD_CLR, 0x00000000u);  /* black */
    rp.reg_write(R_DST_X,       0u);
    rp.reg_write(R_DST_Y,       0u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (1024u << 16) | 768u);  /* W << 16 | H, triggers */

    /* Grey rectangle: simulates the happy Mac screen border */
    rp.reg_write(R_DP_FRGD_CLR, 0x000000C0u);  /* light grey index */
    rp.reg_write(R_DST_X,       192u);
    rp.reg_write(R_DST_Y,       144u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (640u << 16) | 480u);

    /* Darker inner box */
    rp.reg_write(R_DP_FRGD_CLR, 0x00000080u);
    rp.reg_write(R_DST_X,       200u);
    rp.reg_write(R_DST_Y,       152u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (624u << 16) | 464u);

    /* White center area */
    rp.reg_write(R_DP_FRGD_CLR, 0x000000FFu);  /* white index */
    rp.reg_write(R_DST_X,       204u);
    rp.reg_write(R_DST_Y,       156u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (616u << 16) | 456u);

    /* Small icon region (dark) */
    rp.reg_write(R_DP_FRGD_CLR, 0x00000040u);
    rp.reg_write(R_DST_X,       496u);
    rp.reg_write(R_DST_Y,       352u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (32u << 16) | 32u);
}


/* 2D engine checks beyond solid fills (8 bpp, pitch 1024) */
static uint8_t px(RagePro &rp, uint32_t x, uint32_t y) { return rp.vram()[y * 1024u + x]; }

static void engine_checks(RagePro &rp)
{
    printf("\n2D engine, pattern and source paths:\n");
    /* composites: DST_Y_X = Y | X << 16, DST_HEIGHT_WIDTH = H | W << 16 */
    rp.reg_write(R_DP_SRC, 0x100);  rp.reg_write(R_DP_MIX, 0x00070007);
    rp.reg_write(R_DP_FRGD_CLR, 0x11);
    rp.reg_write(R_DST_CNTL, 3);
    rp.reg_write(R_DST_Y_X, (10u << 16) | 20u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (4u << 16) | 2u);
    check("DST_Y_X unpacked (DST_X)", rp.reg_read(R_DST_X), 10u);
    check("DST_Y_X unpacked (DST_Y)", rp.reg_read(R_DST_Y), 20u);
    check("fill 4x2 at (10,20): last pixel", px(rp, 13, 21), 0x11u);
    check("fill 4x2: right of it untouched", px(rp, 14, 21), 0x00u);
    check("fill 4x2: below it untouched", px(rp, 13, 22), 0x00u);
    /* DST_WIDTH triggers with DST_HEIGHT; bit 31 only stores */
    rp.reg_write(R_DP_FRGD_CLR, 0x22);
    rp.reg_write(R_DST_HEIGHT, 1); rp.reg_write(R_DST_Y_X, (30u << 16) | 30u);
    rp.reg_write(R_DST_WIDTH, 0x80000003u);
    check("DST_WIDTH with FILL_DIS draws nothing", px(rp, 30, 30), 0x00u);
    rp.reg_write(R_DST_WIDTH, 3);
    check("DST_WIDTH trigger", px(rp, 32, 30), 0x22u);

    /* mono 8x8 pattern: checkerboard rows 0x55/0xAA, frgd 0xF0 / bkgd 0x0F,
     * screen aligned, xor background mix, scissored at x = 45 */
    rp.reg_write(R_PAT_REG0, 0xAA55AA55u); rp.reg_write(R_PAT_REG1, 0xAA55AA55u);
    rp.reg_write(R_PAT_CNTL, 1);
    rp.reg_write(R_DP_SRC, (1u << 16) | (DP_SRC_FRGD_CLR << 8) | DP_SRC_BKGD_CLR);
    rp.reg_write(R_DP_FRGD_CLR, 0xF0); rp.reg_write(R_DP_BKGD_CLR, 0x0F);
    rp.reg_write(R_DP_MIX, 0x00070005);        /* frgd copy, bkgd xor */
    rp.reg_write(R_SC_LEFT_RIGHT, (45u << 16) | 0u);
    rp.reg_write(R_DST_Y_X, (40u << 16) | 40u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (8u << 16) | 2u);
    /* row 40: 40&3 = 0 -> byte 0x55 = 01010101, x=40 -> bit 7 = 0 */
    check("mono pattern (40,40) bkgd xor 0", px(rp, 40, 40), 0x0Fu);
    check("mono pattern (41,40) frgd", px(rp, 41, 40), 0xF0u);
    check("mono pattern (40,41) frgd (row 0xAA)", px(rp, 40, 41), 0xF0u);
    check("mono pattern clipped at x=46", px(rp, 46, 40), 0x00u);
    rp.reg_write(R_SC_LEFT_RIGHT, (1023u << 16) | 0u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (8u << 16) | 2u);   /* again: xor the bkgd pixels back */
    check("mono pattern xor twice -> 0", px(rp, 40, 40), 0x00u);
    check("mono pattern frgd copy stays", px(rp, 41, 40), 0xF0u);

    /* colour 8x1 pattern: bytes 0..7 of PAT_REG0/1 by x & 7 */
    rp.reg_write(R_PAT_REG0, 0x03020100u); rp.reg_write(R_PAT_REG1, 0x07060504u);
    rp.reg_write(R_PAT_CNTL, 4);
    rp.reg_write(R_DP_SRC, DP_SRC_PAT << 8); rp.reg_write(R_DP_MIX, 0x00070007);
    rp.reg_write(R_DST_Y_X, (60u << 16) | 50u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (16u << 16) | 1u);
    check("colour 8x1 pattern x=63", px(rp, 63, 50), 7u);
    check("colour 8x1 pattern x=66", px(rp, 66, 50), 2u);

    /* source pattern: a 4x4 tile at (100,100) of values 16*y+x, tiled into
     * (200,100) starting at tile (1,2), with rotation back to (0,0) */
    for (uint32_t y = 0; y < 4; ++y) for (uint32_t x = 0; x < 4; ++x)
        rp.vram()[(100 + y) * 1024u + 100 + x] = (uint8_t)(16 * y + x);
    rp.reg_write(R_DP_SRC, DP_SRC_BLIT << 8);
    rp.reg_write(R_SRC_CNTL, 3);
    rp.reg_write(R_SRC_Y_X, (101u << 16) | 102u);
    rp.reg_write(R_SRC_HEIGHT1_WIDTH1, (3u << 16) | 2u);
    rp.reg_write(R_SRC_Y_X_START, (100u << 16) | 100u);
    rp.reg_write(R_SRC_HEIGHT2_WIDTH2, (4u << 16) | 4u);
    rp.reg_write(R_DST_Y_X, (200u << 16) | 100u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (9u << 16) | 6u);
    check("tile (200,100) = tile(1,2)", px(rp, 200, 100), 0x21u);
    check("tile (203,100) wraps to x 0", px(rp, 203, 100), 0x20u);
    check("tile (202,102) wraps to y 0", px(rp, 202, 102), 0x03u);
    check("tile (208,105) = tile(1,3)", px(rp, 208, 105), 0x31u);
    rp.reg_write(R_SRC_CNTL, 0);

    /* right-to-left, bottom-to-top blit: DST/SRC are the first pixel */
    rp.vram()[300 * 1024u + 310] = 0x5A;
    rp.reg_write(R_DST_CNTL, 0);
    rp.reg_write(R_SRC_Y_X, (310u << 16) | 300u);
    rp.reg_write(R_DST_Y_X, (320u << 16) | 302u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (11u << 16) | 3u);
    check("R-L/B-T blit: corner pixel moved", px(rp, 320, 302), 0x5Au);
    rp.reg_write(R_DST_CNTL, 3);

    /* DP_SET_GUI_ENGINE2 0xa5cb1877: copy, frgd blit, dirs, patt+rot,
     * wmask, 8 bpp (pw 2 here: 0xa54b1877), pitch 640, src = dst */
    rp.reg_write(R_DP_SET_GUI_ENGINE2, 0xa54b1877u);
    check("ENGINE2: DP_SRC", rp.reg_read(R_DP_SRC), 0x300u);
    check("ENGINE2: DP_MIX", rp.reg_read(R_DP_MIX), 0x00070007u);
    check("ENGINE2: SRC_CNTL", rp.reg_read(R_SRC_CNTL), 3u);
    check("ENGINE2: DST_CNTL", rp.reg_read(R_DST_CNTL), 3u);
    check("ENGINE2: DP_PIX_WIDTH", rp.reg_read(R_DP_PIX_WIDTH), 0x202u);
    check("ENGINE2: pitch 640", rp.reg_read(R_DST_OFF_PITCH) >> 22, 80u);
    check("ENGINE2: SRC_OFF_PITCH copy", rp.reg_read(R_SRC_OFF_PITCH), rp.reg_read(R_DST_OFF_PITCH));
    rp.reg_write(R_DP_SET_GUI_ENGINE2, 0xc5430877u);  /* pitch 1024 back, src pitch 0 */
    check("ENGINE2: pitch 1024", rp.reg_read(R_DST_OFF_PITCH) >> 22, 128u);
    check("ENGINE2: no trigger, DST_X cleared", rp.reg_read(R_DST_X), 0u);
    rp.reg_write(R_SRC_OFF_PITCH, rp.reg_read(R_DST_OFF_PITCH));

    /* mono host data: 10 pixels a row, packed then byte-aligned rows */
    rp.reg_write(R_DP_SRC, (2u << 16) | (DP_SRC_FRGD_CLR << 8) | DP_SRC_BKGD_CLR);
    rp.reg_write(R_DP_FRGD_CLR, 0x77); rp.reg_write(R_DP_BKGD_CLR, 0x44);
    rp.reg_write(R_HOST_CNTL, 0);
    rp.reg_write(R_DST_Y_X, (400u << 16) | 400u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (10u << 16) | 2u);
    rp.reg_write(R_HOST_DATA0, 0x000040C0u);   /* bytes c0 40: 1100 0000 0100 0000 */
    check("mono host packed: (400,400) frgd", px(rp, 400, 400), 0x77u);
    check("mono host packed: (402,400) bkgd", px(rp, 402, 400), 0x44u);
    check("mono host packed: bit 9 -> (409,400)", px(rp, 409, 400), 0x77u);
    check("mono host packed: row 1 from bit 10 -> bkgd", px(rp, 400, 401), 0x44u);
    rp.reg_write(R_HOST_CNTL, 1);
    rp.reg_write(R_DST_Y_X, (420u << 16) | 400u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (10u << 16) | 2u);
    rp.reg_write(R_HOST_DATA0, 0x00800080u);   /* row 0 byte 0 bit 7, row 1 byte 2 bit 7 */
    check("mono host aligned: (420,400)", px(rp, 420, 400), 0x77u);
    check("mono host aligned: (420,401)", px(rp, 420, 401), 0x77u);
    check("mono host aligned: (421,401)", px(rp, 421, 401), 0x44u);
    rp.reg_write(R_HOST_CNTL, 0);
}


/*
 * Phase 5b: 3D register block (ragepro_3d.h). One triangle written the way
 * the 8.6 ATI 3D Accelerator does it (three 8-dword vertex windows, then
 * ONE_OVER_AREA_UC), one through the duplicate windows, DONT_START_TRI, and
 * the same writes with the 3D block off (plain register storage, no record).
 */
static uint32_t fbits(float f) { uint32_t u; memcpy(&u, &f, 4); return u; }

static void write_vertex(RagePro &rp, int n, float s, float t, float w, uint32_t spec,
                         uint32_t z, uint32_t argb, int x4, int y4)
{
    uint32_t b = R3_VERTEX_1_S + 0x20u * n;
    rp.reg_write(b + 0x00, fbits(s));
    rp.reg_write(b + 0x04, fbits(t));
    rp.reg_write(b + 0x08, fbits(w));
    rp.reg_write(b + 0x0C, spec);
    rp.reg_write(b + 0x10, z);
    rp.reg_write(b + 0x14, argb);
    rp.reg_write(b + 0x18, ((uint32_t)(x4 & 0xFFFF) << 16) | (uint32_t)(y4 & 0xFFFF));
}

/* ---- software rasteriser (ragepro_3d_draw, docs/ragepro_3d.md section 8) ---- */
static Tri3D mk_tri(int32_t x0, int32_t y0, int32_t x1, int32_t y1, int32_t x2, int32_t y2,
                    uint32_t fmt, uint32_t pitch8)
{
    Tri3D t;
    memset(&t, 0, sizeof t);
    const int32_t xs[3] = { x0, x1, x2 }, ys[3] = { y0, y1, y2 };
    for (int i = 0; i < 3; i++) {
        t.v[i].x4 = xs[i]; t.v[i].y4 = ys[i];
        t.v[i].a = 0xFF; t.v[i].r = 0x80; t.v[i].g = 0x40; t.v[i].b = 0x20;
    }
    t.st.dp_pix_width = fmt;
    t.st.dst_off_pitch = pitch8 << 22;
    t.st.sc_left_right = 4095u << 16;
    t.st.sc_top_bottom = 16383u << 16;
    return t;
}

static void test_3d_draw()
{
    printf("\n3D software rasteriser:\n");
    const uint32_t W = 64, H = 64, SZ = W * H * 4;
    static uint8_t a[64 * 64 * 4], b[64 * 64 * 4];
    auto px16 = [&](const uint8_t *m, int x, int y) { return (uint32_t)m[(y * W + x) * 2] | (uint32_t)m[(y * W + x) * 2 + 1] << 8; };

    {   /* square 16x16 at (4,4) split on the diagonal: every pixel once */
        memset(a, 0, SZ); memset(b, 0, SZ);
        Tri3D t1 = mk_tri(16, 16, 80, 16, 80, 80, 4, W / 8);
        Tri3D t2 = mk_tri(16, 16, 80, 80, 16, 80, 4, W / 8);
        uint32_t n1 = r3d_draw_tri(t1, a, SZ, W), n2 = r3d_draw_tri(t2, b, SZ, W);
        uint32_t both = 0, none = 0;
        for (int y = 4; y < 20; y++)
            for (int x = 4; x < 20; x++) {
                bool ia = px16(a, x, y) != 0, ib = px16(b, x, y) != 0;
                both += ia && ib; none += !ia && !ib;
            }
        check("diag split: pixels written total", n1 + n2, 256u);
        check("diag split: overlap", both, 0u);
        check("diag split: gaps", none, 0u);
        check("diag split: nothing outside", px16(a, 20, 10) | px16(b, 3, 10) | px16(a, 10, 20), 0u);
    }
    {   /* fan of 4 around an off-grid centre: watertight, no overlap */
        static uint8_t cnt[64 * 64];
        memset(cnt, 0, sizeof cnt);
        const int32_t cx = 4 * 12 + 1, cy = 4 * 11 + 3;
        const int32_t cx4[5] = { 16, 80, 80, 16, 16 }, cy4[5] = { 16, 16, 80, 80, 16 };
        uint32_t tot = 0;
        for (int k = 0; k < 4; k++) {
            memset(a, 0, SZ);
            Tri3D t = mk_tri(cx, cy, cx4[k], cy4[k], cx4[k + 1], cy4[k + 1], 4, W / 8);
            tot += r3d_draw_tri(t, a, SZ, W);
            for (int y = 0; y < (int)H; y++)
                for (int x = 0; x < (int)W; x++) cnt[y * W + x] += px16(a, x, y) != 0;
        }
        uint32_t ones = 0, more = 0;
        for (uint32_t i = 0; i < W * H; i++) { ones += cnt[i] == 1; more += cnt[i] > 1; }
        check("fan: pixels written", tot, 256u);
        check("fan: covered once", ones, 256u);
        check("fan: overlap", more, 0u);
    }
    {   /* random triangles vs the per-pixel definition (centre 4x+2, edge functions, top-left rule) */
        uint32_t seed = 12345, bad = 0, tot = 0;
        auto rnd = [&](int m) { seed = seed * 1103515245u + 12345u; return (int)((seed >> 8) % (uint32_t)m); };
        for (int k = 0; k < 300; k++) {
            int32_t x[3], y[3];
            for (int i = 0; i < 3; i++) { x[i] = rnd(4 * 80) - 40; y[i] = rnd(4 * 80) - 40; }
            if (k % 5 == 0) { x[2] = x[1] + rnd(3) - 1; y[2] = y[1] + rnd(200); }      /* slivers */
            Tri3D t = mk_tri(x[0], y[0], x[1], y[1], x[2], y[2], 4, W / 8);
            const uint32_t sl = rnd(20), sr = 40 + rnd(24), stp = rnd(20), sb = 40 + rnd(24);
            t.st.sc_left_right = sl | sr << 16; t.st.sc_top_bottom = stp | sb << 16;
            memset(a, 0, SZ);
            tot += r3d_draw_tri(t, a, SZ, W);
            int64_t ar = (int64_t)(x[1] - x[0]) * (y[2] - y[0]) - (int64_t)(x[2] - x[0]) * (y[1] - y[0]);
            if (ar < 0) { int32_t tx = x[1], ty = y[1]; x[1] = x[2]; y[1] = y[2]; x[2] = tx; y[2] = ty; }
            for (int py = 0; py < (int)H; py++)
                for (int px = 0; px < (int)W; px++) {
                    bool in = ar != 0 && px >= (int)sl && px <= (int)sr && py >= (int)stp && py <= (int)sb;
                    for (int i = 0; i < 3 && in; i++) {
                        const int a0 = (i + 1) % 3, b0 = (i + 2) % 3;
                        const int64_t dx = x[b0] - x[a0], dy = y[b0] - y[a0];
                        const int64_t e = dx * (4 * py + 2 - y[a0]) - dy * (4 * px + 2 - x[a0]);
                        const bool tl = dy < 0 || (dy == 0 && dx > 0);
                        in = tl ? e >= 0 : e > 0;
                    }
                    if (in != (px16(a, px, py) != 0)) bad++;
                }
        }
        check("random tris: coverage = definition (300)", bad, 0u);
        check("random tris: drew something", tot > 10000u ? 1u : 0u, 1u);
    }
    {   /* Gouraud at 32 bpp: vertex pixels carry their colours, byte order B G R A */
        memset(a, 0, SZ);
        Tri3D t = mk_tri(4 * 2 + 2, 4 * 2 + 2, 4 * 40 + 2, 4 * 2 + 2, 4 * 2 + 2, 4 * 40 + 2, 6, W / 8);
        t.v[0].r = 255; t.v[0].g = 0;   t.v[0].b = 0;
        t.v[1].r = 0;   t.v[1].g = 255; t.v[1].b = 0;
        t.v[2].r = 0;   t.v[2].g = 0;   t.v[2].b = 255;
        r3d_draw_tri(t, a, SZ, W);
        auto px32 = [&](int x, int y) { const uint8_t *p = a + (y * W + x) * 4; return (uint32_t)p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; };
        check("gouraud: vertex 1 pixel ARGB", px32(2, 2), 0xFFFF0000u);
        uint32_t m = px32(21, 2);                       /* halfway along the top edge */
        uint32_t r = (m >> 16) & 0xFF, g = (m >> 8) & 0xFF;
        check("gouraud: top edge midpoint ~half red/green", (r >= 120 && r <= 136 && g >= 120 && g <= 136) ? 1u : 0u, 1u);
        /* (2,40) is vertex 3 itself (bottom corner: excluded by the fill rule); one row up */
        check("gouraud: next to vertex 3: red, green <= 8", (((px32(2, 39) >> 16) & 0xFF) <= 8 && ((px32(2, 39) >> 8) & 0xFF) <= 8) ? 1u : 0u, 1u);
        check("gouraud: next to vertex 3: blue >= 0xF0", (px32(2, 39) & 0xFF) >= 0xF0 ? 1u : 0u, 1u);
    }
    {   /* flat shade vertex 2, 565 packing */
        memset(a, 0, SZ);
        Tri3D t = mk_tri(0, 0, 4 * 30, 0, 0, 4 * 30, 4, W / 8);
        t.v[1].r = 0xF8; t.v[1].g = 0xFC; t.v[1].b = 0x08;
        t.st.setup_cntl = 2u << 3;
        r3d_draw_tri(t, a, SZ, W);
        check("flat vertex 2: 565 pixel", px16(a, 5, 5), 0xFFE1u);
        check("flat vertex 2: same far pixel", px16(a, 20, 3), 0xFFE1u);
    }
    {   /* ARGB1555 and RGB332 packing */
        memset(a, 0, SZ);
        Tri3D t = mk_tri(0, 0, 4 * 10, 0, 0, 4 * 10, 3, W / 8);
        t.st.setup_cntl = 1u << 3;
        t.v[0].a = 0x80; t.v[0].r = 0xFF; t.v[0].g = 0x00; t.v[0].b = 0x80;
        r3d_draw_tri(t, a, SZ, W);
        check("1555 pixel", px16(a, 1, 1), 0xFC10u);
        memset(a, 0, SZ);
        t.st.dp_pix_width = 2;
        t.v[0].r = 0xE0; t.v[0].g = 0x1C; t.v[0].b = 0xC0;
        r3d_draw_tri(t, a, SZ, W);
        check("332 pixel", a[1 * W + 1], 0xE3u);
    }
    {   /* Z buffer: near then far with LESS; ALWAYS; write mask */
        memset(a, 0, SZ);
        const uint32_t zoff = W * H * 2;               /* Z after the colour buffer, offset / 8 */
        auto tz = [&](uint32_t z, uint32_t fn, bool wr, uint8_t r) {
            Tri3D t = mk_tri(0, 0, 4 * 20, 0, 0, 4 * 20, 4, W / 8);
            for (int i = 0; i < 3; i++) { t.v[i].z = z << 15; t.v[i].r = r; t.v[i].g = 0; t.v[i].b = 0; }
            t.st.z_cntl = Z3_EN | (fn << 4) | (wr ? Z3_MASK_EN : 0);
            t.st.z_off_pitch = (W / 8) << 22 | (zoff / 8);
            return r3d_draw_tri(t, a, SZ, W);
        };
        for (uint32_t i = zoff; i < zoff + W * H * 2; i += 2) { a[i] = 0xFF; a[i + 1] = 0xFF; }
        check("Z LESS near: written", tz(0x1000, 1, true, 0xF8) > 0 ? 1u : 0u, 1u);
        check("Z buffer holds near Z", (uint32_t)a[zoff + 2 * (2 * W + 2)] | a[zoff + 2 * (2 * W + 2) + 1] << 8, 0x1000u);
        check("Z LESS far: nothing", tz(0x2000, 1, true, 0x08), 0u);
        check("Z LESS far: colour kept", px16(a, 2, 2), 0xF800u);
        check("Z ALWAYS no write: drawn", tz(0x3000, 7, false, 0x08) > 0 ? 1u : 0u, 1u);
        check("Z ALWAYS no write: Z kept", (uint32_t)a[zoff + 2 * (2 * W + 2)] | a[zoff + 2 * (2 * W + 2) + 1] << 8, 0x1000u);
        check("Z NEVER: nothing", tz(0x0, 0, true, 0x08), 0u);
    }
    {   /* scissor, winding, zero area, VRAM bound */
        memset(a, 0, SZ);
        Tri3D t = mk_tri(0, 0, 4 * 40, 0, 0, 4 * 40, 4, W / 8);
        t.st.sc_left_right = 5u | 9u << 16;
        t.st.sc_top_bottom = 3u | 4u << 16;
        check("scissor 5..9 x 3..4", r3d_draw_tri(t, a, SZ, W), 10u);
        check("scissor: outside untouched", px16(a, 4, 3) | px16(a, 10, 3) | px16(a, 5, 2) | px16(a, 5, 5), 0u);
        Tri3D cw = mk_tri(4, 6, 4 * 13 + 1, 4 * 31 + 3, 4 * 29, 10, 4, W / 8);
        Tri3D ccw = mk_tri(4, 6, 4 * 29, 10, 4 * 13 + 1, 4 * 31 + 3, 4, W / 8);
        memset(a, 0, SZ); memset(b, 0, SZ);
        uint32_t n1 = r3d_draw_tri(cw, a, SZ, W), n2 = r3d_draw_tri(ccw, b, SZ, W);
        check("winding: same pixel count", n1, n2);
        check("winding: same pixels", memcmp(a, b, SZ) == 0 ? 1u : 0u, 1u);
        check("zero area: nothing", r3d_draw_tri(mk_tri(0, 0, 40, 40, 80, 80, 4, W / 8), a, SZ, W), 0u);
        Tri3D big = mk_tri(0, 0, 4 * 4000, 0, 0, 4 * 4000, 4, W / 8);
        R3DStats st = {};
        uint32_t n = r3d_draw_tri(big, a, 1024, W, &st);
        /* 8 rows of 128 bytes fit; x past the pitch runs into later rows, as on the card:
         * sum over y = 0..7 of (1024 - 128 y) / 2 */
        check("VRAM bound: only in-range pixels", n, 2304u);
        check("stats: covered > written", st.covered > st.written ? 1u : 0u, 1u);
    }
}

/* ---- HPS 3D engine front end: forwarded register stream -> VRAM ---- */
static void test_3d_engine()
{
    printf("\n3D engine (register stream):\n");
    const uint32_t W = 64, SZ = 64 * 64 * 4;
    static uint8_t m[64 * 64 * 4];
    memset(m, 0, SZ);
    R3DEngine e(m, SZ, W);
    auto px16 = [&](int x, int y) { return (uint32_t)m[(y * W + x) * 2] | (uint32_t)m[(y * W + x) * 2 + 1] << 8; };
    auto vtx = [&](int n, int x4, int y4, uint32_t argb, uint32_t z16) {
        const uint32_t b = R3_VERTEX_1_S + 0x20u * n;
        e.write(b + 0x10, z16 << 15);
        e.write(b + 0x14, argb);
        e.write(b + 0x18, ((uint32_t)(x4 & 0xFFFF) << 16) | (uint32_t)(y4 & 0xFFFF));
    };
    check("forwarded: VERTEX_1_X_Y", R3DEngine::forwarded(R3_VERTEX_1_S + 0x18) ? 1u : 0u, 1u);
    check("forwarded: SC_LEFT_RIGHT", R3DEngine::forwarded(0x2A8) ? 1u : 0u, 1u);
    check("forwarded: not CRTC_GEN_CNTL", R3DEngine::forwarded(0x1C) ? 1u : 0u, 0u);
    check("forwarded: not DST_Y_X (2D trigger)", R3DEngine::forwarded(0x10C) ? 1u : 0u, 0u);
    e.write(0x100, (W / 8) << 22);                     /* DST_OFF_PITCH: offset 0, pitch 64 */
    e.write(0x2D0, 0x00040404u);                       /* DP_PIX_WIDTH 565 */
    e.write(0x2A8, 2u | 30u << 16);                    /* SC_LEFT_RIGHT alias */
    e.write(0x2B4, 0u | 40u << 16);                    /* SC_TOP_BOTTOM alias */
    check("SC_LEFT_RIGHT split: SC_RIGHT", e.reg(0x2A4), 30u);
    e.write(R3_SETUP_CNTL, 1u << 3);                   /* flat, vertex 1 */
    vtx(0, 0, 0, 0xFFF80000u, 0);
    vtx(1, 4 * 60, 0, 0xFF00FC00u, 0);
    vtx(2, 0, 4 * 60, 0xFF0000F8u, 0);
    check("no trigger yet: nothing drawn", px16(5, 5), 0u);
    check("ONE_OVER_AREA_UC draws", e.write(R3_ONE_OVER_AREA_UC, fbits(1.0f / 1800.0f)) ? 1u : 0u, 1u);
    check("engine: flat red pixel", px16(5, 5), 0xF800u);
    check("engine: scissor left kept", px16(1, 5), 0u);
    check("engine: scissor right kept", px16(31, 5), 0u);
    check("engine: over 1000 pixels written", (uint32_t)e.stats().written > 1000u ? 1u : 0u, 1u);
    /* strip: rewrite vertex 3 X_Y through its duplicate window (idx 0x1BF) and trigger again */
    e.write(R3_SETUP_CNTL, 3u << 3);                   /* flat, vertex 3 */
    e.write(0x6FC, (uint32_t)(4 * 60) << 16 | (4 * 60));
    e.write(R3_ONE_OVER_AREA_UC, fbits(-1.0f / 1800.0f));
    check("strip tri: vertex 3 colour (blue) over the first", px16(29, 10), 0x001Fu);
    check("strip tri: below the diagonal still red", px16(10, 29), 0xF800u);
    e.write(R3_SETUP_CNTL, SETUP_DONT_START_TRI);
    check("DONT_START_TRI: no draw", e.write(R3_ONE_OVER_AREA_UC, fbits(0.001f)) ? 1u : 0u, 0u);
    check("engine: triangles drawn", (uint32_t)e.stats().tris, 2u);
}

/* ---- capture path (firmware side, sw/g3cpu/platform/baremetal/r3d_capture.h) with a fake ring ---- */
namespace capt {
static uint32_t ring[r3dcap::RING_BYTES / 4];
static uint64_t ticks;
static bool cons_on;
static uint32_t batch = 1000;
struct Env {
    enum : uint64_t { TICKS_PER_MS = 10 };
    static uint32_t ld(uint32_t w) { return ring[w]; }
    static void st(uint32_t w, uint32_t v) { ring[w] = v; }
    static void mb() {}
    static uint64_t now() { return ticks; }
    static void idle();
};
static uint8_t vram[64 * 64 * 4], vref[64 * 64 * 4];
static R3DEngine eng(vram, sizeof vram, 64);
static r3dcap::Consumer<Env, R3DEngine> cons;
static r3dcap::Capture<Env> cap;
void Env::idle() { ticks++; if (cons_on) cons.run(eng, batch); }
}

static void test_3d_capture()
{
    using namespace capt;
    using namespace r3dcap;
    printf("\n3D capture path (firmware ring, fake DDR):\n");
    uint32_t bad = 0;
    for (uint32_t o = 0; o < 0x800; o += 4) {
        if (is_3d(o) != RagePro3D::is_3d_reg(o)) bad++;
        if (r3dcap::forwarded(o) != R3DEngine::forwarded(o)) bad++;
        if (needs_drain(o) && r3dcap::forwarded(o)) bad++;
    }
    check("forwarded set = R3DEngine::forwarded, 3D set = is_3d_reg", bad, 0u);

    memset(ring, 0xA5, sizeof ring);                   /* DDR after power-up: anything */
    cap.init();
    check("init: counters zeroed", ring[W_DROPS] | ring[W_WAITS] | ring[W_BUSY] | ring[W_BAR0], 0u);
    check("init: firmware magic", ring[W_FW_MAGIC], (uint32_t)FW_MAGIC);
    check("init: epoch 1", ring[W_FW_EPOCH], 1u);
    /* the guest's PCI configuration of device 0x12: BAR0 0x81000000, BAR2 0x83000000 (sized first) */
    auto cfg = [&](uint32_t reg, uint32_t val) {
        cap.cfg_write(0xFEC00000u, bswap32(0x80000000u | (0x12u << 11) | reg), 4);
        cap.cfg_write(0xFEE00000u, bswap32(val), 4);
    };
    cfg(0x10, 0xFFFFFFFFu);
    check("BAR0 being sized: unassigned", cap.m_bar0_hi, 0u);
    cfg(0x10, 0x81000000u);
    cfg(0x18, 0x83000000u);
    cap.cfg_write(0xFEC00000u, bswap32(0x80000000u | (0x10u << 11) | 0x10), 4);  /* Heathrow BAR0: ignored */
    cap.cfg_write(0xFEE00000u, bswap32(0x82000000u), 4);
    check("BAR0 snooped", cap.m_bar0_hi, 0x81u);
    check("BAR2 snooped", cap.m_bar2_pg, 0x83000u);
    uint32_t off = 0;
    check("BAR0 block 0 Z_CNTL", cap.classify(0x817FFC00u + 0x14C, off) == cap.REG && off == 0x14C ? 1u : 0u, 1u);
    check("BAR0 BE aperture block 1 VERTEX_1_S", cap.classify(0x81FFF800u + 0x240, off) == cap.REG && off == 0x640 ? 1u : 0u, 1u);
    check("BAR2 block 1 VERTEX_1_S", cap.classify(0x83000240u, off) == cap.REG && off == 0x640 ? 1u : 0u, 1u);
    check("BAR2 block 0 GUI_STAT", cap.classify(0x83000738u, off) == cap.REG && off == 0x338 ? 1u : 0u, 1u);
    check("BAR0 framebuffer", cap.classify(0x81123456u, off), (uint32_t)cap.FB);
    check("other PCI memory", cap.classify(0x82000000u, off), (uint32_t)cap.NONE);

    /* guest register write / read through BAR2 (model offset -> BAR2 offset XOR 0x400) */
    auto gw = [&](uint32_t o, uint32_t v) {
        uint32_t pa = 0x83000000u | (o ^ 0x400u);
        cap.before_write(pa);
        cap.after_write(pa, bswap32(v), 4);
    };
    R3DEngine ref(vref, sizeof vref, 64);
    auto both = [&](uint32_t o, uint32_t v) { gw(o, v); if (R3DEngine::forwarded(o)) ref.write(o, v); };
    auto vtx = [&](int n, int x4, int y4, uint32_t argb, uint32_t z16) {
        const uint32_t b = R3_VERTEX_1_S + 0x20u * n;
        both(b + 0x10, z16 << 15);
        both(b + 0x14, argb);
        both(b + 0x18, ((uint32_t)(x4 & 0xFFFF) << 16) | (uint32_t)(y4 & 0xFFFF));
    };
    memset(vram, 0, sizeof vram); memset(vref, 0, sizeof vref);
    /* 2D-only guest, no consumer: nothing in the ring, no waits */
    both(0x000, 7u << 16);                             /* CRTC_H_TOTAL_DISP: 64 wide */
    both(0x100, 0);                                    /* DST_OFF_PITCH: offset 0, pitch 0 = display width */
    both(0x2D0, 0x00040404u);                          /* DP_PIX_WIDTH 565 */
    both(0x2A8, 1u | 50u << 16);                       /* SC_LEFT_RIGHT */
    both(0x2B4, 0u | 60u << 16);
    gw(0x118, 0x00100010u);                            /* DST_HEIGHT_WIDTH: a 2D trigger */
    both(R3_Z_CNTL, 0);                                /* a 3D write with no consumer: shadow only */
    check("2D only / no consumer: ring empty", ring[W_WR], 0u);
    check("2D only / no consumer: no waits", ring[W_WAITS], 0u);
    check("no consumer: inactive", cap.m_active ? 1u : 0u, 0u);

    /* the consumer starts late: acks; the next 3D write replays the shadow */
    cons.init();
    cons_on = true;
    cons.run(eng, batch);
    check("consumer acked the epoch", ring[W_HPS_EPOCH] == 1u && ring[W_HPS_MAGIC] == HPS_MAGIC ? 1u : 0u, 1u);
    /* from here the consumer only runs while the firmware waits (Env::idle) */
    both(R3_SETUP_CNTL, 0);                            /* Gouraud */
    check("first 3D write: active", cap.m_active ? 1u : 0u, 1u);
    check("replay: 2D state + Z_CNTL + SETUP_CNTL in the ring", ring[W_WR] >= 9u ? 1u : 0u, 1u);
    vtx(0, 4 * 2, 4 * 3, 0xFFF80000u, 0);
    vtx(1, 4 * 60, 4 * 5, 0xFF00FC00u, 0);
    vtx(2, 4 * 7, 4 * 58, 0xFF0000F8u, 0);
    both(R3_ONE_OVER_AREA_UC, fbits(1.0f / 1500.0f));
    check("pending before the barrier", cap.pending() ? 1u : 0u, 1u);
    check("nothing drawn yet (consumer idle)", eng.stats().tris, 0u);
    uint32_t gs = bswap32(0x00800000u);                /* GUI_STAT idle as the card reads */
    cap.after_read(0x83000738u, 4, gs);
    check("GUI_STAT while pending: active", bswap32(gs) & 1u, 1u);
    check("GUI_STAT while pending: < 128 free", ((bswap32(gs) >> 16) & 0xFF) < 128u ? 1u : 0u, 1u);
    uint32_t fs = 0;
    cap.after_read(0x83000710u, 4, fs);
    check("FIFO_STAT while pending: top slot used", bswap32(fs), 0x8000u);
    /* a blit (2D trigger) waits for the triangle */
    cap.before_write(0x83000000u | (0x118u ^ 0x400u));
    check("2D trigger drained the ring", cap.pending() ? 1u : 0u, 0u);
    check("one triangle drawn by the consumer", (uint32_t)eng.stats().tris, 1u);
    check("VRAM = direct engine (Gouraud tri, replayed state)", memcmp(vram, vref, sizeof vram) == 0 ? 1u : 0u, 1u);
    gs = bswap32(0x00800000u);
    cap.after_read(0x83000738u, 4, gs);
    check("GUI_STAT drained: untouched", gs, bswap32(0x00800000u));
    check("barrier counted", ring[W_WAITS], 1u);

    /* 2D state change between triangles goes in just before the next 3D write; a byte write merges */
    both(0x2A8, 0u | 20u << 16);
    uint32_t pa = 0x83000000u | (0x2D0u ^ 0x400u);    /* DP_PIX_WIDTH byte 0 = 6 (8888) */
    cap.before_write(pa);
    cap.after_write(pa, 0x06u, 1);
    ref.write(0x2D0, 0x00040406u);
    uint32_t wr0 = ring[W_WR];
    check("2D state alone: not in the ring", ring[W_WR], wr0);
    vtx(2, 4 * 7, 4 * 30, 0xFFFFFFFFu, 0);
    check("3D write pushes the dirty 2D state first", ring[W_WR] - wr0 >= 4u ? 1u : 0u, 1u);
    both(R3_ONE_OVER_AREA_UC, fbits(1.0f / 1000.0f));
    cap.before_read(0x81000100u);                      /* a framebuffer read waits too */
    check("framebuffer read drained", cap.pending() ? 1u : 0u, 0u);
    check("VRAM = direct engine (8888, narrower scissor)", memcmp(vram, vref, sizeof vram) == 0 ? 1u : 0u, 1u);

    /* ring full: many triangles, the consumer only runs while the firmware waits */
    batch = 777;
    for (int k = 0; k < 8000; k++) {
        vtx(0, 4 * (k % 50), 4 * 2, 0xFF000000u | (uint32_t)k * 2654435761u >> 8, 0);
        vtx(1, 4 * 63, 4 * (k % 60), 0xFF102030u, 0);
        vtx(2, 4 * (k % 40), 4 * 63, 0xFF808080u, 0);
        both(R3_ONE_OVER_AREA_UC, fbits(1.0f / 1000.0f));
    }
    cap.drain();
    check("ring wrapped (> ENTRIES entries)", ring[W_WR] > (uint32_t)ENTRIES ? 1u : 0u, 1u);
    check("ring full: no drop", ring[W_DROPS], 0u);
    check("VRAM = direct engine after 8000 tris", memcmp(vram, vref, sizeof vram) == 0 ? 1u : 0u, 1u);

    /* a consumer that stops: dropped after TIMEOUT_MS, the guest goes on */
    cons_on = false;
    vtx(0, 0, 0, 0xFF00FF00u, 0);
    cap.drain();
    check("dead consumer: dropped", ring[W_DROPS], 1u);
    check("dead consumer: new epoch", ring[W_FW_EPOCH], 2u);
    check("dead consumer: inactive, not pending", !cap.m_active && !cap.pending() ? 1u : 0u, 1u);
    both(R3_ONE_OVER_AREA_UC, fbits(1.0f / 1000.0f));   /* lost (as on a hung card); keep ref in step below */
    /* it comes back: acks epoch 2, the next 3D write replays the whole state */
    cons_on = true;
    cons.run(eng, batch);
    memset(vram, 0, sizeof vram); memset(vref, 0, sizeof vref);
    vtx(0, 4 * 3, 4 * 3, 0xFFFF0000u, 0);
    vtx(1, 4 * 40, 4 * 9, 0xFF00FF00u, 0);
    vtx(2, 4 * 9, 4 * 50, 0xFF0000FFu, 0);
    both(R3_ONE_OVER_AREA_UC, fbits(1.0f / 1000.0f));
    cap.drain();
    check("consumer back: active again", cap.m_active ? 1u : 0u, 1u);
    check("VRAM = direct engine after the restart (replayed state)", memcmp(vram, vref, sizeof vram) == 0 ? 1u : 0u, 1u);
    cons.quit();
    vtx(0, 0, 0, 0xFF00FF00u, 0);
    cap.drain();
    check("consumer quit: dropped at once", ring[W_DROPS], 2u);
}

static void test_3d()
{
    printf("\n3D register block (Phase 5b):\n");
    {   /* off (default): stored, nothing recorded */
        RagePro rp;
        rp.init();
        rp.set_3d(false);
        write_vertex(rp, 0, 0.5f, 0.25f, 1.0f, 0, 100u << 15, 0xFF102030u, 40, 8);
        rp.reg_write(R3_ONE_OVER_AREA_UC, fbits(0.01f));
        check("3D off: VERTEX_1_ARGB stored", rp.reg_read(R3_VERTEX_1_S + 0x14), 0xFF102030u);
        check("3D off: no triangle recorded", (uint32_t)rp.engine3d().tris().size(), 0u);
    }
    RagePro rp;
    rp.init();
    rp.set_3d(true);
    rp.reg_write(R_DST_OFF_PITCH, 0x14000000u);
    rp.reg_write(R3_SCALE_3D_CNTL, 0x00000080u | S3D_DITHER_EN | (1u << 22) | S3D_BILINEAR); /* texture, modulate */
    rp.reg_write(R3_TEX_CNTL, 0x00000000u);
    rp.reg_write(R3_TEX_SIZE_PITCH, 0x00000077u);
    rp.reg_write(R3_TEX_0_OFF, 0x00100000u);
    rp.reg_write(R3_TEX_0_OFF + 4 * 7, 0x00104000u);
    rp.reg_write(R3_Z_OFF_PITCH, 0x14012C00u);
    rp.reg_write(R3_Z_CNTL, Z3_EN | (2u << 4) | Z3_MASK_EN);           /* LEQUAL, write */
    rp.reg_write(R3_ALPHA_TST_CNTL, AT3_EN | (5u << 4) | (0x80u << 16));
    rp.reg_write(R3_SETUP_CNTL, 0u);
    write_vertex(rp, 0, 0.0f, 0.0f, 1.0f, 0xFF000000u, 0x1234u << 15, 0xFFFF0000u, 4 * 10, 4 * 10);
    write_vertex(rp, 1, 1.0f, 0.0f, 1.0f, 0xFF000000u, 0x2345u << 15, 0xFF00FF00u, 4 * 100, 4 * 12);
    write_vertex(rp, 2, 0.0f, 1.0f, 0.5f, 0xFF000000u, 0x3456u << 15, 0xFF0000FFu, -4 * 3, 4 * 90 + 2);
    check("ONE_OVER_AREA_UC not yet: 0 tris", (uint32_t)rp.engine3d().tris().size(), 0u);
    rp.reg_write(R3_ONE_OVER_AREA_UC, fbits(1.0f / 4000.0f));
    const std::vector<Tri3D> &tr = rp.engine3d().tris();
    check("ONE_OVER_AREA_UC starts a triangle", (uint32_t)tr.size(), 1u);
    if (tr.size() == 1) {
        const Tri3D &t = tr[0];
        check("tri v1 x4", (uint32_t)t.v[0].x4, 40u);
        check("tri v2 y4", (uint32_t)t.v[1].y4, 48u);
        check("tri v3 x4 (negative)", (uint32_t)t.v[2].x4, (uint32_t)-12);
        check("tri v3 y4 (quarter pixel)", (uint32_t)t.v[2].y4, 362u);
        check("tri v2 z (16.15)", t.v[1].z >> 15, 0x2345u);
        check("tri v2 g", t.v[1].g, 0xFFu);
        check("tri v3 b", t.v[2].b, 0xFFu);
        check("tri v3 w", fbits(t.v[2].w), fbits(0.5f));
        check("tri v2 s", fbits(t.v[1].s), fbits(1.0f));
        check("tri 1/area", fbits(t.one_over_area), fbits(1.0f / 4000.0f));
        check("tri UC flag", t.uc ? 1u : 0u, 1u);
        check("tri SCALE_3D_CNTL fcn texture", S3D_FCN(t.st.scale_3d_cntl), 2u);
        check("tri SCALE_3D_CNTL modulate", S3D_TEX_LIGHT(t.st.scale_3d_cntl), 1u);
        check("tri Z test LEQUAL", Z3_TEST(t.st.z_cntl), 2u);
        check("tri Z_OFF_PITCH", t.st.z_off_pitch, 0x14012C00u);
        check("tri alpha ref", AT3_REF(t.st.alpha_tst_cntl), 0x80u);
        check("tri TEX_7_OFF", t.st.tex_off[7], 0x00104000u);
        check("tri DST_OFF_PITCH latched", t.st.dst_off_pitch, 0x14000000u);
    }
    /* duplicate windows (idx 0x1AB-0x1BF): V2 X_Y = idx 0x1BE, V3 Z = idx 0x1B9, V1 T = idx 0x1AC */
    rp.reg_write(0x6F8, (uint32_t)(4 * 200) << 16 | (4 * 20));
    rp.reg_write(0x6E4, 0x7777u << 15);
    rp.reg_write(0x6B0, fbits(0.75f));
    check("dup window: V2 X_Y", (uint32_t)rp.engine3d().vertex(1).x4, 800u);
    check("dup window: V3 Z", rp.engine3d().vertex(2).z >> 15, 0x7777u);
    check("dup window: V1 T", fbits(rp.engine3d().vertex(0).t), fbits(0.75f));
    /* VERTEX_1_ONE_OVER_AREA slot (idx 0x197): stored, no trigger */
    rp.reg_write(R3_VERTEX_1_S + 0x1C, fbits(0.5f));
    check("ONE_OVER_AREA slot: no trigger", (uint32_t)rp.engine3d().tris().size(), 1u);
    rp.reg_write(R3_SETUP_CNTL, SETUP_DONT_START_TRI);
    rp.reg_write(R3_ONE_OVER_AREA_UC, fbits(0.001f));
    check("DONT_START_TRI: no new triangle", (uint32_t)rp.engine3d().tris().size(), 1u);
    check("DONT_START_TRI: trigger counted", (uint32_t)rp.engine3d().triggers(), 2u);
    rp.reg_write(R3_SETUP_CNTL, SETUP_FLAT_SHADE(0) | (3u << 3));
    rp.reg_write(R3_ONE_OVER_AREA_UC, fbits(0.001f));
    check("flat shade vertex 3 latched", SETUP_FLAT_SHADE(rp.engine3d().tris().back().st.setup_cntl), 3u);
    check("3D regs still in the register file", rp.reg_read(R3_Z_CNTL), Z3_EN | (2u << 4) | Z3_MASK_EN);
}

int main(void)
{
    printf("ATI 3D Rage Pro model test harness\n");
    printf("===================================\n\n");

    RagePro rp;
    if (!rp.init()) {
        fprintf(stderr, "FATAL: init() failed\n");
        return 1;
    }

    /* ---- PCI config checks ---- */
    printf("PCI config space:\n");
    uint32_t vid_did = rp.pci_read(0x00, 4);
    check("VendorID:DeviceID", vid_did, 0x47501002u);
    check("Subsystem", rp.pci_read(0x2C, 4), RAGEPRO_PCI_SUBSYS);
    check("RevisionID (byte)", rp.pci_read(0x08, 1), RAGEPRO_PCI_REVISION);
    check("ClassCode", (rp.pci_read(0x08, 4) >> 8) & 0xFFFFFFu, 0x030000u);
    check("HeaderType", rp.pci_read(0x0E, 1), 0x00u);

    /* BAR size probing */
    rp.pci_write(0x10, 0xFFFFFFFFu, 4);
    uint32_t bar0_sz = rp.pci_read(0x10, 4);
    /* BAR0: 32-bit non-prefetchable memory */
    check("BAR0 size mask", bar0_sz, ~(RAGEPRO_BAR0_SIZE - 1u));
    rp.pci_write(0x14, 0xFFFFFFFFu, 4);
    check("BAR1 size mask (I/O)", rp.pci_read(0x14, 4), 0xFFFFFF01u);
    rp.pci_write(0x30, 0xFFFFF800u, 4);
    check("no expansion ROM", rp.pci_read(0x30, 4), 0u);
    rp.pci_write(0x10, 0x81000000u, 4);  /* restore */

    setup_bars(rp);

    /* ---- Register init checks ---- */
    printf("\nRegister file:\n");
    check("CNFG_CHIP_ID", rp.reg_read(R_CNFG_CHIP_ID), RAGEPRO_CHIP_ID);
    check("CNFG_STAT0",   rp.reg_read(R_CNFG_STAT0),   RAGEPRO_CNFG_STAT0);
    check("MEM_CNTL",     rp.reg_read(R_MEM_CNTL),     RAGEPRO_MEM_CNTL_INIT);
    check("FIFO_STAT",    rp.reg_read(R_FIFO_STAT),     RAGEPRO_FIFO_EMPTY);
    check("GUI_STAT",     rp.reg_read(R_GUI_STAT),      RAGEPRO_GUI_IDLE);

    /* ---- Driver init + display mode ---- */
    driver_init(rp);

    printf("\nDisplay mode after init:\n");
    check("disp_width",  rp.disp_width(),  1024u);
    check("disp_height", rp.disp_height(), 768u);
    check("disp_bpp",    rp.disp_bpp(),    8u);

    /* ---- 2D engine: solid fill ---- */
    printf("\n2D engine:\n");
    paint_screen(rp);

    /* Verify a pixel inside the white area */
    uint8_t *fb = rp.vram();
    uint32_t pixel_at = 160u * 1024u + 400u;  /* y=160, x=400 — inside white rect */
    check("vram[160*1024+400] == 0xFF (white)", fb[pixel_at], 0xFFu);
    uint32_t pixel_black = 10u * 1024u + 10u;
    check("vram[10*1024+10] == 0x00 (black)",  fb[pixel_black], 0x00u);

    engine_checks(rp);

    /* ---- Framebuffer dump ---- */
    printf("\nFramebuffer dump:\n");
    if (rp.dump_ppm("ragepro_fb.ppm"))
        printf("  Wrote ragepro_fb.ppm (%u×%u)\n", rp.disp_width(), rp.disp_height());
    else
        printf("  WARN  could not write ragepro_fb.ppm\n");

    /* ---- PCI bus target (CPU significance, as through Grackle) ---- */
    printf("\nBus target:\n");
    uint32_t v = 0;
    rp.bus_read(true, 0x1000 + R_CNFG_CHIP_ID, 4, v);
    check("I/O BAR1 CNFG_CHIP_ID (byte-swapped)", v, RagePro_bswap(RAGEPRO_CHIP_ID));
    rp.bus_read(false, 0x81000000u + RAGEPRO_BAR0_BLK0_OFF + R_CNFG_CHIP_ID + 1, 1, v);
    check("BAR0 block 0 CNFG_CHIP_ID byte 1", v, (RAGEPRO_CHIP_ID >> 8) & 0xFF);
    rp.bus_read(false, 0x82000000u + 0x400 + R_CNFG_CHIP_ID, 2, v);
    check("BAR2 block 0 CNFG_CHIP_ID half 0", v, 0x5047u);
    rp.bus_write(false, 0x81800000u + 0x10, 0x11223344u, 4);
    check("BE aperture = same VRAM bytes", rp.vram()[0x10] << 24 | rp.vram()[0x13], 0x11000044u);
    rp.bus_read(false, 0x81000000u + 0x10, 4, v);
    check("LE aperture reads them back", v, 0x11223344u);
    /* aperture byte order (MEM_CNTL[27:26] upper, [25:24] lower) */
    uint32_t mc = rp.reg_read(R_MEM_CNTL);
    rp.reg_write(R_MEM_CNTL, (mc & ~0x0F000000u) | 0x04000000u);     /* upper: 16 bpp swap */
    rp.bus_write(false, 0x81800000u + 0x20, 0x7C001F00u, 4);       /* two BE 15-bpp pixels */
    check("BE aperture 16 bpp swap: pixel 0 LE", rp.vram()[0x20] | rp.vram()[0x21] << 8, 0x7C00u);
    check("BE aperture 16 bpp swap: pixel 1 LE", rp.vram()[0x22] | rp.vram()[0x23] << 8, 0x1F00u);
    rp.bus_read(false, 0x81800000u + 0x22, 2, v);
    check("BE aperture 16 bpp swap: read back", v, 0x1F00u);
    rp.reg_write(R_MEM_CNTL, (mc & ~0x0F000000u) | 0x02000000u);     /* lower: 32 bpp swap */
    rp.bus_write(false, 0x81000000u + 0x24, 0x11223344u, 4);
    check("LE aperture 32 bpp swap", rp.vram()[0x24] << 24 | rp.vram()[0x27], 0x44000011u);
    rp.reg_write(R_MEM_CNTL, mc);
    /* DAC by byte lanes: W index 5, R,G,B, then read back through R index */
    rp.bus_write(true, 0x1000 + R_DAC_W_INDEX, 5, 1);
    rp.bus_write(true, 0x1000 + R_DAC_DATA, 0x3F, 1);
    rp.bus_write(true, 0x1000 + R_DAC_DATA, 0x20, 1);
    rp.bus_write(true, 0x1000 + R_DAC_DATA, 0x01, 1);
    rp.bus_write(true, 0x1000 + R_DAC_R_INDEX, 5, 1);
    uint32_t c0, c1, c2;
    rp.bus_read(true, 0x1000 + R_DAC_DATA, 1, c0);
    rp.bus_read(true, 0x1000 + R_DAC_DATA, 1, c1);
    rp.bus_read(true, 0x1000 + R_DAC_DATA, 1, c2);
    check("DAC entry 5 read back", c0 << 16 | c1 << 8 | c2, 0x3F2001u);
    /* PLL: address 7 with PLL_WR_EN, data 0xA5; read back with WR_EN clear */
    rp.bus_write(true, 0x1000 + R_CLOCK_CNTL + 1, (7 << 2) | 2, 1);
    rp.bus_write(true, 0x1000 + R_CLOCK_CNTL + 2, 0xA5, 1);
    rp.bus_write(true, 0x1000 + R_CLOCK_CNTL + 1, (7 << 2), 1);
    rp.bus_read(true, 0x1000 + R_CLOCK_CNTL + 2, 1, v);
    check("PLL reg 7", v, 0xA5u);
    /* Monitor sense (13" RGB: std 6, ext 0x2B) */
    rp.bus_read(true, 0x1000 + R_GP_IO + 1, 1, v);
    check("sense: std code 6", v, 0x30u);
    rp.bus_write(true, 0x1000 + R_GP_IO + 3, 0x20, 1);   /* drive line 2 */
    rp.bus_write(true, 0x1000 + R_GP_IO + 1, 0x00, 1);   /* low */
    rp.bus_read(true, 0x1000 + R_GP_IO + 1, 1, v);
    check("sense: line 2 low -> lines 1,0 = ext[5:4] = 10", v, 0x10u);
    rp.bus_write(true, 0x1000 + R_GP_IO + 3, 0x01, 1);   /* drive line 0 low */
    rp.bus_read(true, 0x1000 + R_GP_IO + 1, 1, v);
    check("sense: line 0 low -> lines 2,1 = ext[1:0] = 11", v, 0x30u);
    rp.bus_write(true, 0x1000 + R_GP_IO + 3, 0x00, 1);
    /* Command register gates the decode */
    rp.pci_write(0x04, 0x0000u, 2);
    check("I/O decode off -> master abort", rp.bus_read(true, 0x1000, 4, v) ? 1u : 0u, 0u);
    check("mem decode off -> master abort", rp.bus_read(false, 0x81000000u, 4, v) ? 1u : 0u, 0u);
    rp.pci_write(0x04, 0x0007u, 2);

    test_3d();
    test_3d_draw();
    test_3d_engine();
    test_3d_capture();

    /* ---- Summary ---- */
    printf("\n===================================\n");
    printf("Results: %d passed, %d failed\n", g_pass, g_fail);
    return (g_fail > 0) ? 1 : 0;
}
