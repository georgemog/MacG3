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
uint32_t sim_top_audio_last(void);

/* ADB input. code: ADB key code, bit 7 set = key released. Mouse: relative
   counts (+dx right, +dy down, clamped to -128..127 per call) and the
   button state. */
void sim_top_adb_key(uint8_t code);
void sim_top_adb_mouse(int dx, int dy, int button);

/* Non-zero once the sim should end cleanly (SIGINT/SIGTERM, or the
   console script finished with MACG3_SIM_CONSOLE_EXIT set). The backend
   then saves NVRAM/PRAM and exits. */
int sim_top_stop_requested(void);

#ifdef __cplusplus
} /* extern "C" */
#endif
