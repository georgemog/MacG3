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
 * PCI target: macg3_top's pci_* port (config cycles to dev 0x12, PCI
 * memory and I/O space) is served on every clock by the ATI Rage Pro
 * model (sim/ragepro, ragepro_bus.h; MACG3_RAGEPRO=0 removes the card).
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

/* Required when not using SystemC */
double sc_time_stamp() { return 0; }

/* Bus_verilator.cc return codes */
#define BUS_OK    0
#define BUS_EXC   1
#define BUS_FATAL 2

/* Maximum clocks to wait for ack (should be <= 8 for combinatorial) */
#define MAX_WAIT_CLOCKS 32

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

/* one access per request: ack for one clock, then idle a clock */
static void dma_serve(void)
{
    if (top->dma_ack) { top->dma_ack = 0; return; }
    if (!top->dma_req) return;
    uint32_t pa = top->dma_addr & ~3u;
    if (top->dma_we) {
        uint8_t *p = dma_ptr(pa, true);
        if (p) {
            uint32_t v = top->dma_wdata;
            for (int i = 0; i < 4; ++i)
                if (top->dma_be & (8 >> i)) p[i] = (uint8_t)(v >> (24 - 8 * i));
        }
    } else {
        uint8_t *p = dma_ptr(pa, false);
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
    if (top->pci_ack) { top->pci_ack = 0; return; }
    if (!top->pci_req) return;
    static const int nb[4] = { 1, 2, 4, 4 };
    int n = nb[top->pci_size & 3];
    uint32_t d = 0xFFFFFFFFu;
    int sel;
    /* bus clock 66.82 MHz nominal: ~15 ns per clock */
    ragepro_set_time_ns(sim_time * 15u);
    if (top->pci_cfg) {
        uint8_t off = (uint8_t)top->pci_addr;
        sel = top->pci_we ? ragepro_cfg_write(off, top->pci_wdata, n)
                          : ragepro_cfg_read(off, n, &d);
    } else {
        sel = top->pci_we ? ragepro_bus_write(top->pci_io, top->pci_addr, top->pci_wdata, n)
                          : ragepro_bus_read(top->pci_io, top->pci_addr, n, &d);
    }
    top->pci_rdata  = d;
    top->pci_devsel = sel ? 1 : 0;
    top->pci_ack    = 1;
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

/* Tick the clock once */
static void tick(void)
{
    top->clk = 0;
    top->eval();
    top->clk = 1;
    top->eval();
    ++sim_time;
    dma_serve();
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
    }
    const char *wf = getenv("MACG3_SIM_WAV");
    if (wf && *wf) wav_f = fopen(wf, "w+b");
    return 0;
}

void sim_top_done(void)
{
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
    con_gap = CONSOLE_GAP;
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
    return 1;
}

/* Drain ESCC TX: check tx_valid, write to stderr */
void sim_top_escc_drain(void)
{
    if (top->escc_tx_valid) {
        char c = (char)top->escc_tx_char;
        fputc(c, stderr);
        fflush(stderr);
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

    top->cpu_addr = pa;
    top->cpu_wdata= 0;
    top->cpu_re   = 1;
    top->cpu_we   = 0;
    top->cpu_size = (uint8_t)size_enc(size);
    top->eval();

    /* Clock until ack */
    for (int i = 0; i < MAX_WAIT_CLOCKS; ++i) {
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

    top->cpu_addr = pa;
    top->cpu_wdata= (uint32_t)(data & 0xFFFFFFFF);
    top->cpu_we   = 1;
    top->cpu_re   = 0;
    top->cpu_size = (uint8_t)size_enc(size);
    top->eval();
    bool acked = false;

    for (int i = 0; i < MAX_WAIT_CLOCKS; ++i) {
        tick();
        sim_top_escc_drain();
        if (top->cpu_ack) { acked = !top->cpu_err; break; }
    }
    tr_access(acked ? 'W' : 'w', size, pa, (uint32_t)data);
    bus_idle();
    tick();
    return BUS_OK;
}

uint32_t sim_top_poll_irq(uint32_t clocks)
{
    if (!top) return 0;
    pc_sample();
    bus_idle();
    for (uint32_t i = 0; i < clocks; ++i) {
        tick();
        sim_top_escc_drain();
    }
    console_feed();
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
