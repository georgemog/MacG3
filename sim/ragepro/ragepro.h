/*
 * MacG3 — ATI 3D Rage Pro software model
 * sim/ragepro/ragepro.h
 *
 * C++ model of the ATI 3D Rage Pro (mach64 GT family) as found on the
 * Beige Power Mac G3 (Gossamer) motherboard.
 *
 * PCI identity: vendor 0x1002 (ATI), device 0x4750 (GP = 3D Rage Pro PCI),
 * ASIC revision 0x5C (UMC R3B/D/P-A4), subsystem 0x1002:0x6987. Same identity
 * as the Rage Pro in DingusPPC's Gossamer machine (the P5a trace reference).
 *
 * Everything on the PCI side is byte addressed, little-endian lanes:
 * register byte k of a dword is PCI byte address (base + k); the CPU-side
 * byte order is the bridge's business (see bus_read/bus_write).
 *
 * BAR0, 16 MB memory (linear aperture):
 *   [0x000000, 0x7FF7FF]  framebuffer, little-endian aperture
 *   [0x7FF800, 0x7FFBFF]  register block 1 (MM offsets 0x400-0x7FF)
 *   [0x7FFC00, 0x7FFFFF]  register block 0 (MM offsets 0x000-0x3FF)
 *   [0x800000, 0xFFFFFF]  framebuffer, big-endian aperture (same bytes;
 *                         MEM_CNTL[27:26] / [25:24] = 1 or 2 swap the bytes
 *                         of 16 / 32 bpp pixels in the upper / lower
 *                         aperture: the Mac driver sets the upper to 1 at
 *                         thousands of colours)
 * BAR1, 256 bytes I/O: register bytes 0x00-0xFF (block 0 start).
 * BAR2, 4 KB memory: wraps at 2 KB; [0x400, 0x7FF] block 0, [0, 0x3FF] block 1.
 * No expansion ROM (onboard chip: the Beige ROM carries the driver).
 *
 * 3D engine (Phase 5b): register block only (ragepro_3d.h), off by default:
 * set_3d(true) or MACG3_RAGEPRO_3D=1 decodes the 3D registers and records
 * triangle triggers; nothing is drawn. Off = the 2D card as before.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#pragma once

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>

#include "ragepro_3d.h"

/* ---- PCI identity ---- */
#define RAGEPRO_PCI_VENDOR      0x1002u         /* ATI Technologies */
#define RAGEPRO_PCI_DEVICE      0x4750u         /* GP: 3D Rage Pro, PCI */
#define RAGEPRO_PCI_SUBSYS      0x69871002u     /* subsystem id : vendor */
#define RAGEPRO_PCI_REVISION    0x5Cu           /* UMC R3B/D/P-A4 */
#define RAGEPRO_PCI_CLASS       0x030000u       /* VGA-compatible controller */
/* PCI device number on Gossamer bus 0 (CONFIG_ADDR 0x80009000) */
#define RAGEPRO_PCI_DEV         0x12u

/* ---- Memory sizes ---- */
#define RAGEPRO_VRAM_SIZE       (2u * 1024u * 1024u)    /* Beige stock; 4/6 MB with the DIMM */
#define RAGEPRO_VRAM_MAX        (6u * 1024u * 1024u)
#define RAGEPRO_BAR0_SIZE       (16u * 1024u * 1024u)   /* LE+BE aperture */
#define RAGEPRO_BAR0_HALF       (8u  * 1024u * 1024u)   /* each aperture half */
#define RAGEPRO_BAR0_REG_OFF    0x7FF800u               /* register blocks 1, 0 */
#define RAGEPRO_BAR0_BLK0_OFF   0x7FFC00u
#define RAGEPRO_BAR1_SIZE       256u                     /* I/O, 256 bytes */
#define RAGEPRO_BAR2_SIZE       (4u * 1024u)            /* register MMIO */

/* ---- Register file ---- */
/* 2 KB = 512 dwords, covering byte offsets 0x000-0x7FC.             */
/* Indexed as reg[(byte_offset >> 2)] = reg[dword_index].            */
#define RAGEPRO_REG_DWORDS      512u
#define RAGEPRO_REG_SIZE        (RAGEPRO_REG_DWORDS * 4u)  /* 2 KB */

/* ---- Register byte offsets (from mach64.h / ATI Rage Pro docs) ---- */
/* Accelerator CRTC */
#define R_CRTC_H_TOTAL_DISP     0x0000
#define R_CRTC_H_SYNC_STRT_WID  0x0004
#define R_CRTC_V_TOTAL_DISP     0x0008
#define R_CRTC_V_SYNC_STRT_WID  0x000C
#define R_CRTC_VLINE_CRNT       0x0010
#define R_CRTC_OFF_PITCH        0x0014
#define R_CRTC_INT_CNTL         0x0018
#define R_CRTC_GEN_CNTL         0x001C
/* Scratch / clock */
#define R_DSP_CONFIG            0x0020
#define R_DSP_ON_OFF            0x0024
#define R_OVR_CLR               0x0040
#define R_GP_IO                 0x0078  /* monitor sense lines on bits 8/12/13 */
#define R_SCRATCH_REG0          0x0080
#define R_SCRATCH_REG1          0x0084
#define R_SCRATCH_REG2          0x0088
#define R_SCRATCH_REG3          0x008C
#define R_CLOCK_CNTL            0x0090  /* PLL indirect: addr at byte+1, data at byte+2 */
/* Config */
#define R_BUS_CNTL              0x00A0
#define R_MEM_CNTL              0x00B0
#define R_EXT_MEM_CNTL          0x00AC
/* DAC */
#define R_DAC_REGS              0x00C0  /* 4 bytes: W_INDEX, DATA, MASK, R_INDEX */
#define R_DAC_W_INDEX           0x00C0
#define R_DAC_DATA              0x00C1
#define R_DAC_MASK              0x00C2
#define R_DAC_R_INDEX           0x00C3
#define R_DAC_CNTL              0x00C4
/* Test/debug */
#define R_GEN_TEST_CNTL         0x00D0
#define R_CNFG_CNTL             0x00DC
#define R_CNFG_CHIP_ID          0x00E0
#define R_CNFG_STAT0            0x00E4
/* 2D engine — destination */
#define R_DST_OFF_PITCH         0x0100
#define R_DST_X                 0x0104
#define R_DST_Y                 0x0108
#define R_DST_Y_X               0x010C
#define R_DST_WIDTH             0x0110
#define R_DST_HEIGHT            0x0114
#define R_DST_HEIGHT_WIDTH      0x0118  /* write triggers engine */
#define R_DST_X_WIDTH           0x011C  /* write triggers engine */
#define R_DST_BRES_LNTH         0x0120
#define R_DST_BRES_ERR          0x0124
#define R_DST_BRES_INC          0x0128
#define R_DST_BRES_DEC          0x012C
#define R_DST_CNTL              0x0130
/* 2D engine — source */
#define R_SRC_OFF_PITCH         0x0180
#define R_SRC_X                 0x0184
#define R_SRC_Y                 0x0188
#define R_SRC_Y_X               0x018C
#define R_SRC_WIDTH1            0x0190
#define R_SRC_HEIGHT1           0x0194
#define R_SRC_HEIGHT1_WIDTH1    0x0198
#define R_SRC_X_START           0x019C
#define R_SRC_Y_START           0x01A0
#define R_SRC_Y_X_START         0x01A4
#define R_SRC_WIDTH2            0x01A8
#define R_SRC_HEIGHT2           0x01AC
#define R_SRC_HEIGHT2_WIDTH2    0x01B0
#define R_SRC_CNTL              0x01B4
/* Host data */
#define R_HOST_DATA0            0x0200
#define R_HOST_DATAF            0x023C
#define R_HOST_CNTL             0x0240
/* Pattern */
#define R_PAT_REG0              0x0280
#define R_PAT_REG1              0x0284
#define R_PAT_CNTL              0x0288
/* Scissors */
#define R_SC_LEFT               0x02A0
#define R_SC_RIGHT              0x02A4
#define R_SC_LEFT_RIGHT         0x02A8
#define R_SC_TOP                0x02AC
#define R_SC_BOTTOM             0x02B0
#define R_SC_TOP_BOTTOM         0x02B4
/* Data path */
#define R_DP_BKGD_CLR           0x02C0
#define R_DP_FRGD_CLR           0x02C4
#define R_DP_WRITE_MASK         0x02C8
#define R_DP_PIX_WIDTH          0x02D0
#define R_DP_MIX                0x02D4
#define R_DP_SRC                0x02D8
#define R_DP_FRGD_CLR_MIX       0x02DC
#define R_DP_FRGD_BKGD_CLR     0x02E0
#define R_DST_X_Y               0x02E8  /* write triggers engine */
#define R_DST_WIDTH_HEIGHT      0x02EC  /* write triggers engine */
#define R_USR_DST_PITCH         0x02F0
#define R_DP_SET_GUI_ENGINE2    0x02F8
#define R_DP_SET_GUI_ENGINE     0x02FC  /* write triggers engine */
/* Color compare */
#define R_CLR_CMP_CLR           0x0300
#define R_CLR_CMP_MASK          0x0304
#define R_CLR_CMP_CNTL          0x0308
/* FIFO / status */
#define R_FIFO_STAT             0x0310
#define R_GUI_TRAJ_CNTL         0x0330
#define R_GUI_STAT              0x0338
/* Hardware cursor */
#define R_CUR_CLR0              0x0060
#define R_CUR_CLR1              0x0064
#define R_CUR_OFFSET            0x0068
#define R_CUR_HORZ_VERT_POSN    0x006C
#define R_CUR_HORZ_VERT_OFF     0x0070

/* ---- GEN_TEST_CNTL / CRTC_GEN_CNTL / CRTC_INT_CNTL bits ---- */
#define GEN_CUR_EN              0x00000080u
#define CRTC_DISPLAY_DIS        0x00000040u
#define CRTC_VBLANK_INT_EN      0x00000002u
#define CRTC_VBLANK_INT         0x00000004u
#define CRTC_VLINE_INT_EN       0x00000008u
#define CRTC_VLINE_INT          0x00000010u

/* ---- CRTC_GEN_CNTL bits ---- */
#define CRTC_PIX_WIDTH_MASK     0x00000700u
#define CRTC_PIX_WIDTH_8BPP     0x00000200u
#define CRTC_PIX_WIDTH_15BPP    0x00000300u
#define CRTC_PIX_WIDTH_16BPP    0x00000400u
#define CRTC_PIX_WIDTH_24BPP    0x00000500u
#define CRTC_PIX_WIDTH_32BPP    0x00000600u
#define CRTC_EN                 0x02000000u

/* ---- CNFG_CHIP_ID value ---- */
#define RAGEPRO_CHIP_ID         ((uint32_t)(RAGEPRO_PCI_REVISION) << 24 | \
                                 (uint32_t)(RAGEPRO_PCI_DEVICE))

/* ---- CNFG_STAT0: memory type for GT/Rage Pro class (CFG_MEM_TYPE_xT) ---- */
/* SGRAM = 5 per mach64.h memory type table */
#define RAGEPRO_CNFG_STAT0      0x00000005u     /* SGRAM, PCI bus */

/* ---- MEM_CNTL: 6 MB memory size ---- */
#define RAGEPRO_MEM_CNTL_INIT   0x00000000u     /* the ROM programs MEM_SIZE */

/* ---- DP_SRC source selectors (bits[10:8] = frgd, bits[2:0] = bkgd) ---- */
#define DP_SRC_BKGD_CLR         0u
#define DP_SRC_FRGD_CLR         1u
#define DP_SRC_HOST             2u
#define DP_SRC_BLIT             3u
#define DP_SRC_PAT              4u
#define DP_FRGD_SRC(v)          (((v) >> 8) & 0x7u)
#define DP_BKGD_SRC(v)          ((v) & 0x7u)
#define DP_MONO_SRC(v)          (((v) >> 16) & 0x3u)   /* 0 '1', 1 pattern, 2 host, 3 blit */

/* ---- FIFO_STAT / GUI_STAT ---- */
#define RAGEPRO_FIFO_EMPTY      0x00000000u     /* FIFO_STAT: one bit per used slot */
#define RAGEPRO_FIFO_ENTRIES    128u            /* GUI_STAT[22:16] = free entries */
#define RAGEPRO_GUI_IDLE        (RAGEPRO_FIFO_ENTRIES << 16)

#define PCI_CFG_SIZE            256u


class RagePro {
public:
    RagePro();
    ~RagePro();

    /* One-time init. If vram_buf is NULL, allocate internally. */
    bool init(uint8_t *vram_buf = nullptr, uint32_t vram_sz = RAGEPRO_VRAM_SIZE);

    /* ---- PCI config space (little-endian value of `size` bytes at reg) ---- */
    uint32_t pci_read(uint8_t reg, int size) const;
    void     pci_write(uint8_t reg, uint32_t data, int size);

    /* ---- PCI bus target ----
     * One access of `size` (1/2/4) bytes at PCI address `addr` in memory
     * or I/O space. The value is in CPU (big-endian) significance: the byte
     * at addr+0 is the most significant, which is how a big-endian host
     * bridge such as Grackle presents PCI byte lanes. Returns false if no
     * BAR claims the address (master abort). */
    bool bus_read(bool io, uint32_t addr, int size, uint32_t &val);
    /* register byte offset (0-0x7FF) a cycle would hit; false if none */
    bool reg_offset(bool io, uint32_t addr, uint32_t &off) const;
    bool bus_write(bool io, uint32_t addr, uint32_t val, int size);

    /* Time base for CRTC line counter / VBLANK, in nanoseconds. */
    void set_time_ns(uint64_t ns) { m_time_ns = ns; }

    /* Latch CRTC_INT_CNTL VBLANK_INT when a vertical blank started since the
     * last call (time base above); returns the interrupt line. */
    bool poll_irq();

    /* Apple monitor sense: standard 3-bit code and 6-bit extended code
     * (default 6 / 0x2B: Apple 13" RGB / Hi-Res 12-14", 640x480). */
    void set_monitor(uint8_t std_code, uint8_t ext_code) { m_sense_std = std_code; m_sense_ext = ext_code; }

    /* Register access with byte enables (bit k = byte k), LE dword. */
    uint32_t reg_read_be(uint32_t off, uint32_t be);
    void     reg_write_be(uint32_t off, uint32_t val, uint32_t be);

    /* ---- MMIO access ---- */
    /* offset = byte offset from the base of BAR0 (LE aperture if !be) or BAR2.
     * be=true: PPC big-endian byte order (BE aperture / BAR2 / normal PPC access).
     * be=false: little-endian byte order (LE aperture — host data blits etc.). */
    uint32_t mmio_read(uint32_t offset, int size, bool be = true);
    void     mmio_write(uint32_t offset, uint32_t data, int size, bool be = true);

    /* Direct register access by byte offset (host byte order). An
     * unaligned offset is a one-byte access to that byte. */
    uint32_t reg_read(uint32_t off) const;
    void     reg_write(uint32_t off, uint32_t val);

    /* ---- VRAM ---- */
    uint8_t  *vram()      const { return m_vram; }
    uint32_t  vram_size() const { return m_vram_sz; }

    /* Framebuffer dump */
    bool dump_ppm(const char *path) const;
    bool dump_raw(const char *path) const;
    bool crtc_enabled() const;
    bool engine_waiting() const { return m_eng.hd_active; }   /* host-data operation open */

    /* Phase 5b 3D register block (decode + triangle record, no drawing). */
    void set_3d(bool on) { m_3d_on = on; }
    bool has_3d() const { return m_3d_on; }
    const RagePro3D &engine3d() const { return m_3d; }
    RagePro3D &engine3d() { return m_3d; }

    /* Current display parameters (decoded from CRTC registers) */
    uint32_t disp_width()  const;
    uint32_t disp_height() const;
    uint32_t disp_bpp()    const;

    /* BAR base addresses (set by ROM via PCI config writes) */
    uint32_t bar0_base() const;
    uint32_t bar1_base() const;
    uint32_t bar2_base() const;

private:
    uint8_t  m_pci_cfg[PCI_CFG_SIZE];
    uint32_t m_reg[RAGEPRO_REG_DWORDS];

    uint8_t  m_pll[64];

    uint8_t  m_dac_rgb[256][3];
    uint8_t  m_dac_w_idx;
    uint8_t  m_dac_r_idx;
    uint8_t  m_dac_w_comp;
    uint8_t  m_dac_r_comp;
    uint8_t  m_dac_mask;

    uint8_t  m_sense_std, m_sense_ext;
    uint64_t m_time_ns;

    uint32_t gpio_pins() const;
    uint32_t crtc_vline() const;
    bool     in_vblank() const;
    uint64_t vblank_count() const;
    uint64_t m_vb_seen;
    uint32_t pci_bar_base(int n) const;

    RagePro3D m_3d;
    bool      m_3d_on = false;

    uint8_t  *m_vram;
    uint32_t  m_vram_sz;
    bool      m_vram_owned;

    /* 2D engine: the parameters of one operation, latched at its trigger */
    struct Engine2D {
        bool     hd_active;
        std::vector<uint32_t> hd_buf;
        int      hd_count, hd_needed;
        uint32_t bpb;                       /* bytes per pixel (1..4) */
        int32_t  dst_x, dst_y, dst_w, dst_h;
        bool     x_inc, y_inc;              /* DST_CNTL: left to right, top to bottom */
        int32_t  src_x, src_y, src_xs, src_ys;
        uint32_t src_w1, src_h1, src_w2, src_h2;
        bool     src_patt, src_rot, src_lin;
        uint32_t fsel, bsel, msel;          /* DP_SRC */
        uint32_t mix_f, mix_b;
        uint32_t frgd, bkgd, wmask;
        uint32_t pat0, pat1, pat_cntl;
        bool     msb_first;                 /* DP_BYTE_PIX_ORDER = 0 */
        uint32_t host_mode;                 /* 0 none, 1 mono, 2 colour */
        bool     host_align, host_be;
        uint32_t sc_left, sc_right, sc_top, sc_bottom;
        uint32_t dst_pitch, dst_offset;     /* pitch in pixels, offset in bytes */
        uint32_t src_pitch, src_offset;
    } m_eng;

    void pci_init();
    void reg_init();
    void engine_init();

    void on_reg_write(uint32_t off, uint32_t val);
    void engine_trigger(uint32_t w, uint32_t h);
    void engine_run();
    void engine_do_hostdata_word(uint32_t word);
    void engine_flush_hostdata();
    void set_gui_engine2(uint32_t v);
    uint32_t engine_bpb() const;

    bool     clip_ok(int32_t x, int32_t y) const;
    static uint32_t apply_rop(uint32_t mix, uint32_t src, uint32_t dst);

    static uint32_t bswap32(uint32_t v) {
        return ((v & 0xFF) << 24) | (((v >> 8) & 0xFF) << 16) |
               (((v >> 16) & 0xFF) << 8) | (v >> 24);
    }
};
