// tb_swim3.cpp -- unit bench for rtl/swim3.v: a host serving a 1.44 MB image through the
// block-device port, a DBDMA channel stand-in, and the register sequences of the Linux swim3
// driver (seek, ID scan, multi-sector read, escaped single-sector write) plus a track format,
// eject / insert and the drive sense lines.  make tb_swim3
#include "Vswim3.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

static Vswim3 *m;
static uint64_t cyc;
static std::vector<uint8_t> img;
static int fails;

// host block port state
static int h_st, h_word;
static int dma_mode;          // 0 off, 1 input (read), 2 output (write)
static std::vector<uint8_t> dma_buf;
static size_t dma_pos;
static int stb_hold;

#define CHECK(c, ...) do { if (!(c)) { printf("FAIL %s:%d: ", __FILE__, __LINE__); printf(__VA_ARGS__); printf("\n"); fails++; } } while (0)

static size_t swap_at;         // > 0: pulse img_mounted (an OSD swap) once the DMA has sent this many bytes
static int swap_fired, swap_wreq;
static void host_eval_pre()
{
    if (swap_at && !swap_fired && dma_pos >= swap_at) { m->img_mounted = 1; swap_fired = 1; }
    if (swap_fired && m->blk_req && m->blk_write) swap_wreq++;
    // inputs for this clock (outputs from the previous edge are visible)
    m->blk_ack = 0; m->blk_buf_we = 0;
    if (m->blk_req) {
        uint32_t lba = m->blk_lba;
        if (!m->blk_write) {
            if (h_word < 256) {
                m->blk_buf_addr = h_word; m->blk_buf_we = 1;
                m->blk_buf_wdata = (img[lba * 512 + 2 * h_word] << 8) | img[lba * 512 + 2 * h_word + 1];
                h_word++;
            } else if (h_st == 0) { m->blk_ack = 1; h_st = 1; }
        } else {
            // read words back: blk_buf_rdata = word at the previous clock's address
            if (h_word > 0 && h_word <= 256) {
                uint16_t w = m->blk_buf_rdata;
                img[lba * 512 + 2 * (h_word - 1)] = w >> 8;
                img[lba * 512 + 2 * (h_word - 1) + 1] = w & 0xff;
            }
            if (h_word < 256) { m->blk_buf_addr = h_word; h_word++; }
            else if (h_word == 256) h_word++;
            else if (h_st == 0) { m->blk_ack = 1; h_st = 1; }
        }
    } else { h_st = 0; h_word = 0; }

    // DBDMA stand-in: one unit of up to 4 bytes per two clocks
    m->dma_stb = 0;
    if (stb_hold) { stb_hold = 0; return; }
    if (dma_mode && dma_pos < dma_buf.size() && m->dma_ready) {
        size_t n = dma_buf.size() - dma_pos; if (n > 4) n = 4;
        if (dma_mode == 1) {
            uint32_t d = m->dma_rdata;
            for (size_t i = 0; i < n; i++) dma_buf[dma_pos + i] = d >> (24 - 8 * i);
        } else {
            uint32_t d = 0;
            for (size_t i = 0; i < n; i++) d |= (uint32_t)dma_buf[dma_pos + i] << (24 - 8 * i);
            m->dma_wdata = d;
        }
        m->dma_nbytes = n; m->dma_stb = 1; dma_pos += n; stb_hold = 1;
    }
}

static void tick()
{
    host_eval_pre();
    m->clk = 0; m->eval();
    m->clk = 1; m->eval();
    m->we = 0; m->re = 0; m->img_mounted = 0; m->ctl_eject = 0; m->ctl_insert = 0;
    cyc++;
}

static uint8_t rd(int r)
{
    m->addr = r << 4; m->re = 1; tick();
    while (!m->ack) tick();
    uint8_t v = m->rdata & 0xff; tick(); return v;
}
static void wr(int r, uint8_t v)
{
    m->addr = r << 4; m->wdata = v; m->we = 1; tick();
    while (!m->ack) tick();
    tick();
}
static void run_us(int us) { for (int i = 0; i < us * 67; i++) tick(); }
static bool wait_intr(uint8_t bits, int ms)
{
    for (int i = 0; i < ms * 1000; i++) { run_us(1); if (m->irq) return true; }
    (void)bits; return false;
}

enum { DATA, TIMER, ERR, PARAM, PHASES, SETUP, MODE_CLR, MODE_SET, INTR, STEP, CTRACK, CSECT, GAP, SECT1, XFER, IMASK };

static int sense(int reg)
{
    // Linux swim3_select: RELAX, SELECT per bit 3, CA = reg & 7
    wr(PHASES, 3);
    if (reg & 8) wr(MODE_SET, 0x20); else wr(MODE_CLR, 0x20);
    wr(PHASES, reg & 7);
    return (rd(MODE_SET) & 0x08) ? 1 : 0;   // status reg (7): sense
}
static void action(int a)
{
    wr(PHASES, 3);
    if (a & 8) wr(MODE_SET, 0x20); else wr(MODE_CLR, 0x20);
    wr(PHASES, a & 7);
    wr(PHASES, (a & 7) | 8);
    wr(PHASES, a & 7);
}

static void seek_to(int from, int to)
{
    int n = to - from;
    action(n < 0 ? 4 : 0);
    wr(PHASES, 1);                  // CA = step (the hardware strobes it)
    wr(STEP, n < 0 ? -n : n);
    rd(INTR);
    wr(IMASK, 0x02);
    wr(MODE_SET, 0x80);
    CHECK(wait_intr(0x02, 50), "seek: no SEEK_DONE");
    CHECK(rd(INTR) & 0x02, "seek: intr bit");
    CHECK(!(rd(MODE_CLR) & 0x80), "seek: DO_SEEK still set");
    wr(IMASK, 0);
}

static void read_secs(int cyl, int head, int sec, int n)
{
    if (head) wr(MODE_SET, 0x20); else wr(MODE_CLR, 0x20);
    wr(PHASES, head ? 4 : 4);       // READ_DATA_0 / 1 (CA=4)
    wr(MODE_CLR, 0x18); rd(INTR); rd(ERR);
    wr(SECT1, sec); wr(XFER, n); wr(GAP, 0);
    dma_buf.assign(n * 512, 0xEE); dma_pos = 0; dma_mode = 1;
    wr(IMASK, 0x08);
    wr(MODE_SET, 0x08);
    CHECK(wait_intr(0x08, 200), "read c%d h%d s%d n%d: no TRANSFER_DONE", cyl, head, sec, n);
    uint8_t it = rd(INTR);
    CHECK(it & 0x08, "read: intr %02x", it);
    run_us(5);
    wr(IMASK, 0); wr(MODE_CLR, 0x18);
    int lba = (cyl * 2 + head) * 18 + sec - 1;
    CHECK(dma_pos == dma_buf.size(), "read: DMA took %zu of %zu", dma_pos, dma_buf.size());
    CHECK(!memcmp(dma_buf.data(), &img[lba * 512], n * 512), "read c%d h%d s%d n%d: data mismatch", cyl, head, sec, n);
    uint8_t ct = rd(CTRACK);
    CHECK(ct == (cyl | (head << 7)), "ctrack %02x", ct);
    dma_mode = 0;
}

static void write_sec(int cyl, int head, int sec, const uint8_t *data, bool expect = true)
{
    static const uint16_t pre[] = { 0x4e4e, 0x4e4e, 0x4e4e, 0x4e4e, 0x4e4e, 0, 0, 0, 0, 0, 0,
                                    0x99a1, 0x99a1, 0x99a1, 0x99fb, 0x990f };
    static const uint16_t post[] = { 0x9904, 0x4e4e, 0x4e4e, 0x9908, 0, 0, 0, 0, 0, 0 };
    dma_buf.clear();
    for (uint16_t w : pre) { dma_buf.push_back(w >> 8); dma_buf.push_back(w & 0xff); }
    dma_buf.insert(dma_buf.end(), data, data + 512);
    for (uint16_t w : post) { dma_buf.push_back(w >> 8); dma_buf.push_back(w & 0xff); }
    dma_pos = 0; dma_mode = 2;
    if (head) wr(MODE_SET, 0x20); else wr(MODE_CLR, 0x20);
    wr(MODE_CLR, 0x18); rd(INTR); rd(ERR);
    wr(SECT1, sec); wr(XFER, 1); wr(GAP, 0);
    wr(MODE_SET, 0x18);
    wr(IMASK, 0x08);
    wr(MODE_SET, 0x08);
    CHECK(wait_intr(0x08, 200), "write: no TRANSFER_DONE");
    rd(INTR);
    wr(IMASK, 0); wr(MODE_CLR, 0x18);
    int lba = (cyl * 2 + head) * 18 + sec - 1;
    if (expect) CHECK(!memcmp(data, &img[lba * 512], 512), "write c%d h%d s%d: image mismatch", cyl, head, sec);
    dma_mode = 0;
}

int main(int argc, char **argv)
{
    Verilated::commandArgs(argc, argv);
    m = new Vswim3;
    img.resize(2880 * 512);
    for (size_t i = 0; i < img.size(); i++) img[i] = (uint8_t)(i * 7 + (i >> 9) * 13 + (i >> 12));
    m->rst_n = 0; tick(); tick(); m->rst_n = 1; tick();

    // no disk: drive 1 present, no disk in
    wr(MODE_SET, 0x02);
    CHECK(sense(7) == 0, "drive present (NoDrive=0)");
    CHECK(sense(8) == 1, "no disk in");
    CHECK(sense(5) == 1, "superdrive");
    wr(MODE_CLR, 0x02); wr(MODE_SET, 0x04);
    CHECK(sense(7) == 1, "drive 2 absent");
    wr(MODE_CLR, 0x04); wr(MODE_SET, 0x02);

    // insert 1.44 MB
    m->img_sectors = 2880; m->img_wp = 0; m->img_mounted = 1; tick();
    CHECK(sense(8) == 0, "disk in");
    CHECK(sense(15) == 0, "HD media (DD sense low)");
    CHECK(sense(9) == 1, "not write protected");
    CHECK(sense(10) == 0, "track 0");
    action(2);                      // motor on
    CHECK(sense(2) == 0, "motor on");
    CHECK(sense(14) == 0, "ready");
    action(9);                      // MFM mode
    CHECK(sense(13) == 1, "MFM mode");

    // ID scan (Linux scan_track)
    wr(PHASES, 4); rd(INTR); rd(ERR); wr(SECT1, 0x80); wr(IMASK, 0x04); wr(MODE_SET, 0x08);
    CHECK(wait_intr(0x04, 10), "scan: no SEEN_SECTOR");
    CHECK(rd(INTR) & 0x04, "scan intr");
    uint8_t cs = rd(CSECT), ct = rd(CTRACK);
    CHECK((cs & 0x80) && (cs & 0x3f) >= 1 && (cs & 0x3f) <= 18 && (ct & 0x7f) == 0, "scan id c%02x s%02x", ct, cs);
    wr(MODE_CLR, 0x08); wr(IMASK, 0);

    seek_to(0, 5);
    CHECK(sense(10) == 1, "not track 0 after seek");
    read_secs(5, 0, 1, 18);
    read_secs(5, 1, 7, 12);
    read_secs(5, 1, 17, 1);
    seek_to(5, 79);
    read_secs(79, 1, 18, 1);
    seek_to(79, 0);
    CHECK(sense(10) == 0, "back at track 0");
    read_secs(0, 0, 1, 2);

    // write one sector, read it back
    seek_to(0, 12);
    uint8_t data[512];
    for (int i = 0; i < 512; i++) data[i] = (uint8_t)(0x99 ^ (i * 3));   // has $99 bytes (escape off)
    write_sec(12, 1, 9, data);
    read_secs(12, 1, 8, 3);

    // format track 12 head 0 (IDs + data fields, $F6 fill), check the image
    {
        dma_buf.clear();
        auto put = [&](int b, int n) { while (n--) dma_buf.push_back(b); };
        put(0x4e, 80); put(0, 12); put(0x99, 1); put(0xc2, 1); put(0x99, 1); put(0xc2, 1); put(0x99, 1); put(0xc2, 1); put(0xfc, 1);
        put(0x4e, 50);
        for (int s = 1; s <= 18; s++) {
            put(0, 12); for (int i = 0; i < 3; i++) { put(0x99, 1); put(0xa1, 1); }
            put(0xfe, 1); put(12, 1); put(0, 1); put(s, 1); put(2, 1); put(0x99, 1); put(0x04, 1);
            put(0x4e, 22); put(0, 12); for (int i = 0; i < 3; i++) { put(0x99, 1); put(0xa1, 1); }
            put(0xfb, 1); put(0xf6, 512); put(0x99, 1); put(0x04, 1); put(0x4e, 84);
        }
        put(0x99, 1); put(0x08, 1);
        dma_pos = 0; dma_mode = 2;
        wr(MODE_CLR, 0x38); rd(INTR);
        wr(IMASK, 0x08); wr(MODE_SET, 0x48);
        CHECK(wait_intr(0x08, 500), "format: no TRANSFER_DONE");
        rd(INTR); wr(IMASK, 0); wr(MODE_CLR, 0x48);
        bool ok = true;
        for (int i = 0; i < 18 * 512; i++) if (img[(12 * 2) * 18 * 512 + i] != 0xf6) { ok = false; break; }
        CHECK(ok, "format: track not filled with F6");
        CHECK(img[(12 * 2 + 1) * 18 * 512 + 8 * 512] == data[0], "format: other head untouched");
        dma_mode = 0;
    }

    // OSD swap during a write: the mount pulse arrives mid-sector; swim3 takes the disk out and must drop the
    // sector (no host write: the HPS slot may already hold the next image)
    {
        uint8_t d2[512]; for (int i = 0; i < 512; i++) d2[i] = 0xA5 ^ i;
        int lba = (12 * 2 + 1) * 18 + 8 - 1;
        std::vector<uint8_t> before(img.begin() + lba * 512, img.begin() + lba * 512 + 512);
        m->img_sectors = 2880; swap_at = 32 + 200; swap_fired = 0; swap_wreq = 0;
        write_sec(12, 1, 8, d2, false);
        swap_at = 0;
        CHECK(swap_fired, "swap: mount pulse not sent");
        CHECK(swap_wreq == 0, "swap: %d host write clocks after the mount pulse", swap_wreq);
        CHECK(!memcmp(before.data(), &img[lba * 512], 512), "swap: sector written to the image");
        // (release 2: the guest's eject command; no disk-in-place read before it)
        run_us(500);
        CHECK(sense(3) == 1, "swap: switched while held");
        action(7); run_us(250);
        CHECK(sense(8) == 0, "swap: disk in after the guest's eject");
    }

    // timer
    wr(TIMER, 50); rd(INTR); wr(IMASK, 0x01);
    CHECK(wait_intr(0x01, 1), "timer: no TIMER_DONE");
    rd(INTR); wr(IMASK, 0);

    // eject (drive command 7), then insert again from the host
    action(7);
    CHECK(sense(8) == 1, "ejected");
    CHECK(sense(3) == 1, "disk switched after eject");
    action(12);
    CHECK(sense(3) == 0, "switched cleared");
    m->ctl_insert = 1; tick();
    CHECK(sense(8) == 0, "re-inserted");

    // 720 KB image: DD media sense, 9 sectors per track
    img.resize(1440 * 512);
    // mounted while the 1.44 MB disk is in (OSD swap): out, switched, and the drive stays empty until the
    // guest ejects; SWAP_US (200 us here, -G) after that eject the new disk is in
    // (release 1: the guest reads disk-in-place and sees it empty; sense(8) is such a read)
    m->img_sectors = 1440; m->img_mounted = 1; tick();
    CHECK(sense(3) == 1, "swap: disk switched");
    action(12);
    run_us(500);
    CHECK(sense(8) == 1, "swap: still empty until the guest looks");
    run_us(100);
    CHECK(sense(8) == 1, "swap: empty right after the guest saw it empty");
    run_us(250);
    CHECK(sense(8) == 0, "swap: new disk in SWAP_US after the guest saw the drive empty");
    CHECK(sense(15) == 1, "DD media (DD sense high)");
    action(2);
    wr(PHASES, 4); rd(INTR); wr(SECT1, 0x80); wr(IMASK, 0x04);
    int maxs = 0;
    wr(MODE_SET, 0x08);
    for (int i = 0; i < 30; i++) { if (wait_intr(0x04, 5)) { rd(INTR); int s = rd(CSECT) & 0x3f; if (s > maxs) maxs = s; } }
    wr(MODE_CLR, 0x08); wr(IMASK, 0);
    CHECK(maxs == 9, "DD: highest sector %d", maxs);

    // access trace: arm, three accesses (one repeated), read back
    m->trc_arm = 1; tick(); m->trc_arm = 0;
    wr(SECT1, 0x05); wr(SECT1, 0x05); rd(XFER); tick(); tick();
    CHECK(m->trc_n == 2, "trace: %d entries", m->trc_n);
    uint32_t e0 = m->trc_q;
    CHECK((e0 >> 30) == 1 && ((e0 >> 26) & 15) == SECT1 && ((e0 >> 18) & 0xff) == 5, "trace entry 0 %08x", e0);
    m->trc_pop = 1; tick(); m->trc_pop = 0; tick();
    uint32_t e1 = m->trc_q;
    CHECK((e1 >> 30) == 0 && ((e1 >> 26) & 15) == XFER, "trace entry 1 %08x", e1);

    printf("tb_swim3: %s (%d failures, %llu clocks)\n", fails ? "FAIL" : "PASS", fails, (unsigned long long)cyc);
    delete m;
    return fails ? 1 : 0;
}
