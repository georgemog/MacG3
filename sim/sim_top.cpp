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
 * poll_irq: advance model by POLL_CLOCKS bus clocks, check irq_out.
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

/* Required when not using SystemC */
double sc_time_stamp() { return 0; }

/* Bus_verilator.cc return codes */
#define BUS_OK    0
#define BUS_EXC   1
#define BUS_FATAL 2

/* Maximum clocks to wait for ack (should be <= 8 for combinatorial) */
#define MAX_WAIT_CLOCKS 32

/* Bus clocks to advance per poll_irq call.  Each call corresponds to
   ~64 CPU instructions; the Beige bus is 66.8 MHz, TB is 16.7 MHz.
   64 PPC instructions at 6.8 MIPS ≈ 9.4 µs ≈ 628 bus clocks.
   We use a smaller number to stay responsive: 64. */
#define POLL_CLOCKS 64

static Vmacg3_top *top = nullptr;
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
    return 0;
}

void sim_top_done(void)
{
    if (top) {
        top->final();
        delete top;
        top = nullptr;
    }
}

/* Drain ESCC TX: check tx_valid, write to stderr */
void sim_top_escc_drain(void)
{
    if (top->escc_tx_valid) {
        fputc(top->escc_tx_char, stderr);
        fflush(stderr);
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
            bus_idle();
            tick();  /* one idle clock */
            return BUS_OK;
        }
    }

    /* Timeout: master abort */
    *data = 0xFFFFFFFF;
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

    for (int i = 0; i < MAX_WAIT_CLOCKS; ++i) {
        tick();
        sim_top_escc_drain();
        if (top->cpu_ack) {
            bus_idle();
            tick();
            return BUS_OK;
        }
    }

    bus_idle();
    tick();
    return BUS_OK;
}

uint32_t sim_top_poll_irq(void)
{
    if (!top) return 0;
    bus_idle();
    for (int i = 0; i < POLL_CLOCKS; ++i) {
        tick();
        sim_top_escc_drain();
    }
    irq_state = top->irq_out ? 1u : 0u;
    return irq_state;
}

/* NVRAM access: the NVRAM module is inside heathrow_top -> nvram.
   We access it by performing bus cycles (clean, works with any backend). */
int sim_top_nvram_load(const char *path)
{
    FILE *f = fopen(path, "rb");
    if (!f) return -1;

    uint8_t buf[8192];
    size_t  n = fread(buf, 1, sizeof(buf), f);
    fclose(f);
    if (n != 8192) return -1;

    /* Write via bus: each NVRAM byte is at heathrow_bar+0x60000+idx*16
       (the top-level decoder passes offset to nvram module which divides
       by 16 to get the byte index).
       heathrow_bar default is 0xF3000000. */
    for (int i = 0; i < 8192; ++i) {
        uint32_t pa = 0xF3060000 + (uint32_t)(i * 16);
        uint64_t d = buf[i];
        sim_top_write(pa, d, 1);
    }
    return 0;
}

int sim_top_nvram_save(const char *path)
{
    FILE *f = fopen(path, "wb");
    if (!f) return -1;

    uint8_t buf[8192];
    for (int i = 0; i < 8192; ++i) {
        uint32_t pa = 0xF3060000 + (uint32_t)(i * 16);
        uint64_t d  = 0;
        sim_top_read(pa, &d, 1);
        buf[i] = (uint8_t)(d & 0xFF);
    }
    fwrite(buf, 1, 8192, f);
    fclose(f);
    return 0;
}
