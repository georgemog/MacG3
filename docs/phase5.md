# Phase 5a: ATI Rage Pro RTL (2026-11-21)

Branch `claude/ragepro-rtl-cdd585` (from `main` 8e7a7a0). The card is now RTL (`rtl/ragepro*.v`) checked against the
C++ model (`sim/ragepro/`, the golden reference) in Verilator. Scope 5a: register file + PCI config, display path,
2D engine. No 3D (5b). `RAGEPRO_PRESENT=0` stays the board default; nothing in `fpga/` changed.

## Files

| File | What |
|---|---|
| `rtl/ragepro.v` | Card top: PCI target on the `macg3_top` `pci_*` protocol, config space, decode of BAR0 (LE/BE apertures, register blocks 0/1), BAR1 I/O, BAR2; 512-dword register file in RAM + shadows; write FIFO + consumer (PLL, DAC, 2D triggers, host data); `FIFO_STAT`/`GUI_STAT`; `CRTC_INT_CNTL` VBLANK/VLINE interrupt; VRAM arbiter |
| `rtl/ragepro_crtc.v` | CRTC timing, scanout (frame parameters latched at VBLANK, burst fetcher, FIFO, byte unpacker for 8/15/16/24/32 bpp), palette/DAC (6/8-bit), hardware cursor, pixel stream |
| `rtl/ragepro_2d.v` | 2D engine: mach64 pixel data path (mono source 1 / 8x8 pattern / host; colour sources bkgd / frgd / host / blit / colour pattern), 16 mixes, write mask, scissors, start-corner directions, source pattern wrap and linear source; write-back dst word cache + src read cache (see § 2D engine for 9.2.2) |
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

After the 9.2.2 2D-engine rework (below): **4,228 ALMs (10 %)**, 5,388 registers, 16 M10K, 4 DSP; 15 ns met,
worst setup +4.339 ns (slow −40 °C), worst hold +0.054 ns (fast −40 °C), recovery/removal/pulse width met
(build box `~/Development/MacG3-ragepro-pat/rtl/fit`, ~4 min). +684 ALMs over the first version:
the C_UP unpack sequencer, the pattern and source-trajectory registers, the wider pixel mux.

First version, full compile on the build box (`rtl/fit/`, ~4 min), after the RAM fix in 72bce19:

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

## 2D engine for the Mac OS 9.2.2 ATI driver (2026-11-21)

9.2.2 boots to the Finder in the sim, but the desktop was striped and the menu bar missing. Every Rage Pro
register write of a full boot was logged (`MACG3_RAGEPRO_LOG=<file>`, model). The driver **never** writes
`PAT_REG0/1`, `PAT_CNTL` or `DP_SET_GUI_ENGINE` and never uses mono host data, so pattern fills were not the
gap. Against the 3D RAGE LT PRO Register Reference (RRG-G03300, ch. 5) the model was wrong in its basics:

- composite registers were stored but not unpacked (`DST_Y_X` Y low / X high, `SRC_Y_X`, `SRC_HEIGHT1_WIDTH1`,
  `SRC_Y_X_START`, `SRC_HEIGHT2_WIDTH2`, `SC_LEFT_RIGHT`, `SC_TOP_BOTTOM`, `GUI_TRAJ_CNTL`), and
  `DST_HEIGHT_WIDTH` is **height low, width high** (the model had it swapped; same for `DST_X_WIDTH`,
  `DST_WIDTH_HEIGHT`);
- `DP_SET_GUI_ENGINE2` (3,621 writes) sets up mix, sources, directions, pixel width, pitch and SRC = DST
  offset/pitch in one write — the model drew a rectangle on it; `DST_WIDTH` is a trigger (bit 31 = no draw);
- `DP_PIX_WIDTH` was ignored: the Finder runs at thousands of colours (`CRTC_GEN_CNTL` 0x03000300);
- the desktop is a **128×128 source-pattern tile blit** (`SRC_PATT_EN` + `SRC_PATT_ROT_EN`, spans
  `SRC_WIDTH1/HEIGHT1` then `SRC_WIDTH2/HEIGHT2` from `SRC_X/Y_START`) from off-screen VRAM;
- the menu bar is a 15 bpp **colour host blit** (648×20) with `HOST_BIG_ENDIAN_EN`;
- at the 15 bpp switch the driver writes `MEM_CNTL` = 0x04651a73: `UPPER_APER_ENDIAN` [27:26] = 1, 16 bpp
  byte swapping in the BE aperture (QuickDraw draws there). Neither side swapped.

`DP_SET_GUI_ENGINE2` layout (RRG field order and widths; checked against the driver's values, e.g. a5430877 =
copy, foreground colour, 8 bpp, pitch 640, src = dst): [3:0] bkgd mix, [7:4] frgd mix, [10:8] bkgd source,
[13:11] frgd source, [15:14] mono source, 16/17 DST_X/Y_DIR, 18 PAT_MONO_EN, 19 SRC_PATT_EN+ROT_EN,
22 write mask := ~0, [25:23] dst pixel width, 26 src width = dst, [30:27] pitch code (RRG table), 31 SRC_OFF_PITCH
:= DST_OFF_PITCH. Side effects (RRG table 5-13): DST_X/Y/WIDTH/HEIGHT, SRC_X/Y, CLR_CMP_CNTL := 0.
`DP_SET_GUI_ENGINE` (0xBF) is stored only: its field positions are not readable from the PDF and the driver
does not use it.

The engine (model `ragepro_2d.cc` documents it; RTL pixel for pixel) is now the mach64 pixel data path: mono
bit from 1 / 8×8 pattern (screen aligned, MSB first unless `DP_BYTE_PIX_ORDER`) / host bit stream (packed, or
byte-aligned rows with `HOST_BYTE_ALIGN`); colour from bkgd / frgd / host pixel / blit source / colour pattern
(8×1, 4×2); mix by the mono bit; write mask on every op; DST_X/Y = first pixel, `DST_CNTL` directions; source
unbounded, pattern-wrapped or linear. Pixel size from `DP_DST_PIX_WIDTH` (else the display's). The RTL writes
composite components into the register file one per clock (`C_UP`), so reads match. Not modelled: lines,
trapezoids, polygons, `DST_X/Y_TILE` side effects, colour compare, mono blit source, 4 bpp/mono
destinations; a negative source coordinate is unspecified (model and RTL differ).

Also found: `sim_top_read/write` passed only the low word of 64-bit MMIO accesses (`stfd`, which the driver
uses for `HOST_DATA` and off-screen stores): half of every host blit and every other dword of the desktop tile
were lost, and the RTL then sat in host-data wait (`GUI_STAT` busy) so the driver polled forever. Now two dword
cycles (the mister backend already split them).

**Result:** 9.2.2 in the sim (C++ model, SCSI, `bye`, Return on the Disk First Aid alert) reaches the Finder with
the menu bar (Apple, File, Edit, View, Window, Special, Help, clock, application menu) and the Mac OS 9 desktop
pattern, correct colours, icons and Control Strip: `docs/phase5a/finder-922.png` (frame at +10 min, 16,971 block
requests). With `MACG3_RAGEPRO_IMPL=both` (RTL + model in lock step) the same boot drew the desktop with identical
frames and VRAM; the only read differences were `GUI_STAT` busy while the RTL was still drawing (the model is
instant). That run then stopped on a guest `divw` by zero — PearPC's generic core enters its single-step debugger
there (`ppc_alu.cc:312`) where a 750 just leaves the result undefined; a CPU-side follow-up, timing-dependent
(not hit in the model run).

Checks: model unit test 70/70; `tb_ragepro` both seeds 0 mismatches with new vectors (pattern fills, tiles,
ENGINE2 set-ups like the driver's, `DST_WIDTH` triggers, composites, packed/aligned/BE host data, random
aperture swap); seeds 3–12 at 20k ops clean; mutations of the RTL (pattern bit order, tile rotation, host byte
alignment) are caught. `tb` 287/287.

## Board: the card in the MiSTer core (2026-11-22)

Branch `claude/ragepro-board-4f90be`. `RAGEPRO_PRESENT=1` in `fpga/rtl/macg3_fpga.v`.

### VRAM backing: DDR3 (decided)

6 MB of VRAM live in **DDR3 at PA `0x3C000000`**, reached through the MiSTer `DDRAM_*` port (HPS f2sdram, 64-bit
Avalon, clocked by `clk_sys`). Not the SDRAM add-on board (PLAN §9.3 closed). Why:

- it works on every DE10-Nano; the SDRAM board becomes optional;
- the HPS sees VRAM at the same physical address, so board VRAM dumps are one `memdump` of `/dev/mem` (see Bring-up), and a later
  direct ARM framebuffer path is possible;
- bandwidth: one f2sdram port at 66.67 MHz × 8 bytes = 533 MB/s per direction; DDR3-800 × 32 bit = 3.2 GB/s for
  the whole HPS. Needs: 640×480 @ the CRTC's 30 MHz pixel clock is 30 / 60 / 120 MB/s during the active line at
  8 / 16 / 32 bpp, about 0.3 of that on average. The A9s (g3cpu runs mostly from L1/L2), the ACP DMA (DBDMA, audio)
  and `ascal` (8 MB at `0x20000000`, its output read rate) share the controller; together far below its capacity;
- latency is the cost (tens of clocks per read, variable): scanout reads in 32-word bursts into the CRTC's 512-word
  FIFO, so one 640-pixel 16 bpp line (320 words) is 10 bursts.

Region choice: Linux owns `0x00000000–0x1FEFFFFF` (`mem=511M`; `memmap=513M$511M` reserves the rest),
`ascal` uses `0x20000000–0x217FFFFF`, the g3cpu firmware sits at `0x24000000`, g3mem (ROM copy, IRQ word, guest
RAM) `0x27000000–0x2FFFFFFF` (guest RAM up to 256 MB would end at `0x38000000`). `0x3C000000–0x3C5FFFFF` is free
in all of them. (The Menu core zeroes `0x24000000–0x3FFFFFFF`; it never runs together with this core.)

### VRAM controller (`rtl/ragepro_vram.v`) and `rtl/ragepro_sys.v`

The card keeps its one-transaction VRAM port; its arbiter already orders scanout > CPU aperture > 2D engine, so
the controller has one command port:

- write: one word with byte enables → one 64-bit Avalon write (burst 1, the word's lanes). Posted: acked when
  registered; the next command waits until Avalon has taken it. The Avalon port is in order, so later reads see it.
- read of 1–32 words → one Avalon burst of ⌈(addr[0] + len) / 2⌉ qwords; words go back one a clock through a
  32-qword FIFO; an odd start skips the first low half, an even end drops the last high half.
- scanout bursts: new card parameter `SCAN_BURST` (8 before; 32 on the board and in the sim build), `vr_len` /
  CRTC `m_len` 6 bits, FIFO room check `512 − (SCAN_BURST + 4)`.

`ragepro_sys` = card + controller; it is the Verilated top in the sim (`sim/Makefile`, `RP_BURST`, `VRAM_BASE=0`) and
the unit in `fpga/`. Its `dbg_idle`/`dbg_quiet` also wait for a write still held in the Avalon command register
(the card counts a write done at its ack; only a direct look at VRAM, as the bench does, can tell).

Sim memory model (`ragepro_rtl.cc`): serves the Avalon port from the VRAM array; a read burst's first qword
arrives `lat` clocks after the command (`-l`, `MACG3_RAGEPRO_VRAM_LAT`), the rest one a clock; `DDRAM_BUSY` is
asserted on a random `busy` percent of the clocks (`-b`, `MACG3_RAGEPRO_VRAM_BUSY`).

### Checks

| Check | Result |
|---|---|
| `make -C sim tb_ragepro` (seed 1 `-l 24 -b 25`, seed 2 `-l 5 -b 10`, 3,000 ops) | both PASS: 0 mismatches, VRAM 4,263 / 471 compares 0 differ, 18 frames identical |
| seeds 1/3 at `-l 1 -b 50`, `-l 40 -b 50`, `-l 4/8/24 -b 0` | all PASS |
| `tb_ragepro perf -l 30 -b 30`: scanout underflows at 640×480 | 8 bpp 0, 16 bpp 0 (idle and while the engine draws); **32 bpp underflows** (needs ~120 MB/s in the active line with one burst in flight) |
| `make tb` | 287/287 |
| Whole run `MACG3_RAGEPRO_IMPL=both`, ROM → OF → `bye` → "?" disk, 32-word bursts, `lat 24 busy 20` | 401,567 accesses, 129,168 reads (81,851 masked), **0 mismatches**, 100 VRAM compares 0 differ, frames identical |
| ROM → OF → `bye`, RTL card, 6 MB, `lat 24 busy 20` (x86 co-sim) | POST programs the card; grey desktop, flashing "?" disk and arrow after `bye` (`docs/phase5a/after-bye-ddr.png`); VRAM dump `*.vram` next to each frame dump |

Engine cost of the latency (`perf -l 30 -b 30`, clocks per pixel, 8 / 16 / 32 bpp): fill copy 11.6 / 16.2 / 41.7,
xor fill 39 / 59 / 101, blit 42 / 63 / 101 (vs 8–25 at latency 1). One read in flight per engine pixel; the
word-wide engine (left item 2) is the fix.

Sim harness fix found on the way: `sim_top.cpp` faked a master abort after 32 clocks without `cpu_ack`. A card
register read waits until the write FIFO has drained; behind a 32-word scanout burst that took longer, the sim
aborted, and the card's late ack then answered the *next* access (the lock-step run showed the RTL "one read
ahead" after `bye`; 8-word bursts and `main` were clean). PCI memory/I/O accesses now wait up to 4,194,304
clocks (`wait_clocks()`), as the board's H2F bridge does; other unmapped addresses keep 32.

### Integration (`fpga/`)

- `fpga/rtl/macg3_fpga.v`: `ragepro_sys` on the `macg3_top` `pci_*` port, reset with the chipset, monitor sense
  13" RGB (6 / 0x2B) as in the sim; `pci_irq` (VBLANK/VLINE) → `macg3_top` → Heathrow PIC source 22.
- `fpga/MacG3.sv`: `DDRAM_*` to the controller (`DDRAM_CLK = clk_sys`); video = the CRTC stream:
  `CLK_VIDEO = clk_sys`, `CE_PIXEL = pix_stb` (pixel clock `clk_sys × 9/20` ≈ 30 MHz; 640×480 with the totals
  the ROM programs, 864×525, = 66 Hz), R/G/B/DE/HS/VS held between strobes; `sys_top`'s `sync_fix` normalises the sync polarity
  for `ascal` and the analog output. The old status screen is gone.
- `fpga/rtl/macg3_h2f.v`: **PCI memory window.** The H2F window only carried guest PA ≥ `0xC4000000`; Open
  Firmware puts the Rage Pro BARs there (on the board BAR0 = `0x82000000`, 16 MB). Bridge offsets `0–0x03FFFFFF` (would
  be guest `0xC4000000–0xC7FFFFFF`, unused PCI memory) now carry guest `0x80000000–0x83FFFFFF`. Timeout 64 →
  4,194,303 clocks (~63 ms): register and framebuffer reads wait until the card's FIFO is empty and the engine idle
  (a full-screen fill at DDR latency takes ~50 ms).
- `sw/g3cpu/platform/baremetal/bus_bm.cc`: guest `0x80000000–0x83FFFFFF` → host `PA + 0x40000000` (H2F
  `0xC0000000+`). The Linux-process `mister` backend (`phase2/0025`) still reads PCI memory as all-ones: not changed.
- Pixel clock from the PLL registers: **not done** (left item 4). The card would need a divider from the PLL
  values to an NCO step, and modes above `clk_sys/2` (e.g. 1024×768@75, 78.75 MHz) cannot run with one pixel per
  clock enable; `ascal` rescales any rate, so the fixed 30 MHz is fine for HDMI.

### Fit (build box, full core, Quartus 17.0, 2026-11-22)

| | before the card (Phase 3) | with the card | with the card + video diagnostics |
|---|---|---|---|
| ALMs | 16,370 (39 %) | **20,007 (48 %)** | 20,175 (48 %) |
| M10K | 71 | **86** | 86 |
| DSP | 34 | 38 | 38 |
| Registers | — | 28,476 | — |

Timing (slow 1100 mV 100 °C model, multicorner off as in the qsf), card build: setup `clk_sys` **+0.950 ns**,
HDMI PLL +0.370, `h2f_user0_clk` +2.377, `spi_sck` +5.570; hold ≥ +0.226 ns (HDMI PLL), `clk_sys` +0.248, audio
PLL +0.268; recovery ≥ +3.350, removal ≥ +0.912, minimum pulse width ≥ +1.122 ns. Diagnostics build: worst setup
+0.446, hold +0.174 ns. Project `~/Development/MacG3-rpboard/fpga` (~20 min).

### Bring-up on MiSTer1 (2026-11-22/23)

`sw/g3cpu/tests/p5_screen.sh` (files in `/media/fat/macg3/p5`): CPU1 offline + `insmod p3b/g3mem.ko` if needed,
`load_core`, bare-metal interpreter firmware (`g3cpu_fw_rom_be8.bin` built from this branch's `bus_bm.cc`), wait
for `ok` on ttyS1, VRAM dump, `bye`, VRAM dump after `SECS`. VRAM dumps: `memdump 3C000000 600000 <file>`
(`sw/g3cpu/tools/memdump.c`, mmap of `/dev/mem`: `dd` from `/dev/mem` fails above lowmem).

- POST programs the card; OF `ok` after 10 s; `bye` accepted. Card BARs (read from config space through
  Grackle from Linux): BAR0 `0x82000000`, I/O BAR `0x400`, command 0x0006. CRTC after `bye`: 640×480 8 bpp,
  totals 864×525, offset 0x480, pitch 640, `CRTC_EN`; palette loaded; VBLANK interrupt enabled.
- **HDMI: grey desktop and flashing "?" disk, confirmed by the user 2026-11-23** (photo of the monitor, arrow
  cursor top left, rounded corners): ![board HDMI](phase5a/board-hdmi.webp)
- VRAM after `bye` (md5 `310209c3…`, the same in three runs) vs the RTL co-sim's dump (`MACG3_SIM_FBDUMP` →
  `*.vram`, latency 24, busy 20 %): 281 of the 307,200 visible bytes differ; 107 of them in the disk icon
  (x 288–351, y 224–255: the "?" blink phase), the rest at the screen corners and isolated pixels. Rendered board
  VRAM: `docs/phase5a/board-vram-bye.png`.
- **The black screen was the board, not the core.** Before the power cycle, MiSTer1 had run two days of core
  reloads and core #1 runs; its HDMI output was then wrong for every core (this one black with no OSD, the old
  MacG3 core showing stale flickering frames, even NeXT flickered), while VRAM, the CRTC registers and `ascal`'s
  input frames in DDR were all correct. Likely stale `ascal`/HDMI output or Main_MiSTer video set-up state. The
  same core showed the picture right after the user power-cycled the board.
- **Test step: power-cycle the board before judging video output** (a `load_core` is not enough), then check
  that the Menu core's picture is steady before loading MacG3.
- After a reboot `g3mem` is not loaded and CPU1 is online: the script now does both (MiSTer1 needs its
  5.15 `g3mem.ko`, `/media/fat/macg3/p3b/`; MiSTer2's 6.18 module is not interchangeable). Live card registers from Linux: `devmem 0xC27FFCxx`
  (H2F window, values byte-swapped); config space: write the byte-swapped CF8 word to `0xFAC00000`, read
  `0xFAE00000`.
- OSD option "Video" (`fpga/MacG3.sv`): Rage Pro / debug strip (per-frame flags: frame toggle, scanout
  underflow, a non-black pixel, CRTC IRQ, chipset activity) / colour bars on the card's timing. The bars and strip
  need the CRTC programmed (unprogrammed, the display window is 8×1 pixels).

## Left / next

1. ~~VRAM controller and `fpga/` integration~~ — done 2026-11-22/23, DDR3, Toolbox screen on HDMI (§ Board).
   Left there: Linux `mister` backend PCI window (`phase2/0025`); ~~32 bpp scanout bandwidth (two bursts in
   flight)~~ done 2026-11-24; the VBLANK interrupt stays pending on the board after `bye` (`CRTC_INT_CNTL` 0x17, IRQ LED on: the
   guest does not ack it; check the IRQ mirror → PIC source 22 path and the guest handler); the JIT ROM firmware
   with the card (only the interpreter firmware was run); 9.2.2 from a disk on the board once `hps-disks` lands.
2. ~~2D throughput (word-wide fill/blit, read bursts)~~ — word path + fast pixel path 2026-11-24 (§ "2D word path
   and direct registers" below); left: 24 bpp blits / dst-reading mixes.
3. Trace the OS's accelerated paths once 8.x/9.x boot past the extensions; replay with `tb_ragepro trace`; check the
   model's engine semantics against real mach64 behaviour there (e.g. `DP_MONO_SRC` vs the model's
   frgd=host/bkgd≠host mono rule, `SC_LEFT_RIGHT`/`SC_TOP_BOTTOM` packed writes, `DST_X/Y` update after an op).
4. Pixel clock from the PLL registers (now a fixed `clk*9/20`: VBLANK rate depends on the mode's totals).
5. ~~Cursor bit order to be confirmed on a screen with the arrow drawn by the OS.~~ Confirmed on the board (8.6 arrow
   in VRAM, 2026-12-03); vertical offset semantics fixed, § "Cursor at the top edge" below.

## 2D word path and direct registers (2026-11-24)

Board finding behind it (`docs/phase3.md` §7.1): at the 9.2.2 Finder a long slow 2D operation filled the card's
16-entry command FIFO, guest writes stalled past the H2F timeout, and (with the stale-ack bug since fixed in
`macg3_top`) the VBL interrupt got turned off. Two changes make the card behave more like a mach64 under load:

**Direct registers** (`rtl/ragepro.v`). Only draw-engine registers are queued now, as on the mach64. Block 0
dwords 0x00–0x3F (CRTC, cursor, GP_IO, CLOCK_CNTL, BUS/CONFIG/MEM_CNTL, DAC, GEN_TEST_CNTL, CONFIG_CHIP_ID/STAT0;
the range the I/O BAR shows) are read and written directly: the bus takes the register RAM port between two FIFO
entries (`dr_lock`: the consumer pops nothing while the bus holds it; the bus waits until the consumer is not
between a pop and its RAM write, at most a few clocks), reads or read-merge-writes the dword, and applies the side
effects (PLL, DAC index/palette/mask, shadows) through the same code as the consumer (`ap_*`). No wait for the
engine. Writes bypass the FIFO too, so a read after a write sees it, and no queued engine write can be overtaken
in a way the model would notice: the engine only reads two block-0 registers, when an operation starts
(CRTC_H_TOTAL_DISP for the default pitch, CRTC_GEN_CNTL for the default depth), and a write to those two waits
until the FIFO is empty and the engine idle. `CRTC_INT_CNTL` keeps its own path (`B_INTW`). Engine-register reads
and framebuffer accesses still wait for the engine (QuickDraw itself waits for idle before touching the
framebuffer; the sequential model needs it).

**Word path** (`rtl/ragepro_2d.v`, header comment). Fills and blits with 1/2/4-byte pixels, mono source 1, a
constant colour or a blit source (plain or tiled; not linear), no host data / pattern colour: each row is drawn
in whole VRAM words, in chunks of up to 16 words — one burst read of the 17 source words (funnel shift by the
source-destination byte offset), one of the destination words if the mix or write mask uses them, then the
writes back to back (`m_req` stays up, the next word goes out on the previous one's ack: 3 clocks a word).
Scissor and span edges become byte enables. A tiled source (`SRC_CNTL` patt/rotation, the 9.2.2 desktop picture)
splits the row into segments, one per source span, each with its own source offset. A segment whose clipped bytes
leave VRAM, or whose source overlaps the destination row against the x direction, hands the rest of the row to
the pixel path (from that segment's pixel, source x and span count); the pixel caches are written back and dropped
before the first word segment. The card arbiter passes the engine's burst length (`m_len`) to the VRAM port.

**Fast pixel path** (`rtl/ragepro_2d.v`). Everything the word path does not take (8×8 mono / colour patterns,
host data = text and icons, 24 bpp, pixel-path blit rows) used to cost ~7 states a pixel. Now a pixel that lies in
one word goes from `S_GETD` straight to the next pixel when its word is in the destination cache (with valid data
if the mix or write mask reads it) or the old value is not needed; a dirty word it replaces is written back in the
background (`wb_pend`; any state that starts another VRAM access waits for it). Two clocks a pixel.

**Two scanout reads in flight** (`rtl/ragepro_vram.v`, `rtl/ragepro.v` arbiter, `rtl/ragepro_crtc.v`). The VRAM
controller takes a second read while one is returning words (two descriptors, 64-qword FIFO). The card arbiter
splits the command phase (`vr_req` until `vr_ack`) from the data phase (a queue of two reads); only the CRTC may
put a second read behind its own first one, and every write and every bus or engine command waits until no read is
in flight. The CRTC issues its next burst on the command ack (`m_ack`) and counts the words still on the way in its
FIFO room check. So the DDR latency of the next scanout burst overlaps the current one.

A first version also took writes (and bus/engine reads) while reads were open: in the sim the engine got 2–9× more
of the port at 32 bpp, but on MiSTer1 9.2.2 then stalled near the Finder in 2 of 2 runs (grey desktop, empty menu
bar, ROM debugger polling the serial port; never in any sim run, 2 MB or 6 MB). Board bisect: overlap off → Finder;
scanout-only overlap → Finder (kept). The likely cause is the HPS f2sdram port queueing reads and writes
separately, so a read can pass an earlier posted write; the original design already assumed a read issued after a
write was taken sees it, and that window stays as small as it was.

Throughput, `tb_ragepro perf -l 24 -b 25` (clocks per pixel, 640×480, 8 / 16 / 24 / 32 bpp):

| Case | before (pixel FSM) | after |
|---|---|---|
| fill copy | 11.5 / 16.1 / — / 38.8 | **1.14 / 3.33** / 20.5 / 34.0 |
| fill xor (reads dst) | 33.9 / 44.4 / — / 92.2 | **2.23 / 6.50** / 173 / 59.2 |
| blit 600×400 | 37.5 / 51.7 / — / 92.3 | **2.33 / 6.59** / 109 / 60.1 |
| tiled blit 640×384 (64×64 tile) | as blit | **2.40 / 6.76** / 109 / 63.8 |
| 8×8 mono / colour pattern fill | ~11–12 / ~16 / — / ~40 | **2.56 / 3.9** / 20.5 / 39.9 |
| mono expand 640×16 (text) | 12.2 / 16.3 / — / 40.2 | **3.08 / 4.45** / 22.4 / 39.4 |
| scanout underflows while drawing (and idle) | 0 / 0 / — / **3.6 M** (600+ idle) | 0 / 0 / 0 / **0** |

8 bpp is 5–16× faster, 16 bpp 4–8×: a 1024×768 8 bpp blit drops from ~440 ms to ~28 ms at the sim's 66 MHz. At
32 bpp the scanout is now clean but takes most of the port at DDR latency, so the engine gains only ~1.5×. 24 bpp
(packed; Mac OS's "millions" is 32 bpp) stays slow: two of its four pixels straddle a word and take the old states.

Checks: `tb_ragepro` seeds 1–16 at `-l 1/7/24/40` and `-b 0–49` all PASS (2 MB build; a 6 MB build with 32-word
bursts, the board's configuration, PASSes seeds 1/2/3/5/8 at `-l 7/24` and has no underflow at any depth) (VRAM compared after every operation;
the random blits overlap their destination in both directions, instrumented runs showed every row class: word
rows with and without source, overlapping in the safe direction, overlap fallbacks, cache flushes). New in the
bench (`check_int_direct`, RTL only): during a run of fills, a CRTC register read, a cursor colour write + read
back and a DAC mask byte write + read complete with the engine still busy; a CRTC_GEN_CNTL write returns only once
the card is quiet. `make tb` 292/292, `tb_pcix` 13/13.

## Cursor at the top edge: white line under the pointer (2026-12-03, branch `claude/rp-cursor-line`)

User screenshot (MiSTer2, Mac OS 8.6 Finder, kit core `48501ecf`, fw t6 `885d553e`,
`/media/fat/screenshots/macG3/20261203_181640-screen.png`): a white line, 62 px wide, at x 0-61, y 60-61, with the
pointer in the top-left corner. It is there only while the pointer is within 1 px of the top edge, and it moves
with the pointer (user: "if you move the pointer into the top left corner then the line is created").

**Cause: `ragepro_crtc.v` applied `CUR_HORZ_VERT_OFF`'s vertical offset twice.** To clip the cursor at the top edge
the Mac OS ATI driver advances `CUR_OFFSET` by 2 (16 bytes = one 64-pixel 2 bpp row) per hidden row itself and puts
the same count in `CUR_HORZ_VERT_OFF[21:16]`, which on mach64 only shortens the cursor to 64 - n rows (Linux
`atyfb` does the same: `CUR_OFFSET = base + 2*yoff`, `VERT_OFF = 64 - h + yoff`). The CRTC also added n to the row
index, so it skipped n more rows and its last n rows came from past the 1 KB image. On 8.6 those bytes are zero
(code 0 = `CUR_CLR0` = white): n white rows at the bottom of the 64-row cursor box. The horizontal offset is not
pre-applied by the driver (`CUR_OFFSET` unchanged at the left edge) and was already right. The arrow itself was
also drawn one row too high in the clipped case. Both `tb_ragepro` and the model (`ragepro_fb.cc`) had the same rule,
so the lock-step bench could not see it.

Evidence (MiSTer2, kit core, `sw/g3cpu/tests/rpline/probe.sh`: pointer parked with `g3core adb mouse`, registers read
live with `devmem 0xC27FFC00+off` (byte-swapped), Main_MiSTer screenshot each time):

| Pointer (`Mouse`) | `CUR_OFFSET` | `CUR_HORZ_VERT_OFF` (y, x) | `CUR_HORZ_VERT_POSN` | Kit core | Fixed core |
|---|---|---|---|---|---|
| (25,25) | 0x08 (image at VRAM 0x40) | 0, 0 | (24,24) | clean | clean |
| (-1,-1) | 0x0C = 0x08 + 2 rows | 2, 2 | (0,0) | white rows 60-61, x 0-61 | — |
| (0,0) | 0x0A = 0x08 + 1 row | 1, 1 | (0,0) | white row 62, x 0-62 | clean |
| (21,0) | 0x0A | 1, 0 | (20,0) | white row 62, x 20-83 | clean |
| (0,21) | 0x08 | 0, 1 | (0,20) | clean | clean |

VRAM (read from the HPS at PA `0x3C000000`): the 64x64 cursor image at 0x40-0x43F holds the 8.6 arrow (the bit
order assumed above is right: 0 = `CUR_CLR0` white outline, 1 = `CUR_CLR1` black fill, 2 = transparent), and
0x440 onwards is zero; the frame buffer has no line in it. So it is scanout only, not guest VRAM, and not the JIT
(the guest writes the right registers; no firmware A/B needed).

**Fix** (`rtl/ragepro_crtc.v`, model the same): row index = line - `CUR_HORZ_VERT_POSN` y; `VERT_OFF` only limits the
height to 64 - n. `tb_ragepro` (seeds 1, 2) PASS. Core: box `~/Development/MacG3-rpcur` (`git archive` of this
branch's `fpga rtl` = main RTL + this change), Quartus 17.0: **28,080 ALMs (67 %)**, setup clk_sys **+1.016 ns**,
HDMI **+0.120 ns**, h2f_user0 +3.919 ns; hold >= +0.245 ns; rbf **`a122f61c`**. Board (MiSTer2, 8.6, kit fw
`885d553e`, `MGL=../rpline/macg3_rpcur_86.mgl`, files in `/media/fat/macg3/rpline/`): Finder 63 s, no line at any of
the 7 probe positions, arrow clipped correctly in the corner:
![before / after](phase5a/board-86-cursor-topleft-before-after.png)

Mac OS 9.2.2 (MiSTer1, same probe, kit core then the fixed core, kit fw): its ATI driver never uses the vertical
offset. At the top edge `CUR_OFFSET` stays 0x08 and `VERT_OFF` stays 0, with only `HORZ_OFF` at the left edge (x 1 at
(0,0), x 9 at (-1,-1)). So 9.2.2 shows no line on either core: Finder 161 s on the kit core, 156 s on the fixed one,
both clean at all 7 positions. OS X 10.1 was not probed (its driver is different again). Gotcha from this work: do
not copy a new version of a shell script over one that is still running, because `sh` reads it as it goes
(MiSTer2's `t1.sh` died at its tail; the guest had already shut down cleanly).

Re-check after merging main ca090e1 (2026-12-04): the box tree that built `a122f61c` is byte-identical to main's
`fpga rtl` apart from `ragepro_crtc.v` (the fix) and the qsf's Quartus version stamp, so the core already carries the
disk DDR block engine (seam v3.9, as kit core `48501ecf`); no rebuild. Both boards on the current kit (fw t6,
MMIDLE=20, DISK=ddr default), fixed core via the test MGLs in `rpline/`: MiSTer2 8.6 (`m86`) Finder 65 s, MiSTer1
9.2.2 (`m922`) Finder 155 s; both "data through DDR", AXI errors 0, clean Shut Down (Cuda POWER_DOWN). A white-run
scan of the probe shots (rows 22-110, x < 140, run >= 30 px of 255,255,255) finds the line in all three top-edge
shots of the old kit core (`a86`: rows 60-61 at (-1,-1), row 62 at (0,0) and (21,0)) and in none of the fixed-core
shots (`b86fix2`, `m86`, `m922`). Install script staged, not run: `sw/g3cpu/tests/rpline/rpcur_install.sh` (copied to
`/media/fat/macg3/rpline/` on both boards; md5 checks, backs up `48501ecf` and the kit MGLs to `backup/`, installs
as `main/MacG3_c833ec0.rbf` + `_Computer/MacG3.rbf`).

