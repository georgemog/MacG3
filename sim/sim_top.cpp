/*
 * sim_top.cpp -- C++ wrapper over the Verilated macg3_top model.
 *
 * Implements the sim_top API (sim_top.h) used by bus_verilator.cc.
 *
 * Bus cycle model:
 *   read/write: drive signals, clock once (ack combinatorial after 1
 *   clock), read back rdata.  If ack is not seen after MAX_WAIT_CLOCKS,
 *   treat as master-abort and return all-ones / BUS_OK (not an
 *   exception: Grackle master-abort behaviour).
 *
 * poll_irq: advance model by the given number of bus clocks (the caller
 * derives it from the guest timebase), check irq_out.
 *
 * ESCC console: when escc_tx_valid is asserted, write the character to
 * stderr so it appears in the sim terminal.
 *
 * DBDMA memory master: served on every clock from guest RAM / boot ROM
 * (PearPC's gMemory / gBusRom, the same memory the CPU uses); ROM writes
 * and accesses outside both are dropped (reads return all-ones).
 *
 * Sound: MACG3_SIM_WAV=<file> records the AWACS output frames as a
 * 16-bit stereo WAV (rate from the AWACS sound control register).
 *
 * Disk: MACG3_SIM_DISK=<raw image> backs the ATA disk on IDE0 (rtl/ata.v),
 * MACG3_SIM_SCSI=<raw image> the SCSI disk at ID 0 on MESH (rtl/scsi_disk.v),
 * MACG3_SIM_CDROM=<.iso> the SCSI CD-ROM at ID 3 (read only)
 * (block-device port, one buffer word per clock); guest writes stay in a
 * copy-on-write overlay unless MACG3_SIM_DISK_WRITE=1. MACG3_SIM_DISK_LOG=1
 * prints every request on stderr; requests are also noted in the trace.
 *
 * ADB input: MACG3_SIM_ADB=<event file | -> and MACG3_SIM_ADB_TTY=1, see
 * "ADB input" below.
 * PCI target: macg3_top's pci_* port (config cycles to dev 0x12, PCI
 * memory and I/O space) is served on every clock by the ATI Rage Pro
 * (sim/ragepro, ragepro_bus.h; MACG3_RAGEPRO=0 removes the card): the C++
 * model, or with MACG3_RAGEPRO_IMPL=rtl|both the Verilated rtl/ragepro.v
 * (both = model in lock step). Its interrupt drives macg3_top pci_irq.
 * MACG3_SIM_FBDUMP=<prefix> writes the displayed image as a PPM at every
 * console prompt (<prefix>-promptN.ppm), on SIGUSR1 (<prefix>-usrN.ppm) and at a clean stop
 * (<prefix>-exit.ppm).
 */

#include "sim_top.h"
#include "ragepro/ragepro_bus.h"
#include "Vmacg3_top.h"       /* Verilator-generated class */
#include "verilated.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <csignal>
#include <string>
#include <vector>
#include <deque>
#include <unordered_map>
#include <array>
#include <fcntl.h>
#include <unistd.h>
#include <termios.h>

/* Required when not using SystemC */
double sc_time_stamp() { return 0; }

/* Bus_verilator.cc return codes */
#define BUS_OK    0
#define BUS_EXC   1
#define BUS_FATAL 2

/* Maximum clocks to wait for ack (should be <= 8 for combinatorial) */
#define MAX_WAIT_CLOCKS 32
/* PCI memory / I/O cycles go to the Rage Pro, which always acks (a master
   abort included), but a register or framebuffer access waits until its
   write FIFO has drained and the VRAM port is free: far more than 32 clocks
   behind a 2D operation or a scanout burst. Give them as long as the board's
   H2F bridge does (fpga/rtl/macg3_h2f.v TIMEOUT); a short timeout here makes
   the card's late ack answer the next access instead. */
#define PCI_WAIT_CLOCKS 4194304
static int wait_clocks(uint32_t pa)
{
    bool pcimem = pa >= 0x80000000u && pa < 0xFE000000u && !(pa >= 0xF3000000u && pa < 0xF4000000u);
    bool pciio  = pa >= 0xFE000000u && pa < 0xFEC00000u;
    static int pci_wait = -1;             /* MACG3_SIM_PCI_WAIT=<clocks>: override (debug) */
    if (pci_wait < 0) { const char *e = getenv("MACG3_SIM_PCI_WAIT"); pci_wait = e && atoi(e) > 0 ? atoi(e) : PCI_WAIT_CLOCKS; }
    return (pcimem || pciio) ? pci_wait : MAX_WAIT_CLOCKS;
}

static Vmacg3_top *top = nullptr;
static const char *con_in = nullptr;   /* console input, see console_feed() */
static volatile sig_atomic_t stop_req = 0;
static void on_signal(int) { stop_req = 1; }
static volatile sig_atomic_t fb_req = 0;
static void on_usr1(int) { fb_req = 1; }
static const char *fb_prefix = nullptr;
static int fb_prompts = 0, fb_usr = 0;
static void fb_dump(const char *what, int n)
{
    if (!fb_prefix || !ragepro_bus_present()) return;
    char path[512];
    if (n >= 0) snprintf(path, sizeof path, "%s-%s%d.ppm", fb_prefix, what, n);
    else        snprintf(path, sizeof path, "%s-%s.ppm", fb_prefix, what);
    if (ragepro_dump_ppm(path) == 0) fprintf(stderr, "\n[sim] framebuffer -> %s\n", path);
}

/* ------------------------------------------------------------------ */
/* Compressed MMIO trace (debug aid, off by default)                    */
/*   MACG3_SIM_TRACE=<file>      log every MMIO access + IRQ change      */
/*   MACG3_SIM_TRACE_MAX=<n>     stop after n lines (default 500000)     */
/* Consecutive identical accesses (same R/W, size, pa, data, pc) are    */
/* folded into one line with a repeat count, so poll loops cost 1 line. */
/* ------------------------------------------------------------------ */
uint32_t ppc_cpu_get_pc(int cpu);   /* PearPC, C++ linkage */
uint32_t ppc_cpu_get_gpr(int cpu, int i);

static FILE    *tr_f = nullptr;
static long     tr_left = 0;
static char     tr_rw;
static int      tr_size;
static uint32_t tr_pa, tr_data, tr_pc;
static unsigned long tr_rep = 0;

static void tr_flush(void)
{
    if (!tr_f || !tr_rep) return;
    if (tr_left > 0) {
        if (tr_rep > 1)
            fprintf(tr_f, "%c%d %08x %08x pc=%08x x%lu\n", tr_rw, tr_size, tr_pa, tr_data, tr_pc, tr_rep);
        else
            fprintf(tr_f, "%c%d %08x %08x pc=%08x\n", tr_rw, tr_size, tr_pa, tr_data, tr_pc);
        if (--tr_left == 0) { fprintf(tr_f, "-- trace limit --\n"); fflush(tr_f); }
    }
    tr_rep = 0;
}

static void tr_access(char rw, int size, uint32_t pa, uint32_t data)
{
    if (!tr_f || tr_left <= 0) return;
    uint32_t pc = ppc_cpu_get_pc(0);
    if (tr_rep && rw == tr_rw && size == tr_size && pa == tr_pa && data == tr_data && pc == tr_pc) {
        tr_rep++;
        return;
    }
    tr_flush();
    tr_rw = rw; tr_size = size; tr_pa = pa; tr_data = data; tr_pc = pc; tr_rep = 1;
}

/* MACG3_SIM_PCLOG=1: on each poll (every 64 instructions) note the PC in
   the MMIO trace when it moves to another 4 KB page, so the control flow
   between MMIO accesses is visible. */
static int      pc_log = 0;        /* 1: PC, 2: PC + r1 */
static uint32_t pc_last_page = 0xFFFFFFFF;

static void tr_note(const char *what, uint32_t v);
static void pc_sample(void)
{
    if (!pc_log || !tr_f || tr_left <= 0) return;
    uint32_t pc = ppc_cpu_get_pc(0);
    if ((pc >> 16) != pc_last_page) {
        pc_last_page = pc >> 16;
        if (pc_log >= 2) {
            tr_flush();
            fprintf(tr_f, "## PC %08x r1=%08x\n", pc, ppc_cpu_get_gpr(0, 1));
            tr_left--;
        } else
            tr_note("PC", pc);
    }
}

static void tr_note(const char *what, uint32_t v)
{
    if (!tr_f || tr_left <= 0) return;
    tr_flush();
    fprintf(tr_f, "## %s %08x pc=%08x\n", what, v, ppc_cpu_get_pc(0));
    tr_left--;
}
static uint64_t    sim_time = 0;
static uint32_t    irq_state = 0;
static uint64_t sim_time_now(void) { return sim_time; }
static uint32_t irq_now(void) { return top ? top->irq_out : 0; }
/* MACG3_SIM_PCWIN=<lo>:<hi>: debug aid, on each poll with r24 (the 68k PC in
   the Mac OS 68k emulator) in [lo, hi) print r8-r23 (68k D0-D7, A0-A7) */
static void pcwin_sample(void)
{
    static int init = -1;
    static uint32_t lo, hi;
    if (init < 0) {
        const char *e = getenv("MACG3_SIM_PCWIN");
        init = e && sscanf(e, "%x:%x", &lo, &hi) == 2;
    }
    if (!init) return;
    uint32_t r24 = ppc_cpu_get_gpr(0, 24);
    if (r24 < lo || r24 >= hi) return;
    fprintf(stderr, "[sim] pcwin t=%llu pc=%08x r24=%08x d=", (unsigned long long)sim_time, ppc_cpu_get_pc(0), r24);
    for (int i = 8; i < 16; ++i) fprintf(stderr, "%08x%c", ppc_cpu_get_gpr(0, i), i == 15 ? ' ' : ',');
    fprintf(stderr, "a=");
    for (int i = 16; i < 24; ++i) fprintf(stderr, "%08x%c", ppc_cpu_get_gpr(0, i), i == 23 ? '\n' : ',');
}
static void rr_dump(uint32_t pa, uint32_t data);

/* ------------------------------------------------------------------ */
/* Guest memory for the DBDMA master (PearPC globals, C++ linkage)       */
/* ------------------------------------------------------------------ */
extern unsigned char *gMemory;
extern unsigned int   gMemorySize;
extern unsigned char *gBusRom;
extern unsigned int   gBusRomPA;
extern unsigned int   gBusRomSize;

static uint8_t *dma_ptr(uint32_t pa, bool write)
{
    if (gMemory && pa < gMemorySize && gMemorySize - pa >= 4) return gMemory + pa;
    if (!write && gBusRom && pa - gBusRomPA < gBusRomSize && gBusRomSize - (pa - gBusRomPA) >= 4)
        return gBusRom + (pa - gBusRomPA);
    return nullptr;
}

/* MACG3_SIM_DMA_LOG=1: log DBDMA accesses outside guest RAM/ROM (the board's DMA_ERR) */
static bool dma_log = false;
static unsigned long dma_bad = 0;

/* one access per request: ack for one clock, then idle a clock */
static void dma_serve(void)
{
    if (top->dma_ack) { top->dma_ack = 0; return; }
    if (!top->dma_req) return;
    uint32_t pa = top->dma_addr & ~3u;
    if (top->dma_we) {
        uint8_t *p = dma_ptr(pa, true);
        if (!p && dma_log)
            fprintf(stderr, "[sim] dma #%lu W pa=%08x data=%08x be=%x pc=%08x\n", ++dma_bad, pa,
                    (unsigned)top->dma_wdata, (unsigned)top->dma_be, ppc_cpu_get_pc(0));
        if (p) {
            uint32_t v = top->dma_wdata;
            for (int i = 0; i < 4; ++i)
                if (top->dma_be & (8 >> i)) p[i] = (uint8_t)(v >> (24 - 8 * i));
        }
    } else {
        uint8_t *p = dma_ptr(pa, false);
        if (!p && dma_log)
            fprintf(stderr, "[sim] dma #%lu R pa=%08x pc=%08x\n", ++dma_bad, pa, ppc_cpu_get_pc(0));
        top->dma_rdata = p ? ((uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3])
                           : 0xFFFFFFFFu;
    }
    top->dma_ack = 1;
}

/* ------------------------------------------------------------------ */
/* External PCI target: the Rage Pro model                              */
/* ------------------------------------------------------------------ */
static void pci_serve(void)
{
    static const int nb[4] = { 1, 2, 4, 4 };
    uint32_t d = 0xFFFFFFFFu;
    int sel = 0, irq = 0;
    /* bus clock 66.82 MHz nominal: ~15 ns per clock */
    int ack = ragepro_bus_clock(sim_time * 15u, top->pci_req, top->pci_cfg, top->pci_io, top->pci_we,
                                top->pci_addr, top->pci_wdata, nb[top->pci_size & 3], &d, &sel, &irq);
    top->pci_ack = ack ? 1 : 0;
    if (ack) {
        top->pci_rdata  = d;
        top->pci_devsel = sel ? 1 : 0;
    }
    top->pci_irq = irq ? 1 : 0;
}

/* ------------------------------------------------------------------ */
/* Sound capture                                                        */
/* ------------------------------------------------------------------ */
static FILE    *wav_f = nullptr;
static uint32_t wav_frames = 0, wav_rate = 0;
static uint64_t audio_frames = 0;
static uint32_t audio_last = 0;
static const uint32_t awacs_rates[8] = { 44100, 29400, 22050, 17640, 14700, 11025, 8820, 7350 };

static void put32(uint8_t *b, uint32_t v) { b[0] = v; b[1] = v >> 8; b[2] = v >> 16; b[3] = v >> 24; }
static void wav_header(void)
{
    uint8_t h[44] = { 'R','I','F','F', 0,0,0,0, 'W','A','V','E', 'f','m','t',' ',
                      16,0,0,0, 1,0, 2,0, 0,0,0,0, 0,0,0,0, 4,0, 16,0, 'd','a','t','a', 0,0,0,0 };
    put32(h + 4, 36 + wav_frames * 4);
    put32(h + 24, wav_rate);
    put32(h + 28, wav_rate * 4);
    put32(h + 40, wav_frames * 4);
    fseek(wav_f, 0, SEEK_SET);
    fwrite(h, 1, sizeof h, wav_f);
    fseek(wav_f, 0, SEEK_END);
}

static void audio_sample(void)
{
    if (!top->audio_stb) return;
    ++audio_frames;
    audio_last = (uint32_t)top->audio_l << 16 | top->audio_r;
    if (!wav_f) return;
    if (!wav_rate) { wav_rate = awacs_rates[top->audio_rate & 7]; wav_header(); }
    uint8_t s[4] = { (uint8_t)top->audio_l, (uint8_t)(top->audio_l >> 8),
                     (uint8_t)top->audio_r, (uint8_t)(top->audio_r >> 8) };
    fwrite(s, 1, 4, wav_f);
    ++wav_frames;
}


/* ------------------------------------------------------------------ */
/* Disk images: unit 0 = ATA disk on IDE0 (rtl/ata.v), unit 1 = SCSI     */
/* disk on MESH (rtl/scsi_disk.v); same block-device port protocol.     */
/* ------------------------------------------------------------------ */
struct DiskPort {                 /* the model's port signals for one unit */
    CData &present; IData &size; CData &req; CData &write; IData &lba; CData &cnt;
    CData &ack; SData &buf_addr; SData &buf_wdata; CData &buf_we; SData &buf_rdata;
};
struct Drive {
    const char *name;
    FILE    *f = nullptr;
    bool     wt = false;
    uint32_t nsect = 0;
    std::unordered_map<uint32_t, std::array<uint8_t, 512>> ovl;
    enum { IDLE, FILL, DRAIN, ACK } st = IDLE;
    uint8_t  buf[32 * 512];
    uint32_t lba = 0, words = 0, i = 0, issue = 0;
    uint64_t rd_req = 0, rd_sect = 0, wr_req = 0, wr_sect = 0;
};
static Drive drives[3];
static bool  disk_log = false;

static DiskPort port_of(int u)
{
    if (u == 2)
        return { top->cd_present, top->cd_size, top->cd_req, top->cd_write, top->cd_lba,
                 top->cd_cnt, top->cd_ack, top->cd_buf_addr, top->cd_buf_wdata,
                 top->cd_buf_we, top->cd_buf_rdata };
    if (u == 0)
        return { top->disk_present, top->disk_size, top->disk_req, top->disk_write, top->disk_lba,
                 top->disk_cnt, top->disk_ack, top->disk_buf_addr, top->disk_buf_wdata,
                 top->disk_buf_we, top->disk_buf_rdata };
    return { top->scsi_present, top->scsi_size, top->scsi_req, top->scsi_write, top->scsi_lba,
             top->scsi_cnt, top->scsi_ack, top->scsi_buf_addr, top->scsi_buf_wdata,
             top->scsi_buf_we, top->scsi_buf_rdata };
}

static long trace_at_disk = 0;      /* MACG3_SIM_TRACE_DISK: trace only from the nth disk request */
static long trace_held = 0;
static long disk_reqs = 0;
static void disk_note(const Drive &d, char rw, uint32_t lba, uint32_t n)
{
    if (++disk_reqs == trace_at_disk && trace_held) { tr_left = trace_held; trace_held = 0; }
    {   /* MACG3_SIM_RRDISK=<n>: dump the MACG3_SIM_REGRING ring at the nth disk request (debug) */
        static long rr_disk = -1;
        if (rr_disk < 0) { const char *e = getenv("MACG3_SIM_RRDISK"); rr_disk = e ? atol(e) : 0; }
        if (rr_disk && disk_reqs == rr_disk) rr_dump(0, (uint32_t)disk_reqs);
    }
    if (disk_log)
        fprintf(stderr, "[sim] %s %c lba %u count %u pc=%08x\n", d.name, rw, lba, n, ppc_cpu_get_pc(0));
    if (tr_f && tr_left > 0) {
        tr_flush();
        fprintf(tr_f, "## DISK %s %c lba=%u n=%u pc=%08x\n", d.name, rw, lba, n, ppc_cpu_get_pc(0));
        tr_left--;
    }
}

static void disk_read_sect(Drive &d, uint32_t lba, uint8_t *p)
{
    auto it = d.ovl.find(lba);
    if (it != d.ovl.end()) { memcpy(p, it->second.data(), 512); return; }
    memset(p, 0, 512);
    if (d.f && lba < d.nsect && fseek(d.f, (long)lba * 512, SEEK_SET) == 0)
        if (fread(p, 1, 512, d.f) != 512) { /* short read: rest stays 0 */ }
}

static void disk_write_sect(Drive &d, uint32_t lba, const uint8_t *p)
{
    if (lba >= d.nsect) return;
    if (d.wt && d.f && fseek(d.f, (long)lba * 512, SEEK_SET) == 0) {
        fwrite(p, 1, 512, d.f);
        fflush(d.f);
        return;
    }
    memcpy(d.ovl[lba].data(), p, 512);
}

/* called after every clock edge: one buffer word per clock per unit */
static void disk_serve_unit(int u)
{
    Drive &d = drives[u];
    if (!d.f && d.st == Drive::IDLE) return;
    DiskPort pt = port_of(u);
    pt.buf_we = 0;
    switch (d.st) {
    case Drive::IDLE:
        if (!pt.req) break;
        {
            d.lba = pt.lba;
            uint32_t n = pt.cnt ? pt.cnt : 1;
            if (n > 32) n = 32;
            d.words = n * 256;
            d.i = 0; d.issue = 0;
            if (pt.write) {
                ++d.wr_req; d.wr_sect += n;
                disk_note(d, 'W', d.lba, n);
                pt.buf_addr = 0;
                d.issue = 1;
                d.st = Drive::DRAIN;
            } else {
                ++d.rd_req; d.rd_sect += n;
                disk_note(d, 'R', d.lba, n);
                for (uint32_t k = 0; k < n; ++k) disk_read_sect(d, d.lba + k, d.buf + 512 * k);
                d.st = Drive::FILL;
            }
        }
        break;
    case Drive::FILL:
        pt.buf_addr  = d.i;
        pt.buf_wdata = (uint16_t)(d.buf[2 * d.i] << 8 | d.buf[2 * d.i + 1]);
        pt.buf_we    = 1;
        if (++d.i == d.words) d.st = Drive::ACK;
        break;
    case Drive::DRAIN:
        /* rdata = word at the address presented before the last edge */
        d.buf[2 * d.i]     = (uint8_t)(pt.buf_rdata >> 8);
        d.buf[2 * d.i + 1] = (uint8_t)pt.buf_rdata;
        ++d.i;
        if (d.issue < d.words) pt.buf_addr = d.issue++;
        if (d.i == d.words) {
            for (uint32_t k = 0; k < d.words / 256; ++k) disk_write_sect(d, d.lba + k, d.buf + 512 * k);
            d.st = Drive::ACK;
        }
        break;
    case Drive::ACK:
        if (!pt.ack) pt.ack = 1;
        else { pt.ack = 0; d.st = Drive::IDLE; }
        break;
    }
}

static void disk_serve(void) { disk_serve_unit(0); disk_serve_unit(1); disk_serve_unit(2); }

int sim_top_drive_open(int u, const char *path, int writable)
{
    if (u < 0 || u > 2) return -1;
    sim_top_drive_close(u);
    Drive &d = drives[u];
    d.name = u == 2 ? "cdrom" : u ? "scsi" : "ata";
    d.f = fopen(path, writable ? "r+b" : "rb");
    if (!d.f) return -1;
    fseek(d.f, 0, SEEK_END);
    long sz = ftell(d.f);
    d.nsect = sz > 0 ? (uint32_t)(sz / 512) : 0;
    d.wt = writable != 0;
    d.ovl.clear();
    DiskPort pt = port_of(u);
    pt.size    = d.nsect;
    pt.present = d.nsect ? 1 : 0;
    if (u == 1) {                     /* SCSI disk: MACG3_SIM_SCSI_RO=1 = write protected */
        const char *ro = getenv("MACG3_SIM_SCSI_RO");
        top->scsi_wp = ro && *ro && *ro != '0';
        if (top->scsi_wp) fprintf(stderr, "[sim] scsi disk: write protected\n");
    }
    fprintf(stderr, "[sim] %s disk: %s, %u sectors (%u MB)%s\n", d.name, path, d.nsect, d.nsect / 2048,
            d.wt ? ", write-through" : ", writes kept in memory");
    return d.nsect ? 0 : -1;
}

void sim_top_drive_close(int u)
{
    if (u < 0 || u > 2) return;
    Drive &d = drives[u];
    if (top) { DiskPort pt = port_of(u); pt.present = 0; pt.size = 0; }
    if (d.f) fclose(d.f);
    d.f = nullptr;
    d.nsect = 0;
    d.ovl.clear();
}

void sim_top_drive_stats(int u, uint64_t *rq, uint64_t *rs, uint64_t *wq, uint64_t *ws)
{
    const Drive &d = drives[u < 0 || u > 2 ? 0 : u];
    if (rq) *rq = d.rd_req;
    if (rs) *rs = d.rd_sect;
    if (wq) *wq = d.wr_req;
    if (ws) *ws = d.wr_sect;
}

int  sim_top_disk_open(const char *path, int writable) { return sim_top_drive_open(0, path, writable); }
void sim_top_disk_close(void) { sim_top_drive_close(0); }
void sim_top_disk_stats(uint64_t *rq, uint64_t *rs, uint64_t *wq, uint64_t *ws) { sim_top_drive_stats(0, rq, rs, wq, ws); }

static void adb_tty_open(void);
static void adb_tty_restore(void);

/* Tick the clock once */
static void tick(void)
{
    top->clk = 0;
    top->eval();
    top->clk = 1;
    top->eval();
    ++sim_time;
    dma_serve();
    disk_serve();
    pci_serve();
    audio_sample();
}

/* Release bus signals to idle */
static void bus_idle(void)
{
    top->cpu_we   = 0;
    top->cpu_re   = 0;
    top->cpu_addr = 0;
    top->cpu_wdata= 0;
    top->cpu_size = 2; /* word */
    top->bd_we    = 0;
    top->escc_rx_valid = 0;
    top->escc_tx_ready = 1;   /* console sink never full in the sim */
    top->adb_kbd_stb   = 0;
    top->adb_mouse_stb = 0;
}

/* ADB input: one event per call, delivered on the next clock */
void sim_top_adb_key(uint8_t code)
{
    if (!top) return;
    top->adb_kbd_code = code;
    top->adb_kbd_stb  = 1;
    tick();
    top->adb_kbd_stb  = 0;
}

void sim_top_adb_mouse(int dx, int dy, int button)
{
    if (!top) return;
    top->adb_mouse_dx  = (uint8_t)(dx < -128 ? -128 : dx > 127 ? 127 : dx);
    top->adb_mouse_dy  = (uint8_t)(dy < -128 ? -128 : dy > 127 ? 127 : dy);
    top->adb_mouse_btn = button ? 1 : 0;
    top->adb_mouse_stb = 1;
    tick();
    top->adb_mouse_stb = 0;
}

uint64_t sim_top_audio_frames(void) { return audio_frames; }
uint32_t sim_top_audio_last(void) { return audio_last; }

int sim_top_init(void)
{
    Verilated::commandArgs(0, (const char**)nullptr);
    top = new Vmacg3_top;
    ragepro_bus_init();
    fb_prefix = getenv("MACG3_SIM_FBDUMP");
    if (fb_prefix && !*fb_prefix) fb_prefix = nullptr;
    signal(SIGUSR1, on_usr1);

    /* Reset sequence */
    top->rst_n = 0;
    top->clk   = 0;
    bus_idle();
    for (int i = 0; i < 8; ++i)
        tick();
    top->rst_n = 1;
    tick();
    con_in = getenv("MACG3_SIM_CONSOLE_IN");
    signal(SIGINT, on_signal);
    signal(SIGTERM, on_signal);

    const char *tf = getenv("MACG3_SIM_TRACE");
    if (tf && *tf) {
        tr_f = fopen(tf, "w");
        const char *m = getenv("MACG3_SIM_TRACE_MAX");
        tr_left = m ? atol(m) : 500000;
        const char *pl = getenv("MACG3_SIM_PCLOG");
        pc_log = pl ? atoi(pl) : 0;
        const char *td = getenv("MACG3_SIM_TRACE_DISK");
        trace_at_disk = td ? atol(td) : 0;
        if (trace_at_disk > 0) { trace_held = tr_left; tr_left = 0; }
    }
    const char *wf = getenv("MACG3_SIM_WAV");
    if (wf && *wf) wav_f = fopen(wf, "w+b");

    const char *dml = getenv("MACG3_SIM_DMA_LOG");
    dma_log = dml && *dml && *dml != '0';
    const char *dl = getenv("MACG3_SIM_DISK_LOG");
    disk_log = dl && *dl && *dl != '0';
    const char *dw = getenv("MACG3_SIM_DISK_WRITE");
    const char *dfs[3] = { getenv("MACG3_SIM_DISK"), getenv("MACG3_SIM_SCSI"), getenv("MACG3_SIM_CDROM") };
    for (int u = 0; u < 3; ++u)
        if (dfs[u] && *dfs[u] && sim_top_drive_open(u, dfs[u], u < 2 && dw && *dw && *dw != '0') != 0)
            fprintf(stderr, "[sim] disk: cannot open %s\n", dfs[u]);
    const char *as = getenv("MACG3_SIM_ADB");
    if (as && *as && sim_top_adb_script(as) != 0)
        fprintf(stderr, "[sim] adb: cannot open %s\n", as);
    const char *at = getenv("MACG3_SIM_ADB_TTY");
    if (at && *at && *at != '0') adb_tty_open();
    return 0;
}

void sim_top_done(void)
{
    adb_tty_restore();
    for (int u = 0; u < 3; ++u) {
        const Drive &d = drives[u];
        if (d.rd_req || d.wr_req)
            fprintf(stderr, "[sim] %s disk: %llu reads (%llu sectors), %llu writes (%llu sectors)\n", d.name,
                    (unsigned long long)d.rd_req, (unsigned long long)d.rd_sect,
                    (unsigned long long)d.wr_req, (unsigned long long)d.wr_sect);
        sim_top_drive_close(u);
    }
    if (tr_f) { tr_flush(); fclose(tr_f); tr_f = nullptr; }
    if (wav_f) {
        if (!wav_rate) wav_rate = 22050;
        wav_header();
        fclose(wav_f);
        wav_f = nullptr;
        fprintf(stderr, "[sim] sound: %u frames at %u Hz\n", wav_frames, wav_rate);
    }
    fb_dump("exit", -1);
    ragepro_bus_done();
    if (top) {
        top->final();
        delete top;
        top = nullptr;
    }
}

/* ------------------------------------------------------------------ */
/* Console input (debug aid)                                            */
/*   MACG3_SIM_CONSOLE_IN=<text>  typed into ESCC ch A once the first   */
/*   Open Firmware prompt ("> ") has been printed; "\n" -> CR. One char */
/*   per CONSOLE_GAP polls once the receive buffer is empty.            */
/* ------------------------------------------------------------------ */
#define CONSOLE_GAP 2000
static bool        con_armed = false;
static int         con_gap = 0;
static char        tx_prev = 0;

static void console_feed(void)
{
    if (!con_in || !*con_in || !con_armed) return;
    if (con_gap > 0) { --con_gap; return; }
    if (!top->escc_rx_ready) return;
    char c = *con_in++;
    if (c == '\\' && *con_in == 'n') { c = '\r'; ++con_in; }
    else if (c == '\n') c = '\r';
    top->escc_rx_char  = (uint8_t)c;
    top->escc_rx_valid = 1;
    tick();
    top->escc_rx_valid = 0;
    top->escc_tx_ready = 1;   /* console sink never full in the sim */
    con_gap = CONSOLE_GAP;
}


/* ------------------------------------------------------------------ */
/* ADB input                                                            */
/*   MACG3_SIM_ADB=<file>   event script; "-" = stdin, read without      */
/*                          blocking, so events can be piped in live.    */
/*   MACG3_SIM_ADB_TTY=1    stdin as a raw terminal: each key pressed is */
/*                          typed into the ADB keyboard (ASCII map).     */
/* Script lines (one event each, '#' comments):                         */
/*   wait <ms>               guest time (66.82 MHz bus clocks)           */
/*   wait_console <text>     until the ESCC console printed <text>       */
/*   down <code> / up <code> ADB key code (hex 0x.. or decimal)          */
/*   tap <code>              down, 30 ms, up                            */
/*   type <text>             US layout, Shift added, 30 ms per edge;     */
/*                           \n = Return, \t = Tab, \e = Escape          */
/*   mouse <dx> <dy> [btn]   relative motion (+dy = down), button state  */
/*   button <0|1>                                                       */
/* ------------------------------------------------------------------ */
static const uint64_t BUS_HZ = 66820000ull;
static const uint64_t KEY_GAP = BUS_HZ * 30 / 1000;    /* 30 ms between key edges */
struct AdbEv { enum { WAIT, WAITCON, KEY, MOUSE } op; uint64_t n; int a, b, c; std::string text; };
static std::deque<AdbEv> adb_q;
static FILE       *adb_src = nullptr;     /* stdin script */
static std::string adb_line;
static bool        adb_tty = false;
static struct termios adb_tio_save;
static uint64_t    adb_due = 0;           /* sim_time the next event may run */
static bool        adb_wait_armed = false;
static std::string con_hist;              /* console output, for wait_console */
static size_t      con_mark = 0;
static int         mouse_btn = 0;

/* ASCII -> ADB key code (US); bit 8 = needs Shift; -1 = none */
static int adb_ascii(int ch)
{
    static const char *lo = "asdfhgzxcv\0bqweryt123465=97-80]ou[ip\0lj'k;\\,/nm.";
    static const char *hi = "ASDFHGZXCV\0BQWERYT!@#$^%+(&_*)}OU{IP\0LJ\"K:|<?NM>";
    if (ch == '\n' || ch == '\r') return 0x24;
    if (ch == '\t') return 0x30;
    if (ch == ' ')  return 0x31;
    if (ch == '`')  return 0x32;
    if (ch == '~')  return 0x132;
    if (ch == 0x7F || ch == '\b') return 0x33;
    if (ch == 0x1B) return 0x35;
    for (int i = 0; i < 0x30; ++i) {
        if (lo[i] && lo[i] == ch) return i;
        if (hi[i] && hi[i] == ch) return 0x100 | i;
    }
    return -1;
}

static void adb_push_key(int code, bool down) { AdbEv e{AdbEv::KEY, 0, code & 0x7F, down ? 1 : 0, 0, ""}; adb_q.push_back(e); }
static void adb_push_wait(uint64_t clocks) { AdbEv e{AdbEv::WAIT, clocks, 0, 0, 0, ""}; adb_q.push_back(e); }
static void adb_push_tap(int code)
{
    if (code < 0) return;
    if (code & 0x100) { adb_push_key(0x38, true); adb_push_wait(KEY_GAP); }
    adb_push_key(code, true);  adb_push_wait(KEY_GAP);
    adb_push_key(code, false); adb_push_wait(KEY_GAP);
    if (code & 0x100) { adb_push_key(0x38, false); adb_push_wait(KEY_GAP); }
}

static void adb_parse(const std::string &l)
{
    size_t p = l.find_first_not_of(" \t");
    if (p == std::string::npos || l[p] == '#') return;
    size_t q = l.find_first_of(" \t", p);
    std::string cmd = l.substr(p, q == std::string::npos ? std::string::npos : q - p);
    std::string arg = q == std::string::npos ? "" : l.substr(l.find_first_not_of(" \t", q) == std::string::npos ? l.size() : l.find_first_not_of(" \t", q));
    while (!arg.empty() && (arg.back() == '\r' || arg.back() == '\n')) arg.pop_back();
    long v1 = strtol(arg.c_str(), nullptr, 0);
    if (cmd == "wait") adb_push_wait((uint64_t)v1 * BUS_HZ / 1000);
    else if (cmd == "wait_console") { AdbEv e{AdbEv::WAITCON, 0, 0, 0, 0, arg}; adb_q.push_back(e); }
    else if (cmd == "down") { adb_push_key((int)v1, true);  adb_push_wait(KEY_GAP); }
    else if (cmd == "up")   { adb_push_key((int)v1, false); adb_push_wait(KEY_GAP); }
    else if (cmd == "tap")  adb_push_tap((int)v1 & 0x7F);
    else if (cmd == "type") {
        for (size_t i = 0; i < arg.size(); ++i) {
            int ch = (unsigned char)arg[i];
            if (ch == '\\' && i + 1 < arg.size()) {
                char n = arg[++i];
                ch = n == 'n' ? '\n' : n == 't' ? '\t' : n == 'e' ? 0x1B : n;
            }
            adb_push_tap(adb_ascii(ch));
        }
    } else if (cmd == "mouse" || cmd == "button") {
        int dx = 0, dy = 0, b = mouse_btn;
        if (cmd == "mouse") sscanf(arg.c_str(), "%d %d %d", &dx, &dy, &b);
        else b = (int)v1;
        mouse_btn = b;
        AdbEv e{AdbEv::MOUSE, 0, dx, dy, b, ""};
        adb_q.push_back(e);
        adb_push_wait(KEY_GAP);
    } else
        fprintf(stderr, "[sim] adb: unknown event '%s'\n", l.c_str());
}

int sim_top_adb_script(const char *path)
{
    if (!strcmp(path, "-")) {
        adb_src = stdin;
        fcntl(0, F_SETFL, fcntl(0, F_GETFL) | O_NONBLOCK);
        return 0;
    }
    FILE *f = fopen(path, "r");
    if (!f) return -1;
    char buf[1024];
    while (fgets(buf, sizeof buf, f)) adb_parse(buf);
    fclose(f);
    return 0;
}

int sim_top_adb_pending(void) { return (int)adb_q.size() + (adb_src ? 1 : 0); }

static void adb_tty_restore(void) { if (adb_tty) tcsetattr(0, TCSANOW, &adb_tio_save); adb_tty = false; }

static void adb_tty_open(void)
{
    if (!isatty(0) || tcgetattr(0, &adb_tio_save) != 0) {
        fprintf(stderr, "[sim] adb: MACG3_SIM_ADB_TTY needs a terminal on stdin\n");
        return;
    }
    struct termios t = adb_tio_save;
    t.c_lflag &= ~(ICANON | ECHO);             /* ISIG kept: ^C still stops the sim */
    t.c_cc[VMIN] = 0; t.c_cc[VTIME] = 0;
    tcsetattr(0, TCSANOW, &t);
    fcntl(0, F_SETFL, fcntl(0, F_GETFL) | O_NONBLOCK);
    adb_tty = true;
    atexit(adb_tty_restore);
    fprintf(stderr, "[sim] adb: typing goes to the ADB keyboard (^C stops)\n");
}

static void adb_poll(void)
{
    /* new input */
    if (adb_tty) {
        unsigned char c;
        while (read(0, &c, 1) == 1) adb_push_tap(adb_ascii(c == '\n' ? '\r' : c));
    } else if (adb_src) {
        int c;
        while ((c = fgetc(adb_src)) != EOF) {
            if (c == '\n') { adb_parse(adb_line); adb_line.clear(); }
            else adb_line += (char)c;
        }
        if (feof(adb_src)) { if (!adb_line.empty()) adb_parse(adb_line); adb_line.clear(); adb_src = nullptr; }
        else clearerr(adb_src);
    }
    /* due events */
    while (!adb_q.empty() && sim_time >= adb_due) {
        AdbEv &e = adb_q.front();
        if (e.op == AdbEv::WAIT) { adb_due = sim_time + e.n; adb_q.pop_front(); continue; }
        if (e.op == AdbEv::WAITCON) {
            if (!adb_wait_armed) { adb_wait_armed = true; con_mark = con_hist.size(); }
            size_t f = con_hist.find(e.text, con_mark > e.text.size() ? con_mark - e.text.size() : 0);
            if (f == std::string::npos || f + e.text.size() <= con_mark) break;
            adb_wait_armed = false;
            adb_q.pop_front();
            continue;
        }
        if (e.op == AdbEv::KEY) sim_top_adb_key((uint8_t)(e.a | (e.b ? 0 : 0x80)));
        else sim_top_adb_mouse(e.a, e.b, e.c);
        adb_q.pop_front();
    }
    if (con_hist.size() > 65536) {                /* keep the tail */
        size_t cut = con_hist.size() - 4096;
        con_hist.erase(0, cut);
        con_mark = con_mark > cut ? con_mark - cut : 0;
    }
}

/* Load one byte into the ESCC channel A receive buffer (test hook).
   Returns 0 if the buffer was full. */
int sim_top_escc_rx(uint8_t c)
{
    if (!top->escc_rx_ready) return 0;
    top->escc_rx_char  = c;
    top->escc_rx_valid = 1;
    tick();
    top->escc_rx_valid = 0;
    top->escc_tx_ready = 1;   /* console sink never full in the sim */
    return 1;
}

/* Drain ESCC TX: check tx_valid, write to stderr */
void sim_top_escc_drain(void)
{
    if (top->escc_tx_valid) {
        char c = (char)top->escc_tx_char;
        fputc(c, stderr);
        fflush(stderr);
        con_hist += c;
        if (tx_prev == '>' && c == ' ') {
            ++fb_prompts;
            fb_dump("prompt", fb_prompts);
            /* console script done and the prompt is back: stop cleanly */
            if (con_armed && con_in && !*con_in && getenv("MACG3_SIM_CONSOLE_EXIT"))
                stop_req = 1;
            con_armed = true;
        }
        tx_prev = c;
    }
}

/* Convert size (1/2/4) to cpu_size encoding (0/1/2) */
static int size_enc(int size)
{
    switch (size) {
    case 1: return 0;
    case 2: return 1;
    case 4: return 2;
    default: return 2;
    }
}

int sim_top_read(uint32_t pa, uint64_t *data, int size)
{
    if (!top) return BUS_FATAL;
    if (size == 8) {
        /* 64-bit access (lfd/stfd to MMIO, e.g. the ATI driver's
         * HOST_DATA and off-screen stores): two dword cycles, the word at
         * pa first and most significant, as the 60x bus beats */
        uint64_t hi, lo;
        int r = sim_top_read(pa, &hi, 4);
        if (r != BUS_OK) return r;
        r = sim_top_read(pa + 4, &lo, 4);
        *data = (hi & 0xFFFFFFFFu) << 32 | (lo & 0xFFFFFFFFu);
        return r;
    }

    top->cpu_addr = pa;
    top->cpu_wdata= 0;
    top->cpu_re   = 1;
    top->cpu_we   = 0;
    top->cpu_size = (uint8_t)size_enc(size);
    top->eval();

    /* Clock until ack */
    for (int i = 0, n = wait_clocks(pa); i < n; ++i) {
        tick();
        sim_top_escc_drain();
        if (top->cpu_ack) {
            *data = top->cpu_rdata;
            tr_access(top->cpu_err ? 'r' : 'R', size, pa, (uint32_t)*data);
            bus_idle();
            tick();  /* one idle clock */
            return BUS_OK;
        }
    }

    /* Timeout: master abort */
    *data = 0xFFFFFFFF;
    tr_access('r', size, pa, 0xFFFFFFFF);   /* lower case: no ack */
    bus_idle();
    tick();
    return BUS_OK;
}

int sim_top_write(uint32_t pa, uint64_t data, int size)
{
    if (!top) return BUS_FATAL;
    if (size == 8) {                    /* two dword cycles, see sim_top_read */
        int r = sim_top_write(pa, data >> 32, 4);
        return r != BUS_OK ? r : sim_top_write(pa + 4, data & 0xFFFFFFFFu, 4);
    }

    if (pa >= 0xFFF00000u && !getenv("MACG3_SIM_RRDISK")) rr_dump(pa, (uint32_t)data);
    top->cpu_addr = pa;
    top->cpu_wdata= (uint32_t)(data & 0xFFFFFFFF);
    top->cpu_we   = 1;
    top->cpu_re   = 0;
    top->cpu_size = (uint8_t)size_enc(size);
    top->eval();
    bool acked = false;

    for (int i = 0, n = wait_clocks(pa); i < n; ++i) {
        tick();
        sim_top_escc_drain();
        if (top->cpu_ack) { acked = !top->cpu_err; break; }
    }
    tr_access(acked ? 'W' : 'w', size, pa, (uint32_t)data);
    bus_idle();
    tick();
    return BUS_OK;
}


/* MACG3_SIM_REGRING=<n>: debug aid, keep the last n poll samples (every 64
   instructions: pc, r1, r23 = 68k A7, r24 = 68k PC, sim clock, IRQ line) and
   print them on the first CPU write at or above 0xfff00000 (a stray store
   into the ROM window, e.g. through a NULL 68k stack pointer). */
struct RegSample { uint64_t t; uint32_t pc, r1, a[8], r24, ca5; uint8_t irq; };
static std::vector<RegSample> rr_buf;
static size_t rr_pos = 0;
static bool rr_done = false;
static long post_left = -1;           /* MACG3_SIM_POSTLOG=<n>: polls logged after the stray write */
static uint64_t sim_time_now(void);
static uint32_t irq_now(void);
static void rr_sample(void)
{
    static int init = -1;
    if (init < 0) {
        const char *e = getenv("MACG3_SIM_REGRING");
        init = e && atoi(e) > 0;
        if (init) rr_buf.resize((size_t)atoi(e));
    }
    if (!init || rr_done) return;
    RegSample &s = rr_buf[rr_pos++ % rr_buf.size()];
    s.t = sim_time_now(); s.pc = ppc_cpu_get_pc(0); s.r1 = ppc_cpu_get_gpr(0, 1);
    for (int i = 0; i < 8; ++i) s.a[i] = ppc_cpu_get_gpr(0, 16 + i);
    s.r24 = ppc_cpu_get_gpr(0, 24); s.irq = (uint8_t)irq_now();
    s.ca5 = gMemory && gMemorySize > 0x908 ? (uint32_t)gMemory[0x904] << 24 | gMemory[0x905] << 16 | gMemory[0x906] << 8 | gMemory[0x907] : 0;
}
static void rr_dump(uint32_t pa, uint32_t data)
{
    if (post_left < 0 && pa) {
        const char *e = getenv("MACG3_SIM_POSTLOG");
        post_left = e ? atol(e) : 0;
        if (post_left) fprintf(stderr, "[sim] postlog: stray write %08x at t=%llu\n", pa, (unsigned long long)sim_time);
    }
    if (rr_buf.empty() || rr_done) return;
    rr_done = true;
    fprintf(stderr, "[sim] regring: write %08x <- %08x at pc=%08x r23=%08x r24=%08x; last %zu polls:\n", pa, data,
            ppc_cpu_get_pc(0), ppc_cpu_get_gpr(0, 23), ppc_cpu_get_gpr(0, 24), rr_pos < rr_buf.size() ? rr_pos : rr_buf.size());
    size_t n = rr_buf.size(), start = rr_pos < n ? 0 : rr_pos - n;
    for (size_t i = start; i < rr_pos; ++i) {
        const RegSample &s = rr_buf[i % n];
        fprintf(stderr, "[sim] rr t=%llu irq=%u pc=%08x r1=%08x r24=%08x CurA5=%08x r16-23=%08x %08x %08x %08x %08x %08x %08x %08x\n",
                (unsigned long long)s.t, s.irq, s.pc, s.r1, s.r24, s.ca5,
                s.a[0], s.a[1], s.a[2], s.a[3], s.a[4], s.a[5], s.a[6], s.a[7]);
    }
}

/* MACG3_SIM_WATCH=<pa>[,<pa>...]: debug aid, the 32-bit word at each guest
   physical address is compared on every poll (every 64 instructions); a
   change is printed on stderr with the PPC pc and r24 (the 68k PC in the
   Mac OS 68k emulator) and noted in the trace. */
static uint32_t watch_pa[8], watch_v[8];
static int      watch_n = -1;
static void watch_check(void)
{
    if (watch_n < 0) {
        watch_n = 0;
        const char *w = getenv("MACG3_SIM_WATCH");
        while (w && *w && watch_n < 8) {
            char *e;
            watch_pa[watch_n] = (uint32_t)strtoul(w, &e, 0) & ~3u;
            watch_v[watch_n] = 0xDEADBEEF;
            ++watch_n;
            w = (*e == ',') ? e + 1 : nullptr;
        }
    }
    for (int i = 0; i < watch_n; ++i) {
        uint32_t a = watch_pa[i];
        if (!gMemory || a + 4 > gMemorySize) continue;
        uint32_t v = (uint32_t)gMemory[a] << 24 | gMemory[a + 1] << 16 | gMemory[a + 2] << 8 | gMemory[a + 3];
        if (v == watch_v[i]) continue;
        fprintf(stderr, "[sim] watch %08x: %08x -> %08x pc=%08x r24=%08x\n", a, watch_v[i], v,
                ppc_cpu_get_pc(0), ppc_cpu_get_gpr(0, 24));
        if (tr_f && tr_left > 0) {
            tr_flush();
            fprintf(tr_f, "## WATCH %08x %08x pc=%08x r24=%08x\n", a, v, ppc_cpu_get_pc(0), ppc_cpu_get_gpr(0, 24));
            tr_left--;
        }
        watch_v[i] = v;
    }
}

uint32_t sim_top_poll_irq(uint32_t clocks)
{
    if (!top) return 0;
    pc_sample();
    rr_sample();
    pcwin_sample();
    if (post_left > 0) {
        --post_left;
        fprintf(stderr, "[sim] pl %08x %08x %08x %08x\n", ppc_cpu_get_pc(0), ppc_cpu_get_gpr(0, 24),
                ppc_cpu_get_gpr(0, 1), (unsigned)irq_state);
    }
    watch_check();
    bus_idle();
    /* MACG3_SIM_BUSCLK=tb: the bus clocks the CPU's MMIO accesses took since
       the last poll count against this poll's timebase-derived budget, so
       device time stays at 4 bus clocks per TB tick (debug) */
    static int busclk_tb = -1;
    static uint64_t poll_mark = 0, debt = 0;
    if (busclk_tb < 0) {
        const char *e = getenv("MACG3_SIM_BUSCLK");
        busclk_tb = e && !strcmp(e, "tb");
        if (busclk_tb) fprintf(stderr, "[sim] bus clocks of MMIO accesses count against the timebase\n");
        poll_mark = sim_time;
    }
    if (busclk_tb) {
        debt += sim_time - poll_mark;
        uint32_t pay = debt < clocks ? (uint32_t)debt : clocks;
        debt -= pay;
        clocks -= pay;
    }
    for (uint32_t i = 0; i < clocks; ++i) {
        tick();
        sim_top_escc_drain();
    }
    poll_mark = sim_time;
    console_feed();
    adb_poll();
    if (fb_req) { fb_req = 0; fb_dump("usr", ++fb_usr); }
    uint32_t n = top->irq_out ? 1u : 0u;
    if (n != irq_state) tr_note(n ? "IRQ on" : "IRQ off", n);
    irq_state = n;
    return irq_state;
}

/* NVRAM access: the NVRAM module is inside heathrow_top -> nvram.
   We access it by performing bus cycles (clean, works with any backend). */
int sim_top_nvram_load(const char *path)
{
    long tr_save = tr_left; tr_left = 0;   /* keep NVRAM image I/O out of the trace */
    FILE *f = fopen(path, "rb");
    if (!f) { tr_left = tr_save; return -1; }

    uint8_t buf[8192];
    size_t  n = fread(buf, 1, sizeof(buf), f);
    fclose(f);
    if (n != 8192) { tr_left = tr_save; return -1; }

    /* Write via bus: each NVRAM byte is at heathrow_bar+0x60000+idx*16
       (the top-level decoder passes offset to nvram module which divides
       by 16 to get the byte index).
       heathrow_bar default is 0xF3000000. */
    for (int i = 0; i < 8192; ++i) {
        uint32_t pa = 0xF3060000 + (uint32_t)(i * 16);
        uint64_t d = buf[i];
        sim_top_write(pa, d, 1);
    }
    tr_left = tr_save;
    return 0;
}

int sim_top_nvram_save(const char *path)
{
    long tr_save = tr_left; tr_left = 0;   /* keep NVRAM image I/O out of the trace */
    FILE *f = fopen(path, "wb");
    if (!f) { tr_left = tr_save; return -1; }

    uint8_t buf[8192];
    for (int i = 0; i < 8192; ++i) {
        uint32_t pa = 0xF3060000 + (uint32_t)(i * 16);
        uint64_t d  = 0;
        sim_top_read(pa, &d, 1);
        buf[i] = (uint8_t)(d & 0xFF);
    }
    fwrite(buf, 1, 8192, f);
    fclose(f);
    tr_left = tr_save;
    return 0;
}

/* PRAM + RTC image: 256 bytes PRAM, then the RTC (4 bytes, big-endian
   seconds since 1904). Goes through the Cuda backdoor port, the same
   path the HPS uses for battery-backed state on the board. */
int sim_top_pram_load(const char *path)
{
    FILE *f = fopen(path, "rb");
    if (!f) return -1;
    uint8_t buf[260];
    size_t n = fread(buf, 1, sizeof buf, f);
    fclose(f);
    if (n != sizeof buf) return -1;
    bus_idle();
    for (int i = 0; i < 260; ++i) {
        top->bd_addr  = (i < 256) ? i : (0x100 | (i - 256));
        top->bd_wdata = buf[i];
        top->bd_we    = 1;
        tick();
    }
    top->bd_we = 0;
    tick();
    return 0;
}

int sim_top_pram_save(const char *path)
{
    uint8_t buf[260];
    for (int i = 0; i < 260; ++i) {
        top->bd_addr = (i < 256) ? i : (0x100 | (i - 256));
        top->eval();
        buf[i] = top->bd_rdata;
    }
    FILE *f = fopen(path, "wb");
    if (!f) return -1;
    fwrite(buf, 1, sizeof buf, f);
    fclose(f);
    return 0;
}

int sim_top_stop_requested(void)
{
    return stop_req;
}
