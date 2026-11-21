/*
 * MacG3 — ATI 3D Rage Pro software model
 * sim/ragepro/ragepro_bus.h
 *
 * C interface to one Rage Pro instance as a PCI target behind a big-endian
 * host bridge (Grackle). Used by the Verilator bench (sim/sim_top.cpp serves
 * macg3_top's pci_* port with it) and by the pearpc_legacy BusBackend
 * (patch phase5/0022). Data is in CPU (PPC) significance everywhere: for a
 * config access the byte at `off` is the most significant byte, exactly as
 * Grackle's CONFIG_DATA presents it; for memory/I/O the byte at `addr`.
 *
 * Environment (read by ragepro_bus_init):
 *   MACG3_RAGEPRO=0           no Rage Pro (config reads all ones)
 *   MACG3_RAGEPRO_VRAM_MB=n   2 (default, Beige stock), 4 or 6
 *   MACG3_RAGEPRO_MON=s:e     Apple monitor sense codes, hex (default 6:2b,
 *                             13" RGB 640x480); 7:3f = no monitor
 *   MACG3_RAGEPRO_FB=<file>   write a PPM of the displayed image at exit
 *   MACG3_RAGEPRO_TRACE=<f>   log every access the model claims
 *   MACG3_RAGEPRO_IMPL=model  (default) the C++ model serves the bus
 *                     =rtl    the RTL (rtl/ragepro*.v, Verilated) serves it
 *                     =both   the RTL serves it; the model gets the same
 *                             accesses and every read is compared (time-
 *                             dependent bits masked), VRAM too (summary at exit)
 *   MACG3_RAGEPRO_IRQ=1       model: drive the VBLANK interrupt (the RTL always does)
 *   MACG3_RAGEPRO_VRAM_LAT=n  RTL: VRAM ack latency in clocks (default 1)
 */
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

int  ragepro_bus_init(void);            /* 1: Rage Pro present */
void ragepro_bus_done(void);            /* writes MACG3_RAGEPRO_FB if set */
int  ragepro_bus_present(void);

/* config space of the card (device 0x12 on bus 0); return 1 = DEVSEL */
int  ragepro_cfg_read(uint8_t off, int size, uint32_t *data);
int  ragepro_cfg_write(uint8_t off, uint32_t data, int size);

/* memory (io = 0) or I/O (io = 1, port number) cycle; return 1 = claimed */
int  ragepro_bus_read(int io, uint32_t addr, int size, uint32_t *data);
int  ragepro_bus_write(int io, uint32_t addr, uint32_t data, int size);

/* guest time for the CRTC line counter / VBLANK */
void ragepro_set_time_ns(uint64_t ns);

/* One bus clock of the PCI target port (macg3_top pci_*): the master's
   signals after the clock edge in, the target's for the next edge out.
   Returns pci_ack. Used by sim_top.cpp for all implementations. */
int  ragepro_bus_clock(uint64_t time_ns, int req, int cfg, int io, int we, uint32_t addr,
                       uint32_t wdata, int size, uint32_t *rdata, int *devsel, int *irq);

/* PPM of the displayed image; 0 on success */
int  ragepro_dump_ppm(const char *path);

#ifdef __cplusplus
}
#endif
