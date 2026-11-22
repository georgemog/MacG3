/*
 * MacG3 — ATI 3D Rage Pro RTL in the Verilator sim, see ragepro_rtl.h
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#include "ragepro_rtl.h"
#include "Vragepro.h"
#include <cstdio>
#include <cstring>

RageProRTL::RageProRTL(uint32_t vram_size)
    : v(new Vragepro), m_vram(vram_size, 0), m_cyc(0), m_lat(1),
      m_busy_pct(0), m_rng(0x12345678u),
      m_x(0), m_y(0), m_cw(0), m_fw(0), m_fh(0), m_de_q(false), m_in_frame(false),
      m_nframes(0), m_underflow(0)
{
    v->sense_std = 6;
    v->sense_ext = 0x2B;
    reset();
}

RageProRTL::~RageProRTL()
{
    v->final();
    delete v;
}

void RageProRTL::reset()
{
    v->pci_req = 0;
    v->ddr_busy = 0;
    v->ddr_dout_ready = 0;
    v->rst_n = 0;
    v->clk = 0;
    v->eval();
    for (int i = 0; i < 4; ++i) { v->clk = 1; v->eval(); v->clk = 0; v->eval(); }
    v->rst_n = 1;
    v->eval();
    m_rq.clear();
}

void RageProRTL::set_sense(uint8_t s, uint8_t e) { v->sense_std = s & 7; v->sense_ext = e & 0x3F; }

void RageProRTL::set_pci(int req, int cfg, int io, int we, uint32_t addr, uint32_t wdata, int size)
{
    v->pci_req = req ? 1 : 0;
    v->pci_cfg = cfg ? 1 : 0;
    v->pci_io = io ? 1 : 0;
    v->pci_we = we ? 1 : 0;
    v->pci_addr = addr;
    v->pci_wdata = wdata;
    v->pci_size = size == 1 ? 0 : size == 2 ? 1 : 2;
}

uint32_t RageProRTL::pci_rdata() const { return v->pci_rdata; }
int  RageProRTL::pci_devsel() const { return v->pci_devsel; }
int  RageProRTL::irq() const { return v->irq; }
bool RageProRTL::idle() const { return v->dbg_idle; }
bool RageProRTL::quiet() const { return v->dbg_quiet; }
bool RageProRTL::hd_wait() const { return v->dbg_hd_wait; }

/* Avalon port. VRAM_BASE is 0 in the sim build (sim/Makefile), so the qword
   address indexes the array directly. */
void RageProRTL::ddr_take()
{
    if (v->ddr_busy || !(v->ddr_rd || v->ddr_we)) return;
    uint32_t sz = (uint32_t)m_vram.size();
    uint32_t qa = v->ddr_addr;
    if (v->ddr_we) {
        uint64_t d = v->ddr_din;
        uint32_t be = v->ddr_be;
        for (int k = 0; k < 8; ++k) {
            uint64_t a = (uint64_t)qa * 8u + k;
            if ((be >> k) & 1 && a < sz) m_vram[a] = (uint8_t)(d >> (8 * k));
        }
    } else {
        uint32_t n = v->ddr_burstcnt ? v->ddr_burstcnt : 256;
        m_rq.push_back(Rd{qa, n, m_cyc + (uint64_t)m_lat});
    }
}

void RageProRTL::ddr_drive()
{
    v->ddr_dout_ready = 0;
    if (!m_rq.empty() && m_cyc >= m_rq.front().t) {
        Rd &r = m_rq.front();
        uint32_t sz = (uint32_t)m_vram.size();
        uint64_t d = 0;
        for (int k = 0; k < 8; ++k) {
            uint64_t a = (uint64_t)r.qaddr * 8u + k;
            d |= (uint64_t)(a < sz ? m_vram[a] : 0) << (8 * k);
        }
        v->ddr_dout = d;
        v->ddr_dout_ready = 1;
        ++r.qaddr;
        if (--r.n == 0) m_rq.erase(m_rq.begin());
    }
    int busy = 0;
    if (m_busy_pct) {
        m_rng = m_rng * 1103515245u + 12345u;
        busy = (int)((m_rng >> 16) % 100) < m_busy_pct;
    }
    v->ddr_busy = busy;
}

void RageProRTL::capture()
{
    if (!v->pix_stb) return;
    if (v->dbg_underflow) ++m_underflow;
    bool de = v->pix_de;
    const uint32_t S = 2048;                 /* capture stride */
    if (v->pix_sof) {
        if (m_in_frame && m_y > 0 && m_cw > 0) {
            m_fw = m_cw; m_fh = m_y;
            m_frame.resize((size_t)m_fw * m_fh * 3);
            for (uint32_t y = 0; y < m_fh; ++y)
                memcpy(&m_frame[(size_t)y * m_fw * 3], &m_cur[(size_t)y * S * 3], (size_t)m_fw * 3);
            ++m_nframes;
        }
        m_in_frame = true;
        m_x = m_y = 0; m_cw = 0;
    }
    if (de && m_in_frame) {
        if (m_x < S && m_y < S) {
            size_t o = ((size_t)m_y * S + m_x) * 3;
            if (m_cur.size() < o + 3) m_cur.resize(((size_t)m_y + 1) * S * 3);
            m_cur[o] = v->pix_r; m_cur[o + 1] = v->pix_g; m_cur[o + 2] = v->pix_b;
        }
        ++m_x;
    } else if (m_de_q && m_in_frame) {
        if (m_y == 0) m_cw = m_x;
        ++m_y;
        m_x = 0;
    }
    m_de_q = de;
}

int RageProRTL::clock()
{
    ddr_take();
    v->clk = 1;
    v->eval();
    ++m_cyc;
    capture();
    ddr_drive();
    v->clk = 0;
    v->eval();
    return v->pci_ack;
}

uint32_t RageProRTL::access(int cfg, int io, int we, uint32_t addr, uint32_t wdata, int size, int *devsel)
{
    set_pci(1, cfg, io, we, addr, wdata, size);
    for (long n = 0; n < 50000000; ++n) {
        if (clock()) {
            uint32_t d = v->pci_rdata;
            if (devsel) *devsel = v->pci_devsel;
            v->pci_req = 0;
            clock();                         /* the card ignores req for a clock after the ack */
            return d;
        }
    }
    fprintf(stderr, "[ragepro-rtl] access %c%c %08x: no ack\n", cfg ? 'C' : io ? 'I' : 'M', we ? 'W' : 'R', addr);
    v->pci_req = 0;
    if (devsel) *devsel = 0;
    return 0xFFFFFFFFu;
}

bool RageProRTL::dump_ppm(const char *path) const
{
    if (!m_fw || !m_fh) return false;
    FILE *f = fopen(path, "wb");
    if (!f) return false;
    fprintf(f, "P6\n%u %u\n255\n", m_fw, m_fh);
    fwrite(m_frame.data(), 1, m_frame.size(), f);
    fclose(f);
    return true;
}
