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
    if (const char *e = getenv("MACG3_RAGEPRO_3D")) m_3d_on = *e && *e != '0';
    m_3d.reset();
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
                  uint32_t vram_sz, bool *upper = nullptr)
{
    if (upper) *upper = false;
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
            if (upper) *upper = true;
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

/* MEM_CNTL aperture byte order: [25:24] lower (LE) aperture, [27:26] upper
 * (BE) aperture; 1 = 16 bpp swapping, 2 = 32 bpp swapping (RRG 4-17).
 * Byte k of an access goes to VRAM byte (offset + k) ^ 1 / ^ 3. The Mac
 * ATI driver sets the upper one to 1 in thousands of colours. */
static uint32_t aper_xor(uint32_t mem_cntl, bool upper)
{
    switch ((mem_cntl >> (upper ? 26 : 24)) & 3u) {
    case 1:  return 1;
    case 2:  return 3;
    default: return 0;
    }
}

bool RagePro::bus_read(bool io, uint32_t addr, int size, uint32_t &val)
{
    uint32_t off;
    bool upper;
    Hit h = decode(*this, m_pci_cfg, io, addr, off, m_vram_sz, &upper);
    if (h == HIT_NONE) return false;
    val = 0;
    if (h == HIT_VRAM) {
        uint32_t x = aper_xor(m_reg[R_MEM_CNTL >> 2], upper);
        for (int i = 0; i < size; ++i)
            val = (val << 8) | (off + i < m_vram_sz ? m_vram[(off + i) ^ x] : 0xFF);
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
    bool upper;
    Hit h = decode(*this, m_pci_cfg, io, addr, off, m_vram_sz, &upper);
    if (h == HIT_NONE) return false;
    if (h == HIT_VRAM) {
        uint32_t x = aper_xor(m_reg[R_MEM_CNTL >> 2], upper);
        for (int i = 0; i < size; ++i)
            if (off + i < m_vram_sz) m_vram[(off + i) ^ x] = (uint8_t)(val >> (8 * (size - 1 - i)));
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
    case R_CNFG_CNTL:
        /* CFG_MEM_AP_LOC [13:4] = linear aperture (BAR0) address bits
         * [31:22], read-only as on the PCI Rage Pro: Mac OS X 10.2's
         * ATIRagePro takes the VRAM physical address from it */
        v = (v & ~0x3FF0u) | ((bar0_base() >> 22) << 4);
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

    /* MACG3_RAGEPRO_LOG=<file>: every register write except host data
     * (offset, byte enables, merged value) - for driver bring-up */
    static FILE *s_log = nullptr;
    static bool  s_log_init = false;
    if (!s_log_init) {
        s_log_init = true;
        if (const char *p = getenv("MACG3_RAGEPRO_LOG")) s_log = fopen(p, "w");
    }
    if (s_log) {
        if (off >= R_HOST_DATA0 && off <= R_HOST_DATAF) {
            static uint32_t s_hd = 0;
            if ((s_hd++ & 0xFFFu) == 0) fprintf(s_log, "HD %u\n", s_hd);
        } else
            fprintf(s_log, "W %03x %x %08x\n", off, be, nv);
    }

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
    if (m_3d_on && be == 0xF && m_3d.write(off, nv, m_reg)) return;
    if (be == 0xF) on_reg_write(off, nv);
    else if (off >= R_HOST_DATA0 && off <= R_HOST_DATAF) on_reg_write(off, nv);
}

/* ======================================================================
 * Register write side effects (2D engine)
 * ====================================================================== */

void RagePro::on_reg_write(uint32_t off, uint32_t val)
{
    /* Composite registers (full-dword writes only) store their halves in the
     * component registers; DST_WIDTH and the composites holding a width start
     * a rectangle (3D RAGE LT PRO RRG ch. 5). Low half / high half:
     *   DST_Y_X Y/X, DST_X_Y X/Y, DST_HEIGHT_WIDTH H/W*, DST_WIDTH_HEIGHT W/H*,
     *   DST_X_WIDTH X/W*, SRC_Y_X Y/X, SRC_HEIGHT1_WIDTH1 H1/W1,
     *   SRC_Y_X_START YS/XS, SRC_HEIGHT2_WIDTH2 H2/W2, SC_LEFT_RIGHT L/R,
     *   SC_TOP_BOTTOM T/B (* = starts the engine)                          */
    auto set = [this](uint32_t o, uint32_t v) { m_reg[o >> 2] = v; };
    uint32_t lo = val & 0xFFFFu, hi = val >> 16;
    switch (off) {
    case R_DST_Y_X:            set(R_DST_Y, lo); set(R_DST_X, hi); break;
    case R_DST_X_Y:            set(R_DST_X, lo); set(R_DST_Y, hi); break;
    case R_SRC_Y_X:            set(R_SRC_Y, lo); set(R_SRC_X, hi); break;
    case R_SRC_HEIGHT1_WIDTH1: set(R_SRC_HEIGHT1, lo); set(R_SRC_WIDTH1, hi); break;
    case R_SRC_Y_X_START:      set(R_SRC_Y_START, lo); set(R_SRC_X_START, hi); break;
    case R_SRC_HEIGHT2_WIDTH2: set(R_SRC_HEIGHT2, lo); set(R_SRC_WIDTH2, hi); break;
    case R_SC_LEFT_RIGHT:      set(R_SC_LEFT, lo); set(R_SC_RIGHT, hi); break;
    case R_SC_TOP_BOTTOM:      set(R_SC_TOP, lo); set(R_SC_BOTTOM, hi); break;
    case R_DST_HEIGHT_WIDTH:   set(R_DST_HEIGHT, lo); set(R_DST_WIDTH, hi); engine_trigger(hi, lo); break;
    case R_DST_WIDTH_HEIGHT:   set(R_DST_WIDTH, lo); set(R_DST_HEIGHT, hi); engine_trigger(lo, hi); break;
    case R_DST_X_WIDTH:        set(R_DST_X, lo); set(R_DST_WIDTH, hi);
                               engine_trigger(hi, m_reg[R_DST_HEIGHT >> 2]); break;
    case R_DST_WIDTH:          /* bit 31 = DST_WIDTH_FILL_DIS (not stored) */
        set(R_DST_WIDTH, val & 0x7FFFFFFFu);
        if (!(val & 0x80000000u)) engine_trigger(lo, m_reg[R_DST_HEIGHT >> 2]);
        break;
    case R_GUI_TRAJ_CNTL:      /* DST_CNTL | SRC_CNTL << 16 | PAT_CNTL << 24 | HOST_CNTL << 28 */
        set(R_DST_CNTL, val & 0xFFFFu);
        set(R_SRC_CNTL, (val >> 16) & 0xFFu);
        set(R_PAT_CNTL, (val >> 24) & 0x7u);
        set(R_HOST_CNTL, (val >> 28) & 0x3u);
        break;
    case R_DP_SET_GUI_ENGINE2:
        set_gui_engine2(val);
        break;
    /* DP_SET_GUI_ENGINE (0x2FC): field positions not known from the
     * reference text; stored only (the 9.2.2 ATI driver uses ENGINE2). */
    default:
        if (off >= R_HOST_DATA0 && off <= R_HOST_DATAF)
            engine_do_hostdata_word(val);
        break;
    }
}

/* DP_SET_GUI_ENGINE2 (MM 0xBE): one write sets up the data path.
 *   [3:0] DP_BKGD_MIX, [7:4] DP_FRGD_MIX, [10:8] DP_BKGD_SRC, [13:11] DP_FRGD_SRC,
 *   [15:14] DP_MONO_SRC, 16 DST_X_DIR, 17 DST_Y_DIR, 18 PAT_MONO_EN,
 *   19 SRC_PATT_EN + SRC_PATT_ROT_EN, 22 DP_WRITE_MASK := all ones,
 *   [25:23] DP_DST_PIX_WIDTH, 26 DP_SRC_PIX_WIDTH := dst (else mono),
 *   [30:27] DST_PITCH (0 = unchanged, else the pitch table),
 *   31 SRC_OFF_PITCH := DST_OFF_PITCH (else 0).
 * Side effects (RRG table 5-13): DST_X/Y/WIDTH/HEIGHT, SRC_X/Y and
 * CLR_CMP_CNTL := 0; DP_PIX_WIDTH host width and byte order := 0. Bits
 * 20/21 (fast fill / block write) do not change the result. The bit
 * positions follow the field order and widths of the reference and were
 * checked against the 9.2.2 driver's values (e.g. a5430877 = copy, frgd
 * colour, 8 bpp, pitch 640, src = dst). */
void RagePro::set_gui_engine2(uint32_t v)
{
    static const uint16_t pitch_tab[16] = { 0, 320, 352, 384, 640, 800, 896, 512,
                                            1024, 1152, 1280, 400, 832, 1600, 448, 2048 };
    auto set = [this](uint32_t o, uint32_t x) { m_reg[o >> 2] = x; };
    set(R_DP_MIX, ((v >> 4) & 0xFu) << 16 | (v & 0xFu));
    set(R_DP_SRC, ((v >> 14) & 0x3u) << 16 | ((v >> 11) & 0x7u) << 8 | ((v >> 8) & 0x7u));
    set(R_DST_CNTL, (v >> 16) & 0x3u);
    set(R_PAT_CNTL, (v >> 18) & 0x1u);
    set(R_SRC_CNTL, (v & (1u << 19)) ? 0x3u : 0x0u);
    if (v & (1u << 22)) set(R_DP_WRITE_MASK, 0xFFFFFFFFu);
    uint32_t pw = (v >> 23) & 0x7u;
    set(R_DP_PIX_WIDTH, ((v & (1u << 26)) ? pw << 8 : 0) | pw);
    uint32_t dop = m_reg[R_DST_OFF_PITCH >> 2];
    uint32_t p = pitch_tab[(v >> 27) & 0xFu];
    if (p) dop = (dop & 0x003FFFFFu) | ((p / 8u) << 22);
    set(R_DST_OFF_PITCH, dop);
    set(R_SRC_OFF_PITCH, (v & 0x80000000u) ? dop : 0);
    set(R_DST_X, 0); set(R_DST_Y, 0); set(R_DST_WIDTH, 0); set(R_DST_HEIGHT, 0);
    set(R_SRC_X, 0); set(R_SRC_Y, 0);
    set(R_CLR_CMP_CNTL, 0);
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
