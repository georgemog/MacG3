/*
 * MacG3 — ATI 3D Rage Pro software model
 * sim/ragepro/ragepro_bus.cc — C interface, see ragepro_bus.h
 *
 * The synchronous calls (ragepro_cfg_*, ragepro_bus_read/write) are the
 * model's (pearpc_legacy backend). ragepro_bus_clock() serves macg3_top's
 * PCI target port once per bus clock with the implementation picked by
 * MACG3_RAGEPRO_IMPL: the model (instant ack), the RTL (Verilated
 * rtl/ragepro.v, ragepro_rtl.h), or both in lock step.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#include "ragepro_bus.h"
#include "ragepro.h"
#include "ragepro_rtl.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>

#ifndef RAGEPRO_RTL_VRAM
#define RAGEPRO_RTL_VRAM (2u << 20)      /* VRAM_SIZE the RTL was verilated with */
#endif

static RagePro    *rp = nullptr;
static RageProRTL *rtl = nullptr;
static FILE       *trace = nullptr;
enum { IMPL_MODEL, IMPL_RTL, IMPL_BOTH };
static int  impl = IMPL_MODEL;
static bool model_irq = false;
/* RTL access latency (req to ack, clocks): log2 histogram at exit; MACG3_RAGEPRO_STALL_LOG=<n>
 * prints every access that took >= n clocks with the CPU pc (debug) */
static unsigned model_lat = 0, model_wait = 0;
static bool model_lat_rand = false;
static bool st_busy = false;
static uint64_t st_t0, st_log, st_hist[32];
static bool rtl_irq = true;          /* MACG3_RAGEPRO_RTL_IRQ=0: RTL interrupt not passed on (debug) */
static bool rtl_irq_model = false;   /* MACG3_RAGEPRO_RTL_IRQ=model: both mode, line from the model (debug) */

/* lock-step statistics (IMPL_BOTH) */
static unsigned long ls_acc, ls_rd, ls_bad, ls_masked, ls_vcmp, ls_vbad, ls_since;
static int ls_cpu = 0;               /* MACG3_RAGEPRO_LS_CPU: rtl (0), model-stat (1: GUI/FIFO_STAT from the model), model (2: every read) */
static unsigned long ls_print = 20;  /* MACG3_RAGEPRO_LS_PRINT: mismatches printed (with pc and r24 = 68k pc) */
uint32_t ppc_cpu_get_pc(int cpu);    /* PearPC, C++ linkage */
uint32_t ppc_cpu_get_gpr(int cpu, int i);

int ragepro_bus_init(void)
{
    if (rp) return 1;
    const char *e = getenv("MACG3_RAGEPRO");
    if (e && *e == '0') return 0;
    unsigned mb = 2;
    if ((e = getenv("MACG3_RAGEPRO_VRAM_MB")) && atoi(e) > 0) mb = (unsigned)atoi(e);
    if (mb != 2 && mb != 4 && mb != 6) mb = 2;
    rp = new RagePro;
    if (!rp->init(nullptr, mb << 20)) { delete rp; rp = nullptr; return 0; }
    unsigned s = 6, x = 0x2B;
    if ((e = getenv("MACG3_RAGEPRO_MON")) && sscanf(e, "%x:%x", &s, &x) == 2)
        rp->set_monitor((uint8_t)s, (uint8_t)x);
    else
        rp->set_monitor(6, 0x2B);
    if ((e = getenv("MACG3_RAGEPRO_TRACE")) && *e) trace = fopen(e, "w");
    model_irq = (e = getenv("MACG3_RAGEPRO_IRQ")) && *e == '1';
    if ((e = getenv("MACG3_RAGEPRO_STALL_LOG")) && *e) st_log = strtoull(e, nullptr, 0);
    if ((e = getenv("MACG3_RAGEPRO_MODEL_LAT")) && *e) { model_lat = strtoul(e, nullptr, 0); model_lat_rand = !strcmp(e, "rand"); }
    if ((e = getenv("MACG3_RAGEPRO_RTL_IRQ")) && *e == '0') { rtl_irq = false; fprintf(stderr, "[ragepro] RTL interrupt disconnected\n"); }
    if ((e = getenv("MACG3_RAGEPRO_RTL_IRQ")) && !strcmp(e, "model")) { rtl_irq_model = true; fprintf(stderr, "[ragepro] interrupt line from the model\n"); }
    if ((e = getenv("MACG3_RAGEPRO_IMPL")) && *e) {
        if (!strcmp(e, "rtl")) impl = IMPL_RTL;
        else if (!strcmp(e, "both")) impl = IMPL_BOTH;
        else if (strcmp(e, "model")) fprintf(stderr, "[ragepro] MACG3_RAGEPRO_IMPL=%s unknown, using the model\n", e);
    }
    if ((e = getenv("MACG3_RAGEPRO_LS_PRINT")) && *e) ls_print = strtoul(e, nullptr, 0);
    if ((e = getenv("MACG3_RAGEPRO_LS_CPU")) && *e) {
        ls_cpu = !strcmp(e, "model-stat") ? 1 : !strcmp(e, "model") ? 2 : 0;
        if (ls_cpu) fprintf(stderr, "[ragepro] lock-step: CPU reads %s from the model\n", ls_cpu == 1 ? "GUI_STAT/FIFO_STAT" : "every register");
    }
    if (impl != IMPL_MODEL) {
        if ((mb << 20) != RAGEPRO_RTL_VRAM) {
            fprintf(stderr, "[ragepro] RTL built for %u MB VRAM (make RP_VRAM=...), %u MB asked: using the model\n",
                    RAGEPRO_RTL_VRAM >> 20, mb);
            impl = IMPL_MODEL;
        } else {
            rtl = new RageProRTL(mb << 20);
            rtl->set_sense((uint8_t)s, (uint8_t)x);
            if ((e = getenv("MACG3_RAGEPRO_VRAM_LAT")) && atoi(e) > 0) rtl->set_vram_latency(atoi(e));
            if ((e = getenv("MACG3_RAGEPRO_VRAM_BUSY")) && atoi(e) > 0) rtl->set_vram_busy(atoi(e));
            fprintf(stderr, "[ragepro] card: RTL%s, %u MB VRAM\n", impl == IMPL_BOTH ? " + model in lock step" : "", mb);
        }
    }
    return 1;
}

static void vram_check(const char *why)
{
    if (impl != IMPL_BOTH) return;
    ++ls_vcmp;
    uint32_t sz = rp->vram_size();
    if (!memcmp(rp->vram(), rtl->vram(), sz)) return;
    ++ls_vbad;
    if (ls_vbad <= 10) {
        uint32_t i = 0;
        while (rp->vram()[i] == rtl->vram()[i]) ++i;
        fprintf(stderr, "[ragepro] lock-step VRAM differs (%s, access %lu): first at %06x model %02x rtl %02x\n",
                why, ls_acc, i, rp->vram()[i], rtl->vram()[i]);
    }
}

void ragepro_bus_done(void)
{
    if (!rp) return;
    if (impl != IMPL_MODEL) {
        fprintf(stderr, "[ragepro] RTL access latency (clocks, log2 bins):");
        for (int b = 0; b < 32; ++b)
            if (st_hist[b]) fprintf(stderr, " [%llu..]=%llu", 1ull << b, (unsigned long long)st_hist[b]);
        fprintf(stderr, "\n");
    }
    const char *f = getenv("MACG3_RAGEPRO_FB");
    if (f && *f && ragepro_dump_ppm(f) == 0)
        fprintf(stderr, "[ragepro] framebuffer %ux%u %u bpp -> %s\n",
                rp->disp_width(), rp->disp_height(), rp->disp_bpp(), f);
    if (impl == IMPL_BOTH) {
        vram_check("exit");
        fprintf(stderr, "[ragepro] lock-step: %lu accesses, %lu reads (%lu masked), %lu mismatches; "
                "VRAM compares %lu (%lu differ); RTL %llu clocks, %llu frames\n",
                ls_acc, ls_rd, ls_masked, ls_bad, ls_vcmp, ls_vbad,
                (unsigned long long)rtl->cycles(), (unsigned long long)rtl->frames());
    }
    if (trace) { fclose(trace); trace = nullptr; }
    delete rtl;
    rtl = nullptr;
    delete rp;
    rp = nullptr;
}

int ragepro_bus_present(void) { return rp != nullptr; }

/* config: the byte at `off` is the most significant (Grackle format),
   the model stores PCI (little-endian) order */
int ragepro_cfg_read(uint8_t off, int size, uint32_t *data)
{
    if (!rp) { *data = 0xFFFFFFFFu; return 0; }
    uint32_t le = rp->pci_read(off, size), v = 0;
    for (int i = 0; i < size; ++i) v = (v << 8) | ((le >> (8 * i)) & 0xFF);
    *data = v;
    if (trace) fprintf(trace, "C%c%d %02x %08x\n", 'R', size, off, v);
    return 1;
}

int ragepro_cfg_write(uint8_t off, uint32_t data, int size)
{
    if (!rp) return 0;
    uint32_t le = 0;
    for (int i = 0; i < size; ++i) le |= ((data >> (8 * (size - 1 - i))) & 0xFF) << (8 * i);
    rp->pci_write(off, le, size);
    if (trace) fprintf(trace, "C%c%d %02x %08x\n", 'W', size, off, data);
    return 1;
}

int ragepro_bus_read(int io, uint32_t addr, int size, uint32_t *data)
{
    if (!rp || !rp->bus_read(io != 0, addr, size, *data)) return 0;
    if (trace) fprintf(trace, "%cR%d %08x %08x\n", io ? 'I' : 'M', size, addr, *data);
    return 1;
}

int ragepro_bus_write(int io, uint32_t addr, uint32_t data, int size)
{
    if (!rp || !rp->bus_write(io != 0, addr, data, size)) return 0;
    if (trace) fprintf(trace, "%cW%d %08x %08x\n", io ? 'I' : 'M', size, addr, data);
    return 1;
}

void ragepro_set_time_ns(uint64_t ns) { if (rp) rp->set_time_ns(ns); }

/* ---- per-clock port ---- */

static uint32_t lanes(uint32_t d, uint32_t off, int n)
{
    uint32_t v = 0;
    for (int i = 0; i < n; ++i) v = (v << 8) | ((d >> (8 * ((off + i) & 3))) & 0xFF);
    return v;
}

/* the model takes the access the RTL just acknowledged; compare */
static void lockstep(int cfg, int io, int we, uint32_t addr, uint32_t wdata, int size,
                     uint32_t &rdata_cpu, int devsel)
{
    const uint32_t rdata = rdata_cpu;
    ++ls_acc;
    uint32_t off = 0;
    bool isreg = !cfg && rp->reg_offset(io != 0, addr, off);
    uint32_t vm = 0xFFFFFFFFu;
    int sel;
    if (cfg) sel = we ? ragepro_cfg_write((uint8_t)addr, wdata, size) : ragepro_cfg_read((uint8_t)addr, size, &vm);
    else     sel = we ? ragepro_bus_write(io, addr, wdata, size) : ragepro_bus_read(io, addr, size, &vm);
    bool bad = (sel != 0) != (devsel != 0);
    if (!we && sel) {
        ++ls_rd;
        uint32_t mask = size == 4 ? 0xFFFFFFFFu : (1u << (8 * size)) - 1u;
        if (isreg) {
            uint32_t idx = off & ~3u, md = 0xFFFFFFFFu;
            if (idx == R_CRTC_VLINE_CRNT) md = ~(0x7FFu << 16);
            if (idx == R_CRTC_INT_CNTL) md = ~0x15u;
            if ((idx == R_GUI_STAT || idx == R_FIFO_STAT) && !rtl->idle()) md = 0;
            uint32_t m2 = lanes(md, off, size);
            if (m2 != mask) ++ls_masked;
            mask = m2;
        }
        if ((vm ^ rdata) & mask) bad = true;
        /* debug: hand the CPU the model's value instead of the RTL's */
        if (ls_cpu == 2 || (ls_cpu == 1 && isreg && ((off & ~3u) == R_GUI_STAT || (off & ~3u) == R_FIFO_STAT)))
            rdata_cpu = vm;
    }
    if (bad && ++ls_bad <= ls_print)
        fprintf(stderr, "[ragepro] lock-step MISMATCH %c%c%d %08x %08x: model %s%08x rtl %s%08x pc=%08x r24=%08x\n",
                cfg ? 'C' : io ? 'I' : 'M', we ? 'W' : 'R', size, addr, wdata,
                sel ? "" : "(abort) ", vm, devsel ? "" : "(abort) ", rdata,
                ppc_cpu_get_pc(0), ppc_cpu_get_gpr(0, 24));
    if (++ls_since >= 4096 && rtl->idle()) { ls_since = 0; vram_check("periodic"); }
}

int ragepro_bus_clock(uint64_t time_ns, int req, int cfg, int io, int we, uint32_t addr,
                      uint32_t wdata, int size, uint32_t *rdata, int *devsel, int *irq)
{
    static int ack_q = 0;
    static unsigned irq_div = 0;
    static int irq_q = 0;
    if (!rp) { *irq = 0; if (req && !ack_q) { *rdata = 0xFFFFFFFFu; *devsel = 0; ack_q = 1; return 1; } ack_q = 0; return 0; }
    rp->set_time_ns(time_ns);

    if (impl == IMPL_MODEL) {
        if (model_irq && (++irq_div & 255) == 0) irq_q = rp->poll_irq();
        *irq = irq_q;
        if (ack_q) { ack_q = 0; return 0; }
        if (!req) { model_wait = 0; return 0; }
        static unsigned lat_now = 0;
        if (model_wait == 0) {                    /* MACG3_RAGEPRO_MODEL_LAT: ack delay (debug); rand = 1..15, LCG */
            static uint32_t lcg = 12345;
            lcg = lcg * 1103515245u + 12345u;
            lat_now = model_lat_rand ? 1 + (lcg >> 16) % 15 : model_lat;
        }
        if (model_wait++ < lat_now) return 0;
        model_wait = 0;
        uint32_t d = 0xFFFFFFFFu;
        int sel;
        if (cfg) {
            uint8_t off = (uint8_t)addr;
            sel = we ? ragepro_cfg_write(off, wdata, size) : ragepro_cfg_read(off, size, &d);
        } else
            sel = we ? ragepro_bus_write(io, addr, wdata, size) : ragepro_bus_read(io, addr, size, &d);
        *rdata = d;
        *devsel = sel;
        ack_q = 1;
        return 1;
    }

    rtl->set_pci(req, cfg, io, we, addr, wdata, size);
    int ack = rtl->clock();
    if (req && !st_busy) { st_busy = true; st_t0 = rtl->cycles(); }
    if (ack && st_busy) {                          /* access latency statistics */
        st_busy = false;
        uint64_t d = rtl->cycles() - st_t0;
        int b = 0;
        while (b < 31 && (1ull << (b + 1)) <= d) ++b;
        ++st_hist[b];
        if (st_log && d >= st_log)
            fprintf(stderr, "[ragepro] stall %llu clocks %c%c%d %08x pc=%08x r24=%08x\n", (unsigned long long)d,
                    cfg ? 'C' : io ? 'I' : 'M', we ? 'W' : 'R', size, addr, ppc_cpu_get_pc(0), ppc_cpu_get_gpr(0, 24));
    }
    if (rtl_irq_model && impl == IMPL_BOTH) {      /* debug: interrupt line from the model's timing */
        if ((++irq_div & 255) == 0) irq_q = rp->poll_irq();
        *irq = irq_q;
    } else
        *irq = rtl_irq ? rtl->irq() : 0;
    if (!ack) return 0;
    *rdata = rtl->pci_rdata();
    *devsel = rtl->pci_devsel();
    if (impl == IMPL_BOTH)
        lockstep(cfg, io, we, addr, wdata, size, *rdata, *devsel);   /* may replace *rdata (MACG3_RAGEPRO_LS_CPU) */
    else if (trace)
        fprintf(trace, "%c%c%d %0*x %08x\n", cfg ? 'C' : io ? 'I' : 'M', we ? 'W' : 'R', size, cfg ? 2 : 8,
                cfg ? (addr & 0xFF) : addr, we ? wdata : *rdata);
    return 1;
}

/* raw VRAM next to a frame dump (<name>.vram): the reference for board VRAM
   dumps (docs/phase5.md "Board"); the RTL's VRAM when the RTL runs */
static void dump_vram(const char *path)
{
    std::string p(path);
    size_t dot = p.rfind(".ppm");
    p = (dot != std::string::npos ? p.substr(0, dot) : p) + ".vram";
    const uint8_t *m = impl == IMPL_MODEL ? rp->vram() : rtl->vram();
    uint32_t n = impl == IMPL_MODEL ? rp->vram_size() : rtl->vram_size();
    FILE *f = fopen(p.c_str(), "wb");
    if (!f) return;
    fwrite(m, 1, n, f);
    fclose(f);
}

int ragepro_dump_ppm(const char *path)
{
    if (!rp) return -1;
    dump_vram(path);
    if (impl == IMPL_MODEL) return rp->dump_ppm(path) ? 0 : -1;
    if (impl == IMPL_RTL) return rtl->dump_ppm(path) ? 0 : -1;
    /* both: the model's image at path, the RTL's next to it, compared */
    bool ok = rp->dump_ppm(path);
    std::string p2(path);
    size_t dot = p2.rfind(".ppm");
    p2 = (dot != std::string::npos ? p2.substr(0, dot) : p2) + "-rtl.ppm";
    if (rtl->dump_ppm(p2.c_str())) {
        FILE *a = fopen(path, "rb"), *b = fopen(p2.c_str(), "rb");
        long diff = -1;
        if (a && b) {
            diff = 0;
            int ca, cb;
            do { ca = fgetc(a); cb = fgetc(b); if (ca != cb) ++diff; } while (ca != EOF && cb != EOF);
        }
        if (a) fclose(a);
        if (b) fclose(b);
        fprintf(stderr, "\n[ragepro] lock-step frame: %s vs %s: %s (%ld bytes differ)\n", path, p2.c_str(),
                diff == 0 ? "identical" : "DIFFERENT", diff);
    }
    vram_check("frame dump");
    return ok ? 0 : -1;
}
