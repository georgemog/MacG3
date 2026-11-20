/*
 * MacG3 — ATI 3D Rage Pro software model
 * sim/ragepro/ragepro_bus.cc — C interface, see ragepro_bus.h
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License version 2 as
 * published by the Free Software Foundation.
 */
#include "ragepro_bus.h"
#include "ragepro.h"
#include <cstdio>
#include <cstdlib>

static RagePro *rp = nullptr;
static FILE    *trace = nullptr;

int ragepro_bus_init(void)
{
    if (rp) return 1;
    const char *e = getenv("MACG3_RAGEPRO");
    if (e && *e == '0') return 0;
    unsigned mb = 2;
    if ((e = getenv("MACG3_RAGEPRO_VRAM_MB")) && atoi(e) > 0) mb = (unsigned)atoi(e);
    if (mb != 2 && mb != 4 && mb != 6) mb = 2;
    rp = new RagePro;
    if (!rp->init(nullptr, mb << 20)) { delete rp; rp = nullptr; return 0; }
    unsigned s = 6, x = 0x2B;
    if ((e = getenv("MACG3_RAGEPRO_MON")) && sscanf(e, "%x:%x", &s, &x) == 2)
        rp->set_monitor((uint8_t)s, (uint8_t)x);
    else
        rp->set_monitor(6, 0x2B);
    if ((e = getenv("MACG3_RAGEPRO_TRACE")) && *e) trace = fopen(e, "w");
    return 1;
}

void ragepro_bus_done(void)
{
    if (!rp) return;
    const char *f = getenv("MACG3_RAGEPRO_FB");
    if (f && *f) {
        if (rp->dump_ppm(f))
            fprintf(stderr, "[ragepro] framebuffer %ux%u %u bpp -> %s\n",
                    rp->disp_width(), rp->disp_height(), rp->disp_bpp(), f);
    }
    if (trace) { fclose(trace); trace = nullptr; }
    delete rp;
    rp = nullptr;
}

int ragepro_bus_present(void) { return rp != nullptr; }

/* config: the byte at `off` is the most significant (Grackle format),
   the model stores PCI (little-endian) order */
int ragepro_cfg_read(uint8_t off, int size, uint32_t *data)
{
    if (!rp) { *data = 0xFFFFFFFFu; return 0; }
    uint32_t le = rp->pci_read(off, size), v = 0;
    for (int i = 0; i < size; ++i) v = (v << 8) | ((le >> (8 * i)) & 0xFF);
    *data = v;
    if (trace) fprintf(trace, "C%c%d %02x %08x\n", 'R', size, off, v);
    return 1;
}

int ragepro_cfg_write(uint8_t off, uint32_t data, int size)
{
    if (!rp) return 0;
    uint32_t le = 0;
    for (int i = 0; i < size; ++i) le |= ((data >> (8 * (size - 1 - i))) & 0xFF) << (8 * i);
    rp->pci_write(off, le, size);
    if (trace) fprintf(trace, "C%c%d %02x %08x\n", 'W', size, off, data);
    return 1;
}

int ragepro_bus_read(int io, uint32_t addr, int size, uint32_t *data)
{
    if (!rp || !rp->bus_read(io != 0, addr, size, *data)) return 0;
    if (trace) fprintf(trace, "%cR%d %08x %08x\n", io ? 'I' : 'M', size, addr, *data);
    return 1;
}

int ragepro_bus_write(int io, uint32_t addr, uint32_t data, int size)
{
    if (!rp || !rp->bus_write(io != 0, addr, data, size)) return 0;
    if (trace) fprintf(trace, "%cW%d %08x %08x\n", io ? 'I' : 'M', size, addr, data);
    return 1;
}

void ragepro_set_time_ns(uint64_t ns) { if (rp) rp->set_time_ns(ns); }

int ragepro_dump_ppm(const char *path)
{
    return (rp && rp->dump_ppm(path)) ? 0 : -1;
}
