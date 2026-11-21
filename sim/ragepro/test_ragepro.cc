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

    /* ---- Summary ---- */
    printf("\n===================================\n");
    printf("Results: %d passed, %d failed\n", g_pass, g_fail);
    return (g_fail > 0) ? 1 : 0;
}
