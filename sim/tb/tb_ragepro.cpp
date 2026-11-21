/*
 * tb_ragepro.cpp -- lock-step check of the ATI Rage Pro RTL (rtl/ragepro*.v)
 * against the C++ model (sim/ragepro). Both get the same PCI accesses; every
 * read (config, register, framebuffer) and the master-abort/DEVSEL result
 * are compared, VRAM is compared byte for byte after every 2D trigger, and
 * the scanned-out frame of the RTL is compared with the model's dump.
 *
 * Usage:
 *   tb_ragepro [-v vram_mb] [-l vram_latency] [-q] synth [seed] [ops]
 *   tb_ragepro [-v vram_mb] [-l vram_latency] [-q] trace <rp.trace> [...]
 *
 * Trace files: MACG3_RAGEPRO_TRACE output of a sim run ("CR4 00 02105047",
 * "MW4 827ffc7c 00080000", "IR1 00000479 00000030"); the recorded read
 * values are ignored, model and RTL are compared with each other.
 *
 * Reads that depend on time are compared under a mask (the model's CRTC
 * runs on a nominal 67 Hz clock, the RTL's on its pixel counters):
 * CRTC_VLINE_CRNT[26:16], CRTC_INT_CNTL bits 0/2/4. FIFO_STAT and GUI_STAT
 * are read when the RTL is idle (it queues writes; the model never does);
 * GUI_STAT bit 0 is masked while a host-data operation waits for words.
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#include "../ragepro/ragepro.h"
#include "../ragepro/ragepro_rtl.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

double sc_time_stamp() { return 0; }

static RagePro    *M;
static RageProRTL *R;
static bool quiet_mode = false;
static long n_acc, n_rd, n_bad, n_vcmp, n_vbad, n_fcmp, n_fbad, n_masked, n_idle_wait;

/* ---------------- decode mirror (which register a cycle hits) ---------------- */
static bool reg_of(bool io, uint32_t a, uint32_t &off)
{
    uint16_t cmd = (uint16_t)M->pci_read(0x04, 2);
    if (io) {
        uint32_t b1 = M->bar1_base();
        if (!(cmd & 1) || !b1 || a - b1 >= RAGEPRO_BAR1_SIZE) return false;
        off = a - b1; return true;
    }
    if (!(cmd & 2)) return false;
    uint32_t b0 = M->bar0_base(), b2 = M->bar2_base();
    if (b0 && a - b0 < RAGEPRO_BAR0_SIZE) {
        uint32_t o = a - b0;
        if (o >= RAGEPRO_BAR0_HALF) return false;
        if (o >= RAGEPRO_BAR0_BLK0_OFF) { off = o & 0x3FF; return true; }
        if (o >= RAGEPRO_BAR0_REG_OFF)  { off = (o & 0x3FF) + 0x400; return true; }
        return false;
    }
    if (b2 && a - b2 < RAGEPRO_BAR2_SIZE) {
        uint32_t o = (a - b2) & 0x7FF;
        off = (o >= 0x400) ? (o & 0x3FF) : (o & 0x3FF) + 0x400;
        return true;
    }
    return false;
}

static uint32_t lanes(uint32_t d, uint32_t off, int n)
{
    uint32_t v = 0;
    for (int i = 0; i < n; ++i) v = (v << 8) | ((d >> (8 * ((off + i) & 3))) & 0xFF);
    return v;
}

static bool is_trigger(uint32_t off)
{
    off &= ~3u;
    return off == R_DST_HEIGHT_WIDTH || off == R_DST_X_WIDTH || off == R_DST_WIDTH_HEIGHT ||
           off == R_DP_SET_GUI_ENGINE || off == R_DP_SET_GUI_ENGINE2 ||
           (off >= R_HOST_DATA0 && off <= R_HOST_DATAF);
}

static void run_until_quiet(bool want_idle)
{
    for (long n = 0; n < 200000000; ++n) {
        if (want_idle ? R->idle() : R->quiet()) return;
        R->clock();
        ++n_idle_wait;
    }
    fprintf(stderr, "tb: RTL never went %s\n", want_idle ? "idle" : "quiet");
    exit(2);
}

static char hist[64][96];
static int  hist_n;
static void hist_dump()
{
    int n = hist_n < 64 ? hist_n : 64;
    for (int i = hist_n - n; i < hist_n; ++i) fprintf(stderr, "    %s\n", hist[i & 63]);
}

static void vram_compare(const char *why)
{
    ++n_vcmp;
    uint32_t sz = M->vram_size();
    if (!memcmp(M->vram(), R->vram(), sz)) return;
    ++n_vbad;
    if (n_vbad <= 10) {
        uint32_t i = 0;
        while (M->vram()[i] == R->vram()[i]) ++i;
        uint32_t last = sz - 1;
        while (M->vram()[last] == R->vram()[last]) --last;
        long nd = 0;
        for (uint32_t k = i; k <= last; ++k) nd += M->vram()[k] != R->vram()[k];
        fprintf(stderr, "VRAM DIFF after %s (access %ld): %ld bytes in [%06x, %06x], first model %02x rtl %02x\n",
                why, n_acc, nd, i, last, M->vram()[i], R->vram()[i]);
        if (n_vbad == 1) hist_dump();
    }
    /* keep going from a common state */
    memcpy(R->vram(), M->vram(), sz);
}

/* one access to both; returns the RTL's read value */
static uint32_t acc(char kind, bool we, int size, uint32_t addr, uint32_t data)
{
    ++n_acc;
    snprintf(hist[hist_n++ & 63], 96, "#%ld %c%c%d %08x %08x", n_acc, kind, we ? 'W' : 'R', size, addr, data);
    bool cfg = kind == 'C', io = kind == 'I';
    uint32_t off = 0;
    bool isreg = !cfg && reg_of(io, addr, off);
    uint32_t idx = off & ~3u;
    bool stat = isreg && !we && (idx == R_FIFO_STAT || idx == R_GUI_STAT);
    if (stat) run_until_quiet(true);

    M->set_time_ns(R->cycles() * 15u);
    int sel_r = 0;
    uint32_t vr = R->access(cfg, io, we, addr, data, size, &sel_r);
    uint32_t vm = 0xFFFFFFFFu;
    int sel_m;
    if (cfg) {
        uint8_t o = (uint8_t)addr;
        if (we) {
            uint32_t le = 0;
            for (int i = 0; i < size; ++i) le |= ((data >> (8 * (size - 1 - i))) & 0xFF) << (8 * i);
            M->pci_write(o, le, size);
        } else {
            uint32_t le = M->pci_read(o, size);
            vm = 0;
            for (int i = 0; i < size; ++i) vm = (vm << 8) | ((le >> (8 * i)) & 0xFF);
        }
        sel_m = 1;
    } else if (we) {
        sel_m = M->bus_write(io, addr, data, size) ? 1 : 0;
    } else {
        uint32_t v = 0;
        sel_m = M->bus_read(io, addr, size, v) ? 1 : 0;
        if (sel_m) vm = v;
    }

    bool bad = sel_m != sel_r;
    if (!we) {
        ++n_rd;
        uint32_t mask = 0xFFFFFFFFu;
        if (isreg) {
            uint32_t md = 0xFFFFFFFFu;
            if (idx == R_CRTC_VLINE_CRNT) md = ~(0x7FFu << 16);
            if (idx == R_CRTC_INT_CNTL) md = ~0x15u;
            if (idx == R_GUI_STAT && R->hd_wait()) md = ~1u;
            mask = lanes(md, off, size);
            if (mask != (size == 4 ? 0xFFFFFFFFu : (1u << (8 * size)) - 1u)) ++n_masked;
        }
        if (sel_m && ((vm ^ vr) & mask)) bad = true;
    }
    if (bad) {
        ++n_bad;
        if (n_bad <= 30)
            fprintf(stderr, "MISMATCH #%ld %c%c%d %08x %08x: model %s%08x rtl %s%08x%s\n", n_acc, kind,
                    we ? 'W' : 'R', size, addr, data, sel_m ? "" : "(abort)", vm, sel_r ? "" : "(abort)", vr,
                    isreg ? "" : (cfg ? " cfg" : " fb"));
    }
    if (we && isreg && is_trigger(off)) {
        run_until_quiet(false);
        if (!R->hd_wait()) vram_compare("2D operation");   /* the model draws host data at the last word */
    }
    return vr;
}

/* ---------------- frame compare ---------------- */
static bool read_ppm(const char *path, uint32_t &w, uint32_t &h, std::vector<uint8_t> &px)
{
    FILE *f = fopen(path, "rb");
    if (!f) return false;
    unsigned mx;
    if (fscanf(f, "P6 %u %u %u", &w, &h, &mx) != 3) { fclose(f); return false; }
    fgetc(f);
    px.resize((size_t)w * h * 3);
    size_t n = fread(px.data(), 1, px.size(), f);
    fclose(f);
    return n == px.size();
}

static void frame_compare(const char *why)
{
    run_until_quiet(false);
    uint64_t f0 = R->frames();
    /* the scanout prefetches during the vertical blank before a frame: the
       frame after next is the first one fetched entirely after the change */
    for (long n = 0; R->frames() < f0 + 2; ++n) {
        R->clock();
        if (n > 400000000L) { fprintf(stderr, "tb: no frames\n"); exit(2); }
    }
    uint64_t u0 = R->underflows();
    while (R->frames() < f0 + 3) R->clock();
    if (R->underflows() != u0) {
        ++n_fbad;
        fprintf(stderr, "UNDERFLOW %s: %llu pixels in a steady frame\n", why, (unsigned long long)(R->underflows() - u0));
    }
    ++n_fcmp;
    const char *tmp = "tb_ragepro_model.ppm";
    M->set_time_ns(R->cycles() * 15u);
    uint32_t w, h;
    std::vector<uint8_t> px;
    if (!M->dump_ppm(tmp) || !read_ppm(tmp, w, h, px)) { fprintf(stderr, "tb: model dump failed\n"); ++n_fbad; return; }
    if (w != R->frame_w() || h != R->frame_h()) {
        ++n_fbad;
        fprintf(stderr, "FRAME SIZE %s: model %ux%u rtl %ux%u\n", why, w, h, R->frame_w(), R->frame_h());
        return;
    }
    const std::vector<uint8_t> &rf = R->frame();
    long nd = 0, first = -1;
    for (size_t i = 0; i < px.size(); ++i)
        if (px[i] != rf[i]) { if (first < 0) first = (long)i; ++nd; }
    if (nd && getenv("TB_RETRY")) {
        uint64_t f1 = R->frames();
        while (R->frames() < f1 + 3) R->clock();
        const std::vector<uint8_t> &r2 = R->frame();
        long n2 = 0;
        for (size_t i = 0; i < px.size(); ++i) n2 += px[i] != r2[i];
        fprintf(stderr, "  retry after 3 frames: %ld bytes differ\n", n2);
    }
    if (nd) {
        ++n_fbad;
        long p = first / 3;
        fprintf(stderr, "FRAME DIFF %s: %ld bytes, first at x=%ld y=%ld model %02x%02x%02x rtl %02x%02x%02x\n",
                why, nd, p % w, p / w, px[p * 3], px[p * 3 + 1], px[p * 3 + 2], rf[p * 3], rf[p * 3 + 1], rf[p * 3 + 2]);
        R->dump_ppm("tb_ragepro_rtl_diff.ppm");
        { FILE *f = fopen("tb_vram_model.bin", "wb"); fwrite(M->vram(), 1, M->vram_size(), f); fclose(f);
          f = fopen("tb_vram_rtl.bin", "wb"); fwrite(R->vram(), 1, R->vram_size(), f); fclose(f);
          fprintf(stderr, "  CRTC_OFF_PITCH %08x GEN_CNTL %08x GEN_TEST %08x CUR %08x %08x %08x\n",
                  M->reg_read(R_CRTC_OFF_PITCH), M->reg_read(R_CRTC_GEN_CNTL), M->reg_read(R_GEN_TEST_CNTL),
                  M->reg_read(R_CUR_OFFSET), M->reg_read(R_CUR_HORZ_VERT_POSN), M->reg_read(R_CUR_HORZ_VERT_OFF)); }
        rename(tmp, "tb_ragepro_model_diff.ppm");
    } else if (!quiet_mode)
        printf("  frame %s: %ux%u identical\n", why, w, h);
}

/* ---------------- trace replay ---------------- */
static int run_trace(const char *path)
{
    FILE *f = fopen(path, "r");
    if (!f) { perror(path); return 1; }
    char line[256];
    long n = 0;
    while (fgets(line, sizeof line, f)) {
        char k[8];
        unsigned a, d;
        if (sscanf(line, "%7s %x %x", k, &a, &d) != 3 || strlen(k) != 3) continue;
        char kind = k[0];
        bool we = k[1] == 'W';
        int size = k[2] - '0';
        if ((kind != 'C' && kind != 'M' && kind != 'I') || (size != 1 && size != 2 && size != 4)) continue;
        acc(kind, we, size, a, we ? d : 0);
        if (++n % 100000 == 0 && !quiet_mode) { printf("  %ld accesses...\n", n); fflush(stdout); }
    }
    fclose(f);
    run_until_quiet(false);
    vram_compare("end of trace");
    if (M->crtc_enabled()) frame_compare(path);
    return 0;
}

/* ---------------- synthetic operations ---------------- */
static uint64_t rng_s = 1;
static uint32_t rnd() { rng_s ^= rng_s << 13; rng_s ^= rng_s >> 7; rng_s ^= rng_s << 17; return (uint32_t)rng_s; }
static uint32_t rr(uint32_t n) { return n ? rnd() % n : 0; }

static const uint32_t BAR0 = 0x81000000u, BAR1 = 0x1000u, BAR2 = 0x82000000u;
static uint32_t bswap(uint32_t x) { return (x >> 24) | ((x >> 8) & 0xFF00u) | ((x << 8) & 0xFF0000u) | (x << 24); }

/* register write of an LE dword through a random path */
static void W(uint32_t off, uint32_t v)
{
    uint32_t a;
    int path = rr(3);
    if (off < 0x100 && path == 0) { acc('I', true, 4, BAR1 + off, bswap(v)); return; }
    if (path == 1) a = BAR2 + ((off >= 0x400) ? (off - 0x400) : (off + 0x400));
    else a = BAR0 + ((off >= 0x400) ? (0x7FF800 + off - 0x400) : (0x7FFC00 + off));
    acc('M', true, 4, a, bswap(v));
}
static uint32_t Rd(uint32_t off) { return bswap(acc('M', false, 4, BAR0 + 0x7FFC00 + off, 0)); }

static uint32_t g_w, g_h, g_bpp, g_pw, g_pitch;

static void set_mode(uint32_t w, uint32_t h, uint32_t pw, bool dac8)
{
    static const uint32_t bpp_of[8] = { 8, 8, 8, 15, 16, 24, 32, 8 };
    g_w = w; g_h = h; g_pw = pw; g_bpp = bpp_of[pw];
    g_pitch = w + 8 * rr(3);
    W(R_CRTC_H_TOTAL_DISP, ((w / 8 - 1) << 16) | ((w + 64) / 8 - 1));
    W(R_CRTC_H_SYNC_STRT_WID, (2u << 16) | ((w + 16) / 8));
    W(R_CRTC_V_TOTAL_DISP, ((h - 1) << 16) | (h + 6 - 1));
    W(R_CRTC_V_SYNC_STRT_WID, (2u << 16) | (h + 2));
    W(R_CRTC_OFF_PITCH, ((g_pitch / 8) << 22) | rr(4));
    W(R_CRTC_GEN_CNTL, (pw << 8) | CRTC_EN | (rr(2) << 24));
    W(R_DAC_CNTL, dac8 ? 0x100 : 0);
    /* engine pitch/offset: sometimes 0 (falls back to the display width) */
    uint32_t dpo = rr(4) ? ((g_pitch / 8) << 22) | rr(3) : 0;
    W(R_DST_OFF_PITCH, dpo);
    W(R_SRC_OFF_PITCH, rr(3) ? dpo : ((g_pitch / 8) << 22) | rr(5));
}

static void random_palette()
{
    acc('I', true, 1, BAR1 + R_DAC_W_INDEX, 0);
    for (int i = 0; i < 256 * 3; ++i) acc('I', true, 1, BAR1 + R_DAC_DATA, rnd() & 0xFF);
    acc('M', true, 1, BAR0 + 0x7FFC00 + R_DAC_MASK, rr(4) ? 0xFF : rnd() & 0xFF);
}

static void random_fb(uint32_t bytes)
{
    for (uint32_t i = 0; i < bytes; i += 4) {
        bool be = rr(2);
        acc('M', true, 4, BAR0 + (be ? RAGEPRO_BAR0_HALF : 0) + i, rnd());
    }
}

static void common_dp()
{
    W(R_DP_FRGD_CLR, rnd());
    W(R_DP_BKGD_CLR, rnd());
    uint32_t wm = rr(3) == 0 ? rnd() : (rr(2) ? 0xFFFFFFFFu : 0);
    W(R_DP_WRITE_MASK, wm);
    W(R_DP_MIX, (rr(16) << 16) | rr(16));
    if (rr(4) == 0) {
        W(R_SC_LEFT, rr(g_w)); W(R_SC_RIGHT, rr(g_w + 40));
        W(R_SC_TOP, rr(g_h));  W(R_SC_BOTTOM, rr(g_h + 20));
    } else {
        W(R_SC_LEFT, 0); W(R_SC_RIGHT, g_w + 200); W(R_SC_TOP, 0); W(R_SC_BOTTOM, g_h + 200);
    }
}

static void trigger(uint32_t x, uint32_t y, uint32_t w, uint32_t h)
{
    switch (rr(4)) {
    case 0: W(R_DST_X, x); W(R_DST_Y, y); W(R_DST_HEIGHT_WIDTH, (h << 16) | w); break;
    case 1: W(R_DST_Y, y); W(R_DST_HEIGHT, h); W(R_DST_X_WIDTH, (x << 16) | w); break;
    case 2: W(R_DST_X_Y, (y << 16) | x); W(R_DST_WIDTH_HEIGHT, (w << 16) | h); break;
    default: W(R_DST_X, x); W(R_DST_Y, y); W(R_DST_WIDTH, w); W(R_DST_HEIGHT, h);
             W(rr(2) ? R_DP_SET_GUI_ENGINE : R_DP_SET_GUI_ENGINE2, rnd()); break;
    }
}

static void op_fill()
{
    common_dp();
    W(R_DP_SRC, ((rr(3) == 0 ? 0 : 1) << 8) | rr(2));
    uint32_t w = 1 + rr(g_w / 2), h = 1 + rr(g_h / 2);
    trigger(rr(g_w + 8), rr(g_h + 8), w, h);
}

static void op_blit()
{
    common_dp();
    W(R_DP_SRC, (DP_SRC_BLIT << 8));
    uint32_t w = 1 + rr(g_w / 2), h = 1 + rr(g_h / 2);
    uint32_t dx = rr(g_w), dy = rr(g_h);
    uint32_t sx = rr(3) ? (dx + rr(9) - 4) & 0x3FF : rr(g_w), sy = rr(3) ? (dy + rr(5) - 2) & 0x1FF : rr(g_h);
    W(R_SRC_X, sx); W(R_SRC_Y, sy);
    W(R_DST_CNTL, rr(4));
    trigger(dx, dy, w, h);
}

static void op_host(bool mono)
{
    common_dp();
    W(R_DP_SRC, (DP_SRC_HOST << 8) | (mono ? rr(2) : DP_SRC_HOST));
    uint32_t w = 1 + rr(mono ? 80 : 40), h = 1 + rr(12);
    trigger(rr(g_w), rr(g_h), w, h);
    uint32_t bpb = (g_bpp + 7) / 8, ppw = 4 / bpb;
    uint32_t words = mono ? h * ((w + 31) / 32) : (w * h + ppw - 1) / ppw;
    for (uint32_t i = 0; i < words; ++i) {
        uint32_t off = R_HOST_DATA0 + 4 * rr(16);
        if (rr(8) == 0) {                      /* split into two half writes (partial lanes) */
            uint32_t v = rnd();
            acc('M', true, 2, BAR0 + 0x7FFC00 + off, bswap(v) >> 16);
            acc('M', true, 2, BAR0 + 0x7FFC00 + off + 2, bswap(v) & 0xFFFF);
        } else
            W(off, rnd());
    }
}

static void op_regs()
{
    /* plain storage, partial and unaligned accesses, read back */
    static const uint32_t pick[] = { 0x080, 0x084, 0x0A0, 0x0AC, 0x0B0, 0x1B4, 0x330, 0x4C0, 0x4C8, 0x500, 0x704,
                                     R_CLOCK_CNTL, R_GP_IO, R_DAC_REGS, R_CRTC_INT_CNTL, R_CNFG_CHIP_ID,
                                     R_CNFG_STAT0, R_FIFO_STAT, R_GUI_STAT, R_CRTC_VLINE_CRNT, R_GEN_TEST_CNTL };
    uint32_t off = rr(5) ? pick[rr(sizeof pick / sizeof pick[0])] : (rr(0x800) & ~3u);
    if (off == R_GEN_TEST_CNTL || off == R_CRTC_GEN_CNTL || off == R_CRTC_H_TOTAL_DISP ||
        off == R_CRTC_V_TOTAL_DISP || off == R_CRTC_OFF_PITCH || is_trigger(off) || off == R_DAC_CNTL ||
        (off >= 0x060 && off <= 0x070) || (off >= 0x100 && off < 0x340))
        off = 0x084;
    int size = 1 << rr(3);
    uint32_t a = BAR0 + ((off >= 0x400) ? 0x7FF800 + off - 0x400 : 0x7FFC00 + off) + rr(4);
    if (rr(2)) acc('M', true, size, a, rnd());
    acc('M', false, 1 << rr(3), a, 0);
    if (off < 0x100 && rr(2)) acc('I', false, 1 << rr(3), BAR1 + off + rr(4), 0);
    if (rr(4) == 0) {                          /* PLL */
        uint32_t i = rr(64);
        acc('I', true, 1, BAR1 + R_CLOCK_CNTL + 1, (i << 2) | 2);
        acc('I', true, 1, BAR1 + R_CLOCK_CNTL + 2, rnd() & 0xFF);
        acc('I', true, 1, BAR1 + R_CLOCK_CNTL + 1, (rr(64) << 2));
        acc('I', false, 1, BAR1 + R_CLOCK_CNTL + 2, 0);
    }
    if (rr(4) == 0) {                          /* palette readback */
        acc('I', true, 1, BAR1 + R_DAC_R_INDEX, rnd() & 0xFF);
        for (int i = 0; i < 4; ++i) acc('I', false, 1, BAR1 + R_DAC_DATA, 0);
        acc('M', false, 4, BAR0 + 0x7FFC00 + R_DAC_REGS + rr(4), 0);
    }
    if (rr(4) == 0) {                          /* monitor sense */
        acc('I', true, 1, BAR1 + R_GP_IO + 3, rnd() & 0x31);
        acc('I', true, 1, BAR1 + R_GP_IO + 1, rnd() & 0x31);
        acc('I', false, 1, BAR1 + R_GP_IO + 1, 0);
    }
}

static void op_fb()
{
    uint32_t vs = M->vram_size();
    int size = 1 << rr(3);
    uint32_t o = rr(8) == 0 ? vs - rr(8) : rr(vs);
    if (rr(16) == 0) o = vs + rr(64);         /* beyond VRAM: master abort */
    uint32_t a = BAR0 + (rr(2) ? RAGEPRO_BAR0_HALF : 0) + o;
    if (rr(2)) acc('M', true, size, a, rnd());
    acc('M', false, 1 << rr(3), a, 0);
}

static void op_cfg()
{
    uint8_t o = (uint8_t)rr(256);
    int size = 1 << rr(3);
    if (o == 0x04 || o == 0x05 || (o >= 0x10 && o < 0x1C)) o = 0x40 + rr(0xC0);   /* keep the BARs */
    if (rr(2)) acc('C', true, size, o, rnd());
    acc('C', false, 1 << rr(3), o, 0);
}

static void op_cursor()
{
    uint32_t base = (rr(0x8000) + 0x100) & ~7u;
    for (int i = 0; i < 64 * 16; i += 4) acc('M', true, 4, BAR0 + base * 8 / 8 + i, rnd());
    W(R_CUR_OFFSET, base / 8);
    W(R_CUR_CLR0, rnd()); W(R_CUR_CLR1, rnd());
    W(R_CUR_HORZ_VERT_POSN, (rr(g_h + 16) << 16) | rr(g_w + 16));
    W(R_CUR_HORZ_VERT_OFF, (rr(64) << 16) | rr(64));
    W(R_GEN_TEST_CNTL, rr(4) ? 0x80 : 0);
}

static int run_synth(uint32_t seed, long ops)
{
    rng_s = seed ? seed : 1;
    for (int i = 0; i < 10; ++i) rnd();
    /* config: identity, BAR sizing, enable */
    for (int o = 0; o < 0x40; o += 4) acc('C', false, 4, o, 0);
    acc('C', true, 4, 0x10, 0xFFFFFFFFu); acc('C', false, 4, 0x10, 0);
    acc('C', true, 4, 0x14, 0xFFFFFFFFu); acc('C', false, 4, 0x14, 0);
    acc('C', true, 4, 0x18, 0xFFFFFFFFu); acc('C', false, 4, 0x18, 0);
    acc('C', true, 4, 0x10, bswap(BAR0));
    acc('C', true, 4, 0x14, bswap(BAR1 | 1));
    acc('C', true, 4, 0x18, bswap(BAR2));
    acc('M', false, 4, BAR0, 0);                 /* decode off: abort */
    acc('C', true, 2, 0x04, 0x0300);             /* I/O + memory (byte at 04 = 0x03) */
    for (int o = 0; o < 0x40; o += 4) acc('C', false, 4, o, 0);

    static const uint32_t pws[] = { 2, 3, 4, 5, 6 };
    long per = ops / 5 + 1;
    for (int m = 0; m < 5; ++m) {
        uint32_t pw = pws[m];
        set_mode(64 + 8 * rr(12), 32 + rr(32), pw, rr(2));
        random_palette();
        random_fb(g_pitch * (g_h + 4) * 4);
        frame_compare("after random fill of the framebuffer");
        for (long i = 0; i < per; ++i) {
            switch (rr(10)) {
            case 0: case 1: op_fill(); break;
            case 2: case 3: op_blit(); break;
            case 4: op_host(true); break;
            case 5: op_host(false); break;
            case 6: op_regs(); break;
            case 7: op_fb(); break;
            case 8: op_cfg(); break;
            default: if (rr(3) == 0) op_cursor(); else op_fill(); break;
            }
        }
        char why[64];
        snprintf(why, sizeof why, "pix width %u after %ld ops", pw, per);
        run_until_quiet(false);
        vram_compare(why);
        frame_compare(why);
        if (rr(2)) { op_cursor(); W(R_GEN_TEST_CNTL, 0x80); frame_compare("cursor"); }
        W(R_GEN_TEST_CNTL, 0);
        W(R_CRTC_GEN_CNTL, (pw << 8) | CRTC_EN | CRTC_DISPLAY_DIS);
        frame_compare("display disabled");
    }
    /* sweep every register dword (no DAC data pop: lane 1 of DAC_REGS skipped) */
    run_until_quiet(true);
    for (uint32_t off = 0; off < 0x800; off += 4) {
        uint32_t a = BAR0 + ((off >= 0x400) ? 0x7FF800 + off - 0x400 : 0x7FFC00 + off);
        if (off == R_DAC_REGS) { acc('M', false, 1, a, 0); acc('M', false, 2, a + 2, 0); }
        else acc('M', false, 4, a, 0);
    }
    return 0;
}

/* engine throughput: clocks per operation at 640x480 (VRAM latency as -l) */
static uint64_t c0;
static void mark() { c0 = R->cycles(); }
static uint64_t timed(const char *what, uint32_t pixels)
{
    run_until_quiet(true);
    uint64_t c = R->cycles() - c0;
    printf("  %-34s %9llu clocks  %.2f clocks/pixel\n", what, (unsigned long long)c, (double)c / pixels);
    return c;
}
static int run_perf()
{
    run_synth(7, 0);                             /* config + a random mode */
    for (uint32_t pw : { 2u, 4u, 6u }) {
        set_mode(640, 480, pw, true);
        W(R_DST_OFF_PITCH, (640 / 8) << 22); W(R_SRC_OFF_PITCH, (640 / 8) << 22);
        W(R_SC_LEFT, 0); W(R_SC_RIGHT, 4095); W(R_SC_TOP, 0); W(R_SC_BOTTOM, 4095);
        W(R_DP_WRITE_MASK, 0xFFFFFFFFu);
        printf(" pix width %u:\n", pw);
        W(R_DP_MIX, 0x00070007); W(R_DP_SRC, 0x100); W(R_DP_FRGD_CLR, 0x12345678);
        W(R_DST_X, 0); W(R_DST_Y, 0); mark(); W(R_DST_HEIGHT_WIDTH, (480u << 16) | 640u);
        timed("fill 640x480, copy", 640 * 480);
        W(R_DP_MIX, 0x00050005);
        mark(); W(R_DST_HEIGHT_WIDTH, (480u << 16) | 640u);
        timed("fill 640x480, xor", 640 * 480);
        W(R_DP_MIX, 0x00070007); W(R_DP_SRC, 0x300); W(R_DST_CNTL, 3);
        W(R_SRC_X, 0); W(R_SRC_Y, 8); W(R_DST_X, 16); W(R_DST_Y, 0);
        mark(); W(R_DST_HEIGHT_WIDTH, (400u << 16) | 600u);
        timed("blit 600x400 (window drag)", 600 * 400);
        W(R_DP_SRC, 0x200); W(R_DST_X, 0); W(R_DST_Y, 0);
        mark(); W(R_DST_HEIGHT_WIDTH, (16u << 16) | 640u);
        for (uint32_t i = 0; i < 16 * 20; ++i) W(R_HOST_DATA0, rnd());
        timed("mono expand 640x16 (text)", 640 * 16);
    }
    return 0;
}

int main(int argc, char **argv)
{
    Verilated::commandArgs(argc, argv);
    uint32_t mb = 2;
    int lat = 1;
    int i = 1;
    for (; i < argc && argv[i][0] == '-'; ++i) {
        if (!strcmp(argv[i], "-v") && i + 1 < argc) mb = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-l") && i + 1 < argc) lat = atoi(argv[++i]);
        else if (!strcmp(argv[i], "-q")) quiet_mode = true;
    }
    if (i >= argc) {
        fprintf(stderr, "usage: %s [-v mb] [-l lat] [-q] synth [seed] [ops] | trace <file>...\n", argv[0]);
        return 1;
    }
    M = new RagePro;
    M->init(nullptr, mb << 20);
    M->set_monitor(6, 0x2B);
    R = new RageProRTL(mb << 20);
    R->set_sense(6, 0x2B);
    R->set_vram_latency(lat);
    if (R->vram_size() != M->vram_size()) { fprintf(stderr, "tb: VRAM size mismatch (RTL built for another size?)\n"); }

    if (!strcmp(argv[i], "synth")) {
        uint32_t seed = i + 1 < argc ? (uint32_t)strtoul(argv[i + 1], 0, 0) : 1;
        long ops = i + 2 < argc ? atol(argv[i + 2]) : 2000;
        run_synth(seed, ops);
    } else if (!strcmp(argv[i], "perf")) {
        run_perf();
    } else if (!strcmp(argv[i], "trace")) {
        for (int k = i + 1; k < argc; ++k) run_trace(argv[k]);
    } else { fprintf(stderr, "unknown mode %s\n", argv[i]); return 1; }

    printf("tb_ragepro: %ld accesses, %ld reads compared (%ld masked), %ld mismatches; "
           "VRAM compares %ld (%ld diff); frames %ld (%ld diff); RTL %llu clocks, %llu frames, %llu underflows\n",
           n_acc, n_rd, n_masked, n_bad, n_vcmp, n_vbad, n_fcmp, n_fbad,
           (unsigned long long)R->cycles(), (unsigned long long)R->frames(),
           (unsigned long long)R->underflows());
    bool ok = !n_bad && !n_vbad && !n_fbad;
    printf("%s\n", ok ? "PASS" : "FAIL");
    delete R;
    delete M;
    return ok ? 0 : 1;
}
