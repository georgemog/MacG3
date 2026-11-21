# Phase 5a: ATI Rage Pro RTL (2026-11-21)

Branch `claude/ragepro-rtl-cdd585` (from `main` 8e7a7a0). The card is now RTL (`rtl/ragepro*.v`) checked against the
C++ model (`sim/ragepro/`, the golden reference) in Verilator. Scope 5a: register file + PCI config, display path,
2D engine. No 3D (5b). `RAGEPRO_PRESENT=0` stays the board default; nothing in `fpga/` changed.

## Files

| File | What |
|---|---|
| `rtl/ragepro.v` | Card top: PCI target on the `macg3_top` `pci_*` protocol, config space, decode of BAR0 (LE/BE apertures, register blocks 0/1), BAR1 I/O, BAR2; 512-dword register file in RAM + shadows; write FIFO + consumer (PLL, DAC, 2D triggers, host data); `FIFO_STAT`/`GUI_STAT`; `CRTC_INT_CNTL` VBLANK/VLINE interrupt; VRAM arbiter |
| `rtl/ragepro_crtc.v` | CRTC timing, scanout (frame parameters latched at VBLANK, burst fetcher, FIFO, byte unpacker for 8/15/16/24/32 bpp), palette/DAC (6/8-bit), hardware cursor, pixel stream |
| `rtl/ragepro_2d.v` | 2D engine: fill (+ write mask), blit (4 directions), host mono/colour expand, 16 mixes, scissors; write-back dst word cache + src read cache |
| `rtl/ragepro_ram.v` | RAM with byte enables, FWFT FIFO |
| `rtl/fit/` | Standalone Quartus project (estimate only, registered ports on virtual pins) |
| `sim/ragepro/ragepro_rtl.{h,cc}` | `RageProRTL`: Verilated card + VRAM memory model (configurable ack latency) + frame capture |
| `sim/ragepro/ragepro_bus.cc` | `ragepro_bus_clock()`: per-clock service of the PCI port; `MACG3_RAGEPRO_IMPL=model|rtl|both` |
| `sim/tb/tb_ragepro.cpp` | Lock-step bench: synthetic ops, recorded traces, perf |

## Interfaces

- **PCI port**: unchanged `macg3_top` protocol (req held until a one-clock ack, devsel, data in PPC significance).
  The card ignores `req` for one clock after its ack, so it works with the master in the same clock domain.
- **Interrupt**: new `macg3_top` input `pci_irq` (gated by `RAGEPRO_PRESENT`) → Heathrow PIC group 1 source 22
  (`AAPL,interrupts 0x16` in the ROM's device tree for `/pci/ATY,mach64_3DUPro`). The ROM/OS driver enables it
  (`CRTC_INT_CNTL` bit 1) and acks bit 2. `fpga/rtl/macg3_fpga.v` does not connect it yet (Quartus ties an
  unconnected input to 0; with `RAGEPRO_PRESENT=0` it is gated off anyway).
- **VRAM port**: one transaction at a time; `vr_req`/`vr_we`/`vr_addr` (word)/`vr_wdata`/`vr_be`/`vr_len` (1–8 word
  read bursts) → `vr_ack`, then `vr_rvalid` words. Little-endian words. Meant for an SDRAM-board controller (not
  written yet); the sim serves it from a byte array with a configurable latency (`MACG3_RAGEPRO_VRAM_LAT`).
  Arbitration: scanout > CPU aperture > engine.
- **Scanout**: `pix_stb` (one pixel per pixel-clock enable, `clk*9/20` ≈ 30 MHz at 66.67 MHz) with RGB, `de`,
  `hs`, `vs`, `sof` — the input `ascal` needs; the sim captures it into a PPM.

## Ordering model (why register reads match the model exactly)

The model is synchronous: an engine operation is finished when the trigger write returns. The RTL queues every
register write in a 16-entry FIFO, applied in order by one consumer. Register reads (other than `FIFO_STAT`,
`GUI_STAT`) and framebuffer accesses wait until the FIFO is empty and the engine is not drawing, so the CPU never
sees an intermediate state. `GUI_STAT` bit 0 is set while anything is queued, drawing or a host-data op waits for
words; `[23:16]` = 128 − used entries (idle = `0x00800000`, the model's value). `FIFO_STAT` = one bit per used entry
from bit 15 down.

## Driver paths traced (ROM → OF → Mac OS 8.6 "Welcome")

`MACG3_RAGEPRO_TRACE` of the model runs (OF: 47,553 accesses; 8.6 to the Welcome screen: 354,552):

- Config: identity, BAR sizing, command; byte 0x40 written (device-specific bytes kept in RAM).
- POST/OF: I/O BAR only, byte accesses; monitor sense on `GP_IO` (~34k reads).
- Toolbox/OS: BE framebuffer writes by the CPU (268k word writes), CRTC/DAC/PLL programming, palette (2,061 DAC
  data writes), `CRTC_INT_CNTL` VBLANK enable/ack and polling of the VBLANK bit (24k byte reads), cursor registers
  (`CUR_CLR0` white, `CUR_CLR1` black, position 0x7FF/0x7FF = off screen; `GEN_CUR_EN` never set), unaligned word
  reads of registers (e.g. 4 bytes at 0x1F, lanes wrap within the dword, as the model), block-1 registers
  0x4C0–0x500/0x704 (plain storage).
- **No 2D engine operation up to the Welcome screen.** The accelerated QuickDraw paths load with the ATI extensions
  later in the boot, and 8.6 stops after the Welcome screen (NanoKernel crash, `docs/handover_boot_disk.md`), so the
  OS's 2D paths could not be traced yet. The engine implements the model's operation set and is checked on
  synthetic operations. When the OS gets further: trace again (`MACG3_RAGEPRO_TRACE`) and replay the trace with
  `tb_ragepro trace`.

## Model changes (found while matching the RTL to it)

1. Fill and blit/host-data destination reads used the *source* offset/pitch (wrong whenever they differ).
2. Host-data word counts: mono expand needs `h * ceil(w/32)` words (the model asked for `w*h*bpp/32`, 8× too many at
   8 bpp, so the op never finished); colour at 15/24 bpp likewise; the 1,024-word buffer could overflow.
3. Colour host data at 32 bpp: mask `(1u << 32) - 1` (undefined; 0 on x86) → now all ones.
4. `CRTC_H_DISP` mask 0x7F → 0xFF (widths above 1,024 wrapped).
5. A new operation drops a host-data op still waiting for words; zero-sized triggers do nothing; engine bpp latched
   at the trigger.
6. Added: hardware cursor and CRTC blanking in `dump_ppm`, VBLANK status (`CRTC_INT_CNTL` bit 2) and `poll_irq()`.
   In model mode the interrupt line is opt-in (`MACG3_RAGEPRO_IRQ=1`) so default model runs behave as before.
Unit tests `sim/ragepro` 30/30 unchanged.

Cursor encoding (model and RTL, assumption to confirm against an OS screen with the arrow visible): 64×64, 2 bpp,
pixel n of a row in bits [2n+1:2n] (LSB first), 0 = `CUR_CLR0`, 1 = `CUR_CLR1`, 2 = transparent, 3 = inverted;
`CUR_CLRn[31:8]` = R,G,B. The 8.6 trace programs white/black colours consistent with `[31:8]` = RGB.

## Lock-step results

`make -C sim tb_ragepro` (two seeds × 3,000 ops); `obj_dir/tb_ragepro [-v MB] [-l latency] synth|trace|perf`.
Compared: every read (config, register, framebuffer) and DEVSEL/master abort; VRAM byte for byte after every
2D operation; the RTL's scanned-out frame vs the model's `dump_ppm` at each mode, with cursor, and blanked.
Masked (time-dependent): `CRTC_VLINE_CRNT[26:16]`, `CRTC_INT_CNTL` bits 0/2/4; `GUI_STAT`/`FIFO_STAT` are read
when the RTL is idle (bit 0 masked while a host-data op is open).

| Check | Result |
|---|---|
| Synthetic, 30 seeds × 4,000 ops (5 pixel widths each, VRAM latency 1/4/7/10), 2 MB | all pass: ~150k accesses, ~2.5k reads, ~7k VRAM compares, 15–20 frames per seed, 0 differences |
| Synthetic, 3 seeds × 3,000 ops, 6 MB VRAM build | pass |
| Planted bug (mix 0xD) | caught (47 VRAM diffs) |
| Trace replay, ROM → OF | 47,553 accesses, 34,444 reads, 0 mismatches |
| Trace replay, ROM → 8.6 Welcome | 354,552 accesses, 61,383 reads, 0 mismatches; Welcome frame 640×480 identical |
| Whole run `MACG3_RAGEPRO_IMPL=both`, ROM → OF `ok` | 47,553 accesses, 34,444 reads, 0 mismatches, 14 VRAM compares; OF-prompt and exit frames identical |
| Whole run `both`, ROM → `bye` → 8.6 SCSI → "Welcome to Mac OS" | 340,963 accesses, 47,528 reads (10,163 masked), 0 mismatches, 87 VRAM compares 0 differ; OF, Welcome (SIGUSR1) and exit frames identical; 217 disk reads as with the model |
| `make tb` (block bench) | 263/263 |

In `both` the CPU gets the RTL's answers (including its VBLANK interrupts), the model shadows. The Welcome screen
from the RTL scanout: ![welcome](phase5a/welcome-rtl.png)

## Engine throughput (`tb_ragepro perf`, clocks per pixel at 66.67 MHz)

| | 8 bpp lat 1 | 16 bpp lat 1 | 32 bpp lat 1 | 8 bpp lat 8 | 32 bpp lat 8 |
|---|---|---|---|---|---|
| fill 640×480 copy | 8.1 | 8.9 | 15.5 | 9.7 | 24.7 |
| fill 640×480 xor | 10.7 | 13.2 | 17.6 | 17.0 | 49.6 |
| blit 600×400 | 12.7 | 17.2 | 25.3 | 17.8 | 49.7 |
| mono expand 640×16 | 8.6 | 9.4 | 16.6 | 10.0 | 25.2 |

Correct but slow: one pixel through a sequential FSM (full-screen 8 bpp fill ≈ 37 ms). A word-wide fill/blit path
(4 pixels per word at 8 bpp, burst reads) is the obvious next step; it does not change the interface or the checks.

## Fit (standalone, Quartus 17.0, 5CSEBA6U23I7, 6 MB VRAM, clk 15 ns)

Full compile on the build box (`rtl/fit/`, ~4 min), after the RAM fix in 72bce19:

| | |
|---|---|
| ALMs | **3,544 / 41,910 (8 %)** |
| Registers | 4,522 |
| Block memory | 48,336 bits, 16 M10K (register file, palettes ×2 copies ×3 lanes, config RAM, write FIFO, scanout FIFO) |
| DSP | 4 (engine row-address multiplies) |
| Timing, 15 ns (66.67 MHz clk_sys) | worst setup +4.340 ns (slow −40 °C), worst hold +0.072 ns (slow −40 °C); recovery/removal/pulse width met |

The first fit (10,956 ALMs, 19,151 registers) had the palettes and the config RAM in flops: `ragepro_ram_be`
wrote one wide array through a byte-enable loop, which Quartus 17 does not infer. One 8-bit RAM per lane fixed it.
The PLL table (64×8, asynchronous read for `CLOCK_CNTL`) stays in flops on purpose (~250 ALMs).
Estimate for the merged core: 16,115 + 3,544 ≈ 19.7k ALMs (47 %), plus an SDRAM controller for the VRAM port
(not written; typically < 1k ALMs) — inside the PLAN §6 budget of 7–10k for the card.

## Left / next

1. SDRAM-board controller for the VRAM port (6 MB of the 32 MB board), then `fpga/` integration (card next to
   `macg3_top`, `pci_irq`, pixel stream into `ascal`) — a later hardware step with the Phase 3 session.
2. 2D throughput (word-wide fill/blit, read bursts).
3. Trace the OS's accelerated paths once 8.x/9.x boot past the extensions; replay with `tb_ragepro trace`; check the
   model's engine semantics against real mach64 behaviour there (e.g. `DP_MONO_SRC` vs the model's
   frgd=host/bkgd≠host mono rule, `SC_LEFT_RIGHT`/`SC_TOP_BOTTOM` packed writes, `DST_X/Y` update after an op).
4. Pixel clock from the PLL registers (now a fixed `clk*9/20`: VBLANK rate depends on the mode's totals).
5. Cursor bit order to be confirmed on a screen with the arrow drawn by the OS.
