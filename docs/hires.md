# Higher screen resolutions (up to 1280×1024), 2026-12-06

Branch `claude/hires-8cfd4f` (from `main` ab9b097). Goal: Mac OS 9.2.2, 8.6 and OS X 10.1 offer and show 800×600,
1024×768, 1152×870 and 1280×1024 on the Rage Pro, over HDMI (`ascal`), without changing the kit's default
behaviour (640×480 on the 13" RGB sense code).

## 1. Where the mode list comes from

The Beige G3 has no expansion ROM on the card; the ROM's built-in ATI `ndrv` (`ATY,mach64_3DUPro`) drives it in
Mac OS 8.6/9.x, and OS X 10.1 runs the same `ndrv` through `IONDRVFramebuffer` (no native ATI kext for the Beige's
on-board Rage Pro). Both build the mode list from the **Apple monitor sense** on the card's `GP_IO` pins:

- sense lines 0/1/2 = `GP_IO` bits 8/12/13 (data), 24/28/29 (output enable); undriven lines read high;
- the **standard code** (3 bits) is the lines with nothing driven; the **extended code** (6 bits) is read by
  driving one line low at a time (line 2 low → ext[5:4] on lines 1,0; line 1 low → ext[3:2] on lines 2,0;
  line 0 low → ext[1:0] on lines 2,1). `rtl/ragepro.v gpio_pins()` and the C++ model already implement this;
  only the hard-wired `sense_std(3'd6), sense_ext(6'h2B)` in `fpga/rtl/macg3_fpga.v` pins it to 13" RGB.
- **DDC**: Apple's DDC2B on these drivers bit-bangs I²C on the same sense lines (line 1 = SCL, line 2 = SDA, the
  monitor answers only when the code reads 7/0x3F-style "extended"). An EDID ROM would let us publish any mode
  list, but costs an I²C slave + EDID ROM in the card and is only needed if no Apple sense code covers a wanted
  mode. **Not in v1**; noted as an option (§7).

Sense codes and their mode lists (Apple Display Manager `kESC*` codes; mode lists as DingusPPC's
`devices/video/displayid.cpp` table, read as a reference only, GPL-3; **to be confirmed on the board**, §6):

| OSD "Monitor" | std / ext | Apple name | Modes the drivers should offer |
|---|---|---|---|
| **13" RGB (default)** | 6 / 0x2B | `kESCSixStandard` | 640×480 @ 67 (30.24 MHz) — today's behaviour |
| Multiple Scan 17 | 6 / 0x0B | `kESCSixMSB2` | 640×480 @ 67, 832×624 @ 75, 1024×768 @ 75 |
| Multiple Scan 20/21 | 6 / 0x23 | `kESCSixMSB3` | 832×624 @ 75, 1024×768 @ 75, 1152×870 @ 75 recommended (board, OS X 10.1); the rest up to 1280×1024 selectable as non-recommended (§6) |
| VGA / SVGA | 7 / 0x17 | `kESCSevenVGA` | 640×480 @ 60, 800×600 @ 60/72/75, 1024×768 @ 60/70/75, 1280×960 @ 75, 1280×1024 @ 75 |

No single code lists all four target modes: 800×600 is VGA-only, 1152×870 multiscan-only. Hence an OSD choice
(two status bits) rather than one new fixed code. The sense lines are sampled live, so a change takes effect at
the next probe (reset / restart); the OSD line says so.

## 2. Pixel clock

Today: `pix_ce` from a fixed `clk_sys × 9/20` accumulator (30.0 MHz at 66.67 MHz) for every mode. 1280×1024@75
(totals 1728×1066) at 30 MHz is a 16 Hz frame and VBLANK interrupt.

Plan: **NCO step from the card's own PLL registers**, as the real chip:

```
f_vclk = 2 · 14.31818 MHz · VCLKn_FB_DIV / (PLL_REF_DIV · post_div)
  n         = CLOCK_CNTL[1:0]  (CLOCK_SEL)
  post_div  = {1,2,4,8,3,5,6,12}[ PLL_EXT_CNTL[n+4]<<2 | VCLK_POST_DIV[2n+1:2n] ]
PLL index: REF_DIV 2, VCLK_POST_DIV 6, VCLK0..3_FB_DIV 7..10, PLL_EXT_CNTL 11
step (16-bit fraction of clk_sys) = FB_DIV · K / (REF_DIV · post_div),  K = 2·14.31818/66.6667·65536 ≈ 28151
pix_ce = carry of a 17-bit accumulator += min(step, cap)
```

- A small sequential divider (23/12 bit, ~25 clocks) recomputes the step continuously; the PLL bytes change only
  on a mode switch. No new clock domain, no new PLL.
- Fallback to the old fixed step (29491 = 9/20) while the PLL is unprogrammed (`REF_DIV` or `FB_DIV` = 0) or the
  result is out of range (< 8 MHz), so the CRTC never stalls before POST programs it.
- **Cap**: one pixel per `clk_sys` at most (`CLK_VIDEO = clk_sys`, `CE_PIXEL = pix_stb`), and lower for deep
  pixels to stay inside the scanout bandwidth (§3). Modes whose real clock exceeds the cap run slower than the
  monitor's nominal refresh: same picture, lower frame/VBLANK rate. `ascal` frame-buffers the input and scales
  it to the HDMI output timing, so the HDMI refresh does not change.

Nominal vs capped (Apple / VESA totals):

| Mode | totals | real clock | 8/16 bpp (cap 66.67 MHz) | 32 bpp (cap 44.44 MHz, §3) |
|---|---|---|---|---|
| 640×480 @ 67 | 864×525 | 30.24 MHz | 66.7 Hz | 66.7 Hz |
| 800×600 @ 75 | 1056×625 | 49.5 MHz | 75 Hz | 67 Hz |
| 832×624 @ 75 | 1152×667 | 57.3 MHz | 75 Hz | 58 Hz |
| 1024×768 @ 75 | 1312×800 | 78.75 MHz | 63.5 Hz | 42 Hz |
| 1152×870 @ 75 | 1456×915 | 100 MHz | 50 Hz | 33 Hz |
| 1280×1024 @ 75 | 1728×1066 | 135 MHz | 36 Hz | 24 Hz |

Options considered and not taken in v1:

- **Two pixels per clock / faster video clock** (a second PLL output at 2× and a dual-clock line FIFO between the
  CRTC and `CE_PIXEL`): gives the true 75 Hz at 1280×1024, but the CRTC timing, the unpacker and the cursor would
  move to a second clock domain and the scanout bandwidth (§3) would still cap 32 bpp. Follow-up if 36 Hz turns
  out too sluggish in practice.
- **Separate fractional video PLL reconfigured per mode** (`pll_cfg` like the arcade cores): same CDC cost, plus
  reconfiguration logic; no gain over the NCO while the cap is `clk_sys`.

VBLANK: the interrupt follows the CRTC frame (as now), so it is the capped rate above, never below ~27 Hz for
the listed modes. Mac OS uses it for the cursor and VBL tasks; the Time Manager and the decrementer are separate.

## 3. Scanout bandwidth

The card's VRAM port is 32 bits at `clk_sys` = 266.7 MB/s peak, shared by scanout (highest priority), CPU
aperture and the 2D engine; behind it the DDR side is 64 bits (533 MB/s per direction on the f2sdram port). The
CRTC fetches in 32-word bursts, two in flight, into a 512-word FIFO.

| Pixel rate | 8 bpp | 16 bpp | 24 bpp | 32 bpp |
|---|---|---|---|---|
| 66.67 MHz (active line) | 67 MB/s (25 %) | 133 MB/s (50 %) | 200 MB/s (75 %) | 267 MB/s (100 %, impossible) |
| 44.44 MHz | | | 133 MB/s (50 %) | 178 MB/s (67 %) |

**Found in the bench:** the scanout FIFO (`ragepro_fifo`, shared, in `ragepro_ram.v`) pops one word every
**two** clocks (after a pop the head is refetched from its RAM: one clock to read, one to load). That capped
scanout at 0.5 word/clock whatever the DDR did: 32 bpp underflowed above 33.3 MHz even at latency 1 (at the old
30 MHz it just fitted). The CRTC now uses its own `ragepro_fifo_fr` (in `ragepro_crtc.v`: same ports, a staging
register behind the head, one pop per clock). The shared FIFO is unchanged (2D engine, write FIFO).

Deep-pixel cap from the bench (`tb_ragepro hires`, 1280×1024 / 1152×870 / 1024×768 at 32 bpp, idle and during
full-screen fills): with the full-rate FIFO, 49.5 MHz is clean at DDR latency 24 (busy 25 %) but underflows at
latency 64; **44.44 MHz (step 43691)** is clean at latency 48 and 64 (busy 25 %), fails only at 96; 66.67 MHz
fails at any latency at ≥ 1024×768. So `PIX_CAP_DEEP = 43691`. 8/16 bpp at 66.67 MHz are clean at latency 64.
1280×1024×32 bpp = 5 MB fits the 6 MB of VRAM, so the OS will offer Millions there. Widening the scanout read
path to 64 bits (the DDR side already is) would lift the deep-pixel cap; it touches `ragepro_vram.v` and the
arbiter in `ragepro.v` that the 3D session also edits, so it is a follow-up, not v1.

`ascal` input: up to 2048 wide, any `CE_PIXEL` rate ≤ `CLK_VIDEO`; its buffer at DDR `0x20000000` (8 MB) holds
1280×1024. Aspect: `VIDEO_ARX/ARY` stay 4:3 today; Mac pixels are square, so the core sets ARX/ARY to the
measured active width/height (640×480 → 4:3 exactly as before; 1280×1024 → 5:4).

## 4. Changes and ALM cost

| File | Change | ALMs (est.) |
|---|---|---|
| `fpga/MacG3.sv` | OSD `O[4:3]` "Monitor"; ARX/ARY from the measured active size | ~40 |
| `fpga/rtl/macg3_fpga.v` | `mon_sel[1:0]` input → `sense_std`/`sense_ext` table | ~5 |
| `rtl/ragepro.v` (pixel-clock block only), `rtl/ragepro_sys.v` (parameters) | NCO step from the PLL registers, divider, caps | ~150–250 |
| `rtl/ragepro_crtc.v` | full-rate scanout FIFO `ragepro_fifo_fr` (replaces `ragepro_fifo` there only); the CRTC itself runs with `pix_ce` every clock unchanged | ~40 |

Overlap with the 3D session: `rtl/ragepro.v` (only the "Pixel clock enable" block and a few wires from the PLL
array), `rtl/ragepro_sys.v` parameters, `sim/tb/tb_ragepro.cpp` (a new `hires` mode appended). Nothing in the
2D/3D engines, arbiter or VRAM controller.

## 5. Simulation

`sim/tb/tb_ragepro.cpp hires`: per mode (640×480 … 1280×1024) and depth (8/16/32), program the PLL like the
driver (REF_DIV, FB_DIV, post divider, CLOCK_SEL), the CRTC totals/sync and a random framebuffer; check the RTL
frame equals the model's dump, the measured frame period equals the expected (capped) clock × totals, and count
scanout underflows with DDR latency/busy (`-l`/`-b`), idle and during 2D fills.

## 6. Board test (MiSTer2, 2026-12-07)

### Fit

Box `~/Development/MacG3-hires`, branch merged with `main` 13435bb. The first fits of the hires RTL failed timing on
`clk_sys`, **not in hires logic** but on the existing DBDMA channel pick: `elig` → round-robin `pick_c` → mux of
`d_req`/`d_done` → 16-bit subtract → `unit_len` → `p_ni` (seed 1 −0.719 ns, seed 2 −0.409 ns; the disk-ddr work met
the same path family on 2026-12-02 and dodged it with a seed). Fix in `rtl/dbdma.v` (add5ee0): the unit length and
frame tail are computed for all 16 channels in parallel with the pick, and only the 3-bit result is muxed by
`pick_c`. `make tb` 415/415. Fit seed 1 (repo qsf): **28,301 ALMs (68 %)**, 166 RAM blocks, 44 DSP; worst setup
`clk_sys` **+0.292 ns**, HDMI +0.282 ns, hold ≥ +0.197 ns; rbf md5 `b8db5f20`. Kit core a122f61c: 28,080 ALMs, so
hires + the DBDMA change cost ~220 ALMs.

### Test set-up

MiSTer2 only, under `board.lock`, kit untouched: `/media/fat/macg3/hires/` holds `MacG3_hires.rbf`, MGLs
mounting copies of the disks (`macos86_hires.img`, `MacOSPuma2_hires.img`), the kit's firmware (j5 343e0c41) and
tools; runs via `KIT=/media/fat/macg3/hires IMGOVR=<copy> run_main.sh` (`q.sh` waits for other sessions' chains
to finish first). MiSTer2 has no 9.2.2 image, so the default-mode check is 8.6 + OS X 10.1. The monitor is chosen
in the OSD by hand; the core load at the start of a run resets the OSD status, so the hires runs used
`NOLOAD=1` after the OSD change (the guest re-reads the sense lines at restart). Mode switching: the 8.6 image has
no Monitors & Sound control panel (Control Panels holds only AppleTalk, TCP/IP, Startup Disk), so modes were
switched in OS X 10.1 System Preferences ▸ Displays, driven over ADB (`macg3_mouse.py` with a screenshot-matched
OS X pointer). Each mode checked by a Main_MiSTer HDMI screenshot (native size, e.g. 1280×1024) and the CRTC
registers read with `devmem` (BAR0 + 0x7FFC00).

### Default monitor (13" RGB): no regression

| Run | Result | Kit |
|---|---|---|
| 8.6 boot, SECS=240 | Finder **46 s**, clean Shut Down 20 s, g3disk AXI errors 0, 640×480 desktop correct | 47 s |
| OS X 10.1 boot, SECS=240 | desktop at 640×480, clean Shut Down **31 s**, AXI 0 | 31 s |

### Multiple Scan 21 (sense 6 / 0x23)

On restart with the new sense both OSes came up by themselves at **1152×870** (8.6 at 256 colours: Finder 42 s
after the restart, clean Shut Down 20 s, AXI 0). OS X names the display "Multiple Scan Display"; with "Show modes
recommended by display" ticked it offers 832×624, 1024×768, 1152×870 (640×480, 800×600, 1280×960, 1280×1024
greyed: the §1 table's MSB3 list was too long, the driver recommends only those three). Unticked, all seven are
selectable (the non-recommended ones ask for Confirm). OS X itself greys 256 colours.

| Mode | Depth | CRTC (disp / total) | Picture | Shot |
|---|---|---|---|---|
| 640×480 | Millions | 640/840 × 480/500 | correct | |
| 800×600 | Millions | 800/1056 × 600/625 | correct | |
| 832×624 | Thousands, Millions | 832/1152 × 624/667 | correct | |
| 1024×768 | Thousands, Millions | 1024/1312 × 768/800 | correct | |
| 1152×870 | 256 (8.6), Thousands, Millions | 1152/1456 × 870/915 | correct | `hires/86_1152x870_256.png`, `hires/osx_1152x870_millions.png` |
| 1280×960 | Millions | 1280/1680 × 960/1000 | correct | |
| 1280×1024 | Thousands, Millions | 1280/1688 × 1024/1066 | correct | `hires/osx_1280x1024_millions.png` |

No mode showed scanout underflow (torn or shifted lines), wrong geometry or artefacts, including the worst case
1280×1024 Millions (44.44 MHz cap, ~25 Hz frame). After a switch to a larger mode, OS X 10.1 repaints the desktop
picture outside the old area a few seconds later: the Finder's redraw, not the card. OS X clean Shut Down at
832×624 Thousands: 36 s, AXI 0. Displays pane: `hires/osx_displays_msb3.png`.

Not covered on the board: MultiScan 17 and VGA/SVGA sense lists (each needs another OSD change by hand; every
resolution they would offer was already shown via MSB3 with "recommended" unticked), 9.2.2 (no image on MiSTer2),
8 bpp above 1152×870 (8.6 has no Monitors panel, OS X greys 256), and the refresh rate (not measured; §2 gives the
capped rates).

## 7. Left / options

- DDC/EDID on the sense lines (one code with every mode, custom modes).
- 2 px/clock or a 133 MHz video clock for the real 75 Hz at 1152×870 / 1280×1024.
- 64-bit scanout path (lifts the 24/32 bpp cap).
