/*
 * MacG3 — ATI 3D Rage Pro software model
 * sim/ragepro/ragepro.cc
 *
 * Register model: PCI config space, register file, DAC, PLL, CRTC.
 * See ragepro.h for chip identity and memory map notes.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */

#include "ragepro.h"
#include <cstdlib>
#include <cstring>
#include <cstdio>

/* ---- PCI config byte offsets ---- */
#define PCI_VENDOR_ID       0x00
#define PCI_DEVICE_ID       0x02
#define PCI_COMMAND         0x04
#define PCI_STATUS          0x06
#define PCI_REVISION_ID     0x08
#define PCI_CLASS_CODE      0x09  /* 3 bytes */
#define PCI_CACHE_LINE_SIZE 0x0C
#define PCI_LATENCY_TIMER   0x0D
#define PCI_HEADER_TYPE     0x0E
#define PCI_BAR0            0x10
#define PCI_BAR1            0x14
#define PCI_BAR2            0x18
#define PCI_BAR3            0x1C
#define PCI_BAR4            0x20
#define PCI_BAR5            0x24
#define PCI_SUBSYS_VENDOR   0x2C
#define PCI_SUBSYS_ID       0x2E
#define PCI_ROM_BASE        0x30
#define PCI_IRQ_LINE        0x3C
#define PCI_IRQ_PIN         0x3D
#define PCI_MIN_GNT         0x3E
#define PCI_MAX_LAT         0x3F

/* BAR size masks written by firmware size-probing (-1 → size mask) */
#define BAR0_SIZE_MASK      (~(RAGEPRO_BAR0_SIZE - 1u) | 0x8u)  /* MEM, 16 MB, non-prefetchable */
#define BAR1_SIZE_MASK      (~(RAGEPRO_BAR1_SIZE - 1u) | 0x1u)  /* I/O */
#define BAR2_SIZE_MASK      (~(RAGEPRO_BAR2_SIZE - 1u) | 0x8u)  /* MEM, 4 KB */

static uint16_t le16(const uint8_t *p) { return (uint16_t)p[0] | ((uint16_t)p[1] << 8); }
static uint32_t le32(const uint8_t *p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
                                               ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24); }
static void set_le16(uint8_t *p, uint16_t v) { p[0]=v; p[1]=v>>8; }
static void set_le32(uint8_t *p, uint32_t v) { p[0]=v; p[1]=v>>8; p[2]=v>>16; p[3]=v>>24; }


RagePro::RagePro()
    : m_pll_addr(0),
      m_dac_w_idx(0), m_dac_r_idx(0), m_dac_component(0),
      m_vram(nullptr), m_vram_sz(0), m_vram_owned(false)
{
    memset(m_pci_cfg, 0, sizeof m_pci_cfg);
    memset(m_reg, 0, sizeof m_reg);
    memset(m_pll, 0, sizeof m_pll);
    memset(m_dac_rgb, 0, sizeof m_dac_rgb);
    engine_init();
}

RagePro::~RagePro()
{
    if (m_vram_owned) free(m_vram);
}

bool RagePro::init(uint8_t *vram_buf, uint32_t vram_sz)
{
    if (vram_buf) {
        m_vram       = vram_buf;
        m_vram_sz    = vram_sz;
        m_vram_owned = false;
    } else {
        m_vram = (uint8_t *)calloc(1, RAGEPRO_VRAM_SIZE);
        if (!m_vram) return false;
        m_vram_sz    = RAGEPRO_VRAM_SIZE;
        m_vram_owned = true;
    }
    pci_init();
    reg_init();
    return true;
}

/* ======================================================================
 * PCI config space
 * ====================================================================== */

void RagePro::pci_init()
{
    uint8_t *c = m_pci_cfg;
    set_le16(c + PCI_VENDOR_ID, RAGEPRO_PCI_VENDOR);
    set_le16(c + PCI_DEVICE_ID, RAGEPRO_PCI_DEVICE);
    set_le16(c + PCI_COMMAND,   0x0000);
    set_le16(c + PCI_STATUS,    0x0200);     /* DEVSEL medium */
    c[PCI_REVISION_ID] = RAGEPRO_PCI_REVISION;
    c[PCI_CLASS_CODE + 0] = 0x00;           /* prog-if */
    c[PCI_CLASS_CODE + 1] = 0x00;           /* sub-class: VGA */
    c[PCI_CLASS_CODE + 2] = 0x03;           /* class: display */
    c[PCI_HEADER_TYPE] = 0x00;
    /* BAR0: MEM, 16 MB, non-prefetchable */
    set_le32(c + PCI_BAR0, 0x00000008u);
    /* BAR1: I/O */
    set_le32(c + PCI_BAR1, 0x00000001u);
    /* BAR2: MEM, 4 KB */
    set_le32(c + PCI_BAR2, 0x00000008u);
    c[PCI_IRQ_PIN] = 0x01;                  /* INTA */
    c[PCI_MIN_GNT] = 0x08;
    c[PCI_MAX_LAT] = 0x40;
}

uint32_t RagePro::pci_read(uint8_t reg, int size) const
{
    uint32_t r = 0;
    switch (size) {
    case 1: r = m_pci_cfg[reg]; break;
    case 2: r = le16(m_pci_cfg + reg); break;
    case 4: r = le32(m_pci_cfg + reg); break;
    }
    return r;
}

void RagePro::pci_write(uint8_t reg, uint32_t data, int size)
{
    /* Only the writable fields: Command, BARs, IRQ line, latency */
    switch (reg) {
    case PCI_COMMAND:
        if (size == 2 || size == 4)
            set_le16(m_pci_cfg + PCI_COMMAND, (uint16_t)data & 0x0147u);
        break;
    case PCI_LATENCY_TIMER:
        if (size == 1) m_pci_cfg[PCI_LATENCY_TIMER] = (uint8_t)data;
        break;
    case PCI_BAR0:
        if (data == 0xFFFFFFFFu)
            set_le32(m_pci_cfg + PCI_BAR0, BAR0_SIZE_MASK);
        else
            set_le32(m_pci_cfg + PCI_BAR0, (data & ~(RAGEPRO_BAR0_SIZE - 1u)) | 0x8u);
        break;
    case PCI_BAR1:
        if (data == 0xFFFFFFFFu)
            set_le32(m_pci_cfg + PCI_BAR1, BAR1_SIZE_MASK);
        else
            set_le32(m_pci_cfg + PCI_BAR1, (data & ~(RAGEPRO_BAR1_SIZE - 1u)) | 0x1u);
        break;
    case PCI_BAR2:
        if (data == 0xFFFFFFFFu)
            set_le32(m_pci_cfg + PCI_BAR2, BAR2_SIZE_MASK);
        else
            set_le32(m_pci_cfg + PCI_BAR2, (data & ~(RAGEPRO_BAR2_SIZE - 1u)) | 0x8u);
        break;
    case PCI_IRQ_LINE:
        if (size == 1) m_pci_cfg[PCI_IRQ_LINE] = (uint8_t)data;
        break;
    default: break;
    }
}

uint32_t RagePro::bar0_base() const
{
    return le32(m_pci_cfg + PCI_BAR0) & ~(RAGEPRO_BAR0_SIZE - 1u);
}
uint32_t RagePro::bar1_base() const
{
    return le32(m_pci_cfg + PCI_BAR1) & ~(RAGEPRO_BAR1_SIZE - 1u) & ~1u;
}
uint32_t RagePro::bar2_base() const
{
    return le32(m_pci_cfg + PCI_BAR2) & ~(RAGEPRO_BAR2_SIZE - 1u);
}

/* ======================================================================
 * Register file initialisation
 * ====================================================================== */

void RagePro::reg_init()
{
    memset(m_reg, 0, sizeof m_reg);

    m_reg[R_CNFG_CHIP_ID  >> 2] = RAGEPRO_CHIP_ID;
    m_reg[R_CNFG_STAT0    >> 2] = RAGEPRO_CNFG_STAT0;
    m_reg[R_MEM_CNTL      >> 2] = RAGEPRO_MEM_CNTL_INIT;
    /* FIFO: 128 entries free, engine idle */
    m_reg[R_FIFO_STAT     >> 2] = RAGEPRO_FIFO_FREE_128;
    m_reg[R_GUI_STAT      >> 2] = RAGEPRO_GUI_IDLE;
    /* BUS_CNTL: sane default */
    m_reg[R_BUS_CNTL      >> 2] = 0x7F0000F7u;
    /* GEN_TEST_CNTL: GUI engine enabled */
    m_reg[R_GEN_TEST_CNTL >> 2] = 0x00000100u;
    /* Scissors: disabled (0 → full screen) */
    m_reg[R_SC_LEFT        >> 2] = 0;
    m_reg[R_SC_RIGHT       >> 2] = 4095;
    m_reg[R_SC_TOP         >> 2] = 0;
    m_reg[R_SC_BOTTOM      >> 2] = 16383;
    /* DAC mask all-bits */
    m_reg[R_DAC_REGS >> 2] = 0x00FF0000u;  /* byte 2 = DAC_MASK = 0xFF */
}

void RagePro::engine_init()
{
    memset(&m_eng, 0, sizeof m_eng);
    m_eng.sc_right  = 4095;
    m_eng.sc_bottom = 16383;
}

/* ======================================================================
 * MMIO dispatch
 * ====================================================================== */

/*
 * Decode a byte offset within BAR0 (or BAR2) into a register offset
 * and a framebuffer offset.  Returns true for a register access.
 *
 * For BAR0:
 *   [0x000000, 0x7FFBFF] → LE framebuffer at fb_off = offset
 *   [0x7FFC00, 0x7FFFFF] → LE register window, reg_off = offset - 0x7FFC00
 *   [0x800000, 0xFFFBFF] → BE framebuffer at fb_off = offset - 0x800000
 *   [0xFFFC00, 0xFFFFFF] → BE register window, reg_off = offset - 0xFFFC00
 *
 * For BAR2 the entire space is registers, reg_off = offset.
 */
static bool decode_offset(uint32_t offset, bool bar2,
                          uint32_t &reg_off, uint32_t &fb_off, bool &be_fb)
{
    if (bar2) {
        reg_off = offset & (RAGEPRO_REG_SIZE - 1u);
        fb_off  = 0;
        be_fb   = false;
        return true;
    }
    if (offset >= RAGEPRO_BAR0_HALF + RAGEPRO_BAR0_REG_OFF) {
        /* BE register window */
        reg_off = offset - (RAGEPRO_BAR0_HALF + RAGEPRO_BAR0_REG_OFF);
        fb_off  = 0;
        be_fb   = false;
        return reg_off < 0x400u;
    }
    if (offset >= RAGEPRO_BAR0_REG_OFF && offset < RAGEPRO_BAR0_HALF) {
        /* LE register window */
        reg_off = offset - RAGEPRO_BAR0_REG_OFF;
        fb_off  = 0;
        be_fb   = false;
        return reg_off < 0x400u;
    }
    /* Framebuffer */
    reg_off = 0;
    if (offset >= RAGEPRO_BAR0_HALF) {
        fb_off = offset - RAGEPRO_BAR0_HALF;
        be_fb  = true;
    } else {
        fb_off = offset;
        be_fb  = false;
    }
    return false;
}

uint32_t RagePro::mmio_read(uint32_t offset, int size, bool be)
{
    uint32_t reg_off, fb_off; bool be_fb;
    if (decode_offset(offset, be, reg_off, fb_off, be_fb)) {
        return reg_read(reg_off);
    }
    /* Framebuffer read */
    if (!m_vram || fb_off + (uint32_t)size > m_vram_sz) return 0xFFFFFFFFu;
    uint32_t v = 0;
    for (int i = 0; i < size; i++)
        v |= (uint32_t)m_vram[fb_off + i] << (i * 8);
    return v;
}

void RagePro::mmio_write(uint32_t offset, uint32_t data, int size, bool be)
{
    uint32_t reg_off, fb_off; bool be_fb;
    if (decode_offset(offset, be, reg_off, fb_off, be_fb)) {
        /* Byte/half-word write: merge into existing register value */
        if (size == 4) {
            reg_write(reg_off, data);
        } else {
            uint32_t cur = reg_read(reg_off & ~3u);
            int shift = (reg_off & 3u) * 8;
            uint32_t mask = (size == 1) ? 0xFFu << shift : 0xFFFFu << shift;
            cur = (cur & ~mask) | ((data & (mask >> shift)) << shift);
            reg_write(reg_off & ~3u, cur);
        }
        return;
    }
    /* Framebuffer write */
    if (!m_vram || fb_off + (uint32_t)size > m_vram_sz) return;
    for (int i = 0; i < size; i++)
        m_vram[fb_off + i] = (uint8_t)(data >> (i * 8));
}

/* ======================================================================
 * Register read/write
 * ====================================================================== */

uint32_t RagePro::reg_read(uint32_t off) const
{
    off &= ~3u;  /* dword-align */
    if ((off >> 2) >= RAGEPRO_REG_DWORDS) return 0;

    switch (off) {
    case R_CNFG_CHIP_ID:
        return RAGEPRO_CHIP_ID;
    case R_CNFG_STAT0:
        return RAGEPRO_CNFG_STAT0;
    case R_FIFO_STAT:
        return RAGEPRO_FIFO_FREE_128;
    case R_GUI_STAT:
        return RAGEPRO_GUI_IDLE;
    case R_CRTC_INT_CNTL:
        /* Report VBLANK asserted (bit 0) so the driver doesn't spin forever */
        return m_reg[R_CRTC_INT_CNTL >> 2] | 0x00000001u;
    case R_DAC_REGS: {
        /* 4-byte read of DAC_W_INDEX / DAC_DATA / DAC_MASK / DAC_R_INDEX */
        uint8_t r_data = m_dac_rgb[m_dac_r_idx][m_dac_component];
        return ((uint32_t)m_dac_r_idx    << 24) |
               ((uint32_t)m_dac_rgb[0][0] /* mask */ << 16) |  /* simplified mask byte */
               ((uint32_t)r_data          <<  8) |
               ((uint32_t)m_dac_w_idx);
    }
    default:
        return m_reg[off >> 2];
    }
}

void RagePro::reg_write(uint32_t off, uint32_t val)
{
    off &= ~3u;
    if ((off >> 2) >= RAGEPRO_REG_DWORDS) return;

    m_reg[off >> 2] = val;
    on_reg_write(off, val);
}

/* ======================================================================
 * Register write side effects
 * ====================================================================== */

void RagePro::on_reg_write(uint32_t off, uint32_t val)
{
    switch (off) {

    /* ---- DAC palette ---- */
    case R_DAC_W_INDEX & ~3u:  /* 0x00C0 */
        /* byte 0 = W_INDEX, byte 1 = DATA, byte 2 = MASK, byte 3 = R_INDEX */
        /* Writing to W_INDEX (byte 0) resets component counter */
        m_dac_w_idx = (uint8_t)(val & 0xFF);
        m_dac_component = 0;
        /* Writing to R_INDEX (byte 3) resets for read */
        m_dac_r_idx = (uint8_t)(val >> 24);
        /* Writing to DATA (byte 1) advances the palette */
        {
            uint8_t data_byte = (uint8_t)((val >> 8) & 0xFF);
            if (data_byte) {
                m_dac_rgb[m_dac_w_idx][m_dac_component++] = data_byte;
                if (m_dac_component >= 3) {
                    m_dac_component = 0;
                    m_dac_w_idx = (m_dac_w_idx + 1u) & 0xFF;
                }
            }
        }
        break;

    /* Writing to DAC_DATA byte alone (byte offset 0xC1) is handled by
     * the sub-register merge logic in mmio_write; the dword at 0xC0 is
     * then passed here.  Accept any update: */
    case R_DAC_CNTL:
        break;

    /* ---- PLL indirect ---- */
    /* CLOCK_CNTL dword at 0x90.  ATI driver writes:
     *   byte 1 (0x91) = PLL address (bit 1 = PLL_WR_EN must be set)
     *   byte 2 (0x92) = PLL data
     */
    case R_CLOCK_CNTL: {
        uint8_t addr_byte = (uint8_t)((val >> 8) & 0xFF);
        uint8_t data_byte = (uint8_t)((val >> 16) & 0xFF);
        if (addr_byte & 0x02) {  /* PLL_WR_EN */
            m_pll_addr = (addr_byte >> 2) & 0x3F;
            m_pll[m_pll_addr] = data_byte;
        }
        break;
    }

    /* ---- 2D engine triggers ---- */
    case R_DST_HEIGHT_WIDTH: {
        /* packed: bits[31:16] = dst_height, bits[15:0] = dst_width */
        uint32_t h = (val >> 16) & 0xFFFFu;
        uint32_t w = val & 0xFFFFu;
        engine_trigger(w, h);
        break;
    }
    case R_DST_X_WIDTH: {
        /* packed: bits[31:16] = dst_x, bits[15:0] = dst_width */
        uint32_t x = (val >> 16) & 0xFFFFu;
        uint32_t w = val & 0xFFFFu;
        m_reg[R_DST_X >> 2] = x;
        engine_trigger(w, (uint32_t)(int32_t)m_reg[R_DST_HEIGHT >> 2]);
        break;
    }
    case R_DST_WIDTH_HEIGHT: {
        uint32_t w = (val >> 16) & 0xFFFFu;
        uint32_t h = val & 0xFFFFu;
        engine_trigger(w, h);
        break;
    }
    case R_DST_X_Y: {
        /* packed: bits[31:16] = dst_y, bits[15:0] = dst_x */
        m_reg[R_DST_X >> 2] = val & 0xFFFFu;
        m_reg[R_DST_Y >> 2] = (val >> 16) & 0xFFFFu;
        break;
    }
    case R_DP_SET_GUI_ENGINE:
    case R_DP_SET_GUI_ENGINE2:
        engine_trigger(m_reg[R_DST_WIDTH >> 2], m_reg[R_DST_HEIGHT >> 2]);
        break;

    /* ---- Host data ---- */
    default:
        if (off >= R_HOST_DATA0 && off <= R_HOST_DATAF) {
            engine_do_hostdata_word(val);
        }
        break;
    }
}

/* ======================================================================
 * Display mode helpers
 * ====================================================================== */

uint32_t RagePro::disp_bpp() const
{
    uint32_t gcntl = m_reg[R_CRTC_GEN_CNTL >> 2];
    switch (gcntl & CRTC_PIX_WIDTH_MASK) {
    case CRTC_PIX_WIDTH_8BPP:  return  8;
    case CRTC_PIX_WIDTH_15BPP: return 15;
    case CRTC_PIX_WIDTH_16BPP: return 16;
    case CRTC_PIX_WIDTH_24BPP: return 24;
    case CRTC_PIX_WIDTH_32BPP: return 32;
    default:                   return  8;
    }
}

uint32_t RagePro::disp_width() const
{
    /* CRTC_H_TOTAL_DISP bits[31:16] = (displayed_width/8)-1 */
    uint32_t v = m_reg[R_CRTC_H_TOTAL_DISP >> 2];
    return (((v >> 16) & 0x7F) + 1u) * 8u;
}

uint32_t RagePro::disp_height() const
{
    /* CRTC_V_TOTAL_DISP bits[31:16] = displayed_lines - 1 */
    uint32_t v = m_reg[R_CRTC_V_TOTAL_DISP >> 2];
    return ((v >> 16) & 0x7FFu) + 1u;
}
