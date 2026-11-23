/*
 * MacG3 — ATI 3D Rage Pro RTL (rtl/ragepro*.v) in the Verilator sim
 * sim/ragepro/ragepro_rtl.h
 *
 * RageProRTL wraps the Verilated card + VRAM controller (rtl/ragepro_sys.v,
 * prefix Vragepro): it serves the controller's 64-bit Avalon port (the
 * board's DDRAM_* / f2sdram DDR3 port) from a byte array: a command is
 * taken when DDRAM_BUSY is low (busy is asserted at random, `busy` percent
 * of the clocks), a read burst's first qword arrives `lat` clocks after the
 * command, the rest one a clock, in order; writes land when taken. It also
 * captures the scanout pixel stream into frames.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#pragma once
#include <cstdint>
#include <vector>

class Vragepro;

class RageProRTL {
public:
    explicit RageProRTL(uint32_t vram_size);
    ~RageProRTL();

    /* PCI port inputs, applied at the next clock */
    void set_pci(int req, int cfg, int io, int we, uint32_t addr, uint32_t wdata, int size);
    void set_sense(uint8_t std_code, uint8_t ext_code);
    void reset();

    /* one clock (posedge); returns 1 if pci_ack is high after it */
    int  clock();
    uint32_t pci_rdata() const;
    int  pci_devsel() const;
    int  irq() const;
    bool idle() const;          /* FIFO empty, engine idle, no host-data op open */
    bool quiet() const;         /* reads / FB accesses may proceed */
    bool hd_wait() const;

    /* blocking access for test benches: holds req until ack */
    uint32_t access(int cfg, int io, int we, uint32_t addr, uint32_t wdata, int size, int *devsel);

    void set_vram_latency(int lat) { m_lat = lat < 1 ? 1 : lat; }
    void set_vram_busy(int pct) { m_busy_pct = pct < 0 ? 0 : pct > 90 ? 90 : pct; }

    uint8_t *vram() { return m_vram.data(); }
    uint32_t vram_size() const { return (uint32_t)m_vram.size(); }

    /* last complete frame of the pixel stream (RGB24), 0 x 0 if none */
    uint32_t frame_w() const { return m_fw; }
    uint32_t frame_h() const { return m_fh; }
    const std::vector<uint8_t> &frame() const { return m_frame; }
    uint64_t frames() const { return m_nframes; }
    uint64_t underflows() const { return m_underflow; }
    bool dump_ppm(const char *path) const;

    uint64_t cycles() const { return m_cyc; }

private:
    Vragepro *v;
    std::vector<uint8_t> m_vram;
    uint64_t m_cyc;
    int      m_lat;
    /* Avalon port */
    int      m_busy_pct;
    uint32_t m_rng;
    struct Rd { uint32_t qaddr; uint32_t n; uint64_t t; };
    std::vector<Rd> m_rq;       /* read bursts in flight, oldest first */
    /* frame capture */
    std::vector<uint8_t> m_cur, m_frame;
    uint32_t m_x, m_y, m_cw, m_fw, m_fh;
    bool     m_de_q, m_in_frame;
    uint64_t m_nframes, m_underflow;

    void ddr_take();            /* before a posedge: the command the RTL presents */
    void ddr_drive();           /* after it: busy / read data for the next one */
    void capture();
};
