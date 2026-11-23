# Handover: ATI Rage Pro on the MiSTer board (2026-11-23)

Branch `claude/ragepro-board-4f90be` (from `main` db82040), 6 commits, **not pushed, not merged**.
Full write-up: `docs/phase5.md` § "Board: the card in the MiSTer core". Session log: `.agents/progress.md`.

## Result

- MiSTer1 (`root@mister`, 192.168.1.31) runs the MacG3 core with the Rage Pro RTL: ROM → POST programs the card →
  OF `ok` → `bye` → **grey desktop, flashing "?" disk and arrow cursor on HDMI** (user-confirmed, photo
  `docs/phase5a/board-hdmi.webp`).
- Board VRAM after `bye` is reproducible (md5 `310209c3…`) and matches the RTL co-sim except the "?" blink phase
  and a few corner pixels (281 / 307,200 bytes).
- Sim: `make tb` 287/287; `make -C sim tb_ragepro` both seeds PASS (DDR latency/busy model); whole lock-step run
  ROM → `bye` (`MACG3_RAGEPRO_IMPL=both`, latency 24, busy 20 %) 401,567 accesses, 0 mismatches.
- Fit (Quartus 17.0, full core): **20,007 ALMs (48 %)**, 86 M10K, 38 DSP, timing met on every clock (`clk_sys`
  setup +0.950 ns, worst hold +0.226 ns). The build on the board (with OSD video diagnostics): 20,175 ALMs,
  setup +0.446, hold +0.174.

## What changed (by commit)

| Commit | Content |
|---|---|
| `afce7e5` | `rtl/ragepro_vram.v` (VRAM on the MiSTer `DDRAM_*` f2sdram port, 64-bit Avalon, posted writes, read bursts); `rtl/ragepro_sys.v` (card + controller: Verilated top and fpga unit); card `SCAN_BURST` parameter (32 on the board); sim Avalon model with latency/busy (`tb_ragepro -l/-b`, `MACG3_RAGEPRO_VRAM_LAT/BUSY`); `fpga/`: `RAGEPRO_PRESENT=1`, `pci_*` + `pci_irq` wired, CRTC pixels on `CLK_VIDEO=clk_sys`/`CE_PIXEL` |
| `9742801` | `fpga/rtl/macg3_h2f.v`: H2F offsets < 64 MB carry guest PCI memory `0x80000000–0x83FFFFFF` (card BARs), timeout 64 → ~63 ms; `bus_bm.cc` routes that range; `p5_screen.sh`, `memdump.c`; OSD "Video" option (debug strip / colour bars); sim writes raw `*.vram` next to frame dumps; PLAN §9.3 closed (DDR3) |
| `4ab4294` | docs: fit, bring-up |
| `fc11e58` | `sim/sim_top.cpp`: PCI accesses wait up to 4,194,304 clocks (was 32 → fake master abort, late card ack answered the next access); HDMI photo |
| `848b63d` | docs: power-cycle the board before judging video |
| (this) | docs tidy, this handover |

## Decisions

- **VRAM = DDR3 at PA `0x3C000000`** (user, 2026-11-22), not the SDRAM board. Reasons and memory map:
  `docs/phase5.md` "VRAM backing".
- Pixel clock stays fixed `clk_sys × 9/20` (≈30 MHz; the ROM's 640×480 runs at 66 Hz); `ascal` rescales.

## How to run it on the board

1. Power-cycle MiSTer1 first if it has had many core loads (stale HDMI state gave a black screen with no OSD for
   every core, NeXT included). Check the Menu picture is steady.
2. Files are in `/media/fat/macg3/p5` (core `MacG3.rbf` = diagnostics build, md5 `c14c849e…`; firmware
   `g3cpu_fw_rom_be8.bin` from this branch; `memdump`; `p5_screen.sh`).
3. `cd /media/fat/macg3/p5 && KEEP=1 SECS=60 flock /media/fat/macg3/board.lock sh p5_screen.sh`
   (offlines CPU1, loads `../p3b/g3mem.ko` (5.15 build, MiSTer1 only), loads the core, boots, sends `bye`, dumps
   VRAM to `vram_ok.bin` / `vram_bye.bin`). Stop: `./g3core stop`.
4. Live card state from Linux: registers `devmem 0xC27FFC00+off` (byte-swapped values); config space: write the
   byte-swapped CF8 word to `0xFAC00000`, read `0xFAE00000`.

State left: MiSTer1 has the MacG3 core loaded, g3cpu stopped, CTRL = 0. Build box project
`~/Development/MacG3-rpboard` (fit scripts `fit.sh`, `fitq.sh`; `fitq.sh` waits for any other `quartus_sh`).

## Open (next steps, in order of value)

1. VBLANK interrupt stays pending on the board after `bye` (`CRTC_INT_CNTL` reads 0x17, IRQ LED lit): the guest
   never acks it. Check the IRQ mirror → Heathrow PIC source 22 path and whether the Toolbox handler runs.
2. Linux-process `mister` backend: add the same PCI window (`phase2/0025` `bus_mister.cc` still reads PCI memory
   as all-ones).
3. JIT ROM firmware with the card (only the interpreter firmware was run; another session reports the JIT ROM
   firmware gives no OF output on MiSTer2).
4. 32 bpp at 640×480 underflows at DDR latency (one 32-word burst in flight): allow two bursts or prefetch.
5. 2D engine is 2–4× slower per pixel at DDR latency: word-wide fill/blit (`docs/phase5.md` left item 2).
6. Pixel clock from the PLL registers (left item 4).

## Merge notes

- `hps-disks` (`claude/hps-disks-2d43b5`) also edits `fpga/rtl/macg3_fpga.v` (ports after `led_act`, a disk-wire
  block before the macg3_top comment, disk/adb lines in the instance, seam ports, new blocks after the seam) and
  `rtl/ata.v`, `rtl/scsi_disk.v`, `sim/tb/tb_blocks.cpp`. This branch's `macg3_fpga.v` hunks are separate (ports
  after `reset`, the instance parameter + comment, the `pci_*` line, the `ragepro_sys` block). Expect a clean or
  near-clean merge; refit after merging both (they each fit at ~20k ALMs; together roughly 24k).
- `sim/sim_top.cpp` `wait_clocks()` affects every PCI access in the sim; `tb` 287/287 still passes.
- Never commit `sw/ROM/` or `sw/disks/`.
