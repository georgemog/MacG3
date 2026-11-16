/*
 * tb_blocks.cpp -- Phase 2 per-block checks (TEST_PLAN P2-1) on the
 * Verilated macg3_top, through the same sim_top API g3cpu uses.
 *
 *   cd sim && make tb
 *
 * Covers: Grackle config (IDs, BAR sizing, MPC106 registers, sub-word
 * access), Gossamer machine ID, Heathrow ID / PIC (mask, events, clear,
 * VIA source 18 -> irq_out), VIA T1/T2 and IFR/IER, Cuda handshake
 * (sync, pseudo commands, PRAM, RTC set/get/advance, I2C SPD and absent
 * device), NVRAM byte R/W, ESCC TX/RX polling, PRAM/RTC backdoor, PIC
 * Mac OS mode (IntMode clear-all, levels, both-edge events), MESH empty bus
 * (ID, reset, arbitrate, selection timeout, PIC source 12), AWACS Screamer
 * status, TDA7433 on I2C, DBDMA channel control/status.
 */
#include "sim_top.h"
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

uint32_t ppc_cpu_get_pc(int) { return 0; }        /* sim_top trace hooks */
uint32_t ppc_cpu_get_gpr(int, int) { return 0; }

static int fails = 0, checks = 0;
#define CHECK(cond, ...) do { ++checks; if (!(cond)) { ++fails; \
    printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); } } while (0)

static uint32_t rd(uint32_t pa, int size) { uint64_t v = 0; sim_top_read(pa, &v, size); return (uint32_t)v; }
static void     wr(uint32_t pa, uint32_t v, int size) { sim_top_write(pa, v, size); }
static void     clocks(uint32_t n) { while (n) { uint32_t k = n > 100000 ? 100000 : n; sim_top_poll_irq(k); n -= k; } }

static uint32_t bswap(uint32_t v) { return (v >> 24) | ((v >> 8) & 0xFF00) | ((v << 8) & 0xFF0000) | (v << 24); }

/* PCI config: CONFIG_ADDR is written with stwbrx in the ROM, i.e. the bus
   value is the byte-swapped CF8 word. */
static void cfg_sel(int dev, int reg) { wr(0xFEC00000, bswap(0x80000000u | (dev << 11) | (reg & 0xFC)), 4); }
static uint32_t cfg_rd(int dev, int reg) { cfg_sel(dev, reg); return bswap(rd(0xFEE00000, 4)); }
static void cfg_wr(int dev, int reg, uint32_t v) { cfg_sel(dev, reg); wr(0xFEE00000, bswap(v), 4); }

/* ---------------- VIA / Cuda host side ---------------- */
static const uint32_t VIA = 0xF3016000;
#define VREG(n) (VIA + (n) * 0x200)
enum { vB = 0, vDIRB = 2, vT1CL = 4, vT1CH = 5, vT2CL = 8, vT2CH = 9, vSR = 10, vACR = 11, vIFR = 13, vIER = 14 };
enum { TREQ = 0x08, BACK = 0x10, TIP = 0x20 };

static bool wait_sr(int max_polls = 2000)
{
    for (int i = 0; i < max_polls; ++i) {
        if (rd(VREG(vIFR), 1) & 0x04) return true;
        clocks(200);
    }
    return false;
}

static bool cuda_send_recv(const std::vector<uint8_t> &pkt, std::vector<uint8_t> &resp)
{
    resp.clear();
    /* send */
    wr(VREG(vACR), rd(VREG(vACR), 1) | 0x10, 1);
    wr(VREG(vSR), pkt[0], 1);
    wr(VREG(vB), rd(VREG(vB), 1) & ~TIP, 1);            /* assert TIP */
    if (!wait_sr()) return false;
    rd(VREG(vSR), 1);
    for (size_t i = 1; i < pkt.size(); ++i) {
        wr(VREG(vSR), pkt[i], 1);
        wr(VREG(vB), rd(VREG(vB), 1) ^ BACK, 1);        /* toggle byte ack */
        if (!wait_sr()) return false;
        rd(VREG(vSR), 1);
    }
    wr(VREG(vACR), rd(VREG(vACR), 1) & ~0x10, 1);
    wr(VREG(vB), rd(VREG(vB), 1) | TIP | BACK, 1);       /* end of command */
    if (!wait_sr()) return false;
    rd(VREG(vSR), 1);                                    /* idle dummy byte */
    /* wait for TREQ (response) */
    int n = 0;
    while (rd(VREG(vB), 1) & TREQ) { if (++n > 2000) return false; clocks(200); }
    wr(VREG(vB), rd(VREG(vB), 1) & ~TIP, 1);             /* start read */
    for (int i = 0; i < 64; ++i) {
        if (!wait_sr()) return false;
        resp.push_back((uint8_t)rd(VREG(vSR), 1));
        if (rd(VREG(vB), 1) & TREQ) break;               /* last byte */
        wr(VREG(vB), rd(VREG(vB), 1) ^ BACK, 1);
    }
    wr(VREG(vB), rd(VREG(vB), 1) | TIP | BACK, 1);
    wait_sr();
    rd(VREG(vSR), 1);
    return true;
}

/* read an unsolicited Cuda packet (TREQ asserted by Cuda) */
static bool cuda_read_async(std::vector<uint8_t> &resp)
{
    resp.clear();
    if (rd(VREG(vB), 1) & TREQ) return false;
    wr(VREG(vACR), rd(VREG(vACR), 1) & ~0x10, 1);
    rd(VREG(vSR), 1);
    wr(VREG(vB), rd(VREG(vB), 1) & ~TIP, 1);
    for (int i = 0; i < 64; ++i) {
        if (!wait_sr()) return false;
        resp.push_back((uint8_t)rd(VREG(vSR), 1));
        if (rd(VREG(vB), 1) & TREQ) break;
        wr(VREG(vB), rd(VREG(vB), 1) ^ BACK, 1);
    }
    wr(VREG(vB), rd(VREG(vB), 1) | TIP | BACK, 1);
    wait_sr();
    rd(VREG(vSR), 1);
    return true;
}

/* open-ended read: take n data bytes after the 3-byte header */
static bool cuda_read_n(const std::vector<uint8_t> &pkt, int n, std::vector<uint8_t> &resp)
{
    resp.clear();
    wr(VREG(vACR), rd(VREG(vACR), 1) | 0x10, 1);
    wr(VREG(vSR), pkt[0], 1);
    wr(VREG(vB), rd(VREG(vB), 1) & ~TIP, 1);
    if (!wait_sr()) return false;
    rd(VREG(vSR), 1);
    for (size_t i = 1; i < pkt.size(); ++i) {
        wr(VREG(vSR), pkt[i], 1);
        wr(VREG(vB), rd(VREG(vB), 1) ^ BACK, 1);
        if (!wait_sr()) return false;
        rd(VREG(vSR), 1);
    }
    wr(VREG(vACR), rd(VREG(vACR), 1) & ~0x10, 1);
    wr(VREG(vB), rd(VREG(vB), 1) | TIP | BACK, 1);
    if (!wait_sr()) return false;
    rd(VREG(vSR), 1);
    int k = 0;
    while (rd(VREG(vB), 1) & TREQ) { if (++k > 2000) return false; clocks(200); }
    wr(VREG(vB), rd(VREG(vB), 1) & ~TIP, 1);
    for (int i = 0; i < 3 + n; ++i) {
        if (!wait_sr()) return false;
        resp.push_back((uint8_t)rd(VREG(vSR), 1));
        wr(VREG(vB), rd(VREG(vB), 1) ^ BACK, 1);
    }
    wr(VREG(vB), rd(VREG(vB), 1) | TIP | BACK, 1);
    wait_sr();
    rd(VREG(vSR), 1);
    return true;
}

static std::string hex(const std::vector<uint8_t> &v)
{
    std::string s; char b[4];
    for (uint8_t x : v) { snprintf(b, sizeof b, "%02x ", x); s += b; }
    return s;
}

int main()
{
    sim_top_init();

    /* ---- Grackle ---- */
    CHECK(cfg_rd(0x00, 0x00) == 0x00021057, "MPC106 id %08x", cfg_rd(0x00, 0x00));
    CHECK(cfg_rd(0x00, 0x08) == 0x06000040, "MPC106 class %08x", cfg_rd(0x00, 0x08));
    CHECK(cfg_rd(0x10, 0x00) == 0x0010106B, "Heathrow id %08x", cfg_rd(0x10, 0x00));
    CHECK(cfg_rd(0x01, 0x00) == 0xFFFFFFFF, "dev 1 must be absent");
    CHECK(cfg_rd(0x12, 0x00) == 0xFFFFFFFF, "Rage Pro absent in Phase 2");
    cfg_wr(0x00, 0xA0, 0x00000001);
    CHECK(cfg_rd(0x00, 0xA0) == 0x00000001, "MBER %08x", cfg_rd(0x00, 0xA0));
    cfg_wr(0x00, 0x80, 0x00FFFFFF);
    CHECK(cfg_rd(0x00, 0x80) == 0x00FFFFFF, "MSAR1");
    cfg_wr(0x00, 0x00, 0x12345678);
    CHECK(cfg_rd(0x00, 0x00) == 0x00021057, "ID must be read-only");
    cfg_sel(0x00, 0xA8);
    CHECK(rd(0xFEE00000 + 3, 1) == 0xFF, "PICR1 byte 3 (sub-word read) %02x", rd(0xFEE00003, 1));
    cfg_wr(0x10, 0x10, 0xFFFFFFFF);
    CHECK(cfg_rd(0x10, 0x10) == 0xFFF80000, "Heathrow BAR sizing %08x", cfg_rd(0x10, 0x10));
    cfg_wr(0x10, 0x10, 0xF3000000);
    CHECK(cfg_rd(0x10, 0x10) == 0xF3000000, "Heathrow BAR");

    /* ---- machine ID, Heathrow ID ---- */
    CHECK(rd(0xFF000004, 2) == 0xBF3D, "machine id %04x", rd(0xFF000004, 2));
    CHECK(rd(0xF3000034, 4) == 0xF0701070, "Heathrow ID %08x", rd(0xF3000034, 4));
    CHECK(rd(0xF3000035, 1) == 0x70 && rd(0xF3000036, 1) == 0x10 && rd(0xF3000036, 2) == 0x1070,
          "Heathrow ID sub-word reads");

    /* ---- NVRAM ---- */
    wr(0xF3060000 + 0x1234 * 16, 0xA5, 1);
    CHECK(rd(0xF3060000 + 0x1234 * 16, 1) == 0xA5, "NVRAM byte");

    /* ---- ESCC ---- */
    CHECK(rd(0xF3013020, 1) & 0x04, "ESCC RR0 TxEmpty");
    CHECK(!(rd(0xF3013020, 1) & 0x01), "ESCC RR0 no Rx");
    wr(0xF3013020, 0x01, 1);                       /* point to RR1 */
    CHECK(rd(0xF3013020, 1) == 0x01, "ESCC RR1 all sent");
    CHECK(rd(0xF3013020, 1) & 0x04, "ESCC pointer back to RR0");
    wr(0xF3013030, 'X', 1);                         /* goes to stderr */

    /* ---- VIA timers, IFR/IER, PIC ---- */
    wr(VREG(vDIRB), 0x30, 1);
    wr(VREG(vB), TIP | BACK, 1);
    wr(VREG(vIER), 0x7F, 1);                        /* all off */
    CHECK(rd(VREG(vIER), 1) == 0x80, "IER reads bit 7 set");
    wr(VREG(vACR), 0x00, 1);                        /* T1 one-shot */
    wr(VREG(vT1CL), 100, 1);
    wr(VREG(vT1CH), 0, 1);
    CHECK(!(rd(VREG(vIFR), 1) & 0x40), "T1 flag clear after load");
    clocks(85 * 110);
    CHECK(rd(VREG(vIFR), 1) & 0x40, "T1 flag after 100 VIA ticks");
    CHECK(!(rd(VREG(vIFR), 1) & 0x80), "IFR7 = 0 while T1 disabled");
    rd(VREG(vT1CL), 1);
    CHECK(!(rd(VREG(vIFR), 1) & 0x40), "T1CL read clears T1 flag");
    wr(VREG(vT2CL), 50, 1);
    wr(VREG(vT2CH), 0, 1);
    clocks(85 * 60);
    CHECK(rd(VREG(vIFR), 1) & 0x20, "T2 flag after 50 VIA ticks");
    wr(VREG(vIFR), 0x20, 1);
    /* T1 IRQ through the PIC (VIA = source 18 of group 1) */
    wr(0xF3000024, bswap(1u << 18), 4);             /* mask1 */
    wr(VREG(vIER), 0x80 | 0x40, 1);
    wr(VREG(vT1CL), 10, 1);
    wr(VREG(vT1CH), 0, 1);
    CHECK(sim_top_poll_irq(85 * 20) == 1, "T1 -> VIA -> PIC -> irq_out");
    CHECK(bswap(rd(0xF3000020, 4)) & (1u << 18), "PIC events1 bit 18");
    rd(VREG(vT1CL), 1);
    wr(0xF3000028, bswap(1u << 18), 4);             /* clear */
    CHECK(sim_top_poll_irq(4) == 0, "irq_out drops after T1 ack + PIC clear");

    /* PIC in Mac OS mode (IntMode = mask1[31]), as the NanoKernel uses it:
     * ack with bit 31 to IntClear1 (clears all events), dispatch on levels;
     * events latch on both edges */
    wr(0xF3000024, bswap(0x80000000u | (1u << 18)), 4);
    CHECK(bswap(rd(0xF3000014, 4)) == 0x80000000u, "IntMode mirrored into mask2");
    wr(VREG(vT1CL), 10, 1);
    wr(VREG(vT1CH), 0, 1);
    CHECK(sim_top_poll_irq(85 * 20) == 1, "IntMode: T1 -> irq_out");
    CHECK(bswap(rd(0xF300002C, 4)) & (1u << 18), "IntMode: levels1 bit 18 while VIA line high");
    wr(0xF3000028, bswap(0x80000000u), 4);           /* clear all */
    CHECK(sim_top_poll_irq(4) == 0, "IntMode: clear bit 31 drops irq_out, line still high");
    rd(VREG(vT1CL), 1);                              /* VIA ack: line falls */
    CHECK(sim_top_poll_irq(4) == 1, "IntMode: falling edge latches an event");
    CHECK(!(bswap(rd(0xF300002C, 4)) & (1u << 18)), "IntMode: levels1 bit 18 low after ack");
    wr(0xF3000028, bswap(0x80000000u), 4);
    CHECK(sim_top_poll_irq(4) == 0, "IntMode: clear all again");
    wr(0xF3000024, 0, 4);
    wr(VREG(vIER), 0x40, 1);

    /* ---- MESH (empty bus), PIC source 12 ---- */
    {
        const uint32_t M = 0xF3010000;
        CHECK(rd(M + 0xE0, 1) == 4, "MESH ID %02x", rd(M + 0xE0, 1));
        wr(0xF3000024, bswap(1u << 12), 4);
        wr(M + 0x90, 0x07, 1);                       /* int mask */
        wr(M + 0x30, 0x0E, 1);                       /* ResetMesh */
        CHECK(rd(M + 0xA0, 1) == 0x01, "MESH ResetMesh -> CMD_DONE");
        wr(M + 0x90, 0x07, 1);                       /* reset cleared the mask */
        CHECK(sim_top_poll_irq(4) == 1, "MESH -> PIC 12 -> irq_out");
        wr(M + 0xA0, 0x07, 1);
        wr(0xF3000028, bswap(1u << 12), 4);
        CHECK(sim_top_poll_irq(4) == 0, "MESH interrupt clear");
        wr(M + 0x30, 0x01, 1);                       /* Arbitrate */
        CHECK(rd(M + 0xA0, 1) == 0x01, "MESH Arbitrate won");
        wr(M + 0xA0, 0x07, 1);
        wr(M + 0xC0, 0x03, 1);                       /* dest ID 3 */
        wr(M + 0x30, 0x02, 1);                       /* Select */
        CHECK(rd(M + 0xA0, 1) == 0x00, "MESH Select pending");
        clocks(5000);
        CHECK(rd(M + 0xA0, 1) == 0x03 && rd(M + 0x70, 1) == 0x01,
              "MESH Select: selection timeout (int %02x exc %02x)", rd(M + 0xA0, 1), rd(M + 0x70, 1));
        wr(M + 0xA0, 0x07, 1);
        CHECK(rd(M + 0xA0, 1) == 0 && rd(M + 0x70, 1) == 0, "MESH exception cleared");
        wr(0xF3000028, bswap(1u << 12), 4);
        wr(M + 0x90, 0x00, 1);
        wr(0xF3000024, 0, 4);
    }

    /* ---- AWACS (Screamer) status, DBDMA channel registers ---- */
    CHECK(rd(0xF3014020, 4) == 0x00314000, "AWACS status (Screamer) %08x", rd(0xF3014020, 4));
    wr(0xF3014010, 0x08220000, 4);
    CHECK(rd(0xF3014010, 4) == 0x08220000, "AWACS codec ctrl reads back");
    wr(0xF300880C, 0x2000E0FF, 4);                    /* audio out CommandPtrLo */
    CHECK(rd(0xF300880C, 4) == 0x2000E0FF, "DBDMA ch8 CommandPtrLo");
    wr(0xF3008800, 0x008000F0, 4);                    /* mask f000, set RUN */
    CHECK(rd(0xF3008804, 4) == 0x00800000, "DBDMA ch8 status RUN %08x", rd(0xF3008804, 4));
    CHECK(rd(0xF3008704, 4) == 0, "DBDMA ch7 status untouched");
    wr(0xF3008800, 0x000000F0, 4);                    /* clear RUN */
    CHECK(rd(0xF3008804, 4) == 0, "DBDMA ch8 status cleared");

    /* ---- Cuda ---- */
    std::vector<uint8_t> r;
    /* sync like the ROM: TIP negated, byte ack low then high */
    wr(VREG(vB), (rd(VREG(vB), 1) | TIP) & ~BACK, 1);
    clocks(85 * 10);
    CHECK(!(rd(VREG(vB), 1) & TREQ), "TREQ asserted on attention");
    wr(VREG(vB), rd(VREG(vB), 1) | BACK, 1);
    clocks(85 * 10);
    CHECK(rd(VREG(vB), 1) & TREQ, "TREQ negated when idle");
    wait_sr(); rd(VREG(vSR), 1);

    CHECK(cuda_send_recv({0x01, 0x09, 0xB0, 0x00, 0x00, 0x00}, r) && r.size() >= 3 && r[0] == 1 && r[2] == 0x09,
          "SET_REAL_TIME -> %s", hex(r).c_str());
    CHECK(cuda_send_recv({0x01, 0x03}, r) && r.size() == 7 && r[0] == 1 && r[2] == 0x03 && r[3] == 0xB0,
          "GET_REAL_TIME -> %s", hex(r).c_str());
    uint32_t t0 = (r[3] << 24) | (r[4] << 16) | (r[5] << 8) | r[6];
    clocks(66820000 + 1000000);                      /* > 1 s of bus clocks */
    CHECK(cuda_send_recv({0x01, 0x03}, r) && r.size() == 7, "GET_REAL_TIME 2");
    uint32_t t1 = (r[3] << 24) | (r[4] << 16) | (r[5] << 8) | r[6];
    CHECK(t1 == t0 + 1, "RTC advanced 1 s: %08x -> %08x", t0, t1);
    /* one-second mode 3: first packet carries the time, the next is a tick */
    CHECK(cuda_send_recv({0x01, 0x1B, 0x03}, r) && r.size() >= 3 && r[0] == 1 && r[2] == 0x1B,
          "ONE_SECOND_MODE 3 -> %s", hex(r).c_str());
    clocks(66820000 + 1000000);
    CHECK(cuda_read_async(r) && r.size() == 7 && r[0] == 1 && r[2] == 0x03,
          "one-second packet (full) -> %s", hex(r).c_str());
    {
        uint32_t tt = (r.size() == 7) ? (uint32_t)(r[3] << 24 | r[4] << 16 | r[5] << 8 | r[6]) : 0;
        clocks(66820000 + 1000000);
        bool want_full = ((tt + 1) & 3) == 0;
        CHECK(cuda_read_async(r) && (want_full ? r.size() == 7 : (r.size() == 1 && r[0] == 0x03)),
              "one-second packet (tick) -> %s", hex(r).c_str());
    }
    CHECK(cuda_send_recv({0x01, 0x1B, 0x00}, r) && r.size() >= 3, "ONE_SECOND_MODE off");
    clocks(66820000 + 1000000);
    CHECK(rd(VREG(vB), 1) & TREQ, "no one-second packet when off");

    CHECK(cuda_send_recv({0x01, 0x0C, 0x00, 0x10, 0x5A, 0xC3}, r) && r.size() == 3 && r[2] == 0x0C,
          "WRITE_PRAM -> %s", hex(r).c_str());
    CHECK(cuda_read_n({0x01, 0x07, 0x00, 0x10}, 2, r) && r.size() == 5 && r[3] == 0x5A && r[4] == 0xC3,
          "READ_PRAM -> %s", hex(r).c_str());
    CHECK(cuda_send_recv({0x01, 0x42}, r) && r.size() == 4 && r[0] == 2 && r[1] == 2,
          "unknown pseudo -> error %s", hex(r).c_str());
    CHECK(cuda_send_recv({0x00, 0x2C}, r) && r.size() == 3 && r[0] == 0 && r[1] == 0x82,
          "ADB talk -> timeout %s", hex(r).c_str());
    /* SPD byte 2..5 of DIMM 1 (I2C 0x57 -> 0xAE/0xAF) */
    CHECK(cuda_read_n({0x01, 0x25, 0xAE, 0x02, 0xAF}, 4, r) && r.size() == 7 &&
          r[3] == 0x04 && r[4] == 12 && r[5] == 10 && r[6] == 1, "SPD -> %s", hex(r).c_str());
    /* TDA7433 audio processor (I2C 0x45 -> 0x8A/0x8B): sub-address 1, write, read back */
    CHECK(cuda_send_recv({0x01, 0x22, 0x8A, 0x01, 0x6F}, r) && r.size() >= 3 && r[0] == 1 && r[1] == 0,
          "TDA7433 write -> %s", hex(r).c_str());
    CHECK(cuda_read_n({0x01, 0x25, 0x8A, 0x01, 0x8B}, 1, r) && r.size() >= 4 && r[3] == 0x6F,
          "TDA7433 read back -> %s", hex(r).c_str());
    CHECK(cuda_send_recv({0x01, 0x25, 0xAC, 0x02, 0xAD}, r) && r.size() == 4 && r[0] == 2 && r[1] == 5,
          "absent DIMM -> I2C error %s", hex(r).c_str());

    /* ---- backdoor ---- */
    const char *tf = getenv("TB_PRAM_FILE");
    if (tf) {
        CHECK(sim_top_pram_save(tf) == 0, "pram save");
        FILE *f = fopen(tf, "rb");
        uint8_t img[260] = {0};
        if (f) { fread(img, 1, sizeof img, f); fclose(f); }
        CHECK(img[0x10] == 0x5A && img[0x11] == 0xC3, "PRAM image bytes");
        CHECK(img[256] == 0xB0, "RTC in image");
    }

    sim_top_done();
    printf("\n%d checks, %d failed\n", checks, fails);
    return fails ? 1 : 0;
}
