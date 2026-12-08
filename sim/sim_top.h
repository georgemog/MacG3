/*
 * sim_top.h -- C++ API wrapping the Verilated macg3_top model.
 *
 * Called from bus_verilator.cc (the BusBackend "verilator") to perform
 * MMIO reads, writes and IRQ polling against the Verilated FPGA model.
 *
 * Threading: single-threaded.  The model is stepped synchronously from
 * within read/write/poll_irq; no background threads.
 *
 * Build: sim/Makefile runs verilator on rtl/macg3_top.v first, then
 * builds this file against the generated Vmacg3_top.h.
 */
#pragma once

#include <cstdint>

#ifdef __cplusplus
extern "C" {
#endif

/* Initialise the Verilated model.  Must be called once before any
   other sim_top_* function.  Returns 0 on success. */
int sim_top_init(void);

/* Tear down the model (called at exit). */
void sim_top_done(void);

/* Perform an MMIO read.  pa is the guest physical address, size is
   1/2/4 bytes.  Returns the value in PPC (big-endian) significance.
   On master-abort returns 0xFFFFFFFF. */
int sim_top_read(uint32_t pa, uint64_t *data, int size);

/* Perform an MMIO write.  data is in PPC significance. */
int sim_top_write(uint32_t pa, uint64_t data, int size);

/* Advance the model by `clocks` bus clocks (the caller converts guest
   time to bus clocks), then return the current IRQ state
   (0 = no interrupt, non-zero = INT asserted). */
uint32_t sim_top_poll_irq(uint32_t clocks);

/* Drain any bytes the ESCC channel A TX FIFO has buffered.  Called
   periodically by poll_irq and by the read/write paths.  Each byte
   is written to stderr (the sim console). */
void sim_top_escc_drain(void);

/* Load one byte into the ESCC channel A receive buffer (bench hook).
   Returns 0 if the buffer was full. */
int sim_top_escc_rx(uint8_t c);

/* Load a saved NVRAM image (8192 bytes) into the model.
   Returns 0 on success, -1 if the file is not found/wrong size. */
int sim_top_nvram_load(const char *path);

/* Save the current NVRAM contents to a file. */
int sim_top_nvram_save(const char *path);

/* Load / save the Cuda PRAM (256 bytes) + RTC (4 bytes, BE seconds
   since 1904) as one 260-byte image. Returns 0 on success, -1 if the
   file is missing or has the wrong size. */
int sim_top_pram_load(const char *path);
int sim_top_pram_save(const char *path);

/* Sound out: frames the AWACS has played so far, and the last frame
   (left << 16 | right). */
uint64_t sim_top_audio_frames(void);
/* DBDMA memory-master accesses outside guest RAM/ROM so far (the board's DMA_ERR) */
unsigned long sim_top_dma_bad(void);
uint32_t sim_top_audio_last(void);

/* ADB input. code: ADB key code, bit 7 set = key released. Mouse: relative
   counts (+dx right, +dy down, clamped to -128..127 per call) and the
   button state. */
void sim_top_adb_key(uint8_t code);
void sim_top_adb_mouse(int dx, int dy, int button);

/* BMac host window (rtl/bmac.v: frame slots + ring registers, the board's
   LW 0x20000-0x2FFFF). a = byte offset, 32-bit little-endian words. */
uint32_t sim_top_net_rd(uint16_t a);
void     sim_top_net_wr(uint16_t a, uint32_t v);

/* ATA disk on IDE0, backed by a raw image file (512-byte sectors, e.g. an
   Apple-partitioned HFS/HFS+ disk). writable = 0: guest writes go to an
   in-memory overlay (the file is never changed); 1: written through.
   sim_top_init opens MACG3_SIM_DISK (MACG3_SIM_DISK_WRITE=1 for write-
   through). Returns 0 on success, -1 if the file cannot be opened. */
int  sim_top_disk_open(const char *path, int writable);
void sim_top_disk_close(void);
/* requests served so far: read/write commands and sectors */
void sim_top_disk_stats(uint64_t *rd_req, uint64_t *rd_sect, uint64_t *wr_req, uint64_t *wr_sect);

/* Same per unit: 0 = ATA disk on IDE0, 1 = SCSI disk at ID 0 on MESH,
   2 = SCSI CD-ROM at ID 3 on MESH (sim_top_init opens MACG3_SIM_SCSI as
   unit 1 and MACG3_SIM_CDROM as unit 2, read only). */
int  sim_top_drive_open(int unit, const char *path, int writable);
void sim_top_drive_close(int unit);
void sim_top_drive_stats(int unit, uint64_t *rd_req, uint64_t *rd_sect, uint64_t *wr_req, uint64_t *wr_sect);
/* guest RAM bytes for the DIMM SPD the ROM reads over Cuda I2C (rtl/cuda_via.v); 0 = 128 MB */
void sim_top_set_ram_size(uint32_t bytes);
/* CD-ROM block unit (drive 2) on IDE1 as an ATAPI drive (1) or on MESH ID 3 (0, default) */
void sim_top_set_cd_atapi(int on);

/* ADB input script (see sim_top.cpp "ADB input"): a file of events, or
   "-" for stdin read without blocking (events can be piped in live).
   sim_top_init loads MACG3_SIM_ADB; MACG3_SIM_ADB_TTY=1 turns stdin into a
   raw terminal and types every key pressed into the ADB keyboard.
   Returns 0 on success. */
int sim_top_adb_script(const char *path);
/* events still queued (0 = script done) */
int sim_top_adb_pending(void);

/* Non-zero once the sim should end cleanly (SIGINT/SIGTERM, or the
   console script finished with MACG3_SIM_CONSOLE_EXIT set). The backend
   then saves NVRAM/PRAM and exits. */
int sim_top_stop_requested(void);

/* Cuda power control: bit0 POWER_DOWN, bit1 RESTART_SYSTEM received
   (sticky until a chipset reset). sim_top_poll_irq stops the run on
   either; sim_top_done then exits the process with SIM_EXIT_POWER_OFF
   (0, guest shut down) or SIM_EXIT_RESTART (3: the PearPC CPU cannot be
   reset in place, so the caller re-runs the sim to reboot). */
#define SIM_EXIT_POWER_OFF 0
#define SIM_EXIT_RESTART   3
int sim_top_power_state(void);
/* pulse the chipset reset (rst_n) and forget a power event */
void sim_top_chip_reset(void);

/* Bench hook: force the Rage Pro interrupt line (PIC source 22) high (1) or
   low (0); -1 (default) = the Rage Pro model drives it. */
void sim_top_force_pci_irq(int level);

#ifdef __cplusplus
} /* extern "C" */
#endif
