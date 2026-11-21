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


static uint16_t le16(const uint8_t *p) { return (uint16_t)p[0] | ((uint16_t)p[1] << 8); }
static uint32_t le32(const uint8_t *p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
                                               ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24); }
static void set_le16(uint8_t *p, uint16_t v) { p[0]=v; p[1]=v>>8; }
static void set_le32(uint8_t *p, uint32_t v) { p[0]=v; p[1]=v>>8; p[2]=v>>16; p[3]=v>>24; }


RagePro::RagePro()
    : m_dac_w_idx(0), m_dac_r_idx(0), m_dac_w_comp(0), m_dac_r_comp(0),
      m_dac_mask(0xFF), m_sense_std(6), m_sense_ext(0x2B), m_time_ns(0), m_vb_seen(0),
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
        if (!vram_sz || vram_sz > RAGEPRO_VRAM_MAX) vram_sz = RAGEPRO_VRAM_SIZE;
        m_vram = (uint8_t *)calloc(1, vram_sz);
        if (!m_vram) return false;
        m_vram_sz    = vram_sz;
        m_vram_owned = true;
    }
    pci_init();
    reg_init();
    return true;
}

/* ======================================================================
 * PCI config space
 * ====================================================================== */

/* BAR geometry: size and the read-only low flag bits */
static const uint32_t bar_size[3] = { RAGEPRO_BAR0_SIZE, RAGEPRO_BAR1_SIZE, RAGEPRO_BAR2_SIZE };
static const uint32_t bar_flag[3] = { 0x0u, 0x1u, 0x0u };   /* mem, I/O, mem (non-prefetchable) */

void RagePro::pci_init()
{
    uint8_t *c = m_pci_cfg;
    set_le16(c + PCI_VENDOR_ID, RAGEPRO_PCI_VENDOR);
    set_le16(c + PCI_DEVICE_ID, RAGEPRO_PCI_DEVICE);
    set_le16(c + PCI_COMMAND,   0x0000);
    set_le16(c + PCI_STATUS,    0x0000);
    c[PCI_REVISION_ID] = RAGEPRO_PCI_REVISION;
    c[PCI_CLASS_CODE + 0] = 0x00;           /* prog-if */
    c[PCI_CLASS_CODE + 1] = 0x00;           /* sub-class: VGA */
    c[PCI_CLASS_CODE + 2] = 0x03;           /* class: display */
    c[PCI_HEADER_TYPE] = 0x00;
    for (int i = 0; i < 3; ++i) set_le32(c + PCI_BAR0 + 4 * i, bar_flag[i]);
    set_le32(c + PCI_SUBSYS_VENDOR, RAGEPRO_PCI_SUBSYS);
    c[PCI_IRQ_PIN] = 0x01;                  /* INTA */
    c[PCI_MIN_GNT] = 0x08;
    c[PCI_MAX_LAT] = 0x00;
}

uint32_t RagePro::pci_read(uint8_t reg, int size) const
{
    uint32_t r = 0;
    for (int i = 0; i < size; ++i)
        r |= (uint32_t)m_pci_cfg[(uint8_t)(reg + i)] << (8 * i);
    return r;
}

void RagePro::pci_write(uint8_t reg, uint32_t data, int size)
{
    for (int i = 0; i < size; ++i) {
        uint8_t o = (uint8_t)(reg + i), b = (uint8_t)(data >> (8 * i));
        if (o == PCI_COMMAND)            m_pci_cfg[o] = b & 0x47;   /* I/O, mem, master, parity */
        else if (o == PCI_COMMAND + 1)   m_pci_cfg[o] = b & 0x01;   /* SERR */
        else if (o == PCI_STATUS + 1)    m_pci_cfg[o] &= ~(b & 0xF9); /* W1C error bits */
        else if (o == PCI_CACHE_LINE_SIZE || o == PCI_LATENCY_TIMER || o == PCI_IRQ_LINE)
            m_pci_cfg[o] = b;
        else if (o >= PCI_BAR0 && o < PCI_BAR3) {
            int n = (o - PCI_BAR0) >> 2, k = (o - PCI_BAR0) & 3;
            uint32_t mask = ~(bar_size[n] - 1u);            /* address bits that stick */
            uint8_t  m = (uint8_t)(mask >> (8 * k));
            uint8_t  f = (uint8_t)(bar_flag[n] >> (8 * k));
            m_pci_cfg[o] = (b & m) | f;
        }
        else if (o >= 0x40)              m_pci_cfg[o] = b;          /* device specific */
        /* everything else read-only; expansion ROM BAR reads 0 (none) */
    }
}

uint32_t RagePro::pci_bar_base(int n) const
{
    return le32(m_pci_cfg + PCI_BAR0 + 4 * n) & ~(bar_size[n] - 1u);
}
uint32_t RagePro::bar0_base() const { return pci_bar_base(0); }
uint32_t RagePro::bar1_base() const { return pci_bar_base(1); }
uint32_t RagePro::bar2_base() const { return pci_bar_base(2); }

/* ======================================================================
 * Register file initialisation
 * ====================================================================== */

void RagePro::reg_init()
{
    memset(m_reg, 0, sizeof m_reg);

    m_reg[R_CNFG_CHIP_ID  >> 2] = RAGEPRO_CHIP_ID;
    m_reg[R_CNFG_STAT0    >> 2] = RAGEPRO_CNFG_STAT0;
    m_reg[R_MEM_CNTL      >> 2] = RAGEPRO_MEM_CNTL_INIT;
    m_reg[R_CRTC_GEN_CNTL >> 2] = 0x00000040u;     /* CRTC_DISPLAY_DIS: blanked at reset */
    /* Scissors: disabled (0 → full screen) */
    m_reg[R_SC_LEFT        >> 2] = 0;
    m_reg[R_SC_RIGHT       >> 2] = 4095;
    m_reg[R_SC_TOP         >> 2] = 0;
    m_reg[R_SC_BOTTOM      >> 2] = 16383;
    m_dac_mask = 0xFF;
}

void RagePro::engine_init()
{
    m_eng = Engine2D();
    m_eng.hd_active = false;
    m_eng.sc_right  = 4095;
    m_eng.sc_bottom = 16383;
}

/* ======================================================================
 * PCI bus target
 * ====================================================================== */

/* Which register (MM offset) or VRAM byte a PCI address hits */
enum Hit { HIT_NONE, HIT_REG, HIT_VRAM };

static Hit decode(const RagePro &rp, const uint8_t *cfg, bool io, uint32_t a, uint32_t &off,
                  uint32_t vram_sz)
{
    uint16_t cmd = le16(cfg + PCI_COMMAND);
    if (io) {
        uint32_t b1 = rp.bar1_base();
        if (!(cmd & 1) || !b1 || a - b1 >= RAGEPRO_BAR1_SIZE) return HIT_NONE;
        off = a - b1;
        return HIT_REG;
    }
    if (!(cmd & 2)) return HIT_NONE;
    uint32_t b0 = rp.bar0_base(), b2 = rp.bar2_base();
    if (b0 && a - b0 < RAGEPRO_BAR0_SIZE) {
        uint32_t o = a - b0;
        if (o >= RAGEPRO_BAR0_HALF) {                         /* BE aperture: VRAM only */
            o -= RAGEPRO_BAR0_HALF;
            if (o >= vram_sz) return HIT_NONE;
            off = o;
            return HIT_VRAM;
        }
        if (o >= RAGEPRO_BAR0_BLK0_OFF) { off = o & 0x3FF;           return HIT_REG; }
        if (o >= RAGEPRO_BAR0_REG_OFF)  { off = (o & 0x3FF) + 0x400; return HIT_REG; }
        if (o >= vram_sz) return HIT_NONE;
        off = o;
        return HIT_VRAM;
    }
    if (b2 && a - b2 < RAGEPRO_BAR2_SIZE) {
        uint32_t o = (a - b2) & 0x7FF;
        off = (o >= 0x400) ? (o & 0x3FF) : (o & 0x3FF) + 0x400;
        return HIT_REG;
    }
    return HIT_NONE;
}

bool RagePro::reg_offset(bool io, uint32_t addr, uint32_t &off) const
{
    return decode(*this, m_pci_cfg, io, addr, off, m_vram_sz) == HIT_REG;
}

bool RagePro::bus_read(bool io, uint32_t addr, int size, uint32_t &val)
{
    uint32_t off;
    Hit h = decode(*this, m_pci_cfg, io, addr, off, m_vram_sz);
    if (h == HIT_NONE) return false;
    val = 0;
    if (h == HIT_VRAM) {
        for (int i = 0; i < size; ++i)
            val = (val << 8) | (off + i < m_vram_sz ? m_vram[off + i] : 0xFF);
        return true;
    }
    /* registers: lanes of one dword (an access never crosses a dword here) */
    uint32_t be = ((1u << size) - 1u) << (off & 3);
    uint32_t d  = reg_read_be(off & ~3u, be & 0xF);
    for (int i = 0; i < size; ++i)
        val = (val << 8) | ((d >> (8 * ((off + i) & 3))) & 0xFF);
    return true;
}

bool RagePro::bus_write(bool io, uint32_t addr, uint32_t val, int size)
{
    uint32_t off;
    Hit h = decode(*this, m_pci_cfg, io, addr, off, m_vram_sz);
    if (h == HIT_NONE) return false;
    if (h == HIT_VRAM) {
        for (int i = 0; i < size; ++i)
            if (off + i < m_vram_sz) m_vram[off + i] = (uint8_t)(val >> (8 * (size - 1 - i)));
        return true;
    }
    uint32_t d = 0, be = 0;
    for (int i = 0; i < size; ++i) {
        unsigned lane = (off + i) & 3;
        d  |= ((val >> (8 * (size - 1 - i))) & 0xFF) << (8 * lane);
        be |= 1u << lane;
    }
    reg_write_be(off & ~3u, d, be);
    return true;
}

/* ======================================================================
 * CRTC timing (line counter, VBLANK) from the time base
 * ====================================================================== */

static uint32_t v_total(const uint32_t *r)  { return (r[R_CRTC_V_TOTAL_DISP >> 2] & 0x7FF) + 1; }
static uint32_t v_disp(const uint32_t *r)   { return ((r[R_CRTC_V_TOTAL_DISP >> 2] >> 16) & 0x7FF) + 1; }

uint32_t RagePro::crtc_vline() const
{
    uint32_t vt = v_total(m_reg);
    if (vt < 2) vt = 525;
    /* ~67 Hz frame; exact pixel clock does not matter to the drivers */
    uint64_t line_ns = 1000000000ull / 67u / vt;
    return (uint32_t)((m_time_ns / line_ns) % vt);
}

bool RagePro::in_vblank() const
{
    return crtc_vline() >= v_disp(m_reg);
}

/* number of vertical blanks started up to now */
uint64_t RagePro::vblank_count() const
{
    uint32_t vt = v_total(m_reg);
    if (vt < 2) vt = 525;
    uint64_t line_ns = 1000000000ull / 67u / vt;
    uint64_t line = m_time_ns / line_ns;
    uint64_t vd = v_disp(m_reg);
    if (vd >= vt) return 0;
    /* blank of frame f starts at line f*vt + vd */
    return line >= vd ? (line - vd) / vt + 1 : 0;
}

bool RagePro::poll_irq()
{
    uint64_t n = vblank_count();
    if (n != m_vb_seen) {
        if (n > m_vb_seen) m_reg[R_CRTC_INT_CNTL >> 2] |= CRTC_VBLANK_INT;
        m_vb_seen = n;
    }
    uint32_t ic = m_reg[R_CRTC_INT_CNTL >> 2];
    return ((ic & CRTC_VBLANK_INT) && (ic & CRTC_VBLANK_INT_EN)) ||
           ((ic & CRTC_VLINE_INT) && (ic & CRTC_VLINE_INT_EN));
}

bool RagePro::crtc_enabled() const
{
    return (m_reg[R_CRTC_GEN_CNTL >> 2] & CRTC_EN) != 0;
}

/* ======================================================================
 * Apple monitor sense on GP_IO
 *   lines 0/1/2 = GP_IO bits 8/12/13 (data), 24/28/29 (output enable).
 *   Undriven lines are pulled up; the monitor straps lines low (standard
 *   code) and, when exactly one line is driven low, connects the other two
 *   per its extended code: line 2 low -> ext[5:4] on lines 1,0; line 1 low
 *   -> ext[3:2] on lines 2,0; line 0 low -> ext[1:0] on lines 2,1.
 * ====================================================================== */

uint32_t RagePro::gpio_pins() const
{
    static const int dbit[3] = { 8, 12, 13 };
    uint32_t r = m_reg[R_GP_IO >> 2];
    uint8_t oe = 0, ov = 0;
    for (int i = 0; i < 3; ++i) {
        if (r & (1u << (dbit[i] + 16))) oe |= 1u << i;
        if (r & (1u << dbit[i]))        ov |= 1u << i;
    }
    uint8_t low = oe & ~ov & 7;
    uint8_t mon;
    switch (low) {
    case 4:  mon = 4 | ((m_sense_ext >> 4) & 3); break;                          /* 2 low */
    case 2:  mon = 2 | (((m_sense_ext >> 3) & 1) << 2) | ((m_sense_ext >> 2) & 1); break;
    case 1:  mon = 1 | ((m_sense_ext & 3) << 1); break;
    default: mon = m_sense_std & 7; break;
    }
    uint8_t lines = (uint8_t)((mon & ~oe) | (ov & oe)) & 7;
    uint32_t v = r & ~((1u << 8) | (1u << 12) | (1u << 13));
    for (int i = 0; i < 3; ++i)
        if (lines & (1u << i)) v |= 1u << dbit[i];
    return v;
}

/* ======================================================================
 * Register read/write
 * ====================================================================== */

uint32_t RagePro::reg_read_be(uint32_t off, uint32_t be)
{
    off &= ~3u;
    if ((off >> 2) >= RAGEPRO_REG_DWORDS) return 0;
    uint32_t v = m_reg[off >> 2];

    switch (off) {
    case R_CRTC_VLINE_CRNT:
        v = (v & 0x7FF) | (crtc_vline() << 16);
        break;
    case R_CRTC_INT_CNTL:
        poll_irq();
        v = (m_reg[off >> 2] & ~1u) | (in_vblank() ? 1u : 0u);
        break;
    case R_CLOCK_CNTL:
        v = (v & 0xFF00FFFFu) | ((uint32_t)m_pll[(v >> 10) & 0x3F] << 16);
        break;
    case R_GP_IO:
        v = gpio_pins();
        break;
    case R_DAC_REGS:
        v = (uint32_t)m_dac_w_idx | ((uint32_t)m_dac_mask << 16) | ((uint32_t)m_dac_r_idx << 24);
        if (be & 2) {
            v |= (uint32_t)m_dac_rgb[m_dac_r_idx][m_dac_r_comp] << 8;
            if (++m_dac_r_comp == 3) { m_dac_r_comp = 0; ++m_dac_r_idx; }
        }
        break;
    case R_FIFO_STAT:
        v = RAGEPRO_FIFO_EMPTY;
        break;
    case R_GUI_STAT:
        v = RAGEPRO_GUI_IDLE;
        break;
    default:
        break;
    }
    return v;
}

uint32_t RagePro::reg_read(uint32_t off) const
{
    /* side-effect free view (tests, dumps) */
    return const_cast<RagePro *>(this)->reg_read_be(off, 0xD);   /* lane 1 (DAC data) not popped */
}

void RagePro::reg_write(uint32_t off, uint32_t val)
{
    if (off & 3) reg_write_be(off & ~3u, (val & 0xFF) << (8 * (off & 3)), 1u << (off & 3));
    else         reg_write_be(off, val, 0xF);
}

void RagePro::reg_write_be(uint32_t off, uint32_t val, uint32_t be)
{
    off &= ~3u;
    if ((off >> 2) >= RAGEPRO_REG_DWORDS) return;
    uint32_t mask = 0;
    for (int i = 0; i < 4; ++i) if (be & (1u << i)) mask |= 0xFFu << (8 * i);
    uint32_t old = m_reg[off >> 2];
    uint32_t nv  = (old & ~mask) | (val & mask);

    switch (off) {
    case R_CNFG_CHIP_ID:
    case R_CNFG_STAT0:
    case R_FIFO_STAT:
    case R_GUI_STAT:
        return;                                     /* read-only */
    case R_CRTC_INT_CNTL: {
        const uint32_t ack = 0x00000514u;           /* VBLANK/VLINE/SNAPSHOT/I2C int: write 1 to clear */
        nv = (nv & ~ack) | (old & ack & ~(val & mask));
        break;
    }
    case R_CLOCK_CNTL:
        nv &= ~0x40u;                               /* CLOCK_STROBE is write-only */
        if ((be & 4) && (nv & 0x200))               /* PLL_WR_EN + data byte written */
            m_pll[(nv >> 10) & 0x3F] = (uint8_t)(nv >> 16);
        break;
    case R_DAC_REGS:
        if (be & 1) { m_dac_w_idx = (uint8_t)nv; m_dac_w_comp = 0; }
        if (be & 2) {
            m_dac_rgb[m_dac_w_idx][m_dac_w_comp] = (uint8_t)(nv >> 8);
            if (++m_dac_w_comp == 3) { m_dac_w_comp = 0; ++m_dac_w_idx; }
        }
        if (be & 4) m_dac_mask = (uint8_t)(nv >> 16);
        if (be & 8) { m_dac_r_idx = (uint8_t)(nv >> 24); m_dac_r_comp = 0; }
        break;
    default:
        break;
    }
    m_reg[off >> 2] = nv;
    if (be == 0xF) on_reg_write(off, nv);
    else if (off >= R_HOST_DATA0 && off <= R_HOST_DATAF) on_reg_write(off, nv);
}

/* ======================================================================
 * Register write side effects (2D engine)
 * ====================================================================== */

void RagePro::on_reg_write(uint32_t off, uint32_t val)
{
    switch (off) {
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
    default:
        if (off >= R_HOST_DATA0 && off <= R_HOST_DATAF)
            engine_do_hostdata_word(val);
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
    /* CRTC_H_TOTAL_DISP bits[23:16] = (displayed_width/8)-1 */
    uint32_t v = m_reg[R_CRTC_H_TOTAL_DISP >> 2];
    return (((v >> 16) & 0xFF) + 1u) * 8u;
}

uint32_t RagePro::disp_height() const
{
    /* CRTC_V_TOTAL_DISP bits[31:16] = displayed_lines - 1 */
    uint32_t v = m_reg[R_CRTC_V_TOTAL_DISP >> 2];
    return ((v >> 16) & 0x7FFu) + 1u;
}
