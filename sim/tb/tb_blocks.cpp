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
 * R0/R2/R3, address and handler changes, SendReset, clamping, autopoll),
 * ATA disk on IDE0 (signature, SRST, absent slave, IDENTIFY, PIO READ /
 * WRITE SECTORS, CHS translation, READ/WRITE MULTIPLE, errors, READ/WRITE
 * DMA through DBDMA channel 11, INTRQ on PIC 13, DMA interrupt 2), SCSI
 * disk on MESH (selection with/without ATN, INQUIRY, READ(6/10) by PIO and
 * by DMA on channel 0, WRITE(10) by DMA, phase mismatch on BusFree, CHECK
 * CONDITION + REQUEST SENSE, READ CAPACITY), SCSI CD-ROM at ID 3 (INQUIRY
 * type 5, 2048-byte blocks, MODE SELECT to 512 and back, Apple mode page
 * 0x30, READ TOC LBA/MSF, write protect), ADB event script.
 */
#include "sim_top.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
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

/* Mac OS X AppleMesh-style DBDMA channel program on MESH (channel 0): the
 * descriptors write MESH registers with key-6 STORE_QUADs, "wait while S5"
 * (MESH command in progress) and "branch to the error exit unless S6 & S7"
 * (no exception, no error); a stage word in RAM records how far it got.
 * Program at CP: +0x00 error exit (int mask 7, stage EE, STOP); +0x40
 * entry: stage 4, int = CMD_DONE, sequence = Select (+ATN), NOP w1 b2 -> +0,
 * stage 5, STOP. Returns the stage word. */
static uint32_t mesh_cp_select(int id)
{
    const uint32_t M = 0xF3010000, D0 = 0xF3008000, CP = 0xA000, STG = 0xA100;
    const uint16_t SQ = 0x4600, NOPW1B2 = 0x6000 | (2 << 2) | 1, STOP = 0x7000;
    desc(CP + 0x00, SQ, 1, M + 0x90, 0x07);
    desc(CP + 0x10, SQ, 4, STG, 0xEE);
    desc(CP + 0x20, STOP, 0, 0, 0);
    desc(CP + 0x40, SQ, 4, STG, 4);
    desc(CP + 0x50, SQ, 1, M + 0xA0, 0x01);
    desc(CP + 0x60, SQ, 1, M + 0x30, 0x22);
    desc(CP + 0x70, NOPW1B2, 0, 0, CP + 0x00);
    desc(CP + 0x80, SQ, 4, STG, 5);
    desc(CP + 0x90, STOP, 0, 0, 0);
    le32(STG, 0);
    wr(M + 0x90, 0x00, 1);
    wr(M + 0xC0, (uint32_t)id, 1);
    wr(M + 0x30, 0x01, 1);                           /* Arbitrate by PIO, as runDBDMA */
    wr(M + 0xA0, 0x07, 1);
    wr(D0, bswap(0xF0000000u), 4);                   /* reset: RUN/PAUSE/FLUSH/WAKE off */
    wr(D0 + 0x10, 0, 4);
    wr(D0 + 0x18, bswap(0x00200020u), 4);            /* wait: S5 */
    wr(D0 + 0x14, bswap(0x00C000C0u), 4);            /* branch: S7 & S6 */
    wr(D0 + 0x0C, bswap(CP + 0x40), 4);
    wr(D0, bswap(0x80008000u), 4);                   /* RUN */
    clocks(6000);
    return gle32(STG);
}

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

/* send a command that gets no reply; true if every byte was taken */
static bool cuda_send_only(const std::vector<uint8_t> &pkt)
{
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
    return true;
}

/* POWER_DOWN / RESTART_SYSTEM as Mac OS X AppleCuda sends them: the last byte, then TIP
   and BYTEACK negated with the shift register left as output (CUDA_STATE_ATTN_EXPECTED).
   A powered-off Cuda never interrupts again; returns true when no SR interrupt came
   within `wait` clocks (an idle SR interrupt here = port B 0x38, the AppleCuda panic). */
static bool cuda_send_power(const std::vector<uint8_t> &pkt, int wait)
{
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
    wr(VREG(vB), rd(VREG(vB), 1) | TIP | BACK, 1);     /* direction stays output */
    clocks(wait);
    return !(rd(VREG(vIFR), 1) & 0x04);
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

        /* LocalTalk on an empty port (Mac OS 9.2.2 "SCC LocalTalk B", docs/debug_922_crash.md section 12):
           SDLC + hunt + Rx on, ext/status IE with Break/Abort only -> the idle line gives an abort and an
           external/status interrupt on channel B (PIC source 16); then the Tx underrun/EOM latch */
        wr(0xF3000024, bswap(1u << 16), 4);            /* mask1: SCC B */
        wr(LB, 0x09, 1); wr(LB, 0x40, 1);              /* WR9: reset ch B (MIE off) */
        wr(LB, 0x04, 1); wr(LB, 0x20, 1);              /* WR4: SDLC */
        wr(LB, 0x03, 1); wr(LB, 0xDD, 1);              /* WR3: Rx on, hunt, CRC, address search */
        wr(LB, 0x10, 1); wr(LB, 0x10, 1);              /* reset ext/status x2 */
        wr(LB, 0x01, 1); wr(LB, 0x09, 1);              /* WR1: ext/status IE */
        wr(LB, 0x0F, 1); wr(LB, 0x80, 1);              /* WR15: Break/Abort IE only */
        wr(LB, 0x09, 1); wr(LB, 0x08, 1);              /* WR9: MIE, status low */
        CHECK(rd(LB, 1) == 0x54, "SCC B SDLC: Sync/Hunt, EOM, Tx empty, no abort yet (%02x)", rd(LB, 1));
        CHECK(sim_top_poll_irq(4) == 0, "SCC B no ext IP before the abort is seen");
        clocks(5000);
        CHECK(rd(LB, 1) == 0xD4, "SCC B idle line -> Break/Abort (%02x)", rd(LB, 1));
        wr(LA, 0x03, 1);
        CHECK(rd(LA, 1) == 0x01, "SCC RR3 ext IP B");
        wr(LB, 0x02, 1);
        CHECK(rd(LB, 1) == 0x02, "SCC RR2 ch B: B ext code 001");
        CHECK(sim_top_poll_irq(4) == 1, "SCC B ext IP -> PIC -> irq_out");
        CHECK(bswap(rd(0xF300002C, 4)) & (1u << 16), "PIC levels1 bit 16 (SCC B)");
        CHECK(rd(LA, 1) == 0x44, "SCC A RR0 unchanged (async) %02x", rd(LA, 1));
        wr(LB, 0x10, 1);                               /* reset ext/status */
        wr(LA, 0x03, 1);
        CHECK(rd(LA, 1) == 0x00, "SCC reset ext/status clears RR3");
        wr(0xF3000028, bswap(1u << 16), 4);
        CHECK(sim_top_poll_irq(4) == 0, "SCC B irq drops");
        clocks(2000);
        CHECK(sim_top_poll_irq(4) == 0, "SCC B abort persists without a new IP");
        wr(LB, 0x0F, 1); wr(LB, 0x40, 1);              /* WR15: EOM IE only */
        wr(LB, 0xC0, 1);                               /* reset Tx underrun/EOM latch */
        CHECK(rd(LB, 1) == 0x94, "SCC B EOM latch reset (%02x)", rd(LB, 1));
        clocks(100);
        CHECK(sim_top_poll_irq(4) == 0, "SCC B no IP for the latch reset itself");
        wr(LBD, 0x55, 1);                              /* one byte, then nothing: underrun */
        clocks(1000);
        CHECK(rd(LB, 1) == 0x94, "SCC B EOM still 0 within the character time");
        clocks(2000);
        CHECK(rd(LB, 1) == 0xD4, "SCC B Tx underrun/EOM after the last byte (%02x)", rd(LB, 1));
        CHECK(sim_top_poll_irq(4) == 1, "SCC B EOM ext IP -> irq_out");
        wr(LB, 0x10, 1);
        wr(0xF3000028, bswap(1u << 16), 4);
        CHECK(sim_top_poll_irq(4) == 0, "SCC B irq drops after reset ext/status");
        /* slow host (9.2.2 LocalTalk on the board, section 15): last byte, then the latch reset only after
           the character time; the driver then waits for EOM. The underrun must come again. */
        wr(LBD, 0xA5, 1);
        clocks(3000);                                  /* EOM already set when the reset arrives */
        wr(LB, 0xC0, 1);
        CHECK(rd(LB, 1) == 0x94, "SCC B late EOM reset clears the latch (%02x)", rd(LB, 1));
        clocks(3000);
        CHECK(rd(LB, 1) == 0xD4, "SCC B EOM sets again after a late reset (slow host) (%02x)", rd(LB, 1));
        wr(LB, 0xC0, 1);                               /* reset with no byte sent since the last one */
        clocks(3000);
        CHECK(rd(LB, 1) == 0x94, "SCC B EOM stays 0 with no data after the reset (%02x)", rd(LB, 1));
        wr(LB, 0x10, 1);
        wr(0xF3000028, bswap(1u << 16), 4);
        wr(LB, 0x09, 1); wr(LB, 0x40, 1);              /* reset ch B */
        CHECK(rd(LB, 1) == 0x44, "SCC B back to async idle 44 after reset (%02x)", rd(LB, 1));
        wr(LB, 0x09, 1); wr(LB, 0x18, 1);              /* WR9 back to MIE + status high, as before */
        wr(0xF3000024, 0, 4);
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

    /* Native mode level-OR (Mac OS X): level-type sources 20-28 (here the
     * Rage Pro line, 22) request while high and unmasked even after their
     * event is cleared; an edge source (VIA 18 above) does not */
    sim_top_force_pci_irq(0);
    sim_top_poll_irq(4);
    wr(0xF3000028, bswap(0xFFFFFFFFu), 4);
    wr(0xF3000024, bswap(1u << 22), 4);
    CHECK(sim_top_poll_irq(4) == 0, "level-OR: Rage Pro line low, no request");
    sim_top_force_pci_irq(1);
    CHECK(sim_top_poll_irq(4) == 1, "level-OR: Rage Pro line high -> irq_out");
    wr(0xF3000028, bswap(1u << 22), 4);             /* clear the event, line still high */
    CHECK(!(bswap(rd(0xF3000020, 4)) & (1u << 22)), "level-OR: event 22 cleared");
    CHECK(sim_top_poll_irq(4) == 1, "level-OR: held level keeps requesting after clear");
    wr(0xF3000024, 0, 4);
    CHECK(sim_top_poll_irq(4) == 0, "level-OR: masked -> no request");
    wr(0xF3000024, bswap(1u << 22), 4);
    CHECK(sim_top_poll_irq(4) == 1, "level-OR: unmasked while high -> request again");
    sim_top_force_pci_irq(0);
    CHECK(sim_top_poll_irq(4) == 0, "level-OR: line low, event cleared -> no request");
    wr(0xF3000024, bswap(0x80000000u | (1u << 22)), 4);  /* Mac OS mode: no level-OR */
    sim_top_force_pci_irq(1);
    sim_top_poll_irq(4);
    wr(0xF3000028, bswap(0x80000000u), 4);
    CHECK(sim_top_poll_irq(4) == 0, "level-OR: not in Mac OS mode");
    sim_top_force_pci_irq(0);
    sim_top_poll_irq(4);
    wr(0xF3000028, bswap(0x80000000u), 4);
    wr(0xF3000024, 0, 4);
    sim_top_force_pci_irq(-1);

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
        /* AppleMesh channel program, empty ID 3: selection timeout -> S5 low,
           S6 low -> branch to the error exit, which unmasks the MESH interrupt */
        wr(0xF3000028, bswap(1u << 12), 4);
        CHECK(sim_top_poll_irq(4) == 0, "MESH CP: no interrupt pending before");
        CHECK(mesh_cp_select(3) == 0xEE, "MESH CP: selection timeout -> error exit (stage %x)", gle32(0xA100));
        CHECK(rd(M + 0xA0, 1) == 0x03 && rd(M + 0x70, 1) == 0x01 && rd(M + 0x90, 1) == 0x07,
              "MESH CP: SEL_TO, int mask written by STORE_QUAD (int %02x exc %02x mask %02x)",
              rd(M + 0xA0, 1), rd(M + 0x70, 1), rd(M + 0x90, 1));
        CHECK(sim_top_poll_irq(4) == 1, "MESH CP: MESH interrupt -> PIC 12 -> irq_out");
        CHECK((bswap(rd(0xF3008004, 4)) & 0x04E0) == 0x0080, "DBDMA ch0 stopped, S7..S5 = 100 after SEL_TO (%08x)",
              bswap(rd(0xF3008004, 4)));
        wr(M + 0xA0, 0x07, 1);
        CHECK((bswap(rd(0xF3008004, 4)) & 0x00E0) == 0x00E0, "DBDMA ch0 S7..S5 = 111 with the interrupt clear");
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

        /* AWACS FRAME_COUNT (+0x50, little-endian like the other AWACS registers): CPU write/read
           back, counts output frames; Mac OS 9.2.2's sound-out program reads it with a key-6
           LOAD_QUAD from F3014050 (Heathrow register bus, not RAM: no DMA_ERR) */
        wr(0xF3014050, bswap(100), 4);
        CHECK(rd(0xF3014050, 4) == bswap(100), "AWACS FRAME_COUNT reads back %08x", rd(0xF3014050, 4));
        for (int k = 0; k < 4; ++k) {
            uint32_t a = 0x2100 + 4 * k;
            tb_ram[a] = 0x30; tb_ram[a + 1] = k; tb_ram[a + 2] = 0x40; tb_ram[a + 3] = k;
        }
        desc(0x1400, 0x5600, 4, 0xF3014050, 0xFFFFFFFF); /* LOAD_QUAD key 6, FRAME_COUNT -> cmdDep */
        desc(0x1410, 0x1000, 16, 0x2100, 0);           /* OUTPUT_LAST 4 frames */
        desc(0x1420, 0x5600, 4, 0xF3014050, 0xFFFFFFFF);
        desc(0x1430, 0x6000, 0, 0, 0);                 /* NOP */
        desc(0x1440, 0x4600, 4, 0xF3014050, 7);        /* STORE_QUAD key 6: FRAME_COUNT = 7 */
        desc(0x1450, 0x7000, 0, 0, 0);
        unsigned long bad0 = sim_top_dma_bad();
        f0 = sim_top_audio_frames();
        wr(D8 + 0x0C, bswap(0x1400), 4);
        wr(D8, 0x008000F0, 4);                         /* RUN */
        clocks(8 * 3030);
        CHECK(rd(D8 + 4, 4) == 0x00800000, "FRAME_COUNT program idle on STOP %08x", rd(D8 + 4, 4));
        CHECK(sim_top_audio_frames() - f0 == 4, "FRAME_COUNT program: 4 frames played (%llu)",
              (unsigned long long)(sim_top_audio_frames() - f0));
        CHECK(gle32(0x1408) == 100, "LOAD_QUAD F3014050 -> FRAME_COUNT %08x (want 100)", gle32(0x1408));
        CHECK(gle32(0x1428) == 104, "LOAD_QUAD after 4 frames -> %08x (want 104)", gle32(0x1428));
        CHECK(gle16(0x140E) == 0x8400 && gle16(0x144E) == 0x8400, "quad xferStatus %04x/%04x",
              gle16(0x140E), gle16(0x144E));
        CHECK(rd(0xF3014050, 4) == bswap(7), "STORE_QUAD -> FRAME_COUNT %08x (want 7)", bswap(rd(0xF3014050, 4)));
        CHECK(sim_top_dma_bad() == bad0, "no DBDMA access left the RAM/register map (%lu)", sim_top_dma_bad() - bad0);
        wr(0xF3000028, bswap(1u << 8), 4);
        wr(D8, 0x000000F0, 4);
        CHECK(rd(D8 + 4, 4) == 0, "DBDMA ch8 status cleared");

        /* channel 0: STORE_QUAD, LOAD_QUAD, wait on S0, invalid command (S7..S5 are the
           MESH's, masked out: MESH idle with no interrupt pending = 111) */
        const uint32_t MS = ~0xE0000000u;              /* status read without S7..S5 */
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
        CHECK(gle16(0x120C) == 4 && (gle16(0x120E) & ~0xE0) == 0x8401, "STORE_QUAD resCount/xferStatus %04x/%04x",
              gle16(0x120C), gle16(0x120E));
        CHECK(rd(D0 + 0x0C, 4) == bswap(0x1220) && (rd(D0 + 4, 4) & MS) == 0x01840000,
              "waiting on NOP while S0 (%08x %08x)", bswap(rd(D0 + 0x0C, 4)), rd(D0 + 4, 4));
        wr(D0, 0x00000100, 4);                         /* S0 = 0 */
        clocks(200);
        CHECK((rd(D0 + 4, 4) & MS) == 0x00880000, "invalid command -> DEAD %08x", rd(D0 + 4, 4));
        CHECK(rd(D0 + 0x0C, 4) == bswap(0x1230), "stopped at the invalid descriptor");
        wr(D0, 0x000000F0, 4);
        CHECK((rd(D0 + 4, 4) & MS) == 0, "RUN off clears DEAD");

        /* channel 9 (audio in, AWACS silence at the sample rate): a 64-byte INPUT_LAST (16 frames) is
           still ACTIVE after 500 clocks; RUN off aborts it with the interrupt */
        desc(0x1300, 0x3030, 64, 0x4000, 0);
        wr(D9 + 0x0C, bswap(0x1300), 4);
        wr(D9, 0x008000F0, 4);
        clocks(500);
        CHECK(rd(D9 + 4, 4) == 0x00840000 && rd(D9 + 0x0C, 4) == bswap(0x1300), "ch9 input in progress stays ACTIVE");
        wr(D9, 0x000000F0, 4);
        CHECK(rd(D9 + 4, 4) == 0, "ch9 RUN off");
        CHECK(bswap(rd(0xF300002C, 4)) & (1u << 9), "abort raised DMA interrupt 9");
        wr(0xF3000028, bswap(1u << 9), 4);

        /* channel 9 as Mac OS 9.2.2's sound input driver runs it (docs/debug_922_crash.md section 11): a ring
           of INPUT_MORE, branch if S0 -> STOP; the driver sets S0 and waits for ACTIVE to clear */
        for (int k = 0; k < 16; ++k) tb_ram[0x4100 + k] = 0xAA;
        desc(0x1340, 0x2004, 16, 0x4100, 0x1360);      /* INPUT_MORE 16 (4 frames), b=1 -> 0x1360 */
        desc(0x1350, 0x600C, 0, 0, 0x1340);            /* NOP, branch always -> 0x1340 */
        desc(0x1360, 0x7000, 0, 0, 0);                 /* STOP */
        wr(D9 + 0x14, bswap(0x00010001), 4);           /* BranchSelect: S0 */
        wr(D9 + 0x0C, bswap(0x1340), 4);
        wr(D9, 0x008000F0, 4);
        clocks(12 * 3030);                             /* ~3 descriptors' worth at 22050 Hz */
        CHECK(rd(D9 + 4, 4) == 0x00840000, "ch9 ring running %08x", rd(D9 + 4, 4));
        CHECK(gle16(0x134E) == 0x8400 && gle16(0x134C) == 0, "ch9 INPUT_MORE completed (xferStatus %04x resCount %04x)",
              gle16(0x134E), gle16(0x134C));
        bool zero = true;
        for (int k = 0; k < 16; ++k) zero = zero && tb_ram[0x4100 + k] == 0;
        CHECK(zero, "ch9 buffer filled with silence");
        wr(D9, 0x01000100, 4);                         /* S0 = 1 (LE 00010001): the driver's stop request */
        clocks(6 * 3030);
        CHECK(rd(D9 + 4, 4) == 0x01800000, "ch9 stopped on S0: RUN|S0, not ACTIVE (%08x)", rd(D9 + 4, 4));
        CHECK(rd(D9 + 0x0C, 4) == bswap(0x1360), "ch9 on the STOP descriptor (%08x)", bswap(rd(D9 + 0x0C, 4)));
        wr(D9, 0x00000180, 4);                         /* RUN off, S0 = 0 (LE mask 8001, value 0) */
        CHECK(rd(D9 + 4, 4) == 0, "ch9 RUN off after stop %08x", rd(D9 + 4, 4));
        wr(D9 + 0x14, 0, 4);
        wr(0xF3000028, bswap(1u << 9), 4);
    }

    /* ---- ATA disk on IDE0 (+0x20000), DBDMA channel 11, PIC 13 / DMA 2 ---- */
    {
        const uint32_t A = 0xF3020000, D11 = 0xF3008B00;
        auto areg = [&](int r) { return A + (uint32_t)r * 0x10; };
        auto pat = [](uint32_t lba, uint32_t j) { return (uint8_t)(lba * 7 + j * 3 + (j >> 8)); };
        const char *df = getenv("TB_DISK_FILE");
        std::string dpath = df ? df : "tb_disk.img";
        {
            FILE *f = fopen(dpath.c_str(), "wb");
            for (uint32_t l = 0; l < 64; ++l)
                for (uint32_t j = 0; j < 512; ++j) {
                    uint8_t b = pat(l, j);
                    if (l == 0 && j < 2) b = j ? 'R' : 'E';
                    fputc(b, f);
                }
            fclose(f);
        }
        CHECK(rd(areg(7), 1) == 0 && rd(areg(0x16), 1) == 0, "ATA: no disk, status reads 0");
        wr(areg(0x20), 0x26852F00, 4);
        CHECK(rd(areg(0x20), 4) == 0x26852F00, "ATA timing config reads back");
        CHECK(sim_top_disk_open(dpath.c_str(), 0) == 0, "disk image opened");
        clocks(200);
        CHECK(rd(areg(0x16), 1) == 0x50 && rd(areg(2), 1) == 1 && rd(areg(3), 1) == 1 &&
              rd(areg(4), 1) == 0 && rd(areg(5), 1) == 0 && rd(areg(1), 1) == 1,
              "ATA reset signature (status %02x)", rd(areg(0x16), 1));
        auto wait_nbsy = [&]() { for (int k = 0; k < 20000; ++k) { uint32_t s = rd(areg(0x16), 1); if (!(s & 0x80)) return s; clocks(20); } return 0xFFu; };
        /* SRST */
        wr(areg(0x16), 0x0E, 1);
        CHECK(rd(areg(0x16), 1) == 0x80, "SRST -> BSY");
        wr(areg(3), 0x55, 1);
        wr(areg(0x16), 0x0A, 1);
        CHECK(wait_nbsy() == 0x50 && rd(areg(3), 1) == 1, "SRST released: signature again");
        /* absent slave */
        wr(areg(6), 0xB0, 1);
        CHECK(rd(areg(7), 1) == 0 && rd(areg(0x16), 1) == 0, "slave selected: status 0");
        wr(areg(7), 0xEC, 1);
        clocks(100);
        wr(areg(6), 0xA0, 1);
        CHECK(rd(areg(0x16), 1) == 0x50, "command to the absent slave ignored");

        /* IDENTIFY, interrupt through PIC source 13 (nIEN clear) */
        wr(0xF3000024, bswap(1u << 13), 4);
        wr(areg(0x16), 0x08, 1);
        wr(areg(7), 0xEC, 1);
        CHECK(wait_nbsy() == 0x58, "IDENTIFY -> DRQ");
        CHECK(sim_top_poll_irq(4) == 1, "ATA INTRQ -> PIC 13 -> irq_out");
        std::vector<uint16_t> id(256);
        for (int k = 0; k < 256; ++k) { uint32_t w = rd(areg(0), 2); id[k] = (uint16_t)((w >> 8) | (w << 8)); }
        CHECK(id[0] == 0x0040 && id[3] == 16 && id[6] == 63 && id[60] == 64 && id[61] == 0,
              "IDENTIFY words 0/3/6/60 %04x %u %u %u", id[0], id[3], id[6], id[60]);
        CHECK(id[49] == 0x0300 && id[47] == 0x8010 && id[63] == 0x0407, "IDENTIFY LBA+DMA, multiple 16, MW DMA 2");
        CHECK((id[27] >> 8) == 'M' && (id[27] & 0xFF) == 'a', "IDENTIFY model string %04x", id[27]);
        CHECK((id[53] & 1) && id[54] == id[1] && id[55] == 16 && id[56] == 63 &&
              (id[57] | (uint32_t)id[58] << 16) == (uint32_t)id[1] * 1008u,
              "IDENTIFY current CHS + capacity (words 53-58, OF 2.0f1 ata-disk) %04x %u %u %u %04x%04x",
              id[53], id[54], id[55], id[56], id[58], id[57]);
        CHECK(rd(areg(0x16), 1) == 0x50, "DRQ off after 256 words");
        CHECK(bswap(rd(0xF300002C, 4)) & (1u << 13), "INTRQ held until status read (PIC level 13)");
        rd(areg(7), 1);
        CHECK(!(bswap(rd(0xF300002C, 4)) & (1u << 13)), "status read clears INTRQ");
        wr(0xF3000028, bswap(1u << 13), 4);
        CHECK(sim_top_poll_irq(4) == 0, "irq_out off after IntClear");

        auto pio_read = [&](uint32_t lba, std::vector<uint8_t> &out, uint32_t words) {
            out.clear();
            for (uint32_t k = 0; k < words; ++k) {
                if (k % 256 == 0 && wait_nbsy() != 0x58) return false;
                uint32_t w = rd(areg(0), 2);
                out.push_back((uint8_t)(w >> 8)); out.push_back((uint8_t)w);
            }
            (void)lba;
            return true;
        };
        auto same = [&](const std::vector<uint8_t> &v, uint32_t lba) {
            for (size_t j = 0; j < v.size(); ++j)
                if (v[j] != pat(lba + (uint32_t)(j / 512), (uint32_t)(j % 512))) return false;
            return true;
        };
        std::vector<uint8_t> buf;
        /* READ SECTORS, LBA 5, 2 sectors (one DRQ block each) */
        wr(areg(2), 2, 1); wr(areg(3), 5, 1); wr(areg(4), 0, 1); wr(areg(5), 0, 1); wr(areg(6), 0xE0, 1);
        wr(areg(7), 0x20, 1);
        CHECK(pio_read(5, buf, 512) && same(buf, 5), "READ SECTORS LBA 5 x2");
        CHECK(wait_nbsy() == 0x50, "READ SECTORS done");
        /* INITIALIZE DEVICE PARAMETERS 16 heads x 32 (as the ROM), CHS 0/0/1 = LBA 0 */
        wr(areg(2), 32, 1); wr(areg(6), 0xAF, 1); wr(areg(7), 0x91, 1);
        CHECK(wait_nbsy() == 0x50, "INITIALIZE DEVICE PARAMETERS");
        wr(areg(2), 1, 1); wr(areg(3), 1, 1); wr(areg(4), 0, 1); wr(areg(5), 0, 1); wr(areg(6), 0xA0, 1);
        wr(areg(7), 0x20, 1);
        CHECK(pio_read(0, buf, 256) && buf[0] == 'E' && buf[1] == 'R' && buf[2] == pat(0, 2), "CHS 0/0/1 = block 0 (ER..)");
        /* CHS 0/1/2 with 32 sectors per track = LBA 33 */
        wr(areg(2), 1, 1); wr(areg(3), 2, 1); wr(areg(6), 0xA1, 1); wr(areg(7), 0x20, 1);
        CHECK(pio_read(33, buf, 256) && same(buf, 33), "CHS 0/1/2 = LBA 33");
        /* errors */
        wr(areg(2), 2, 1); wr(areg(3), 63, 1); wr(areg(6), 0xE0, 1); wr(areg(7), 0x20, 1);
        CHECK(wait_nbsy() == 0x51 && rd(areg(1), 1) == 0x10, "past the end -> IDNF");
        wr(areg(7), 0xA1, 1);
        CHECK(wait_nbsy() == 0x51 && rd(areg(1), 1) == 0x04, "IDENTIFY PACKET -> abort");
        wr(areg(2), 1, 1); wr(areg(3), 1, 1); wr(areg(7), 0xC4, 1);
        CHECK(wait_nbsy() == 0x51 && rd(areg(1), 1) == 0x04, "READ MULTIPLE without SET MULTIPLE -> abort");
        wr(areg(2), 3, 1); wr(areg(7), 0xC6, 1);
        CHECK(wait_nbsy() == 0x51, "SET MULTIPLE 3 -> abort");
        /* SET MULTIPLE 4, READ MULTIPLE 8 from LBA 10: two blocks of 4 sectors */
        wr(areg(2), 4, 1); wr(areg(7), 0xC6, 1);
        CHECK(wait_nbsy() == 0x50, "SET MULTIPLE 4");
        wr(areg(2), 8, 1); wr(areg(3), 10, 1); wr(areg(7), 0xC4, 1);
        bool ok = wait_nbsy() == 0x58;
        buf.clear();
        bool mid = true;
        for (int k = 0; ok && k < 1024; ++k) {
            if (k == 512) mid = rd(areg(0x16), 1) == 0x58;
            uint32_t w = rd(areg(0), 2); buf.push_back(w >> 8); buf.push_back(w);
        }
        CHECK(ok && mid && same(buf, 10), "READ MULTIPLE block 1 (4 sectors, DRQ across sectors)");
        ok = wait_nbsy() == 0x58;
        buf.clear();
        for (int k = 0; ok && k < 1024; ++k) { uint32_t w = rd(areg(0), 2); buf.push_back(w >> 8); buf.push_back(w); }
        CHECK(ok && same(buf, 14) && wait_nbsy() == 0x50, "READ MULTIPLE block 2");
        /* WRITE SECTORS LBA 20 (overlay), read back; image file unchanged */
        wr(areg(2), 1, 1); wr(areg(3), 20, 1); wr(areg(7), 0x30, 1);
        CHECK(wait_nbsy() == 0x58, "WRITE SECTORS: DRQ for the first block (after BSY)");
        for (int k = 0; k < 256; ++k) wr(areg(0), (uint32_t)(0xA500 + k), 2);
        CHECK(wait_nbsy() == 0x50 && sim_top_poll_irq(4) == 1, "WRITE SECTORS done with INTRQ");
        rd(areg(7), 1);
        wr(areg(2), 1, 1); wr(areg(3), 20, 1); wr(areg(7), 0x20, 1);
        CHECK(pio_read(20, buf, 256) && buf[0] == 0xA5 && buf[1] == 0x00 && buf[510] == 0xA5 && buf[511] == 0xFF,
              "written sector reads back");
        {
            FILE *f = fopen(dpath.c_str(), "rb");
            uint8_t b[2] = {0, 0};
            if (f) { fseek(f, 20 * 512, SEEK_SET); fread(b, 1, 2, f); fclose(f); }
            CHECK(b[0] == pat(20, 0) && b[1] == pat(20, 1), "image file not written (overlay)");
        }
        rd(areg(7), 1);

        /* READ DMA LBA 30 x3 through DBDMA ch 11: INPUT_MORE 0x400 @0x6000, INPUT_LAST 0x200 @0x7001
           (unaligned), interrupt, STOP */
        memset(tb_ram + 0x6000, 0, 0x2000);
        desc(0x1400, 0x2000, 0x400, 0x6000, 0);
        desc(0x1410, 0x3030, 0x200, 0x7001, 0);
        desc(0x1420, 0x7000, 0, 0, 0);
        wr(D11 + 0x0C, bswap(0x1400), 4);
        wr(D11, 0x008000F0, 4);
        wr(0xF3000024, bswap((1u << 13) | (1u << 2)), 4);
        wr(areg(2), 3, 1); wr(areg(3), 30, 1); wr(areg(6), 0xE0, 1); wr(areg(7), 0xC8, 1);
        CHECK(rd(areg(0x16), 1) & 0x80, "READ DMA: BSY");
        ok = false;
        for (int k = 0; k < 2000 && !ok; ++k) { clocks(500); ok = !(rd(areg(0x16), 1) & 0x80); }
        CHECK(ok && rd(areg(0x16), 1) == 0x50, "READ DMA done");
        {
            bool m = true;
            for (uint32_t j = 0; j < 0x400; ++j) m = m && tb_ram[0x6000 + j] == pat(30 + j / 512, j % 512);
            for (uint32_t j = 0; j < 0x200; ++j) m = m && tb_ram[0x7001 + j] == pat(32, j);
            CHECK(m && tb_ram[0x7000] == 0 && tb_ram[0x7201] == 0, "READ DMA data in RAM (unaligned tail buffer)");
        }
        CHECK(gle16(0x140E) == 0x8400 && gle16(0x141E) == 0x8400 && gle16(0x141C) == 0,
              "DMA descriptors written back %04x %04x", gle16(0x140E), gle16(0x141E));
        CHECK(rd(D11 + 4, 4) == 0x00800000 && rd(D11 + 0x0C, 4) == bswap(0x1420), "ch 11 stopped on STOP");
        CHECK(bswap(rd(0xF300002C, 4)) & (1u << 2), "PIC DMA level 2 (IDE0 DMA)");
        CHECK(bswap(rd(0xF300002C, 4)) & (1u << 13), "PIC level 13 (IDE0 INTRQ)");
        rd(areg(7), 1);
        wr(0xF3000028, bswap((1u << 13) | (1u << 2)), 4);
        wr(D11, 0x000000F0, 4);

        /* WRITE DMA LBA 40 x2 from RAM 0x6000, read back with PIO */
        for (uint32_t j = 0; j < 0x400; ++j) tb_ram[0x6000 + j] = (uint8_t)(0x5A ^ j ^ (j >> 8));
        desc(0x1500, 0x1030, 0x400, 0x6000, 0);
        desc(0x1510, 0x7000, 0, 0, 0);
        wr(D11 + 0x0C, bswap(0x1500), 4);
        wr(D11, 0x008000F0, 4);
        wr(areg(2), 2, 1); wr(areg(3), 40, 1); wr(areg(7), 0xCA, 1);
        ok = false;
        for (int k = 0; k < 2000 && !ok; ++k) { clocks(500); ok = !(rd(areg(0x16), 1) & 0x80); }
        CHECK(ok && rd(areg(0x16), 1) == 0x50 && sim_top_poll_irq(4) == 1, "WRITE DMA done with INTRQ");
        rd(areg(7), 1);
        wr(0xF3000028, bswap((1u << 13) | (1u << 2)), 4);
        wr(D11, 0x000000F0, 4);
        wr(areg(2), 2, 1); wr(areg(3), 40, 1); wr(areg(7), 0x20, 1);
        ok = pio_read(40, buf, 512);
        for (uint32_t j = 0; ok && j < 0x400; ++j) ok = buf[j] == (uint8_t)(0x5A ^ j ^ (j >> 8));
        CHECK(ok, "WRITE DMA data reads back");
        wr(0xF3000024, 0, 4);
        uint64_t rq, rs, wq, ws;
        sim_top_disk_stats(&rq, &rs, &wq, &ws);
        CHECK(rq == 10 && rs == 18 && wq == 2 && ws == 3, "block requests %llu/%llu reads, %llu/%llu writes",
              (unsigned long long)rq, (unsigned long long)rs, (unsigned long long)wq, (unsigned long long)ws);
        sim_top_disk_close();
        CHECK(rd(areg(0x16), 1) == 0, "disk removed: status 0");
    }

    /* ---- SCSI disk at ID 0 on MESH, DBDMA channel 0 ---- */
    {
        const uint32_t M = 0xF3010000, D0 = 0xF3008000;
        auto mr = [&](int r) { return M + (uint32_t)r * 0x10; };
        auto pat = [](uint32_t lba, uint32_t j) { return (uint8_t)(lba * 5 + j * 7 + (j >> 8)); };
        const char *df = getenv("TB_DISK_FILE");
        std::string dpath = std::string(df ? df : "tb_disk.img") + ".scsi";
        {
            FILE *f = fopen(dpath.c_str(), "wb");
            for (uint32_t l = 0; l < 64; ++l)
                for (uint32_t j = 0; j < 512; ++j) fputc(pat(l, j), f);
            fclose(f);
        }
        CHECK(sim_top_drive_open(1, dpath.c_str(), 0) == 0, "SCSI image opened");
        auto wait_int = [&]() {
            for (int k = 0; k < 5000; ++k) { uint32_t v = rd(mr(0xA), 1); if (v) { wr(mr(0xA), 0x07, 1); return v; } clocks(20); }
            return 0xFFu;
        };
        auto cmd = [&](std::vector<uint8_t> cdb) {
            wr(mr(1), 0, 1); wr(mr(0), (uint32_t)cdb.size(), 1); wr(mr(3), 0x03, 1);
            for (uint8_t b : cdb) wr(mr(2), b, 1);
            return wait_int();
        };
        auto pio_in = [&](uint32_t n, std::vector<uint8_t> &out) {
            out.clear();
            wr(mr(1), n >> 8, 1); wr(mr(0), n & 0xFF, 1); wr(mr(3), 0x06, 1);
            for (int k = 0; k < 200000 && out.size() < n; ++k) {
                uint32_t c = rd(mr(6), 1);
                for (uint32_t j = 0; j < c; ++j) out.push_back((uint8_t)rd(mr(2), 1));
                if (!c) clocks(10);
            }
            return wait_int();
        };
        auto finish = [&](uint8_t &status, uint32_t n = 1) {
            std::vector<uint8_t> b;
            wr(mr(1), 0, 1); wr(mr(0), n, 1); wr(mr(3), 0x04, 1);
            uint32_t i1 = wait_int();
            status = (uint8_t)rd(mr(2), 1);
            bool msg_ph = rd(mr(4), 1) == 0x07;
            wr(mr(0), n, 1); wr(mr(3), 0x08, 1);
            uint32_t i2 = wait_int();
            uint8_t msg = (uint8_t)rd(mr(2), 1);
            bool ackh = rd(mr(4), 1) == 0x17;
            wr(mr(3), 0x09, 1);
            uint32_t i3 = wait_int();
            return i1 == 1 && i2 == 1 && i3 == 1 && msg == 0 && msg_ph && ackh && rd(mr(4), 1) == 0 && rd(mr(5), 1) == 0;
        };
        auto select = [&](bool atn, int id = 0) {
            wr(mr(0xC), (uint32_t)id, 1); wr(mr(3), 0x01, 1); wait_int();
            wr(mr(3), atn ? 0x22 : 0x02, 1);
            uint32_t i = wait_int();
            if (atn && i == 1) {
                wr(mr(0), 1, 1); wr(mr(3), 0x07, 1); wr(mr(2), 0x80, 1);   /* IDENTIFY */
                i = wait_int();
            }
            return i;
        };
        std::vector<uint8_t> b;
        uint8_t st = 0xFF;
        CHECK(select(false) == 1 && rd(mr(4), 1) == 0x02 && rd(mr(5), 1) == 0x40, "SCSI select ID 0: connected, COMMAND phase");
        CHECK(cmd({0x12, 0, 0, 0, 36, 0}) == 1 && rd(mr(4), 1) == 0x21, "INQUIRY command -> DATA IN with REQ");
        CHECK(pio_in(36, b) == 1 && b.size() == 36 && b[0] == 0 && b[2] == 2 && b[4] == 31 &&
              std::string(b.begin() + 8, b.begin() + 13) == "MACG3", "INQUIRY data via the FIFO");
        CHECK(finish(st) && st == 0, "STATUS 00, MESSAGE IN 00 (ACK held), BusFree");
        /* Open Firmware's MESH driver issues Status and MessageIn with count 0 (DingusPPC: one byte either way) */
        CHECK(select(false) == 1 && cmd({0x1B, 1, 0, 0, 1, 0}) == 1 && rd(mr(4), 1) == 0x23,
              "START STOP UNIT -> STATUS phase");
        CHECK(finish(st, 0) && st == 0, "count 0: STATUS 00, MESSAGE IN 00, BusFree (one byte each)");
        /* OF 2.0f1: Status (count 0), then BusFree straight from MESSAGE IN without a MessageIn */
        CHECK(select(false) == 1 && cmd({0x00, 0, 0, 0, 0, 0}) == 1 && rd(mr(4), 1) == 0x23, "TEST UNIT READY -> STATUS");
        wr(mr(0), 0, 1); wr(mr(3), 0x04, 1);
        CHECK(wait_int() == 1 && rd(mr(6), 1) == 1 && rd(mr(2), 1) == 0 && (rd(mr(4), 1) & 7) == 7, "Status count 0 -> 00, MESSAGE IN");
        wr(mr(3), 0x09, 1);
        CHECK(wait_int() == 1 && rd(mr(4), 1) == 0 && rd(mr(5), 1) == 0, "BusFree from MESSAGE IN -> CMD_DONE, bus free");
        /* READ(10) LBA 5 x2 by DMA into RAM 0x8000 (one INPUT_LAST, interrupt), ATN + IDENTIFY first */
        memset(tb_ram + 0x8000, 0, 0x500);
        desc(0x1600, 0x3030, 0x400, 0x8000, 0);
        desc(0x1610, 0x7000, 0, 0, 0);
        CHECK(select(true) == 1 && rd(mr(4), 1) == 0x02, "select with ATN, IDENTIFY message, COMMAND phase");
        CHECK(cmd({0x28, 0, 0, 0, 0, 5, 0, 0, 2, 0}) == 1, "READ(10) LBA 5 x2");
        wr(mr(1), 0x04, 1); wr(mr(0), 0x00, 1); wr(mr(3), 0x86, 1);
        wr(D0 + 0x0C, bswap(0x1600), 4);
        wr(D0, 0x008000F0, 4);
        CHECK(wait_int() == 1 && rd(mr(0), 1) == 0 && rd(mr(1), 1) == 0, "DMA DataIn 1024 -> CMD_DONE, count 0");
        clocks(200);
        {
            bool m = true;
            for (uint32_t j = 0; j < 0x400; ++j) m = m && tb_ram[0x8000 + j] == pat(5 + j / 512, j % 512);
            CHECK(m && tb_ram[0x8400] == 0, "READ(10) data in RAM through DBDMA ch 0");
        }
        CHECK((gle16(0x160E) & ~0xE0) == 0x8400 && gle16(0x160C) == 0 && (rd(D0 + 4, 4) & ~0xE0000000u) == 0x00800000,
              "ch 0 descriptor written back, stopped (%04x %08x)", gle16(0x160E), rd(D0 + 4, 4));
        CHECK(bswap(rd(0xF300002C, 4)) & 1u, "PIC DMA level 0 (MESH DMA)");
        wr(0xF3000028, bswap(1u), 4);
        wr(D0, 0x000000F0, 4);
        CHECK(finish(st) && st == 0, "READ(10) status GOOD");
        /* READ(6) LBA 1, BusFree while DATA IN -> phase mismatch, then the data by PIO */
        select(false);
        CHECK(cmd({0x08, 0, 0, 1, 1, 0}) == 1, "READ(6) LBA 1");
        wr(mr(3), 0x09, 1);
        CHECK(wait_int() == 0x02, "BusFree in DATA IN -> exception only");
        bool same = pio_in(512, b) == 1 && b.size() == 512;
        for (uint32_t j = 0; same && j < 512; ++j) same = b[j] == pat(1, j);
        CHECK(same, "READ(6) data by PIO (FIFO, 16 at a time)");
        CHECK(finish(st) && st == 0, "READ(6) status GOOD");
        /* WRITE(10) LBA 20 by DMA from RAM, read back */
        for (uint32_t j = 0; j < 512; ++j) tb_ram[0x8000 + j] = (uint8_t)(0xC3 ^ j);
        desc(0x1600, 0x1030, 0x200, 0x8000, 0);
        select(false);
        CHECK(cmd({0x2A, 0, 0, 0, 0, 20, 0, 0, 1, 0}) == 1 && rd(mr(4), 1) == 0x20, "WRITE(10) -> DATA OUT");
        wr(mr(1), 0x02, 1); wr(mr(0), 0x00, 1); wr(mr(3), 0x85, 1);
        wr(D0 + 0x0C, bswap(0x1600), 4);
        wr(D0, 0x008000F0, 4);
        CHECK(wait_int() == 1, "DMA DataOut 512 -> CMD_DONE");
        clocks(2000);
        CHECK(finish(st) && st == 0, "WRITE(10) status GOOD");
        wr(0xF3000028, bswap(1u), 4);
        wr(D0, 0x000000F0, 4);
        select(false);
        cmd({0x28, 0, 0, 0, 0, 20, 0, 0, 1, 0});
        same = pio_in(512, b) == 1;
        for (uint32_t j = 0; same && j < 512; ++j) same = b[j] == (uint8_t)(0xC3 ^ j);
        CHECK(same && finish(st) && st == 0, "written block reads back");
        /* errors and capacity */
        select(false);
        CHECK(cmd({0x28, 0, 0, 0, 0, 63, 0, 0, 2, 0}) == 1 && rd(mr(4), 1) == 0x23, "past the end -> STATUS phase");
        CHECK(finish(st) && st == 2, "CHECK CONDITION");
        select(false);
        cmd({0x03, 0, 0, 0, 18, 0});
        CHECK(pio_in(18, b) == 1 && b[0] == 0x70 && b[2] == 5 && b[12] == 0x21 && finish(st) && st == 0,
              "REQUEST SENSE: ILLEGAL REQUEST / 21");
        select(false);
        cmd({0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0});
        CHECK(pio_in(8, b) == 1 && b[3] == 63 && b[6] == 2 && b[7] == 0 && finish(st) && st == 0,
              "READ CAPACITY: last block 63, 512 bytes");
        select(false);
        cmd({0xC1, 0, 0, 0, 0, 0});
        CHECK(rd(mr(4), 1) == 0x23 && finish(st) && st == 2, "unknown opcode -> CHECK CONDITION");
        wr(mr(3), 0x04, 1);
        CHECK(wait_int() == 3 && (rd(mr(7), 1) & 2) == 0, "phase command with no target -> PHASE_MM");
        wr(mr(0xC), 1, 1); wr(mr(3), 0x02, 1);
        clocks(5000);
        CHECK(wait_int() == 3, "ID 1 still times out");
        /* AppleMesh channel program, ID 0 present: Select with ATN completes,
           S6 & S7 set -> no branch, stage 5, target in MESSAGE OUT */
        CHECK(mesh_cp_select(0) == 5, "MESH CP: select ID 0 -> stage 5 (stage %x)", gle32(0xA100));
        CHECK(rd(mr(0xA), 1) == 0x01 && (rd(mr(4), 1) & 7) == 6, "MESH CP: connected, MESSAGE OUT (int %02x bs0 %02x)",
              rd(mr(0xA), 1), rd(mr(4), 1));
        wr(mr(0xA), 0x07, 1);
        wr(mr(5), 0x80, 1); wr(mr(5), 0x00, 1);         /* SCSI bus reset: release the target */
        clocks(100);
        uint64_t rq, rs, wq, ws;
        sim_top_drive_stats(1, &rq, &rs, &wq, &ws);
        CHECK(rq == 3 && rs == 4 && wq == 1 && ws == 1, "SCSI block requests %llu/%llu, %llu/%llu",
              (unsigned long long)rq, (unsigned long long)rs, (unsigned long long)wq, (unsigned long long)ws);
        sim_top_drive_close(1);
        remove(dpath.c_str());

        /* CD-ROM at ID 3: 64 sectors = 16 blocks of 2048 */
        {
            FILE *f = fopen(dpath.c_str(), "wb");
            for (uint32_t l = 0; l < 64; ++l)
                for (uint32_t j = 0; j < 512; ++j) fputc(pat(l, j), f);
            fclose(f);
        }
        CHECK(select(false, 3) == 3, "no disc ever in the CD drive: ID 3 selection timeout");
        CHECK(sim_top_drive_open(2, dpath.c_str(), 0) == 0, "CD image opened");
        clocks(2000);
        CHECK(select(false, 0) == 3, "no disk at ID 0 now: selection timeout");
        CHECK(select(false, 3) == 1, "CD-ROM selected at ID 3");
        cmd({0x12, 0, 0, 0, 36, 0});
        CHECK(pio_in(36, b) == 1 && b[0] == 0x05 && b[1] == 0x80 &&
              std::string(b.begin() + 16, b.begin() + 31) == "SIM SCSI CD-ROM" && finish(st) && st == 0,
              "CD INQUIRY: type 5, removable");
        select(false, 3);
        cmd({0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0});
        CHECK(pio_in(8, b) == 1 && b[3] == 15 && b[6] == 0x08 && finish(st) && st == 0, "CD READ CAPACITY: 16 x 2048");
        select(false, 3);
        cmd({0x28, 0, 0, 0, 0, 2, 0, 0, 1, 0});
        same = pio_in(2048, b) == 1 && b.size() == 2048;
        for (uint32_t j = 0; same && j < 2048; ++j) same = b[j] == pat(8 + j / 512, j % 512);
        CHECK(same && finish(st) && st == 0, "CD READ(10) block 2 = sectors 8..11");
        select(false, 3);
        cmd({0x1A, 0, 0x30, 0, 36, 0});
        CHECK(pio_in(36, b) == 1 && b[0] == 35 && b[12] == 0x30 && b[13] == 0x16 &&
              std::string(b.begin() + 14, b.begin() + 33) == "APPLE COMPUTER, INC" && finish(st) && st == 0,
              "MODE SENSE Apple page 0x30");
        auto mode_select_bs = [&](uint8_t mid) {
            select(false, 3);
            cmd({0x15, 0x10, 0, 0, 12, 0});
            wr(mr(1), 0, 1); wr(mr(0), 12, 1); wr(mr(3), 0x05, 1);
            for (uint8_t v : std::vector<uint8_t>{0, 0, 0, 8, 0, 0, 0, 0, 0, 0, mid, 0}) wr(mr(2), v, 1);
            uint32_t i = wait_int();
            return i == 1 && finish(st) && st == 0;
        };
        select(false, 3);
        cmd({0x1A, 0, 0x3F, 0, 12, 0});
        CHECK(pio_in(12, b) == 1 && (b[2] & 0x80) && b[10] == 0x08 && finish(st) && st == 0,
              "CD MODE SENSE: write protected, 2048-byte blocks");
        CHECK(mode_select_bs(0x02), "MODE SELECT block length 512");
        select(false, 3);
        cmd({0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0});
        CHECK(pio_in(8, b) == 1 && b[3] == 63 && b[6] == 0x02 && finish(st) && st == 0, "512-byte blocks: 64 x 512");
        select(false, 3);
        cmd({0x08, 0, 0, 5, 1, 0});
        same = pio_in(512, b) == 1;
        for (uint32_t j = 0; same && j < 512; ++j) same = b[j] == pat(5, j);
        CHECK(same && finish(st) && st == 0, "READ(6) of 512-byte block 5");
        CHECK(mode_select_bs(0x08), "MODE SELECT back to 2048");
        select(false, 3);
        cmd({0x43, 0, 0, 0, 0, 0, 0, 0, 20, 0});
        CHECK(pio_in(20, b) == 1 && b[1] == 0x12 && b[2] == 1 && b[5] == 0x14 && b[14] == 0xAA && b[19] == 16 &&
              finish(st) && st == 0, "READ TOC (LBA): track 1, lead-out at 16");
        select(false, 3);
        cmd({0x43, 0x02, 0, 0, 0, 0, 0, 0, 20, 0});
        CHECK(pio_in(20, b) == 1 && b[17] == 0 && b[18] == 2 && b[19] == 16 && finish(st) && st == 0,
              "READ TOC (MSF): lead-out 00:02:16");
        select(false, 3);
        CHECK(cmd({0x2A, 0, 0, 0, 0, 1, 0, 0, 1, 0}) == 1 && rd(mr(4), 1) == 0x23 && finish(st) && st == 2,
              "CD WRITE -> CHECK CONDITION");
        select(false, 3);
        cmd({0x03, 0, 0, 0, 18, 0});
        CHECK(pio_in(18, b) == 1 && b[2] == 7 && b[12] == 0x27 && finish(st) && st == 0, "sense: DATA PROTECT / 27");
        sim_top_drive_stats(2, &rq, &rs, &wq, &ws);
        CHECK(rq == 2 && rs == 5 && wq == 0, "CD block requests %llu/%llu", (unsigned long long)rq, (unsigned long long)rs);
        /* media handling: eject, empty drive on the bus, new disc -> UNIT ATTENTION 28 */
        auto tur = [&]() { select(false, 3); cmd({0x00, 0, 0, 0, 0, 0}); finish(st); return st; };
        auto sense = [&](uint8_t &key, uint8_t &asc) {
            select(false, 3); cmd({0x03, 0, 0, 0, 18, 0});
            bool ok = pio_in(18, b) == 1 && finish(st) && st == 0;
            key = b[2] & 0x0F; asc = b[12]; return ok;
        };
        uint8_t key = 0xFF, asc = 0xFF;
        CHECK(tur() == 0, "CD TEST UNIT READY with a disc: GOOD");
        select(false, 3);
        CHECK(cmd({0x1B, 0, 0, 0, 0x02, 0}) == 1 && finish(st) && st == 0, "START STOP UNIT LoEj (eject): GOOD");
        CHECK(tur() == 2 && sense(key, asc) && key == 2 && asc == 0x3A, "ejected: TUR -> NOT READY / 3A (%x/%02x)", key, asc);
        select(false, 3);
        CHECK(cmd({0x28, 0, 0, 0, 0, 2, 0, 0, 1, 0}) == 1 && rd(mr(4), 1) == 0x23 && finish(st) && st == 2,
              "ejected: READ(10) -> CHECK CONDITION, no data phase");
        select(false, 3);
        cmd({0x12, 0, 0, 0, 36, 0});
        CHECK(pio_in(36, b) == 1 && b[0] == 0x05 && finish(st) && st == 0, "ejected: INQUIRY still answers");
        select(false, 3);
        CHECK(cmd({0x1B, 0, 0, 0, 0x03, 0}) == 1 && finish(st) && st == 0, "START STOP UNIT LoEj+Start (load): GOOD");
        CHECK(tur() == 2 && sense(key, asc) && key == 6 && asc == 0x28, "reloaded: UNIT ATTENTION / 28 once (%x/%02x)", key, asc);
        CHECK(tur() == 0, "then TUR GOOD");
        sim_top_drive_close(2);
        clocks(100);
        CHECK(select(false, 3) == 1 && cmd({0x00, 0, 0, 0, 0, 0}) == 1 && finish(st) && st == 2,
              "image unmounted: drive still on the bus, TUR -> CHECK CONDITION");
        CHECK(sense(key, asc) && key == 2 && asc == 0x3A, "empty drive: NOT READY / 3A (%x/%02x)", key, asc);
        CHECK(sim_top_drive_open(2, dpath.c_str(), 0) == 0, "CD image mounted again");
        clocks(2000);
        CHECK(tur() == 2 && sense(key, asc) && key == 6 && asc == 0x28, "new disc: UNIT ATTENTION / 28 (%x/%02x)", key, asc);
        select(false, 3);
        cmd({0x28, 0, 0, 0, 0, 3, 0, 0, 1, 0});
        same = pio_in(2048, b) == 1 && b.size() == 2048;
        for (uint32_t j = 0; same && j < 2048; ++j) same = b[j] == pat(12 + j / 512, j % 512);
        CHECK(same && finish(st) && st == 0, "new disc: READ(10) block 3 = sectors 12..15");
        select(false, 3);
        cmd({0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0});
        CHECK(pio_in(8, b) == 1 && b[3] == 15 && b[6] == 0x08 && finish(st) && st == 0, "new disc: READ CAPACITY 16 x 2048");
        sim_top_drive_close(2);
        remove(dpath.c_str());
    }

    /* ---- ATAPI CD-ROM on IDE1 (+0x21000), DBDMA channel 12, PIC 14 / DMA 3 ---- */
    {
        const uint32_t A1 = 0xF3021000, D12 = 0xF3008C00;
        auto ar = [&](int r) { return A1 + (uint32_t)r * 0x10; };
        auto pat = [](uint32_t s5, uint32_t j) { return (uint8_t)(s5 * 11 + j * 5 + (j >> 8)); };
        const char *df = getenv("TB_DISK_FILE");
        std::string cpath = std::string(df ? df : "tb_disk.img") + ".atapi";
        {
            FILE *f = fopen(cpath.c_str(), "wb");
            for (uint32_t l = 0; l < 64; ++l)
                for (uint32_t j = 0; j < 512; ++j) fputc(pat(l, j), f);
            fclose(f);
        }
        CHECK(rd(ar(7), 1) == 0 && rd(ar(4), 1) == 0, "IDE1 with the CD on SCSI: empty bus (reads 0)");
        sim_top_set_cd_atapi(1);
        clocks(50);
        CHECK(rd(ar(4), 1) == 0x14 && rd(ar(5), 1) == 0xEB && rd(ar(2), 1) == 1 && rd(ar(3), 1) == 1 &&
              rd(ar(7), 1) == 0x00, "ATAPI signature (count 1, sector 1, cyl EB14, status 00)");
        auto wnb = [&]() { for (int k = 0; k < 40000; ++k) { uint32_t s = rd(ar(0x16), 1); if (!(s & 0x80)) return s; clocks(20); } return 0xFFu; };
        wr(ar(0x16), 0x0E, 1);
        CHECK(rd(ar(0x16), 1) == 0x80, "IDE1 SRST -> BSY");
        wr(ar(4), 0x00, 1);
        wr(ar(0x16), 0x0A, 1);
        CHECK(wnb() == 0x00 && rd(ar(4), 1) == 0x14 && rd(ar(5), 1) == 0xEB, "SRST released: ATAPI signature, status 00");
        wr(ar(6), 0xB0, 1);
        CHECK(rd(ar(7), 1) == 0, "IDE1 slave: absent (status 0)");
        wr(ar(6), 0xA0, 1);
        wr(0xF3000024, bswap((1u << 14) | (1u << 3)), 4);
        wr(ar(0x16), 0x08, 1);                             /* nIEN clear */
        /* IDENTIFY DEVICE: the IDENTIFY PACKET data, not an abort (atapi_cd.v header: 9.2.2 Iomega Driver hang) */
        wr(ar(7), 0xEC, 1);
        CHECK(wnb() == 0x58 && sim_top_poll_irq(4) == 1 && rd(ar(4), 1) == 0x14 && rd(ar(5), 1) == 0xEB,
              "IDENTIFY DEVICE -> DRQ, INTRQ on PIC 14, signature cylinders kept");
        {
            std::vector<uint16_t> ie(256);
            for (int k = 0; k < 256; ++k) { uint32_t w = rd(ar(0), 2); ie[k] = (uint16_t)((w >> 8) | (w << 8)); }
            CHECK(ie[0] == 0x85C0 && ie[49] == 0x0300 && (ie[27] >> 8) == 'M' && rd(ar(7), 1) == 0x50 &&
                  !(bswap(rd(0xF300002C, 4)) & (1u << 14)), "IDENTIFY DEVICE data = IDENTIFY PACKET (word 0 %04x), "
                  "then status 50, no INTRQ at the end", ie[0]);
            wr(0xF3000028, bswap(1u << 14), 4);
        }
        wr(ar(7), 0xA1, 1);
        CHECK(wnb() == 0x58 && sim_top_poll_irq(4) == 1, "IDENTIFY PACKET DEVICE -> DRQ, INTRQ on PIC 14");
        std::vector<uint16_t> id(256);
        for (int k = 0; k < 256; ++k) { uint32_t w = rd(ar(0), 2); id[k] = (uint16_t)((w >> 8) | (w << 8)); }
        CHECK(id[0] == 0x85C0 && id[49] == 0x0300 && id[63] == 0x0407 && (id[27] >> 8) == 'M',
              "IDENTIFY PACKET words 0/49/63/27 %04x %04x %04x %04x", id[0], id[49], id[63], id[27]);
        CHECK(rd(ar(7), 1) == 0x50 && !(bswap(rd(0xF300002C, 4)) & (1u << 14)), "status read clears INTRQ");
        wr(0xF3000028, bswap(1u << 14), 4);

        CHECK(sim_top_drive_open(2, cpath.c_str(), 0) == 0, "CD image on the ATAPI drive");
        clocks(2000);
        /* PACKET, PIO: returns the final status; data in -> out, data out <- dout */
        int nchunks = 0;
        auto packet = [&](std::vector<uint8_t> cdb, uint16_t bcl, std::vector<uint8_t> &out, bool dma = false,
                          const std::vector<uint8_t> &dout = {}) -> uint32_t {
            out.clear(); nchunks = 0;
            cdb.resize(12, 0);
            wr(ar(1), dma ? 1 : 0, 1); wr(ar(4), bcl & 0xFF, 1); wr(ar(5), bcl >> 8, 1);
            wr(ar(7), 0xA0, 1);
            if (wnb() != 0x58 || (rd(ar(2), 1) & 3) != 1) return 0x100;
            for (int k = 0; k < 12; k += 2) wr(ar(0), (uint32_t)cdb[k] << 8 | cdb[k + 1], 2);
            size_t di = 0;
            for (int guard = 0; guard < 64; ++guard) {
                uint32_t s = wnb(), ir = rd(ar(2), 1) & 3;
                if (s & 0x08) {
                    uint32_t n = rd(ar(4), 1) | rd(ar(5), 1) << 8;
                    ++nchunks;
                    if (ir == 2) {
                        for (uint32_t k = 0; k < (n + 1) / 2; ++k) {
                            uint32_t w = rd(ar(0), 2);
                            out.push_back((uint8_t)(w >> 8)); if (2 * k + 1 < n) out.push_back((uint8_t)w);
                        }
                    } else if (ir == 0) {
                        for (uint32_t k = 0; k < (n + 1) / 2; ++k, di += 2)
                            wr(ar(0), (uint32_t)(di < dout.size() ? dout[di] : 0) << 8 | (di + 1 < dout.size() ? dout[di + 1] : 0), 2);
                    } else return 0x200 | s;
                } else
                    return ir == 3 ? s : (0x300 | s);
            }
            return 0x400;
        };
        std::vector<uint8_t> b;
        CHECK(packet({0x00}, 0, b) == 0x50, "TEST UNIT READY: GOOD (status 50, reason IO|CoD)");
        CHECK(sim_top_poll_irq(4) == 1, "packet completion interrupts (PIC 14)");
        rd(ar(7), 1); wr(0xF3000028, bswap(1u << 14), 4);
        CHECK(packet({0x12, 0, 0, 0, 36}, 0xFFFE, b) == 0x50 && b.size() == 36 && b[0] == 0x05 && b[1] == 0x80 &&
              std::string(b.begin() + 16, b.begin() + 31) == "SIM SCSI CD-ROM", "INQUIRY: CD-ROM, removable");
        CHECK(packet({0x12, 0, 0, 0, 35}, 0xFFFE, b) == 0x50 && b.size() == 35, "INQUIRY 35 bytes: odd byte count");
        CHECK(packet({0x25}, 8, b) == 0x50 && b.size() == 8 && b[3] == 15 && b[6] == 0x08, "READ CAPACITY: 16 x 2048");
        bool m = packet({0x28, 0, 0, 0, 0, 2, 0, 0, 1}, 0xFFFE, b) == 0x50 && b.size() == 2048 && nchunks == 1;
        for (uint32_t j = 0; m && j < 2048; ++j) m = b[j] == pat(8 + j / 512, j % 512);
        CHECK(m, "READ(10) block 2 (PIO, one chunk)");
        m = packet({0x28, 0, 0, 0, 0, 1, 0, 0, 3}, 0x1000, b) == 0x50 && b.size() == 6144 && nchunks == 3;
        for (uint32_t j = 0; m && j < 6144; ++j) m = b[j] == pat(4 + j / 512, j % 512);
        CHECK(m, "READ(10) blocks 1-3 in 2048-byte chunks (%d chunks, %zu bytes)", nchunks, b.size());
        m = packet({0x28, 0, 0, 0, 0, 5, 0, 0, 1}, 512, b) == 0x50 && b.size() == 2048 && nchunks == 4;
        for (uint32_t j = 0; m && j < 2048; ++j) m = b[j] == pat(20 + j / 512, j % 512);
        CHECK(m, "byte count limit 512: four chunks (%d)", nchunks);
        m = packet({0xA8, 0, 0, 0, 0, 3, 0, 0, 0, 1}, 0xFFFE, b) == 0x50 && b.size() == 2048;
        for (uint32_t j = 0; m && j < 2048; ++j) m = b[j] == pat(12 + j / 512, j % 512);
        CHECK(m, "READ(12) block 3");
        /* READ CD as the Mac ROM sends it to boot (user data only, byte 9 = 0x10) */
        m = packet({0xBE, 0, 0, 0, 0, 6, 0, 0, 1, 0x10, 0, 0}, 0xFFFE, b) == 0x50 && b.size() == 2048;
        for (uint32_t j = 0; m && j < 2048; ++j) m = b[j] == pat(24 + j / 512, j % 512);
        CHECK(m, "READ CD (BE) block 6, user data");
        CHECK(packet({0xBE, 0, 0, 0, 0, 6, 0, 0, 1, 0xF8, 0, 0}, 0xFFFE, b) == 0x51 && rd(ar(1), 1) == 0x50,
              "READ CD with sync/header: ILLEGAL REQUEST (%02x)", rd(ar(1), 1));
        CHECK(packet({0x03, 0, 0, 0, 18}, 0xFFFE, b) == 0x50 && b.size() == 18 && (b[2] & 15) == 5 && b[12] == 0x24,
              "REQUEST SENSE after bad READ CD: 5/24");
        CHECK(packet({0x28, 0, 0, 0, 0, 20, 0, 0, 1}, 0xFFFE, b) == 0x51 && rd(ar(1), 1) == 0x50,
              "READ past the end: ERR, error = ILLEGAL REQUEST << 4 (%02x)", rd(ar(1), 1));
        CHECK(packet({0x03, 0, 0, 0, 18}, 0xFFFE, b) == 0x50 && b.size() == 18 && (b[2] & 15) == 5 && b[12] == 0x21,
              "REQUEST SENSE: 5/21");
        CHECK(packet({0x15, 0x10, 0, 0, 12}, 0xFFFE, b, false, {0, 0, 0, 8, 0, 0, 0, 0, 0, 0, 0x08, 0}) == 0x50,
              "MODE SELECT(6), 12 bytes data out (PIO)");
        CHECK(packet({0x43, 0, 0, 0, 0, 0, 0, 0, 20}, 0xFFFE, b) == 0x50 && b.size() == 20 && b[2] == 1 && b[19] == 16,
              "READ TOC: lead-out 16");
        CHECK(packet({0x43, 2, 0, 0, 0, 0, 0, 0, 0x30, 0x80}, 0xFFFE, b) == 0x50 && b.size() == 48 && b[1] == 0x2E &&
              b[7] == 0xA0 && b[12] == 1 && b[18] == 0xA1 && b[29] == 0xA2 && b[34] == 0 && b[35] == 2 && b[36] == 16 &&
              b[40] == 1 && b[46] == 2, "READ TOC format 2 (full TOC): A0/A1/A2 lead-out 00:02:16, track 1 00:02:00");
        CHECK(packet({0x5A, 0, 0x2A, 0, 0, 0, 0, 0, 28}, 0xFFFE, b) == 0x50 && b.size() == 28 && b[1] == 26 && b[7] == 0 &&
              b[8] == 0x2A && b[9] == 0x12 && b[14] == 0x29, "MODE SENSE(10) page 2A: CD capabilities, no block descriptor");
        CHECK(packet({0x5A, 0, 0x2A, 0, 0, 0, 0, 0, 8}, 0xFFFE, b) == 0x50 && b.size() == 8 && b[1] == 26,
              "MODE SENSE(10) page 2A header only: length 26");
        /* READ(10) blocks 4-5 by DMA: INPUT_LAST 4096 to 0x6000 on channel 12 */
        memset(tb_ram + 0x6000, 0, 0x1100);
        desc(0x1600, 0x3030, 0x1000, 0x6000, 0);
        desc(0x1610, 0x7000, 0, 0, 0);
        wr(D12 + 0x0C, bswap(0x1600), 4);
        wr(D12, 0x008000F0, 4);
        uint32_t st = packet({0x28, 0, 0, 0, 0, 4, 0, 0, 2}, 0xFFFE, b, true);
        m = st == 0x50 && b.empty();
        for (uint32_t j = 0; m && j < 4096; ++j) m = tb_ram[0x6000 + j] == pat(16 + j / 512, j % 512);
        CHECK(m && tb_ram[0x7000] == 0, "READ(10) by DMA through channel 12 (status %x)", st);
        CHECK(bswap(rd(0xF300002C, 4)) & (1u << 3), "PIC DMA level 3 (IDE1 DMA)");
        wr(D12, 0x000000F0, 4);
        rd(ar(7), 1); wr(0xF3000028, bswap((1u << 14) | (1u << 3)), 4);
        CHECK(packet({0x1B, 0, 0, 0, 0x02}, 0, b) == 0x50, "START STOP UNIT eject");
        CHECK(packet({0x00}, 0, b) == 0x51 && rd(ar(1), 1) == 0x20, "ejected: TUR -> NOT READY (error %02x)", rd(ar(1), 1));
        CHECK(packet({0x1B, 0, 0, 0, 0x03}, 0, b) == 0x50 && packet({0x00}, 0, b) == 0x51 && rd(ar(1), 1) == 0x60 &&
              packet({0x00}, 0, b) == 0x50, "load: UNIT ATTENTION once, then GOOD");
        uint64_t rq, rs, wq, ws;
        sim_top_drive_stats(2, &rq, &rs, &wq, &ws);
        CHECK(wq == 0 && rq >= 6, "ATAPI block requests %llu/%llu", (unsigned long long)rq, (unsigned long long)rs);
        sim_top_drive_close(2);
        clocks(100);
        CHECK(packet({0x00}, 0, b) == 0x51 && rd(ar(1), 1) == 0x20, "no disc: drive still answers, NOT READY");
        wr(0xF3000024, 0, 4);
        sim_top_set_cd_atapi(0);
        clocks(20);
        CHECK(rd(ar(7), 1) == 0 && rd(ar(4), 1) == 0, "CD back on SCSI: IDE1 empty again");
        remove(cpath.c_str());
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

    /* Slow host (board, 9.2.2 stall): a one-second packet falls due while a
       transaction is open. The host ends it (TIP + BYTEACK negated), sees the
       idle dummy SR flag, but reads SR only ~300 us later (an interrupt in
       between), as the ROM Cuda Manager does at ffc0a1dc..ffc0a1e4. The one
       SR read must not swallow the SR interrupt of the next packet: Cuda may
       start an unsolicited packet only after the previous flag was read. */
    {
        CHECK(cuda_send_recv({0x01, 0x1B, 0x03}, r) && r.size() >= 3, "ONE_SECOND_MODE 3 (slow host)");
        /* READ_PRAM, open-ended, held open across a one-second tick */
        wr(VREG(vACR), rd(VREG(vACR), 1) | 0x10, 1);
        wr(VREG(vSR), 0x01, 1);
        wr(VREG(vB), rd(VREG(vB), 1) & ~TIP, 1);
        bool ok = wait_sr();
        rd(VREG(vSR), 1);
        for (uint8_t b : {0x07, 0x00, 0x10}) {
            wr(VREG(vSR), b, 1);
            wr(VREG(vB), rd(VREG(vB), 1) ^ BACK, 1);
            ok = ok && wait_sr();
            rd(VREG(vSR), 1);
        }
        wr(VREG(vACR), rd(VREG(vACR), 1) & ~0x10, 1);
        wr(VREG(vB), rd(VREG(vB), 1) | TIP | BACK, 1);
        ok = ok && wait_sr();
        rd(VREG(vSR), 1);
        int k = 0;
        while ((rd(VREG(vB), 1) & TREQ) && ++k < 2000) clocks(200);
        wr(VREG(vB), rd(VREG(vB), 1) & ~TIP, 1);
        for (int i = 0; i < 4; ++i) {
            ok = ok && wait_sr();
            rd(VREG(vSR), 1);
            wr(VREG(vB), rd(VREG(vB), 1) ^ BACK, 1);
        }
        clocks(66820000 + 1000000);                      /* tick falls due, transaction open */
        wr(VREG(vB), rd(VREG(vB), 1) | TIP | BACK, 1);   /* end of transaction */
        ok = ok && wait_sr();                            /* idle dummy flag seen ... */
        clocks(20000);                                   /* ... SR read ~300 us later */
        rd(VREG(vSR), 1);
        CHECK(ok, "slow host: transaction");
        bool flag = wait_sr();
        bool treq = !(rd(VREG(vB), 1) & TREQ);
        CHECK(!treq || flag,"slow host: TREQ asserted with no SR interrupt to announce it");
        CHECK(treq && cuda_read_async(r) && (r.size() == 7 || r.size() == 1),
              "slow host: one-second packet after the flag was read -> %s", hex(r).c_str());
        CHECK(cuda_send_recv({0x01, 0x1B, 0x00}, r) && r.size() >= 3, "ONE_SECOND_MODE off (slow host)");
        clocks(66820000 + 1000000);
        if (!(rd(VREG(vB), 1) & TREQ)) cuda_read_async(r);
    }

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

        /* ADB event script (MACG3_SIM_ADB format): type + mouse, delivered in guest time */
        {
            const char *sp = "tb_adb.txt";
            FILE *f = fopen(sp, "w");
            fprintf(f, "# bench\nwait 1\ntype a\nmouse 3 -2 1\n");
            fclose(f);
            CHECK(sim_top_adb_script(sp) == 0 && sim_top_adb_pending() > 0, "ADB script loaded");
            remove(sp);
            for (int k = 0; k < 400 && sim_top_adb_pending(); ++k) clocks(100000);
            CHECK(sim_top_adb_pending() == 0, "ADB script played");
            CHECK(adb({0x00, 0x2C}) && is({0x00, 0x80, 0x2C, 0x00, 0x80}), "script 'type a' -> key down/up %s", hex(r).c_str());
            CHECK(adb({0x00, 0x3C}) && r.size() == 5 && (r[3] & 0x7F) == 0x7E && !(r[3] & 0x80) && (r[4] & 0x7F) == 3,
                  "script mouse 3 -2 button -> %s", hex(r).c_str());
        }
    }
    /* SPD byte 2..5 of DIMM 1 (I2C 0x57 -> 0xAE/0xAF) */
    CHECK(cuda_read_n({0x01, 0x25, 0xAE, 0x02, 0xAF}, 4, r) && r.size() == 7 &&
          r[3] == 0x04 && r[4] == 12 && r[5] == 10 && r[6] == 1, "SPD -> %s", hex(r).c_str());
    /* the SPD follows the guest RAM size (seam RAM_SIZE): column bits 9 / 11, row density (byte 31) 0x10 / 0x40 */
    for (auto sz : std::vector<std::pair<uint32_t, int>>{{0x04000000u, 9}, {0x10000000u, 11}, {0x08000000u, 10}, {0u, 10}}) {
        sim_top_set_ram_size(sz.first);
        std::vector<uint8_t> d;
        bool ok = cuda_read_n({0x01, 0x25, 0xAE, 0x04, 0xAF}, 1, r) && r.size() == 4 && r[3] == sz.second &&
                  cuda_read_n({0x01, 0x25, 0xAE, 0x1F, 0xAF}, 1, d) && d.size() == 4 &&
                  d[3] == (sz.second == 9 ? 0x10 : sz.second == 11 ? 0x40 : 0x20);
        CHECK(ok, "RAM %u MB: SPD cols %s dens %s", sz.first >> 20, hex(r).c_str(), hex(d).c_str());
    }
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

    /* ---- Cuda power control (POWER_DOWN 0x0A / RESTART_SYSTEM 0x11) ----
       No reply (a real Cuda drops the power / resets at once); the request
       is latched for the host (seam POWER) until the chipset reset. */
    {
        CHECK(sim_top_power_state() == 0, "power state 0 before");
        CHECK(cuda_send_power({0x01, 0x0A}, 85 * 200), "POWER_DOWN: no SR interrupt after the packet");
        CHECK(rd(VREG(vB), 1) & TREQ, "POWER_DOWN: no reply (TREQ negated)");
        CHECK(sim_top_power_state() == 1, "POWER_DOWN latched: state %d", sim_top_power_state());
        clocks(100000);
        CHECK(sim_top_power_state() == 1, "POWER_DOWN sticky");
        CHECK(!(rd(VREG(vIFR), 1) & 0x04) && (rd(VREG(vB), 1) & TREQ),
              "POWER_DOWN: Cuda silent (no SR interrupt, TREQ negated, no autopoll / one-second packets)");
        wr(VREG(vB), rd(VREG(vB), 1) & ~TIP, 1);       /* host pokes the handshake: still silent */
        clocks(85 * 200);
        CHECK(!(rd(VREG(vIFR), 1) & 0x04) && (rd(VREG(vB), 1) & TREQ), "POWER_DOWN: handshake ignored");
        wr(VREG(vB), rd(VREG(vB), 1) | TIP, 1);
        sim_top_chip_reset();
        CHECK(sim_top_power_state() == 0, "chip reset clears POWER_DOWN");
        /* VIA back to reset state: drive TIP/BYTEACK again, resync like the ROM */
        wr(VREG(vDIRB), 0x30, 1);
        wr(VREG(vB), (rd(VREG(vB), 1) | TIP) & ~BACK, 1);
        clocks(85 * 10);
        wr(VREG(vB), rd(VREG(vB), 1) | BACK, 1);
        clocks(85 * 10);
        wait_sr(); rd(VREG(vSR), 1);
        CHECK(cuda_send_power({0x01, 0x11}, 85 * 200), "RESTART_SYSTEM: no SR interrupt after the packet");
        CHECK(rd(VREG(vB), 1) & TREQ, "RESTART_SYSTEM: no reply (TREQ negated)");
        CHECK(sim_top_power_state() == 2, "RESTART_SYSTEM latched: state %d", sim_top_power_state());
        sim_top_chip_reset();
        CHECK(sim_top_power_state() == 0, "chip reset clears RESTART_SYSTEM");
        wr(VREG(vDIRB), 0x30, 1);
        wr(VREG(vB), (rd(VREG(vB), 1) | TIP) & ~BACK, 1);
        clocks(85 * 10);
        wr(VREG(vB), rd(VREG(vB), 1) | BACK, 1);
        clocks(85 * 10);
        wait_sr(); rd(VREG(vSR), 1);
        CHECK(cuda_send_recv({0x01, 0x03}, r) && r.size() == 7 && r[0] == 1 && r[2] == 0x03,
              "Cuda answers after the restart reset: %s", hex(r).c_str());
        /* PRAM and RTC are battery-backed: the chipset reset (Restart) keeps them
           (SET_REAL_TIME 0xB0000000 and PRAM 0x10 = 5A C3 were written above) */
        CHECK(r.size() == 7 && r[3] == 0xB0, "RTC kept over the chipset reset: %s", hex(r).c_str());
        CHECK(cuda_read_n({0x01, 0x07, 0x00, 0x10}, 2, r) && r.size() == 5 && r[3] == 0x5A && r[4] == 0xC3,
              "PRAM kept over the chipset reset: %s", hex(r).c_str());
    }

    /* ---- BMac Ethernet (+0x11000), no cable: chip ID, SROM station address, no PHY, link
       down, transmit through DBDMA channel 2 completes (FrameSent, PIC 42), receive idle ---- */
    {
        const uint32_t B = 0xF3011000, D2 = 0xF3008200, D3 = 0xF3008300;
        /* the drivers' accessors: byte-reversed halfwords (lhbrx / sthbrx) */
        auto brd = [&](uint32_t r) { uint32_t v = rd(B + r, 2); return (uint16_t)(((v & 0xFF) << 8) | ((v >> 8) & 0xFF)); };
        auto bwr = [&](uint32_t r, uint16_t v) { wr(B + r, ((v & 0xFF) << 8) | (v >> 8), 2); };
        CHECK(brd(0x170) == 0x00B0, "BMac CHIPID %04x (want 00B0, Heathrow)", brd(0x170));
        CHECK(rd(B + 0x170, 4) == 0xB0000000, "BMac CHIPID word read %08x", rd(B + 0x170, 4));
        CHECK(rd(B + 0x170, 1) == 0xB0 && rd(B + 0x171, 1) == 0, "BMac CHIPID bytes (LE)");
        /* registers read back (MADD0, hash), byte writes merge */
        bwr(0x680, 0x1234);
        CHECK(brd(0x680) == 0x1234, "BMac MADD0 reads back %04x", brd(0x680));
        wr(B + 0x681, 0xAB, 1);
        CHECK(brd(0x680) == 0xAB34, "BMac byte write to the high byte %04x", brd(0x680));
        bwr(0x730, 0xFFFF);
        CHECK(brd(0x730) == 0xFFFF && brd(0x720) == 0, "BMac HASH0 %04x, HASH1 %04x", brd(0x730), brd(0x720));
        CHECK(brd(0xE80) == 0xAB34, "BMac mirror at +0x800");
        /* tx reset completes at once (the driver spins on bit 0) */
        bwr(0x420, 1);
        CHECK((brd(0x420) & 1) == 0, "BMac TXRST bit 0 self-clears");
        /* no MII PHY: MDIO in floats high, so the preamble check passes and the turnaround
           check fails (BMacEnet / bmac.c miiReadWord: no PHY found) */
        bwr(0x180, 0x0004);
        CHECK(brd(0x180) & 0x0008, "BMac MIFCSR DataIn high (no PHY) %04x", brd(0x180));
        /* link status: XCVRIF bit 8 = 1 is link fail (no cable); the rest reads back */
        bwr(0x160, 0x000E);
        CHECK(brd(0x160) == 0x010E, "BMac XCVRIF %04x (want 010E: link down)", brd(0x160));
        /* SROM: reset_and_select + read command 110, 6 address bits, 16 data bits */
        auto srom = [&](unsigned a) {
            bwr(0x190, 0);
            auto in = [&](unsigned b) { bwr(0x190, (b << 3) | 1); bwr(0x190, (b << 3) | 3); bwr(0x190, (b << 3) | 1); };
            in(1); in(1); in(0);
            for (int i = 5; i >= 0; --i) in((a >> i) & 1);
            unsigned d = 0;
            for (int i = 0; i < 16; ++i) { bwr(0x190, 3); d = (d << 1) | ((brd(0x190) >> 2) & 1); bwr(0x190, 1); }
            bwr(0x190, 0);
            return d;
        };
        auto rev8 = [](unsigned b) { unsigned r = 0; for (int i = 0; i < 8; ++i) if (b & (1u << i)) r |= 0x80u >> i; return r; };
        unsigned char ea[6];
        for (int i = 0; i < 3; ++i) { unsigned d = srom(10 + i); ea[2 * i] = rev8(d & 0xFF); ea[2 * i + 1] = rev8(d >> 8); }
        CHECK(ea[0] == 0x00 && ea[1] == 0x05 && ea[2] == 0x02 && ea[3] == 0x4D && ea[4] == 0x47 && ea[5] == 0x33,
              "BMac SROM station address %02x:%02x:%02x:%02x:%02x:%02x", ea[0], ea[1], ea[2], ea[3], ea[4], ea[5]);
        CHECK(srom(3) == 0, "BMac SROM word 3 reads 0");
        /* STAT: nothing pending, all sources disabled after reset */
        CHECK(brd(0x210) == 0xFFFF, "BMac INTDISABLE reset value %04x", brd(0x210));
        CHECK(brd(0x200) == 0, "BMac STAT clear");

        /* transmit as BMacEnet does: OUTPUT_LAST of the frame, LOAD_QUAD (key 6, 2 bytes) of
           STAT, interrupts on FrameSent / TxUnderrun only (~0x0300), PIC group 2 bit 10 */
        bwr(0x210, (uint16_t)~0x0300);
        wr(0xF3000014, bswap(1u << 10 | 1u << 0 | 1u << 1), 4);   /* mask2: BMac, tx/rx DMA */
        for (int k = 0; k < 64; ++k) tb_ram[0x3000 + k] = k;
        desc(0x1600, 0x1000, 60, 0x3000, 0);           /* OUTPUT_LAST 60 bytes */
        desc(0x1610, 0x5630, 2, B + 0x200, 0xFFFFFFFF); /* LOAD_QUAD STAT, interrupt always */
        desc(0x1620, 0x7000, 0, 0, 0);                 /* STOP */
        unsigned long bad0 = sim_top_dma_bad();
        wr(D2 + 0x0C, bswap(0x1600), 4);
        wr(D2, bswap(0xF0008000), 4);                  /* RUN */
        clocks(400);
        /* S5 is driven by the BMac (1 = no frame bytes pending) */
        CHECK(rd(D2 + 4, 4) == bswap(0x8020), "BMac tx DMA idle on STOP %08x", bswap(rd(D2 + 4, 4)));
        CHECK((gle16(0x160E) & ~0x20) == 0x8400 && gle16(0x160C) == 0, "tx OUTPUT_LAST done: xferStatus %04x resCount %04x",
              gle16(0x160E), gle16(0x160C));
        CHECK((gle16(0x161E) & ~0x20) == 0x8400 && gle32(0x1618) == 0, "tx LOAD_QUAD STAT done, read %08x (STAT 0 then)",
              gle32(0x1618));
        CHECK(bswap(rd(0xF300001C, 4)) & 1u, "PIC levels2 bit 0 (tx DMA interrupt)");
        CHECK(sim_top_dma_bad() == bad0, "BMac tx: no DBDMA access left the RAM/register map");
        clocks(1200);
        CHECK(bswap(rd(0xF3000010, 4)) & (1u << 10), "BMac FrameSent -> PIC events2 bit 10");
        CHECK(sim_top_poll_irq(4) == 1, "BMac -> PIC 42 -> irq_out");
        CHECK(brd(0x200) == 0x0100, "BMac STAT FrameSent %04x", brd(0x200));
        CHECK(brd(0x200) == 0, "BMac STAT cleared by the read");
        CHECK(!(bswap(rd(0xF300001C, 4)) & (1u << 10)), "BMac interrupt line low after STAT read");
        wr(0xF3000018, bswap(1u << 10 | 1u << 0), 4);  /* IntClear2 */
        CHECK(sim_top_poll_irq(4) == 0, "irq_out drops after STAT read + IntClear2");
        wr(D2, bswap(0xF0000000), 4);                  /* RUN off */

        /* masked FrameSent does not interrupt */
        bwr(0x210, 0xFFFF);
        desc(0x1620, 0x1000, 60, 0x3000, 0);
        desc(0x1630, 0x7000, 0, 0, 0);
        wr(D2 + 0x0C, bswap(0x1620), 4);
        wr(D2, bswap(0xF0008000), 4);
        clocks(1600);
        CHECK(brd(0x200) == 0x0100, "BMac STAT FrameSent with the source disabled");
        CHECK(!(bswap(rd(0xF3000010, 4)) & (1u << 10)), "no PIC event while disabled");
        wr(D2, bswap(0xF0000000), 4);

        /* receive: nothing ever arrives; the INPUT descriptor stays ACTIVE, no write-back */
        desc(0x1700, 0x3000, 1536, 0x4000, 0);         /* INPUT_LAST */
        desc(0x1710, 0x7000, 0, 0, 0);
        wr(D3 + 0x0C, bswap(0x1700), 4);
        wr(D3, bswap(0xF0008000), 4);
        clocks(20000);
        CHECK(rd(D3 + 4, 4) == bswap(0x8400), "BMac rx DMA RUN|ACTIVE, waiting %08x", bswap(rd(D3 + 4, 4)));
        CHECK(gle16(0x170E) == 0 && rd(D3 + 0x0C, 4) == bswap(0x1700), "rx descriptor untouched");
        CHECK(!(bswap(rd(0xF300001C, 4)) & 2u), "no rx DMA interrupt");
        wr(D3, bswap(0xF0000000), 4);
        wr(0xF3000014, 0, 4);
    }


    /* ---- BMac frame path: host window (ID, MAC, link), transmit into the tx slots
       (Apple's wait-on-S5 program, two segments, back-pressure with both slots full, MAC
       disabled), receive from the rx slots (Linux INPUT_LAST, Apple's two-segment entry
       with branch/interrupt on S6, FCS + status word, drop with RxMACEnable clear) ---- */
    {
        const uint32_t B = 0xF3011000, D2 = 0xF3008200, D3 = 0xF3008300;
        auto brd = [&](uint32_t r) { uint32_t v = rd(B + r, 2); return (uint16_t)(((v & 0xFF) << 8) | ((v >> 8) & 0xFF)); };
        auto bwr = [&](uint32_t r, uint16_t v) { wr(B + r, ((v & 0xFF) << 8) | (v >> 8), 2); };
        auto hr  = [&](uint16_t a) { return sim_top_net_rd(a); };
        auto hw  = [&](uint16_t a, uint32_t v) { sim_top_net_wr(a, v); };
        auto hbyte = [&](uint16_t base, unsigned i) { return (unsigned)((hr(base + (i & ~3u)) >> (8 * (i & 3))) & 0xFF); };
        CHECK(hr(0x3000) == 0x424D4E31, "net ID %08x", hr(0x3000));
        CHECK(hr(0x3008) == 0x0005 && hr(0x300C) == 0x024D4733, "net default MAC %04x %08x", hr(0x3008), hr(0x300C));
        /* per-board MAC through the SROM */
        hw(0x3008, 0x0211); hw(0x300C, 0x22334455);
        auto srom = [&](unsigned a) {
            bwr(0x190, 0);
            auto in = [&](unsigned b) { bwr(0x190, (b << 3) | 1); bwr(0x190, (b << 3) | 3); bwr(0x190, (b << 3) | 1); };
            in(1); in(1); in(0);
            for (int i = 5; i >= 0; --i) in((a >> i) & 1);
            unsigned d = 0;
            for (int i = 0; i < 16; ++i) { bwr(0x190, 3); d = (d << 1) | ((brd(0x190) >> 2) & 1); bwr(0x190, 1); }
            bwr(0x190, 0);
            return d;
        };
        auto rev8 = [](unsigned b) { unsigned r = 0; for (int i = 0; i < 8; ++i) if (b & (1u << i)) r |= 0x80u >> i; return r; };
        unsigned char ea[6];
        for (int i = 0; i < 3; ++i) { unsigned d = srom(10 + i); ea[2 * i] = rev8(d & 0xFF); ea[2 * i + 1] = rev8(d >> 8); }
        CHECK(ea[0] == 0x02 && ea[1] == 0x11 && ea[2] == 0x22 && ea[3] == 0x33 && ea[4] == 0x44 && ea[5] == 0x55,
              "SROM station address from the host MAC %02x:%02x:%02x:%02x:%02x:%02x", ea[0], ea[1], ea[2], ea[3], ea[4], ea[5]);
        CHECK(brd(0x160) & 0x0100, "XCVRIF link fail while the host has no link");
        hw(0x3004, 3);                                  /* link up, host attached */
        CHECK((brd(0x160) & 0x0100) == 0, "XCVRIF link up %04x", brd(0x160));

        /* guest set-up as BMacEnet: MADD, hash, TXCFG/RXCFG enable */
        bwr(0x680, 0x0211); bwr(0x670, 0x2233); bwr(0x660, 0x4455);
        bwr(0x700, 0x1111); bwr(0x710, 0x2222); bwr(0x720, 0x3333); bwr(0x730, 0x4444);
        bwr(0x430, 0x0001);
        bwr(0x630, 0x0100 | 0x0800 | 0x0200 | 0x0001);  /* CRC kept, hash filter, reject own, enable */
        CHECK(hr(0x3040) == 0x0B01 && hr(0x3044) == 0x0001, "host sees RXCFG %04x TXCFG %04x", hr(0x3040), hr(0x3044));
        CHECK(hr(0x3048) == 0x22330211 && hr(0x304C) == 0x4455, "host sees MADD %08x %08x", hr(0x3048), hr(0x304C));
        CHECK(hr(0x3050) == 0x22221111 && hr(0x3054) == 0x44443333, "host sees hash %08x %08x", hr(0x3050), hr(0x3054));

        /* ---- transmit ---- */
        wr(D2 + 0x18, bswap(0x00200020), 4);           /* WaitSelect S5 (BMacEnet) */
        for (int k = 0; k < 256; ++k) tb_ram[0x3000 + k] = (uint8_t)(k * 7 + 1);
        desc(0x1600, 0x1002, 60, 0x3000, 0);           /* OUTPUT_LAST 60, wait while S5 clear */
        desc(0x1610, 0x5600, 2, B + 0x200, 0);         /* LOAD_QUAD STAT */
        desc(0x1620, 0x0000, 13, 0x3041, 0);           /* frame 2: OUTPUT_MORE 13 (unaligned) */
        desc(0x1630, 0x1002, 51, 0x3077, 0);           /*          OUTPUT_LAST 51 */
        desc(0x1640, 0x1002, 70, 0x3100, 0);           /* frame 3: waits for a free slot */
        desc(0x1650, 0x7000, 0, 0, 0);
        wr(D2 + 0x0C, bswap(0x1600), 4);
        wr(D2, bswap(0xF0008000), 4);
        clocks(2000);
        CHECK(hr(0x3010) == 2, "TX_PUT %u after two frames (third held)", hr(0x3010));
        CHECK(hr(0x3018) == 60 && hr(0x301C) == 64, "TXLEN %u %u", hr(0x3018), hr(0x301C));
        bool ok1 = true, ok2 = true;
        for (unsigned i = 0; i < 60; ++i) ok1 &= hbyte(0x2000, i) == tb_ram[0x3000 + i];
        for (unsigned i = 0; i < 13; ++i) ok2 &= hbyte(0x2800, i) == tb_ram[0x3041 + i];
        for (unsigned i = 0; i < 51; ++i) ok2 &= hbyte(0x2800, 13 + i) == tb_ram[0x3077 + i];
        CHECK(ok1, "tx frame 1 bytes in slot 0");
        CHECK(ok2, "tx frame 2 (two segments, unaligned) bytes in slot 1");
        CHECK((gle16(0x160E) & 0x8400) == 0x8400 && (gle16(0x163E) & 0x8400) == 0x8400, "tx frames 1, 2 written back");
        CHECK(gle16(0x164E) == 0 && rd(D2 + 0x0C, 4) == bswap(0x1640), "tx frame 3 stalled on full slots (cmdPtr %08x)",
              bswap(rd(D2 + 0x0C, 4)));
        hw(0x3014, 2);                                  /* host took both */
        clocks(2000);
        CHECK(hr(0x3010) == 3 && hr(0x3018) == 70, "frame 3 committed after TX_GET: TX_PUT %u TXLEN0 %u", hr(0x3010), hr(0x3018));
        CHECK(hbyte(0x2000, 0) == tb_ram[0x3100] && hbyte(0x2000, 69) == tb_ram[0x3100 + 69], "tx frame 3 bytes");
        CHECK(rd(D2 + 4, 4) == bswap(0x8020), "tx DMA idle on STOP %08x", bswap(rd(D2 + 4, 4)));
        hw(0x3014, 3);
        CHECK(hr(0x3058) == 3, "TX_FRAMES %u", hr(0x3058));
        /* MAC disabled: the frame is dropped but the descriptor completes */
        uint32_t txd0 = hr(0x3064);
        bwr(0x430, 0x0000);
        desc(0x1650, 0x1002, 60, 0x3000, 0);
        desc(0x1660, 0x7000, 0, 0, 0);
        wr(D2, bswap(0xF0000000), 4);
        wr(D2 + 0x0C, bswap(0x1650), 4);
        wr(D2, bswap(0xF0008000), 4);
        clocks(1000);
        CHECK(hr(0x3010) == 3 && hr(0x3064) == txd0 + 1 && (gle16(0x165E) & 0x8400) == 0x8400,
              "tx with TxMACEnable clear: dropped (TX_DROP %u), descriptor done", hr(0x3064));
        wr(D2, bswap(0xF0000000), 4);
        bwr(0x430, 0x0001);

        /* ---- receive ---- */
        auto post = [&](unsigned, unsigned len, unsigned seed) {
            unsigned slot = hr(0x3020) & 3;                 /* the host writes slot RX_PUT % 4 */
            for (unsigned i = 0; i < len; i += 4) {
                uint32_t w = 0;
                for (unsigned j = 0; j < 4; ++j) w |= (uint32_t)((seed + i + j) * 13 & 0xFF) << (8 * j);
                hw(slot * 0x800 + i, w);
            }
            hw(0x3028 + 4 * slot, len);
            hw(0x3020, hr(0x3020) + 1);
        };
        auto pbyte = [](unsigned seed, unsigned i) { return (uint8_t)((seed + i) * 13 & 0xFF); };
        /* a real unicast header: dst = the guest MAC 02:11:22:33:44:55 (bits that a stray byte would show) */
        auto post_uc = [&](unsigned, unsigned len) {
            unsigned slot = hr(0x3020) & 3;
            uint8_t f[64];
            const uint8_t hd[14] = { 0x02, 0x11, 0x22, 0x33, 0x44, 0x55, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x08, 0x00 };
            for (unsigned i = 0; i < 64; ++i) f[i] = i < 14 ? hd[i] : (uint8_t)i;
            for (unsigned i = 0; i < len; i += 4)
                hw(slot * 0x800 + i, f[i] | f[i + 1] << 8 | f[i + 2] << 16 | (uint32_t)f[i + 3] << 24);
            hw(0x3028 + 4 * slot, len);
            hw(0x3020, hr(0x3020) + 1);
        };
        clocks(2000);
        (void)brd(0x200);                               /* clear the last FrameSent */
        wr(0xF3000018, bswap(1u << 10), 4);
        bwr(0x210, (uint16_t)~0x0001);                  /* RxFrameReceived enabled */
        wr(0xF3000014, bswap(1u << 10 | 1u << 1), 4);  /* mask2: BMac, rx DMA */
        /* Linux bmac.c: INPUT_LAST | INTR_ALWAYS of RX_BUFLEN (1520) */
        memset(tb_ram + 0x5000, 0xEE, 0x1000);
        desc(0x1800, 0x3030, 1520, 0x5000, 0);
        desc(0x1810, 0x7000, 0, 0, 0);
        wr(D3 + 0x0C, bswap(0x1800), 4);
        wr(D3, bswap(0xF0008000), 4);
        post(0, 60, 1);
        clocks(2000);
        bool okr = true;
        for (unsigned i = 0; i < 60; ++i) okr &= tb_ram[0x5000 + i] == pbyte(1, i);
        CHECK(okr, "rx frame bytes in the guest buffer");
        CHECK(gle32(0x5000 + 60) == 0 && tb_ram[0x5040] == 0x00 && tb_ram[0x5041] == 64 && tb_ram[0x5042] == 0xEE,
              "rx FCS zeros + status word 0040 (BE), nothing after: %02x %02x %02x", tb_ram[0x5040], tb_ram[0x5041], tb_ram[0x5042]);
        CHECK(gle16(0x180C) == 1520 - 66 && gle16(0x180E) == 0x8440, "rx INPUT_LAST ended early: resCount %u xferStatus %04x",
              gle16(0x180C), gle16(0x180E));
        CHECK(1520 - gle16(0x180C) - 2 - 4 == 60, "Linux length = 60");
        CHECK(hr(0x3024) == 1 && hr(0x305C) == 1, "RX_GET %u RX_FRAMES %u", hr(0x3024), hr(0x305C));
        CHECK(bswap(rd(0xF300001C, 4)) & 2u, "rx DMA interrupt (PIC 33)");
        CHECK(bswap(rd(0xF3000010, 4)) & (1u << 10), "RxFrameReceived -> PIC 42");
        uint16_t st0 = brd(0x200);
        CHECK(st0 == 0x0001, "STAT RxFrameReceived %04x", st0);
        wr(0xF3000018, bswap(1u << 10 | 1u << 1), 4);
        wr(D3, bswap(0xF0000000), 4);

        /* BMacEnet: entries of two segments, INPUT_MORE (interrupt + branch if S6, cmdDep = the
           next entry) + INPUT_LAST (interrupt always); BranchSelect = InterruptSelect = S6 */
        wr(D3 + 0x14, bswap(0x00400040), 4);
        wr(D3 + 0x10, bswap(0x00400040), 4);
        memset(tb_ram + 0x5000, 0xEE, 0x2000);
        desc(0x1800, 0x2014, 100, 0x5003, 0x1820);     /* entry 0 */
        desc(0x1810, 0x3030, 1420, 0x5100, 0);
        desc(0x1820, 0x2014, 100, 0x5803, 0x1840);     /* entry 1 */
        desc(0x1830, 0x3030, 1420, 0x5900, 0);
        desc(0x1840, 0x7000, 0, 0, 0);
        desc(0x1850, 0x6000, 0, 0, 0);
        wr(D3 + 0x0C, bswap(0x1800), 4);
        wr(D3, bswap(0xF0008000), 4);
        post(1, 50, 5);                                  /* fits the first segment */
        post(2, 200, 9);                                 /* spills into the second */
        clocks(6000);
        CHECK(gle16(0x180E) == (0x8400 | 0x0100 | 0x0040) && gle16(0x180C) == 44,
              "entry 0 seg 0: BT + S6, resCount %u (xferStatus %04x)", gle16(0x180C), gle16(0x180E));
        CHECK(gle16(0x181E) == 0, "entry 0 seg 1 skipped by the branch (%04x)", gle16(0x181E));
        okr = true;
        for (unsigned i = 0; i < 50; ++i) okr &= tb_ram[0x5003 + i] == pbyte(5, i);
        unsigned n0 = 100 - gle16(0x180C);
        CHECK(okr && ((tb_ram[0x5003 + n0 - 2] << 8) | tb_ram[0x5003 + n0 - 1]) == 54, "frame A data + status 54");
        CHECK(gle16(0x182E) == 0x8400 && gle16(0x182C) == 0, "entry 1 seg 0 full, no branch (%04x, res %u)",
              gle16(0x182E), gle16(0x182C));
        CHECK(gle16(0x183E) == 0x8440 && gle16(0x183C) == 1420 - 106, "entry 1 seg 1: 106 bytes (%04x, res %u)",
              gle16(0x183E), gle16(0x183C));
        unsigned rfs = 100 - gle16(0x182C) + 1420 - gle16(0x183C);   /* BMacEnet receivedFrameSize */
        std::vector<uint8_t> fb(tb_ram + 0x5803, tb_ram + 0x5803 + 100);
        fb.insert(fb.end(), tb_ram + 0x5900, tb_ram + 0x5900 + 106);
        unsigned st = (fb[rfs - 2] << 8) | fb[rfs - 1];
        okr = rfs == 206 && (st & 0x3FFF) == 204 && !(st & 0x8000);
        for (unsigned i = 0; i < 200; ++i) okr &= fb[i] == pbyte(9, i);
        CHECK(okr, "frame B across two buffers: size %u, status %04x", rfs, st);
        CHECK(rd(D3 + 4, 4) == bswap(0x8040) && hr(0x3024) == 3, "rx DMA stopped, S6 %08x, RX_GET %u",
              bswap(rd(D3 + 4, 4)), hr(0x3024));
        wr(D3, bswap(0xF0000000), 4);

        /* back-to-back frames: nothing of one frame's last word leaks into the next (the 0x40
           status byte of a 60-byte frame once turned dst 02:.. into 42:..) */
        memset(tb_ram + 0x5000, 0xEE, 0x400);
        desc(0x1800, 0x2030, 0x100, 0x5000, 0);        /* Mac OS 9: INPUT_MORE | INTR_ALWAYS */
        desc(0x1810, 0x2030, 0x100, 0x5100, 0);
        desc(0x1820, 0x2030, 0x100, 0x5200, 0);
        desc(0x1830, 0x7000, 0, 0, 0);
        wr(D3 + 0x14, 0, 4); wr(D3 + 0x10, 0, 4);
        wr(D3 + 0x0C, bswap(0x1800), 4);
        wr(D3, bswap(0xF0008000), 4);
        post_uc(0, 60); post_uc(1, 61); post_uc(2, 62);
        clocks(6000);
        bool okh = true;
        const uint8_t gm[6] = { 0x02, 0x11, 0x22, 0x33, 0x44, 0x55 };
        for (unsigned k = 0; k < 3; ++k) for (unsigned i = 0; i < 6; ++i) okh &= tb_ram[0x5000 + 0x100 * k + i] == gm[i];
        CHECK(okh, "back-to-back frames keep their dst MAC: %02x %02x %02x", tb_ram[0x5000], tb_ram[0x5100], tb_ram[0x5200]);
        CHECK(tb_ram[0x5100 + 61 + 4] == 0 && tb_ram[0x5100 + 61 + 5] == 65 && tb_ram[0x5200 + 62 + 5] == 66 &&
              gle16(0x181C) == 0x100 - 67 && gle16(0x182C) == 0x100 - 68, "odd-length frames: status 65/66, resCount %u %u",
              gle16(0x181C), gle16(0x182C));
        wr(D3, bswap(0xF0000000), 4);

        /* RxMACEnable clear: posted frames are dropped */
        bwr(0x630, 0x0100);
        uint32_t rg0 = hr(0x3024);
        post(3, 64, 0);
        clocks(50);
        CHECK(hr(0x3024) == ((rg0 + 1) & 15) && hr(0x3060) == 1, "rx dropped with the MAC disabled: RX_GET %u RX_DROP %u",
              hr(0x3024), hr(0x3060));
        hw(0x3004, 0);
        wr(D3 + 0x10, 0, 4); wr(D3 + 0x14, 0, 4); wr(D2 + 0x18, 0, 4);
        wr(0xF3000014, 0, 4);
        bwr(0x210, 0xFFFF);
    }

    /* ---- SWIM3 floppy (+0x15000), DBDMA channel 1, PIC 19 / DMA 1 (docs/swim3.md) ---- */
    {
        const uint32_t F = 0xF3015000, D1 = 0xF3008100;
        auto freg = [&](int r) { return F + (uint32_t)r * 0x10; };
        bool ok = false;
        auto pat = [](uint32_t lba, uint32_t j) { return (uint8_t)(lba * 11 + j * 5 + (j >> 7)); };
        std::string fpath = std::string(getenv("TB_DISK_FILE") ? getenv("TB_DISK_FILE") : "tb_disk.img") + ".fd";
        {
            FILE *f = fopen(fpath.c_str(), "wb");
            for (uint32_t l = 0; l < 2880; ++l) for (uint32_t j = 0; j < 512; ++j) fputc(pat(l, j), f);
            fclose(f);
        }
        CHECK(sim_top_drive_open(3, fpath.c_str(), 0) == 0, "floppy image opened");
        clocks(400);
        auto sense = [&](int r) {               /* {SEL, CA2..0} -> status bit 3 */
            wr(freg(4), 3, 1); wr(freg(r & 8 ? 7 : 6), 0x20, 1); wr(freg(4), r & 7, 1);
            return (rd(freg(7), 1) >> 3) & 1;
        };
        auto strobe = [&](int r) {
            wr(freg(4), 3, 1); wr(freg(r & 8 ? 7 : 6), 0x20, 1);
            wr(freg(4), r & 7, 1); wr(freg(4), (r & 7) | 8, 1); wr(freg(4), r & 7, 1);
        };
        wr(freg(7), 0x02, 1);                   /* drive 1 */
        CHECK(sense(7) == 0 && sense(8) == 0 && sense(15) == 0, "floppy: drive present, disk in, HD (DD sense low)");
        strobe(2); strobe(9);                   /* motor on, MFM */
        wr(freg(6), 0x20, 1);                   /* head 0 */
        /* cylinder 2 */
        strobe(0); wr(freg(4), 1, 1); wr(freg(9), 2, 1); rd(freg(8), 1); wr(freg(15), 0x02, 1); wr(freg(7), 0x80, 1);
        ok = false;
        for (int k = 0; k < 200 && !ok; ++k) { clocks(2000); ok = (rd(freg(8), 1) & 0x02) != 0; }
        CHECK(ok, "floppy: seek done");
        /* read c2 h1 s5..s7 (3 sectors): INPUT_MORE 0x400 @0x6000, INPUT_LAST 0x200 @0x7001, STOP */
        memset(tb_ram + 0x6000, 0, 0x2000);
        desc(0x1400, 0x2000, 0x400, 0x6000, 0);
        desc(0x1410, 0x3030, 0x200, 0x7001, 0);
        desc(0x1420, 0x7000, 0, 0, 0);
        wr(D1 + 0x0C, bswap(0x1400), 4);
        wr(D1, bswap(0x80008000), 4);
        wr(0xF3000024, bswap((1u << 19) | (1u << 1)), 4);
        wr(freg(7), 0x20, 1);
        wr(freg(13), 5, 1); wr(freg(14), 3, 1); rd(freg(8), 1); wr(freg(15), 0x08, 1); wr(freg(7), 0x08, 1);
        ok = false;
        bool irq19 = false;
        for (int k = 0; k < 2000 && !ok; ++k) {
            clocks(2000);
            irq19 = (bswap(rd(0xF300002C, 4)) >> 19) & 1;
            ok = irq19 && (rd(freg(8), 1) & 0x08);
        }
        CHECK(ok, "floppy: read done, irq (PIC 19)");
        wr(freg(15), 0, 1); wr(freg(6), 0x08, 1);
        {
            uint32_t lba = (2 * 2 + 1) * 18 + 4;
            bool m = true;
            for (uint32_t j = 0; j < 0x400; ++j) m = m && tb_ram[0x6000 + j] == pat(lba + j / 512, j % 512);
            for (uint32_t j = 0; j < 0x200; ++j) m = m && tb_ram[0x7001 + j] == pat(lba + 2, j);
            CHECK(m && tb_ram[0x7000] == 0 && tb_ram[0x7201] == 0, "floppy: DBDMA read data in RAM (lba %u..)", lba);
            if (!m) for (uint32_t j = 0; j < 0x600; ++j) {
                uint32_t a = j < 0x400 ? 0x6000 + j : 0x7001 + j - 0x400;
                if (tb_ram[a] != pat(lba + j / 512, j % 512)) { printf("  first mismatch at byte %u: %02x want %02x, intr %02x\n", j, tb_ram[a], pat(lba + j / 512, j % 512), rd(freg(8),1)); break; }
            }
        }
        CHECK(rd(D1 + 4, 4) == 0x00800000, "floppy: ch 1 stopped (%08x)", rd(D1 + 4, 4));
        /* write c2 h1 s9: OUTPUT_MORE preamble, OUTPUT_MORE data, OUTPUT_LAST postamble (Linux swim3.c stream) */
        static const uint8_t pre[] = { 0x4e,0x4e,0x4e,0x4e,0x4e,0x4e,0x4e,0x4e,0x4e,0x4e, 0,0,0,0,0,0,0,0,0,0,0,0,
                                       0x99,0xa1,0x99,0xa1,0x99,0xa1,0x99,0xfb,0x99,0x0f };
        static const uint8_t post[] = { 0x99,0x04,0x4e,0x4e,0x4e,0x4e,0x99,0x08,0,0,0,0,0,0,0,0,0,0,0,0 };
        memcpy(tb_ram + 0x5000, pre, sizeof pre);
        for (int j = 0; j < 512; ++j) tb_ram[0x5100 + j] = (uint8_t)(0x99 ^ j);
        memcpy(tb_ram + 0x5400, post, sizeof post);
        desc(0x1500, 0x0000, sizeof pre, 0x5000, 0);
        desc(0x1510, 0x0000, 512, 0x5100, 0);
        desc(0x1520, 0x1000, sizeof post, 0x5400, 0);
        desc(0x1530, 0x7000, 0, 0, 0);
        wr(D1, bswap(0x80000000), 4);
        wr(D1 + 0x0C, bswap(0x1500), 4);
        wr(D1, bswap(0x80008000), 4);
        wr(freg(13), 9, 1); wr(freg(14), 1, 1); rd(freg(8), 1); wr(freg(15), 0x08, 1); wr(freg(7), 0x18, 1);
        ok = false;
        for (int k = 0; k < 2000 && !ok; ++k) { clocks(2000); ok = (rd(freg(8), 1) & 0x08) != 0; }
        CHECK(ok, "floppy: write done");
        wr(freg(15), 0, 1); wr(freg(6), 0x18, 1);
        /* read it back */
        memset(tb_ram + 0x6000, 0, 0x400);
        desc(0x1400, 0x3000, 0x200, 0x6000, 0);
        desc(0x1410, 0x7000, 0, 0, 0);
        wr(D1, bswap(0x80000000), 4);
        wr(D1 + 0x0C, bswap(0x1400), 4);
        wr(D1, bswap(0x80008000), 4);
        wr(freg(13), 9, 1); wr(freg(14), 1, 1); rd(freg(8), 1); wr(freg(15), 0x08, 1); wr(freg(7), 0x08, 1);
        ok = false;
        for (int k = 0; k < 2000 && !ok; ++k) { clocks(2000); ok = (rd(freg(8), 1) & 0x08) != 0; }
        wr(freg(15), 0, 1); wr(freg(6), 0x08, 1);
        {
            bool m = ok;
            for (int j = 0; j < 512; ++j) m = m && tb_ram[0x6000 + j] == (uint8_t)(0x99 ^ j);
            CHECK(m, "floppy: written sector reads back through DBDMA");
        }
        strobe(7);
        CHECK(sense(8) == 1, "floppy: ejected");
        wr(0xF3000028, bswap((1u << 19) | (1u << 1)), 4);
    }

    sim_top_done();
    printf("\n%d checks, %d failed\n", checks, fails);
    return fails ? 1 : 0;
}
