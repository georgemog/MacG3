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
 */

#include "sim_top.h"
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

/* Tick the clock once */
static void tick(void)
{
    top->clk = 0;
    top->eval();
    top->clk = 1;
    top->eval();
    ++sim_time;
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
}

int sim_top_init(void)
{
    Verilated::commandArgs(0, (const char**)nullptr);
    top = new Vmacg3_top;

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
    return 0;
}

void sim_top_done(void)
{
    if (tr_f) { tr_flush(); fclose(tr_f); tr_f = nullptr; }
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

/* Drain ESCC TX: check tx_valid, write to stderr */
void sim_top_escc_drain(void)
{
    if (top->escc_tx_valid) {
        char c = (char)top->escc_tx_char;
        fputc(c, stderr);
        fflush(stderr);
        if (tx_prev == '>' && c == ' ') {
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
            tr_access('R', size, pa, (uint32_t)*data);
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
        if (top->cpu_ack) { acked = true; break; }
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
