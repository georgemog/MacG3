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
 * device), NVRAM byte R/W, ESCC TX/RX polling and legacy/MacRISC decode, PRAM/RTC backdoor, PIC
 * Mac OS mode (IntMode clear-all, levels, both-edge events), MESH empty bus
 * (ID, reset, arbitrate, selection timeout, PIC source 12), AWACS Screamer
 * status, TDA7433 on I2C, DBDMA engine (register model, OUTPUT to the
 * AWACS at the sample rate with descriptor write-back and the PIC DMA
 * interrupt, NOP branch, STORE/LOAD_QUAD, wait, invalid command -> DEAD,
 * input channel without a device), ADB keyboard + mouse (Talk/Listen
 * R0/R2/R3, address and handler changes, SendReset, clamping, autopoll).
 */
#include "sim_top.h"
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

uint32_t ppc_cpu_get_pc(int) { return 0; }        /* sim_top trace hooks */
uint32_t ppc_cpu_get_gpr(int, int) { return 0; }

/* guest memory the DBDMA master sees (PearPC globals in the real sim) */
static unsigned char tb_ram[0x10000];
unsigned char *gMemory = tb_ram;
unsigned int   gMemorySize = sizeof tb_ram;
unsigned char *gBusRom = nullptr;
unsigned int   gBusRomPA = 0xFFC00000u;
unsigned int   gBusRomSize = 0;

static void le16(uint32_t a, uint16_t v) { tb_ram[a] = v; tb_ram[a + 1] = v >> 8; }
static void le32(uint32_t a, uint32_t v) { le16(a, v); le16(a + 2, v >> 16); }
static uint16_t gle16(uint32_t a) { return tb_ram[a] | tb_ram[a + 1] << 8; }
static uint32_t gle32(uint32_t a) { return gle16(a) | (uint32_t)gle16(a + 2) << 16; }
static void desc(uint32_t a, uint16_t cmd, uint16_t req, uint32_t addr, uint32_t dep)
{
    le16(a, req); le16(a + 2, cmd); le32(a + 4, addr); le32(a + 8, dep); le32(a + 12, 0);
}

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
    /* ---- Rage Pro (dev 0x12, the C++ model behind macg3_top's pci_* port) ---- */
    CHECK(cfg_rd(0x12, 0x00) == 0x47501002, "Rage Pro id %08x", cfg_rd(0x12, 0x00));
    CHECK(cfg_rd(0x12, 0x08) == 0x0300005C, "Rage Pro class/rev %08x", cfg_rd(0x12, 0x08));
    CHECK(cfg_rd(0x12, 0x2C) == 0x69871002, "Rage Pro subsystem %08x", cfg_rd(0x12, 0x2C));
    cfg_wr(0x12, 0x10, 0xFFFFFFFF);
    CHECK(cfg_rd(0x12, 0x10) == 0xFF000000, "Rage Pro BAR0 sizing %08x", cfg_rd(0x12, 0x10));
    cfg_wr(0x12, 0x14, 0xFFFFFFFF);
    CHECK(cfg_rd(0x12, 0x14) == 0xFFFFFF01, "Rage Pro BAR1 (I/O) sizing %08x", cfg_rd(0x12, 0x14));
    cfg_wr(0x12, 0x30, 0xFFFFF800);
    CHECK(cfg_rd(0x12, 0x30) == 0, "Rage Pro: no expansion ROM");
    cfg_sel(0x12, 0x00);
    CHECK(rd(0xFEE00002, 2) == 0x5047, "Rage Pro device id sub-word %04x", rd(0xFEE00002, 2));
    CHECK(rd(0x82000000, 4) == 0xFFFFFFFF, "Rage Pro memory decode off before BAR/command");
    cfg_wr(0x12, 0x10, 0x82000000);
    cfg_wr(0x12, 0x14, 0x00000400);
    cfg_wr(0x12, 0x04, 0x00000003);                     /* I/O + memory */
    CHECK(rd(0xFE0004E0, 4) == 0x5047005C, "Rage Pro CONFIG_CHIP_ID via I/O BAR %08x", rd(0xFE0004E0, 4));
    CHECK(rd(0x827FFCE0, 4) == 0x5047005C, "Rage Pro CONFIG_CHIP_ID via BAR0 block 0 %08x", rd(0x827FFCE0, 4));
    wr(0x82000010, 0xA1B2C3D4, 4);
    CHECK(rd(0x82800010, 4) == 0xA1B2C3D4 && rd(0x82000013, 1) == 0xD4, "Rage Pro VRAM through both apertures");
    CHECK(rd(0xFE000479, 1) == 0x30, "Rage Pro monitor sense (13in RGB, code 6) %02x", rd(0xFE000479, 1));
    CHECK(rd(0x83000000, 4) == 0xFFFFFFFF, "unclaimed PCI memory: master abort");
    cfg_wr(0x12, 0x04, 0x00000000);
    cfg_wr(0x12, 0x10, 0x00000000);
    cfg_wr(0x12, 0x14, 0x00000000);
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
    CHECK(rd(0xF3013020, 1) == 0x07, "ESCC RR1 all sent, residue 011");
    CHECK(rd(0xF3013020, 1) == 0x44, "ESCC pointer back to RR0, idle 44");
    wr(0xF3013030, 'X', 1);                         /* goes to stderr */

    /* ---- ESCC legacy addressing (+0x12000) and the shared cell ---- */
    {
        const uint32_t LB = 0xF3012000, LA = 0xF3012002, LBD = 0xF3012004, LAD = 0xF3012006;
        const uint32_t MB = 0xF3013000, MA = 0xF3013020;
        CHECK(rd(LA, 1) == 0x44, "SCC legacy ch A RR0");
        CHECK(rd(LB, 1) == 0x44, "SCC legacy ch B RR0 (Toolbox poll value)");
        CHECK(rd(0xF3012003, 1) == 0x44, "SCC legacy odd byte = same register");
        /* WR12 written through legacy ch A, read back through MacRISC */
        wr(LA, 0x0C, 1); wr(LA, 0x5A, 1);
        wr(MA, 0x0C, 1);
        CHECK(rd(MA, 1) == 0x5A, "SCC WR12 legacy -> RR12 MacRISC");
        wr(MB, 0x0C, 1);
        CHECK(rd(MB, 1) == 0x00, "SCC ch B WR12 separate");
        /* shared pointer: WR0 on ch B, then ch A control uses it */
        wr(LB, 0x0C, 1);
        CHECK(rd(LA, 1) == 0x5A, "SCC register pointer shared by both channels");
        wr(MA, 0x0D, 1); wr(MA, 0x33, 1);              /* WR13 */
        wr(MA, 0x09, 1);
        CHECK(rd(MA, 1) == 0x33, "SCC RR9 = RR13");
        wr(MA, 0x0F, 1);                               /* point high + 7 = 15 */
        CHECK(rd(MA, 1) == 0xF8, "SCC point high -> RR15 = WR15 reset F8");
        wr(MA, 0x0B, 1);
        CHECK(rd(MA, 1) == 0xF8, "SCC RR11 = RR15");
        wr(MA, 0x05, 1);
        CHECK(rd(MA, 1) == 0x07, "SCC RR5 = RR1");
        /* holes, fall-through and extra registers */
        wr(0xF3012010, 0x0C, 1);
        CHECK(rd(LA, 1) == 0x44, "SCC legacy +0x10 write has no effect");
        CHECK(rd(0xF3012010, 1) == 0, "SCC legacy hole reads 0");
        wr(0xF3012080, 0x77, 1);
        CHECK(rd(0xF3013080, 1) == 0x77, "SCC legacy +0x80 falls through to LocalTalk rec count");
        wr(0xF301200A, 0x13, 1);
        CHECK(rd(0xF3013050, 1) == 0x10, "SCC ch A enhanced reg: legacy +A = MacRISC +50, bit 4 kept");
        wr(0xF3013090, 1, 1);
        CHECK(rd(0xF30130B0, 1) == 2, "SCC LocalTalk start A sets detect bit 1");
        wr(0xF3013090, 0, 1);

        /* Tx interrupt through legacy addressing, PIC source 15 */
        wr(0xF3000024, bswap(1u << 15), 4);            /* mask1: SCC A */
        wr(LA, 0x02, 1); wr(LA, 0x00, 1);              /* WR2 vector 00 */
        wr(LA, 0x01, 1); wr(LA, 0x02, 1);              /* WR1: Tx int enable */
        wr(LA, 0x09, 1); wr(LA, 0x08, 1);              /* WR9: MIE */
        CHECK(sim_top_poll_irq(4) == 0, "SCC no Tx IP before a byte is sent");
        wr(LAD, 'Y', 1);                               /* legacy ch A data -> console */
        wr(LA, 0x03, 1);
        CHECK(rd(LA, 1) == 0x10, "SCC RR3 Tx IP A");
        wr(LB, 0x02, 1);
        CHECK(rd(LB, 1) == 0x08, "SCC RR2 ch B: vector with A Tx code 100");
        CHECK(sim_top_poll_irq(4) == 1, "SCC A Tx IP -> PIC -> irq_out");
        CHECK(bswap(rd(0xF300002C, 4)) & (1u << 15), "PIC levels1 bit 15 (SCC A)");
        wr(LA, 0x28, 1);                               /* WR0: reset Tx IP */
        wr(LA, 0x03, 1);
        CHECK(rd(LA, 1) == 0x00, "SCC reset Tx IP clears RR3");
        wr(0xF3000028, bswap(1u << 15), 4);
        CHECK(sim_top_poll_irq(4) == 0, "SCC irq drops after reset Tx IP");
        wr(LB, 0x03, 1);
        CHECK(rd(LB, 1) == 0x00, "SCC RR3 via ch B reads 0");

        /* Rx interrupt and receive via legacy data port */
        wr(LA, 0x01, 1); wr(LA, 0x10, 1);              /* WR1: Rx int on all chars */
        CHECK(sim_top_escc_rx('k') == 1, "SCC rx byte accepted");
        CHECK(rd(LA, 1) == 0x45, "SCC RR0 Rx available");
        wr(LA, 0x03, 1);
        CHECK(rd(LA, 1) == 0x20, "SCC RR3 Rx IP A");
        wr(LB, 0x02, 1);
        CHECK(rd(LB, 1) == 0x0C, "SCC RR2 ch B: A Rx code 110, status low");
        wr(LA, 0x09, 1); wr(LA, 0x18, 1);              /* WR9: MIE + status high */
        wr(LB, 0x02, 1);
        CHECK(rd(LB, 1) == 0x30, "SCC RR2 ch B: A Rx code, status high");
        CHECK(sim_top_poll_irq(4) == 1, "SCC A Rx IP -> irq_out");
        CHECK(sim_top_escc_rx('z') == 0, "SCC rx buffer full");
        CHECK(rd(LAD, 1) == 'k', "SCC legacy ch A data read");
        CHECK(rd(LA, 1) == 0x44, "SCC Rx available clears after read");
        wr(0xF3000028, bswap(1u << 15), 4);
        CHECK(sim_top_poll_irq(4) == 0, "SCC irq drops after data read");
        /* RR8 through the control port */
        sim_top_escc_rx('q');
        wr(MA, 0x08, 1);
        CHECK(rd(MA, 1) == 'q', "SCC RR8 via control = receive data");

        /* ch B Tx IP on source 16, then the Toolbox's hardware reset (legacy ch B) */
        wr(0xF3000024, bswap(1u << 16), 4);
        wr(LB, 0x01, 1); wr(LB, 0x02, 1);
        wr(LBD, 0x55, 1);                              /* ch B transmit: discarded */
        CHECK(sim_top_poll_irq(4) == 1, "SCC B Tx IP -> PIC source 16 -> irq_out");
        wr(LB, 0x09, 1); wr(LB, 0xC0, 1);              /* WR9 force hardware reset */
        wr(0xF3000028, bswap(1u << 16), 4);
        CHECK(sim_top_poll_irq(4) == 0, "SCC hardware reset clears IPs and MIE");
        wr(LA, 0x01, 1); wr(LA, 0x00, 1);
        wr(0xF3000024, 0, 4);
        CHECK(rd(LB, 1) == 0x44, "SCC RR0 after hardware reset");
    }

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
    /* ---- DBDMA engine ---- */
    {
        const uint32_t D8 = 0xF3008800, D0 = 0xF3008000, D9 = 0xF3008900;
        /* register model: CommandPtr, selects masked to 00FF00FF, control reads 0 */
        wr(D8 + 0x0C, bswap(0x00001000), 4);
        CHECK(rd(D8 + 0x0C, 4) == bswap(0x00001000), "DBDMA ch8 CommandPtrLo");
        wr(D8 + 0x10, bswap(0x12345678), 4);
        CHECK(rd(D8 + 0x10, 4) == bswap(0x00340078), "DBDMA InterruptSelect mask %08x", rd(D8 + 0x10, 4));
        wr(D8 + 0x10, 0, 4);
        CHECK(rd(0xF3008704, 4) == 0, "DBDMA ch7 status untouched");

        /* audio out: 4 + 2 frames, interrupt on the last, then STOP */
        wr(0xF3014000, 0x11020000, 4);                 /* 22050 Hz, as POST */
        for (int k = 0; k < 6; ++k) {
            uint32_t a = 0x2000 + 4 * k;
            tb_ram[a] = 0x10; tb_ram[a + 1] = k; tb_ram[a + 2] = 0x20; tb_ram[a + 3] = k;
        }
        desc(0x1000, 0x0000, 16, 0x2000, 0);           /* OUTPUT_MORE */
        desc(0x1010, 0x1030, 8, 0x2010, 0);            /* OUTPUT_LAST, i=always */
        desc(0x1020, 0x7000, 0, 0, 0);                 /* STOP */
        uint64_t f0 = sim_top_audio_frames();
        wr(D8, 0x008000F0, 4);                         /* mask f000, RUN */
        CHECK(rd(D8 + 4, 4) == 0x00840000, "DBDMA ch8 RUN|ACTIVE %08x", rd(D8 + 4, 4));
        CHECK(rd(D8, 4) == 0, "DBDMA control reads 0");
        clocks(3 * 3030);
        CHECK(rd(D8 + 4, 4) == 0x00840000, "DBDMA still ACTIVE while playing");
        CHECK(sim_top_audio_frames() - f0 >= 2 && sim_top_audio_frames() - f0 <= 4,
              "AWACS paced at the sample rate (%llu frames)", (unsigned long long)(sim_top_audio_frames() - f0));
        clocks(5 * 3030);
        CHECK(rd(D8 + 4, 4) == 0x00800000, "DBDMA ch8 idle after STOP %08x", rd(D8 + 4, 4));
        CHECK(sim_top_audio_frames() - f0 == 6, "6 frames played (%llu)", (unsigned long long)(sim_top_audio_frames() - f0));
        CHECK(sim_top_audio_last() == 0x10052005, "last frame %08x", sim_top_audio_last());
        CHECK(rd(D8 + 0x0C, 4) == bswap(0x1020), "CommandPtr stays on STOP %08x", bswap(rd(D8 + 0x0C, 4)));
        CHECK(gle16(0x100C) == 0 && gle16(0x100E) == 0x8400, "desc 0 resCount/xferStatus %04x/%04x",
              gle16(0x100C), gle16(0x100E));
        CHECK(gle16(0x101E) == 0x8400 && gle16(0x102E) == 0, "desc 1 written back, STOP not");
        CHECK(bswap(rd(0xF300002C, 4)) & (1u << 8), "PIC level 8 (audio out DMA) set");
        wr(0xF3000028, bswap(1u << 8), 4);
        CHECK(!(bswap(rd(0xF300002C, 4)) & (1u << 8)), "PIC level 8 cleared by IntClear1");

        /* WAKE refetches the (rewritten) STOP descriptor: NOP, branch always -> STOP at 0x1100 */
        desc(0x1020, 0x600C, 0, 0, 0x1100);
        le16(0x102C, 0xBEEF);
        desc(0x1100, 0x7000, 0, 0, 0);
        wr(D8, 0x00100010, 4);                         /* mask/val WAKE */
        clocks(200);
        CHECK(rd(D8 + 0x0C, 4) == bswap(0x1100), "NOP branch -> 0x1100 (%08x)", bswap(rd(D8 + 0x0C, 4)));
        CHECK(gle16(0x102E) == 0x8500 && gle16(0x102C) == 0xBEEF, "NOP xferStatus BT %04x, resCount kept %04x",
              gle16(0x102E), gle16(0x102C));
        CHECK(rd(D8 + 4, 4) == 0x00800000, "idle on STOP again %08x", rd(D8 + 4, 4));
        wr(D8, 0x000000F0, 4);                         /* RUN off */
        CHECK(rd(D8 + 4, 4) == 0, "DBDMA ch8 status cleared");

        /* channel 0: STORE_QUAD, LOAD_QUAD, wait on S0, invalid command */
        desc(0x1200, 0x4600, 4, 0x3000, 0x11223344);   /* STORE_QUAD 4 bytes */
        desc(0x1210, 0x5600, 2, 0x3002, 0);            /* LOAD_QUAD 2 bytes from 0x3002 */
        desc(0x1220, 0x6001, 0, 0, 0);                 /* NOP, wait while (S & 1) == 1 */
        desc(0x1230, 0xF000, 0, 0, 0);                 /* invalid */
        wr(D0 + 0x18, bswap(0x00010001), 4);           /* WaitSelect: mask 01, value 01 */
        wr(D0 + 0x0C, bswap(0x1200), 4);
        wr(D0, 0x01800180, 4);                         /* RUN, S0 = 1 */
        clocks(200);
        CHECK(gle32(0x3000) == 0x11223344, "STORE_QUAD -> %08x", gle32(0x3000));
        CHECK(gle32(0x1218) == 0x1122, "LOAD_QUAD -> cmdDep %08x", gle32(0x1218));
        CHECK(gle16(0x120C) == 4 && gle16(0x120E) == 0x8401, "STORE_QUAD resCount/xferStatus %04x/%04x",
              gle16(0x120C), gle16(0x120E));
        CHECK(rd(D0 + 0x0C, 4) == bswap(0x1220) && rd(D0 + 4, 4) == 0x01840000,
              "waiting on NOP while S0 (%08x %08x)", bswap(rd(D0 + 0x0C, 4)), rd(D0 + 4, 4));
        wr(D0, 0x00000100, 4);                         /* S0 = 0 */
        clocks(200);
        CHECK(rd(D0 + 4, 4) == 0x00880000, "invalid command -> DEAD %08x", rd(D0 + 4, 4));
        CHECK(rd(D0 + 0x0C, 4) == bswap(0x1230), "stopped at the invalid descriptor");
        wr(D0, 0x000000F0, 4);
        CHECK(rd(D0 + 4, 4) == 0, "RUN off clears DEAD");

        /* channel 9 (audio in, no device): INPUT_LAST stays ACTIVE, RUN off aborts with the interrupt */
        desc(0x1300, 0x3030, 64, 0x4000, 0);
        wr(D9 + 0x0C, bswap(0x1300), 4);
        wr(D9, 0x008000F0, 4);
        clocks(500);
        CHECK(rd(D9 + 4, 4) == 0x00840000 && rd(D9 + 0x0C, 4) == bswap(0x1300), "input without device stays ACTIVE");
        wr(D9, 0x000000F0, 4);
        CHECK(rd(D9 + 4, 4) == 0, "ch9 RUN off");
        CHECK(bswap(rd(0xF300002C, 4)) & (1u << 9), "abort raised DMA interrupt 9");
        wr(0xF3000028, bswap(1u << 9), 4);
    }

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
    /* ---- ADB keyboard (2) and mouse (3) behind Cuda ---- */
    {
        auto adb = [&](std::vector<uint8_t> p) { return cuda_send_recv(p, r) && r.size() >= 3; };
        auto is = [&](std::vector<uint8_t> v) { return r == v; };
        CHECK(adb({0x00, 0x2F}) && r.size() == 5 && r[1] == 0x80 && (r[3] & 0x70) == 0x40 && r[4] == 2,
              "kbd Talk R3 -> %s", hex(r).c_str());
        CHECK(adb({0x00, 0x3F}) && r.size() == 5 && r[1] == 0x80 && r[4] == 1, "mouse Talk R3 -> %s", hex(r).c_str());
        CHECK(adb({0x00, 0x4C}) && is({0x00, 0x82, 0x4C}), "Talk R0 addr 4 -> timeout %s", hex(r).c_str());
        sim_top_adb_key(0x00);                              /* 'a' down */
        CHECK(adb({0x00, 0x2C}) && is({0x00, 0x80, 0x2C, 0x00, 0xFF}), "kbd Talk R0 one key -> %s", hex(r).c_str());
        sim_top_adb_key(0x01); sim_top_adb_key(0x81);
        CHECK(adb({0x00, 0x2C}) && is({0x00, 0x80, 0x2C, 0x01, 0x81}), "kbd Talk R0 two keys -> %s", hex(r).c_str());
        sim_top_adb_key(0x7B);                              /* right shift -> shift, R2 bit 10 */
        CHECK(adb({0x00, 0x2E}) && is({0x00, 0x80, 0x2E, 0xFB, 0xFF}), "kbd Talk R2 shift held -> %s", hex(r).c_str());
        CHECK(adb({0x00, 0x2C}) && is({0x00, 0x80, 0x2C, 0x38, 0xFF}), "right shift reported as 38 -> %s", hex(r).c_str());
        sim_top_adb_key(0xFB);
        CHECK(adb({0x00, 0x2C}) && is({0x00, 0x80, 0x2C, 0xB8, 0xFF}), "shift up -> %s", hex(r).c_str());
        CHECK(adb({0x00, 0x2A, 0x00, 0x05}) && adb({0x00, 0x2E}) && is({0x00, 0x80, 0x2E, 0xFF, 0xFD}),
              "kbd Listen R2 LEDs -> %s", hex(r).c_str());
        CHECK(adb({0x00, 0x2B, 0x62, 0x01}) && adb({0x00, 0x2F}) && r.size() == 5 && r[4] == 1,
              "kbd Listen R3 handler 1 -> %s", hex(r).c_str());
        adb({0x00, 0x2B, 0x62, 0x02});
        CHECK(adb({0x00, 0x3B, 0x2A, 0x00}) && adb({0x00, 0xAF}) && r.size() == 5 && r[1] == 0x80,
              "mouse moved to address 10 -> %s", hex(r).c_str());
        CHECK(adb({0x00, 0x3F}) && r[1] == 0x82, "nothing left at address 3");
        CHECK(adb({0x00, 0x00}) && adb({0x00, 0x3F}) && r[1] == 0x80, "SendReset: mouse back at 3");
        CHECK(adb({0x00, 0x3C}) && is({0x00, 0x82, 0x3C}), "mouse Talk R0 without motion -> timeout");
        sim_top_adb_mouse(5, -3, 0);
        CHECK(adb({0x00, 0x3C}) && is({0x00, 0x80, 0x3C, 0xFD, 0x85}), "mouse dX 5 dY -3 -> %s", hex(r).c_str());
        sim_top_adb_mouse(100, 0, 1);
        CHECK(adb({0x00, 0x3C}) && is({0x00, 0x80, 0x3C, 0x00, 0xBF}), "mouse clamp 63 + button -> %s", hex(r).c_str());
        CHECK(adb({0x00, 0x3C}) && is({0x00, 0x80, 0x3C, 0x00, 0xA5}), "mouse remainder 37 -> %s", hex(r).c_str());
        sim_top_adb_mouse(0, 0, 0);
        CHECK(adb({0x00, 0x3C}) && is({0x00, 0x80, 0x3C, 0x80, 0x80}), "button release reported -> %s", hex(r).c_str());

        /* autopoll: key, then mouse motion, arrive as [0, C0, Talk R0, data] */
        CHECK(cuda_send_recv({0x01, 0x01, 0x01}, r) && r.size() >= 3 && r[1] == 0, "START_AUTOPOLL");
        auto wait_treq = [&]() { for (int k = 0; k < 200; ++k) { if (!(rd(VREG(vB), 1) & TREQ)) return true; clocks(10000); } return false; };
        CHECK(wait_treq() == false, "autopoll: nothing to report");
        sim_top_adb_key(0x02);
        CHECK(wait_treq() && cuda_read_async(r) && is({0x00, 0xC0, 0x2C, 0x02, 0xFF}), "autopoll key -> %s", hex(r).c_str());
        sim_top_adb_mouse(1, 1, 0);
        CHECK(wait_treq() && cuda_read_async(r) && is({0x00, 0xC0, 0x3C, 0x81, 0x81}), "autopoll mouse -> %s", hex(r).c_str());
        CHECK(cuda_send_recv({0x01, 0x01, 0x00}, r) && r.size() >= 3, "STOP_AUTOPOLL");
        sim_top_adb_key(0x82);
        CHECK(wait_treq() == false, "no autopoll packet when stopped");
        CHECK(adb({0x00, 0x2C}) && is({0x00, 0x80, 0x2C, 0x82, 0xFF}), "queued key still there for Talk");
    }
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
