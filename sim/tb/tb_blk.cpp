/*
 * tb_blk.cpp -- bench for the HPS block-device server (fpga/rtl/macg3_blk.v
 * behind macg3_seam.v) and the seam ADB registers, through LW AXI3
 * transactions as the Linux helper (sw/g3cpu/tools/g3disk) issues them.
 * make -C sim tb_blk
 */
#include <cstdio>
#include <cstdint>
#include <cstdlib>
#include <vector>
#include "Vtb_blk_top.h"
#include "verilated.h"

static Vtb_blk_top *t;
static int fails = 0, checks = 0;
static int kbd_stb = 0, mouse_stb = 0;
static uint8_t kbd_code = 0;
static uint32_t mouse_word = 0;

/* DBDMA agent on macg3_acp's dma_* port: while dq_on, writes word k to guest
   PA 4k, reads it back, checks (traffic beside the block engine's bursts) */
static bool dq_on = false;
static int dq_k = 0, dq_phase = 0, dq_bad = 0, dq_ops = 0;
static uint32_t dq_val(int k) { return 0x5EED0000u ^ (uint32_t)k * 0x9E3779B1u; }
static void dq_drive()
{
    if (!dq_on && !t->d_req) return;
    if (t->d_req) return;                     /* waiting for d_ack */
    if (!dq_on) return;
    t->d_addr = 4u * (uint32_t)(dq_k & 0x3FFF);
    t->d_we = dq_phase == 0;
    t->d_wdata = dq_val(dq_k);
    t->d_req = 1;
}

static void tick()
{
    t->clk = 0; t->eval();
    t->clk = 1; t->eval();
    if (t->d_req && t->d_ack) {
        if (!t->d_we && t->d_rdata != dq_val(dq_k)) ++dq_bad;
        ++dq_ops;
        if (dq_phase == 0) dq_phase = 1; else { dq_phase = 0; ++dq_k; }
        t->d_req = 0;
    }
    if (t->adb_kbd_stb) { ++kbd_stb; kbd_code = t->adb_kbd_code; }
    if (t->adb_mouse_stb) {
        ++mouse_stb;
        mouse_word = t->adb_mouse_dx | (uint32_t)t->adb_mouse_dy << 8 | (uint32_t)t->adb_mouse_btn << 16;
    }
    t->t_go = 0;
    t->pa_we = 0;
    t->m_stb = 0;
    t->x_we = 0;
    dq_drive();
}

/* ACP memory (tb_acp_mem): word index from host PA 0x3A000000 */
static void xpoke(uint32_t w, uint32_t v) { t->x_addr = w; t->x_wdata = v; t->x_we = 1; tick(); }
static uint32_t xpeek(uint32_t w) { t->x_addr = w; t->eval(); return t->x_rdata; }
static uint32_t pat32(int u, uint32_t lba, int k)
{
    uint32_t v = 0;
    for (int b = 0; b < 4; ++b) { int i = 4 * k + b; v |= (uint32_t)(uint8_t)(i * 7 + lba * 13 + u * 101 + (i >> 9)) << (8 * b); }
    return v;
}

static void macc(uint32_t pa) { t->m_pa = pa; t->m_stb = 1; tick(); }

static void check(bool ok, const char *what, uint64_t got = 0, uint64_t want = 0)
{
    ++checks;
    if (!ok) { ++fails; printf("FAIL %s: got %llx want %llx\n", what, (unsigned long long)got, (unsigned long long)want); }
}

/* AXI3 write burst (INCR), beats = n, waits for each handshake */
static void axi_write(uint32_t a, const uint32_t *d, int n, uint8_t strb = 0xF)
{
    t->awaddr = a; t->awlen = n - 1; t->awid = 0x5A; t->awvalid = 1;
    int g = 0;
    do { tick(); } while (!t->awready && ++g < 1000);
    t->awvalid = 0;
    for (int i = 0; i < n; ++i) {
        t->wdata = d[i]; t->wstrb = strb; t->wlast = (i == n - 1); t->wvalid = 1;
        t->eval();
        g = 0;
        while (!t->wready && ++g < 1000) { tick(); }
        tick();                               /* beat taken on this edge */
    }
    t->wvalid = 0; t->wlast = 0;
    t->bready = 1;
    g = 0;
    while (!t->bvalid && ++g < 1000) tick();
    check(t->bid == 0x5A, "bid", t->bid, 0x5A);
    tick();
    t->bready = 0;
}

static void axi_read(uint32_t a, uint32_t *d, int n)
{
    t->araddr = a; t->arlen = n - 1; t->arid = 0x33; t->arvalid = 1;
    int g = 0;
    do { tick(); } while (!t->arready && ++g < 1000);
    t->arvalid = 0;
    t->rready = 1;
    for (int i = 0; i < n; ++i) {
        g = 0;
        t->eval();
        while (!t->rvalid && ++g < 1000) { tick(); }
        d[i] = t->rdata;
        check(t->rlast == (i == n - 1), "rlast", t->rlast, i == n - 1);
        tick();
    }
    t->rready = 0;
    tick();
}

static void wr(uint32_t a, uint32_t v) { axi_write(a, &v, 1); }
static uint32_t rd(uint32_t a) { uint32_t v; axi_read(a, &v, 1); return v; }

static uint16_t peek(int u, int a)
{
    t->pa_unit = u; t->pa_addr = a; t->eval();
    return t->pa_rdata;
}
static void poke(int u, int a, uint16_t v)
{
    t->pa_unit = u; t->pa_addr = a; t->pa_wdata = v; t->pa_we = 1;
    tick();
}

enum { BLK = 0x10000, REGS = 0x18000 };
static uint32_t ureg(int u, int r) { return REGS + u * 0x20 + r; }

static uint8_t pat(int u, uint32_t lba, int i) { return (uint8_t)(i * 7 + lba * 13 + u * 101 + (i >> 9)); }

int main(int argc, char **argv)
{
    Verilated::commandArgs(argc, argv);
    t = new Vtb_blk_top;
    t->rst_n = 0; tick(); tick(); t->rst_n = 1; tick();

    /* seam still there, version bumped, block ID */
    check(rd(0x00) == 0x4D473353, "seam ID", rd(0x00), 0x4D473353);
    check(rd(0x04) == 0x0003000C, "seam VERSION", rd(0x04), 0x0003000C);
    check(rd(0x94) == 0x000000A5, "seam OSD", rd(0x94), 0x000000A5);
    check(rd(0x98) == 0, "seam CFG reset 0", rd(0x98), 0);
    wr(0x98, 1);
    check(rd(0x98) == 1, "seam CFG write (CD-ROM on IDE1)", rd(0x98), 1);
    wr(0x98, 0);

    /* POWER (0x78, v3.5): Cuda power request, mirrored in STATUS bits 3/4;
       read-only and not cleared by seam writes (the chipset reset clears it
       in cuda_via) */
    check(rd(0x78) == 0 && (rd(0x0C) & 0x18) == 0, "POWER idle", rd(0x78), 0);
    t->p_off = 1; tick();
    check(rd(0x78) == 1 && (rd(0x0C) & 0x18) == 0x08, "POWER power-down", rd(0x78), 1);
    wr(0x78, 0); wr(0x24, 0);
    check(rd(0x78) == 1, "POWER not cleared by writes", rd(0x78), 1);
    t->p_off = 0; t->p_restart = 1; tick();
    check(rd(0x78) == 2 && (rd(0x0C) & 0x18) == 0x10, "POWER restart", rd(0x78), 2);
    t->p_restart = 0; tick();
    check(rd(0x78) == 0, "POWER follows cuda_via", rd(0x78), 0);

    /* PRAM window (0x7C address, 0x80 data, v3.6): writes and reads auto-increment */
    wr(0x7C, 0x0FE);
    check(rd(0x7C) == 0x0FE, "PRAM_ADDR", rd(0x7C), 0x0FE);
    for (uint32_t k = 0; k < 6; k++) wr(0x80, 0xA0 + k);          /* 0x0FE..0x103 */
    check(rd(0x7C) == 0x104, "PRAM_ADDR after 6 writes", rd(0x7C), 0x104);
    wr(0x7C, 0x0FE);
    for (uint32_t k = 0; k < 6; k++) { uint32_t v = rd(0x80); check(v == 0xA0 + k, "PRAM_DATA read back", v, 0xA0 + k); }
    wr(0x7C, 0x0FE);
    { uint32_t v = 0; for (uint32_t k = 0; k < 6; k++) v = rd(0x80); check(v == 0xA5 && rd(0x7C) == 0x104, "PRAM_DATA auto-increment", v, 0xA5); }
    wr(0x24, 0);
    wr(0x7C, 0x100);
    { uint32_t v = rd(0x80); check(v == 0xA2, "counter clear leaves the PRAM window", v, 0xA2); }

    /* ATA_CNT (0x74): H2F accesses to IDE0, PA 0xF3020000-0xF3020FFF, only */
    check(rd(0x74) == 0, "ATA_CNT reset", rd(0x74), 0);
    macc(0xF3020000); macc(0xF3020FFC); macc(0xF3020170); macc(0xF30201F0);
    macc(0xF301FFFC); macc(0xF3021000); macc(0xF3021170); macc(0xF3000000);
    macc(0xF2020000); macc(0x73020000); macc(0x80000000);
    check(rd(0x74) == 4, "ATA_CNT counts IDE0 only", rd(0x74), 4);
    check(rd(0x24) == 11, "MMIO_CNT counts all", rd(0x24), 11);
    macc(0xF3020004); tick();
    check(rd(0x74) == 5, "ATA_CNT +1", rd(0x74), 5);
    wr(0x74, 0);
    check(rd(0x74) == 0 && rd(0x24) == 0, "ATA_CNT write clears (with counters)", rd(0x74), 0);
    macc(0xF3020010);
    wr(0x24, 0);
    check(rd(0x74) == 0, "MMIO_CNT write clears ATA_CNT too", rd(0x74), 0);
    check(rd(REGS + 0x60) == 0x424C4B31, "blk ID", rd(REGS + 0x60), 0x424C4B31);
    wr(0x4C, 0x12345678);
    check(rd(0x4C) == 0x12345678, "seam scratch");
    check(rd(BLK + 0x4C) != 0x12345678, "blk window not aliasing the seam", rd(BLK + 0x4C), 0);

    /* configuration */
    wr(ureg(0, 0), 1); wr(ureg(0, 4), 8388608);
    wr(ureg(1, 0), 3); wr(ureg(1, 4), 1300000);
    wr(ureg(2, 0), 1); wr(ureg(2, 4), 650000 * 4);
    check(t->t_present == 7, "present", t->t_present, 7);
    check(t->t_wp == 1, "wp", t->t_wp, 1);
    check(t->t_size0 == 8388608 && t->t_size1 == 1300000 && t->t_size2 == 2600000, "sizes");
    check(rd(ureg(1, 0)) == 3 && rd(ureg(2, 4)) == 2600000, "cfg readback");
    /* CFG bit2: media change while the unit stays LW-owned (g3disk --cd-slot): present low one clock, back high */
    { uint8_t r0 = t->t_cd_rise; wr(ureg(2, 0), 5);
      check((uint8_t)(t->t_cd_rise - r0) == 1, "CFG bit2: one CD present rising edge", t->t_cd_rise - r0, 1);
      check(t->t_present == 7 && rd(ureg(2, 0)) == 1, "CFG bit2: present again, reads back 1", t->t_present, 7);
      r0 = t->t_cd_rise; wr(ureg(2, 0), 1);
      check(t->t_cd_rise == r0, "CFG rewrite without bit2: no edge", t->t_cd_rise - r0, 0); }
    wr(ureg(2, 0), 3);
    check(t->t_wp == 1 && rd(ureg(2, 0)) == 1, "wp only on unit 1");
    check(rd(REGS + 0x64) == 0, "nothing pending");

    /* ACK without a request is ignored */
    wr(ureg(0, 0x10), 1);
    check(t->t_acks0 == 0, "stray ack", t->t_acks0, 0);

    /* read requests on each unit: host fills the buffer with single writes */
    for (int u = 0; u < 3; ++u) {
        uint32_t lba = 1000 + u * 77; int cnt = u == 2 ? 4 : 16;
        t->t_go = 1 << u; t->t_wr = 0; t->t_lba = lba; t->t_cnt = cnt; tick();
        uint32_t pend = rd(REGS + 0x64);
        check(pend == (1u << u), "pending read", pend, 1u << u);
        uint32_t rq = rd(ureg(u, 8));
        check(rq == (0x80000000u | cnt), "REQ", rq, 0x80000000u | cnt);
        check(rd(ureg(u, 0xC)) == lba, "LBA");
        for (int k = 0; k < cnt * 128; ++k) {
            uint32_t v = 0;
            for (int b = 0; b < 4; ++b) v |= (uint32_t)pat(u, lba, 4 * k + b) << (8 * b);
            wr(BLK + u * 0x2000 + 4 * k, v);
        }
        int bad = 0;
        for (int i = 0; i < cnt * 256; ++i) {
            uint16_t w = peek(u, i), want = (uint16_t)(pat(u, lba, 2 * i) << 8 | pat(u, lba, 2 * i + 1));
            if (w != want && bad++ < 3) printf("  unit %d word %d: %04x want %04x\n", u, i, w, want);
        }
        check(bad == 0, "buffer contents (read fill)", bad, 0);
        wr(ureg(u, 0x10), 1);
        uint32_t acks = u == 0 ? t->t_acks0 : u == 1 ? t->t_acks1 : t->t_acks2;
        check(acks == 1, "one ack", acks, 1);
        check(!(t->t_req >> u & 1), "req dropped");
        check(rd(ureg(u, 0x14)) == 1, "NREQ");
        check(rd(REGS + 0x64) == 0, "nothing pending after ack");
    }

    /* write request on unit 1: host drains with single reads, then bursts */
    {
        int u = 1; uint32_t lba = 4242; int cnt = 16;
        for (int i = 0; i < 4096; ++i)
            poke(u, i, (uint16_t)(pat(u, lba, 2 * i) << 8 | pat(u, lba, 2 * i + 1)));
        t->t_go = 1 << u; t->t_wr = 1; t->t_lba = lba; t->t_cnt = cnt; tick();
        uint32_t pend = rd(REGS + 0x64);
        check(pend == ((1u << u) | (1u << (8 + u))), "pending write", pend, (1u << u) | (1u << (8 + u)));
        check(rd(ureg(u, 8)) == (0x80000100u | cnt), "REQ write");
        int bad = 0;
        for (int k = 0; k < 1024; ++k) {
            uint32_t v = rd(BLK + u * 0x2000 + 4 * k), want = 0;
            for (int b = 0; b < 4; ++b) want |= (uint32_t)pat(u, lba, 4 * k + b) << (8 * b);
            if (v != want && bad++ < 3) printf("  word %d: %08x want %08x\n", k, v, want);
        }
        std::vector<uint32_t> bb(16);
        for (int k = 1024; k < 2048; k += 16) {
            axi_read(BLK + u * 0x2000 + 4 * k, bb.data(), 16);
            for (int j = 0; j < 16; ++j) {
                uint32_t want = 0;
                for (int b = 0; b < 4; ++b) want |= (uint32_t)pat(u, lba, 4 * (k + j) + b) << (8 * b);
                if (bb[j] != want && bad++ < 3) printf("  burst word %d: %08x want %08x\n", k + j, bb[j], want);
            }
        }
        check(bad == 0, "drain (single + burst reads)", bad, 0);
        wr(ureg(u, 0x10), 0);
        check(t->t_acks1 == 2 && !(t->t_req >> u & 1), "write ack");
    }

    /* burst writes into unit 0 */
    {
        std::vector<uint32_t> d(16);
        for (int j = 0; j < 16; ++j) d[j] = 0xA0B0C000u + j * 0x01010101u;
        axi_write(BLK + 0 * 0x2000 + 4 * 100, d.data(), 16);
        int bad = 0;
        for (int j = 0; j < 16; ++j) {
            uint32_t v = d[j];
            uint16_t lo = (uint16_t)((v & 0xFF) << 8 | (v >> 8 & 0xFF));
            uint16_t hi = (uint16_t)((v >> 16 & 0xFF) << 8 | (v >> 24));
            if (peek(0, 200 + 2 * j) != lo || peek(0, 201 + 2 * j) != hi) ++bad;
        }
        check(bad == 0, "burst write", bad, 0);
        check(peek(0, 199) == (uint16_t)(pat(0, 1000, 2 * 199) << 8 | pat(0, 1000, 2 * 199 + 1)), "burst: no overrun before");
        check(peek(0, 232) == (uint16_t)(pat(0, 1000, 2 * 232) << 8 | pat(0, 1000, 2 * 232 + 1)), "burst: no overrun after");
    }

    /* no unit 3 in the data window */
    check(rd(BLK + 3 * 0x2000) == 0, "unit 3 data reads 0");

    /* ADB */
    wr(0x6C, 0x24);
    check(kbd_stb == 1 && kbd_code == 0x24, "ADB key", kbd_stb, 1);
    wr(0x6C, 0xA4);
    check(kbd_stb == 2 && kbd_code == 0xA4, "ADB key up", kbd_code, 0xA4);
    wr(0x70, 0x1FB05);
    check(mouse_stb == 1 && mouse_word == 0x1FB05, "ADB mouse", mouse_word, 0x1FB05);

    /* ---- hps_io host (macg3_hpsdisk): units without the LW CFG present bit ---- */
    for (int u = 0; u < 3; ++u) wr(ureg(u, 0), 0);
    check(t->t_present == 0, "no LW units, nothing mounted", t->t_present, 0);
    auto mount = [](int u, uint64_t bytes, int ro) {
        t->img_size = bytes; t->img_readonly = ro; t->img_mounted = 1 << u; tick();
        t->img_mounted = 0; tick();
    };
    mount(1, 1300000ull * 512, 1);
    mount(0, 8388608ull * 512, 0);
    check(t->t_present == 3 && t->t_wp == 1, "hps mount present/wp", t->t_present, 3);
    check(t->t_size1 == 1300000 && t->t_size0 == 8388608, "hps mount sizes");
    mount(2, 1ull << 42, 1);
    /* CD remount (disc swap): present drops for the mount clock (media change for scsi_disk.v), units 0/1 do not */
    t->img_size = 1ull << 42; t->img_mounted = 4; tick();
    check(t->t_present == 3, "CD remount: unit 2 present low for a clock, 0/1 kept", t->t_present, 3);
    t->img_mounted = 0; tick();
    check(t->t_present == 7, "CD remount: present again", t->t_present, 7);
    t->img_size = 8388608ull * 512; t->img_mounted = 1; tick();
    check(t->t_present == 7, "disk remount: no drop", t->t_present, 7);
    t->img_mounted = 0; tick();
    check(t->t_size2 == 0xFFFFFFFFu, "hps size saturates", t->t_size2, 0xFFFFFFFFu);
    auto wait_sd = [](int u, bool w) {
        int g = 0;
        while (!((w ? t->sd_wr : t->sd_rd) >> u & 1) && ++g < 100) tick();
        return g < 100;
    };
    /* read on unit 1: HPS writes 16 sectors of LE words */
    {
        int u = 1; uint32_t lba = 777; int cnt = 16;
        t->t_go = 1 << u; t->t_wr = 0; t->t_lba = lba; t->t_cnt = cnt; tick();
        check(wait_sd(u, false), "sd_rd raised");
        check((uint32_t)(t->sd_lba[u]) == lba, "sd_lba", t->sd_lba[u], lba);
        check((t->sd_blk_cnt >> (6 * u) & 63) == (unsigned)cnt - 1, "sd_blk_cnt", t->sd_blk_cnt >> (6 * u) & 63, cnt - 1);
        check(rd(REGS + 0x64) == 0, "hps request not visible to the LW server");
        t->sd_ack = 1 << u; tick(); tick();
        check(!(t->sd_rd >> u & 1), "sd_rd dropped after sd_ack");
        for (int i = 0; i < cnt * 256; ++i) {
            t->sd_buff_addr = i;
            t->sd_buff_dout = (uint16_t)(pat(u, lba, 2 * i) | pat(u, lba, 2 * i + 1) << 8);
            t->sd_buff_wr = 1; tick(); t->sd_buff_wr = 0; tick();
        }
        check(t->t_acks1 == 2, "no ack while sd_ack high", t->t_acks1, 2);
        t->sd_ack = 0; for (int k = 0; k < 4; ++k) tick();
        check(t->t_acks1 == 3 && !(t->t_req >> u & 1), "blk_ack after sd_ack falls", t->t_acks1, 3);
        int bad = 0;
        for (int i = 0; i < cnt * 256; ++i)
            if (peek(u, i) != (uint16_t)(pat(u, lba, 2 * i) << 8 | pat(u, lba, 2 * i + 1))) ++bad;
        check(bad == 0, "hps read fill", bad, 0);
        check(rd(ureg(1, 0x14)) == 3, "NREQ counts hps acks too", rd(ureg(1, 0x14)), 3);
        check(rd(ureg(1, 0x18)) == 1300000, "DSIZE = hps mount", rd(ureg(1, 0x18)), 1300000);
        check((rd(REGS + 0x68) & 0x7777) == 0x0007, "DRIVES: 3 present, none LW, idle", rd(REGS + 0x68), 7);
        for (int k = 0; k < 10; ++k) tick();
        check(!(t->sd_rd >> u & 1), "no second request");
    }
    /* write on unit 0: HPS reads LE words, one clock of buffer latency */
    {
        int u = 0; uint32_t lba = 31337; int cnt = 3;
        for (int i = 0; i < cnt * 256; ++i) poke(u, i, (uint16_t)(pat(u, lba, 2 * i) << 8 | pat(u, lba, 2 * i + 1)));
        t->t_go = 1 << u; t->t_wr = 1; t->t_lba = lba; t->t_cnt = cnt; tick();
        check(wait_sd(u, true), "sd_wr raised");
        check((t->sd_blk_cnt >> (6 * u) & 63) == 2, "sd_blk_cnt write");
        t->sd_ack = 1 << u; tick();
        int bad = 0;
        for (int i = 0; i < cnt * 256; ++i) {
            t->sd_buff_addr = i; tick(); tick();
            uint16_t w = (uint16_t)(t->sd_buff_din >> (16 * u));
            if (w != (uint16_t)(pat(u, lba, 2 * i) | pat(u, lba, 2 * i + 1) << 8)) ++bad;
        }
        check(bad == 0, "hps write drain", bad, 0);
        t->sd_ack = 0; for (int k = 0; k < 4; ++k) tick();
        check(t->t_acks0 == 2 && !(t->t_req & 1), "write blk_ack", t->t_acks0, 2);
    }
    /* LW override of an hps-mounted unit, then back */
    wr(ureg(1, 4), 4242); wr(ureg(1, 0), 1);
    check(t->t_size1 == 4242 && t->t_wp == 0, "LW owns unit 1", t->t_size1, 4242);
    check((rd(REGS + 0x68) >> 4 & 7) == 2, "DRIVES: unit 1 LW-owned", rd(REGS + 0x68), 0x27);
    t->t_go = 2; t->t_wr = 0; t->t_lba = 5; t->t_cnt = 1; tick();
    for (int k = 0; k < 10; ++k) tick();
    { uint32_t pd = rd(REGS + 0x64);
      check(!(t->sd_rd & 2) && pd == 2, "LW-owned request goes to LW", pd, 2); }
    wr(ureg(1, 0x10), 1);
    check(t->t_acks1 == 4 && !(t->t_req & 2), "LW ack on LW-owned unit", t->t_acks1, 4);
    wr(ureg(1, 0), 0);
    check(t->t_size1 == 1300000 && t->t_wp == 1, "back to hps mount", t->t_size1, 1300000);
    mount(1, 0, 0);
    check(!(t->t_present & 2), "unmount", t->t_present, 0);

    /* ---- DDR data path (seam v3.9, docs/disk_ddr.md phase 2) ---- */
    {
        const uint32_t DDRBASE = REGS + 0x6C, DDRSTAT = REGS + 0x70, PEND = REGS + 0x64;
        const uint32_t SLOT = 0x2000 / 4;                   /* words per unit slot */
        auto acks = [](int u) { return u == 0 ? t->t_acks0 : u == 1 ? t->t_acks1 : t->t_acks2; };
        auto wait_ack = [&](int u, uint32_t n0) {
            int g = 0;
            while (acks(u) == n0 && ++g < 200000) tick();
            return g;
        };
        auto bufpat_ok = [](int u, uint32_t lba, int nsec) {
            int bad = 0;
            for (int i = 0; i < nsec * 256; ++i) {
                uint16_t want = (uint16_t)(pat(u, lba, 2 * i) << 8 | pat(u, lba, 2 * i + 1));
                if (peek(u, i) != want && bad++ < 3) printf("  unit %d word %d: %04x want %04x\n", u, i, peek(u, i), want);
            }
            return bad;
        };
        check(rd(DDRBASE) == 0, "DDRBASE reset 0", rd(DDRBASE), 0);
        check(rd(PEND) == 0, "DDR: nothing pending");
        for (int u = 0; u < 3; ++u) { wr(ureg(u, 4), 1000000); wr(ureg(u, 0), 1); }

        /* ACK|2 with the DDR path off: plain ack (old behaviour), slot not read */
        {
            uint32_t n0 = t->t_acks0, rb0 = t->x_rbursts;
            t->t_go = 1; t->t_wr = 0; t->t_lba = 9; t->t_cnt = 1; tick();
            check(rd(PEND) == 1, "DDR off: pending");
            wr(ureg(0, 0x10), 2);
            check(t->t_acks0 == n0 + 1 && t->x_rbursts == rb0, "ACK|2 with DDR off = plain ack", t->t_acks0, n0 + 1);
        }
        wr(DDRBASE, 0x3A000001);
        check(rd(DDRBASE) == 0x3A000001, "DDRBASE readback", rd(DDRBASE), 0x3A000001);
        wr(DDRBASE, 0x3A00FFFF);
        check(rd(DDRBASE) == 0x3A000001, "DDRBASE low bits read 0", rd(DDRBASE), 0x3A000001);

        for (int jit = 0; jit < 2; ++jit) {
            t->x_jitter = jit;
            /* read requests: 16, 1, 0 (= 1) and 7 sectors on units 0..2, slot filled by the "helper" */
            const int cnts[4] = { 16, 1, 0, 7 };
            for (int c = 0; c < 4; ++c) {
                int u = c % 3, n = cnts[c] ? cnts[c] : 1;
                uint32_t lba = 50000 + 1000 * jit + 37 * c;
                for (int i = 0; i < 4096; ++i) poke(u, i, 0xDEAD);
                for (int k = 0; k < 2048; ++k) xpoke(u * SLOT + k, k < n * 128 ? pat32(u, lba, k) : 0xBADBAD00u + k);
                uint32_t n0 = acks(u), cp0 = rd(DDRSTAT) & 0xFFFF, rb0 = t->x_rbursts;
                t->t_go = 1 << u; t->t_wr = 0; t->t_lba = lba; t->t_cnt = cnts[c]; tick();
                check(rd(PEND) == (1u << u), "DDR read: pending", rd(PEND), 1u << u);
                wr(ureg(u, 0x10), 2);
                check(rd(PEND) == 0, "DDR read: hidden while the engine copies", rd(PEND), 0);
                int g = wait_ack(u, n0);
                check(acks(u) == n0 + 1 && g < 200000, "DDR read: one ack", acks(u), n0 + 1);
                for (int k = 0; k < 8; ++k) tick();
                check(!(t->t_req >> u & 1) && rd(PEND) == 0, "DDR read: request gone");
                check(bufpat_ok(u, lba, n) == 0, "DDR read: buffer = slot");
                if (n < 16) check(peek(u, n * 256) == 0xDEAD, "DDR read: no overrun past n sectors", peek(u, n * 256), 0xDEAD);
                check(t->x_rbursts - rb0 == (unsigned)(n * 16), "DDR read: 16 bursts per sector", t->x_rbursts - rb0, n * 16);
                check((rd(DDRSTAT) & 0xFFFF) == cp0 + 1, "DDRSTAT copies", rd(DDRSTAT) & 0xFFFF, cp0 + 1);
                if (jit == 0 && c == 0) printf("  DDR read 16 sectors: %d clocks from ACK to blk_ack\n", g);
            }
            /* write requests: buffer -> slot before PENDING shows them, plain ACK */
            const int wcnts[3] = { 16, 5, 1 };
            for (int c = 0; c < 3; ++c) {
                int u = (c + 1) % 3, n = wcnts[c];
                uint32_t lba = 70000 + 1000 * jit + c;
                for (int i = 0; i < 4096; ++i) poke(u, i, (uint16_t)(pat(u, lba, 2 * i) << 8 | pat(u, lba, 2 * i + 1)));
                for (int k = 0; k < 2048; ++k) xpoke(u * SLOT + k, 0x11111111u);
                uint32_t n0 = acks(u), wb0 = t->x_wbursts;
                t->t_go = 1 << u; t->t_wr = 1; t->t_lba = lba; t->t_cnt = n; tick();
                check(rd(PEND) == 0, "DDR write: not pending before the copy", rd(PEND), 0);
                int g = 0; uint32_t pd;
                while ((pd = rd(PEND)) == 0 && ++g < 20000) ;
                check(pd == ((1u << u) | (1u << (8 + u))), "DDR write: pending after the copy", pd, (1u << u) | (1u << (8 + u)));
                check(t->x_wbursts - wb0 == (unsigned)(n * 16), "DDR write: 16 bursts per sector", t->x_wbursts - wb0, n * 16);
                int bad = 0;
                for (int k = 0; k < 2048; ++k) {
                    uint32_t want = k < n * 128 ? pat32(u, lba, k) : 0x11111111u;
                    if (xpeek(u * SLOT + k) != want && bad++ < 3) printf("  slot %d word %d: %08x want %08x\n", u, k, xpeek(u * SLOT + k), want);
                }
                check(bad == 0, "DDR write: slot = buffer, nothing past n sectors", bad, 0);
                check(acks(u) == n0, "DDR write: no ack before the helper's", acks(u), n0);
                wr(ureg(u, 0x10), 1);
                check(acks(u) == n0 + 1, "DDR write: plain ACK acks", acks(u), n0 + 1);
                for (int k = 0; k < 8; ++k) tick();
                check(rd(PEND) == 0 && !(t->t_req >> u & 1), "DDR write: gone");
            }
        }

        /* two units at once (write on 1 copied first or later, read on 0), with DBDMA traffic */
        {
            t->x_jitter = 1;
            dq_on = true;
            uint32_t lr = 81000, lw = 82000;
            for (int k = 0; k < 2048; ++k) xpoke(0 * SLOT + k, pat32(0, lr, k));
            for (int i = 0; i < 4096; ++i) poke(1, i, (uint16_t)(pat(1, lw, 2 * i) << 8 | pat(1, lw, 2 * i + 1)));
            uint32_t a0 = acks(0), a1 = acks(1);
            t->t_go = 1; t->t_wr = 0; t->t_lba = lr; t->t_cnt = 16; tick();
            wr(ureg(0, 0x10), 2);
            t->t_go = 2; t->t_wr = 1; t->t_lba = lw; t->t_cnt = 16; tick();
            /* LW data window access while the engine runs: answered (0), no hang */
            check(rd(BLK + 0 * 0x2000) == 0, "data window reads 0 while the engine runs");
            int g = 0; uint32_t pd;
            while (!((pd = rd(PEND)) & 2) && ++g < 20000) ;
            check(pd == 0x202, "concurrent: write pending", pd, 0x202);
            wait_ack(0, a0);
            check(acks(0) == a0 + 1 && bufpat_ok(0, lr, 16) == 0, "concurrent: read done, data");
            int bad = 0;
            for (int k = 0; k < 2048; ++k) if (xpeek(1 * SLOT + k) != pat32(1, lw, k)) ++bad;
            check(bad == 0, "concurrent: write slot", bad, 0);
            wr(ureg(1, 0x10), 1);
            check(acks(1) == a1 + 1, "concurrent: write acked", acks(1), a1 + 1);
            dq_on = false;
            for (int k = 0; k < 50; ++k) tick();
            check(dq_ops > 100 && dq_bad == 0 && !t->d_req, "DBDMA traffic beside the engine", dq_bad, 0);
            printf("  DBDMA beside the engine: %d accesses\n", dq_ops);
        }

        /* AXI error responses: counted, the copy still completes and acks */
        {
            t->x_err = 1;
            uint32_t a0 = acks(2), e0 = rd(DDRSTAT) >> 16;
            t->t_go = 4; t->t_wr = 0; t->t_lba = 5; t->t_cnt = 1; tick();
            wr(ureg(2, 0x10), 2);
            wait_ack(2, a0);
            t->x_err = 0;
            check(acks(2) == a0 + 1, "AXI error: still acked", acks(2), a0 + 1);
            check((rd(DDRSTAT) >> 16) == e0 + 16, "DDRSTAT errors: one per burst", rd(DDRSTAT) >> 16, e0 + 16);
        }

        /* disable: ACK|2 is a plain ack again; write requests pend at once */
        wr(DDRBASE, 0);
        {
            uint32_t a1 = acks(1);
            t->t_go = 2; t->t_wr = 1; t->t_lba = 3; t->t_cnt = 2; tick();
            check(rd(PEND) == 0x202, "DDR off: write pends at once", rd(PEND), 0x202);
            wr(ureg(1, 0x10), 1);
            check(acks(1) == a1 + 1, "DDR off: write ack");
        }
        check(t->x_perr == 0, "ACP protocol checks (wlast, 4 KB, window, one outstanding)", t->x_perr, 0);
        for (int u = 0; u < 3; ++u) wr(ureg(u, 0), 0);
    }

    printf("tb_blk: %d/%d checks passed\n", checks - fails, checks);
    delete t;
    return fails ? 1 : 0;
}
