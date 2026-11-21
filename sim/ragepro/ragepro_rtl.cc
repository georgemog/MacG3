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
      m_busy(false), m_wait(0), m_words(0), m_addr(0), m_we(false),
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
    v->vr_ack = 0;
    v->vr_rvalid = 0;
    v->rst_n = 0;
    v->clk = 0;
    v->eval();
    for (int i = 0; i < 4; ++i) { v->clk = 1; v->eval(); v->clk = 0; v->eval(); }
    v->rst_n = 1;
    v->eval();
    m_busy = false;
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
bool RageProRTL::hd_wait() const { return v->dbg_quiet && !v->dbg_idle; }

/* VRAM port: decided after a posedge, presented for the next one */
void RageProRTL::vram_serve()
{
    v->vr_ack = 0;
    v->vr_rvalid = 0;
    if (!m_busy) {
        if (!v->vr_req) return;
        m_busy  = true;
        m_wait  = m_lat;
        m_addr  = v->vr_addr;
        m_we    = v->vr_we;
        m_words = m_we ? 0 : (v->vr_len ? v->vr_len : 16);
    }
    if (m_wait > 0 && --m_wait > 0) return;
    uint32_t sz = (uint32_t)m_vram.size();
    if (m_we) {
        uint32_t a = m_addr * 4u, d = v->vr_wdata, be = v->vr_be;
        for (int k = 0; k < 4; ++k)
            if ((be >> k) & 1 && a + k < sz) m_vram[a + k] = (uint8_t)(d >> (8 * k));
        v->vr_ack = 1;
        m_busy = false;
        return;
    }
    if (v->vr_req) v->vr_ack = 1;            /* command phase still open: ack with word 0 */
    uint32_t a = m_addr * 4u, d = 0;
    for (int k = 0; k < 4; ++k) d |= (uint32_t)(a + k < sz ? m_vram[a + k] : 0) << (8 * k);
    v->vr_rdata  = d;
    v->vr_rvalid = 1;
    ++m_addr;
    if (--m_words == 0) m_busy = false;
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
    v->clk = 1;
    v->eval();
    ++m_cyc;
    capture();
    vram_serve();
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
