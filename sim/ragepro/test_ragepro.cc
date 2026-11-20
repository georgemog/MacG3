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
    rp.reg_write(R_DST_HEIGHT_WIDTH, (768u << 16) | 1024u);  /* triggers engine */

    /* Grey rectangle: simulates the happy Mac screen border */
    rp.reg_write(R_DP_FRGD_CLR, 0x000000C0u);  /* light grey index */
    rp.reg_write(R_DST_X,       192u);
    rp.reg_write(R_DST_Y,       144u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (480u << 16) | 640u);

    /* Darker inner box */
    rp.reg_write(R_DP_FRGD_CLR, 0x00000080u);
    rp.reg_write(R_DST_X,       200u);
    rp.reg_write(R_DST_Y,       152u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (464u << 16) | 624u);

    /* White center area */
    rp.reg_write(R_DP_FRGD_CLR, 0x000000FFu);  /* white index */
    rp.reg_write(R_DST_X,       204u);
    rp.reg_write(R_DST_Y,       156u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (456u << 16) | 616u);

    /* Small icon region (dark) */
    rp.reg_write(R_DP_FRGD_CLR, 0x00000040u);
    rp.reg_write(R_DST_X,       496u);
    rp.reg_write(R_DST_Y,       352u);
    rp.reg_write(R_DST_HEIGHT_WIDTH, (32u << 16) | 32u);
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
