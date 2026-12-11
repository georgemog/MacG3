# Black & white and 2/4 bpp on the Rage Pro: investigation and estimate, 2026-12-10

Branch `claude/ragepro-bw-842233` (from `main` 702dbb8). Question: what would it take for Mac OS to run the MacG3
Rage Pro at 640×480 in Black & White (1 bpp), 4 grays / 4 colours (2 bpp) and 16 grays / 16 colours (4 bpp)?
Investigation only; nothing in the RTL, model, firmware or kit was changed.

**Short answer:** the Beige G3's own display driver never offers those depths, and the Rage Pro hardware
cannot display 1 or 2 bpp at all. With the stock ROM, Mac OS 9.2.2 lists only 256, Thousands and Millions (plus 256
Grays). B&W / 4 grays would need a custom scan-out mode *and* a patched or replacement `ndrv`, which is
weeks of high-risk work for a mode the real machine never had. Only 4 bpp exists in the hardware, and nothing
we run uses it.

## 1. What the core does today

### RTL (`rtl/ragepro_crtc.v`, `rtl/ragepro.v`, `rtl/ragepro_2d.v`)

- **Scan-out**: `CRTC_GEN_CNTL[10:8]` (CRTC_PIX_WIDTH) is latched at vertical blank. `bpb_of()` maps 3/4 → 2 bytes,
  5 → 3, 6 → 4 and **everything else (0, 1, 2, 7) → 1 byte a pixel through the palette**. The unpacker works in
  whole bytes (`ub` byte buffer, `f_bpb` 1–4). There is no sub-byte pixel path, and `CRTC_BYTE_PIX_ORDER` (bit 11)
  is ignored.
- **DAC**: 256×24 palette (two copies, CPU readback and scan-out), index = byte & `DAC_MASK`, 6- or 8-bit DAC
  (`DAC_CNTL[8]`). This handles grey palettes at 8 bpp, which is all "256 Grays" needs.
- **2D engine**: `g_bpb` takes `DP_DST_PIX_WIDTH` 2–6 (8–32 bpp). 0 (mono) and 1 (4 bpp) fall back to the
  display depth, so the engine is byte-granular only (no nibble or bit read-modify-write).
- So if anything programmed CRTC_PIX_WIDTH = 1 (4 bpp), the screen would show each *byte* as one 8 bpp pixel:
  the picture at double width (the left half of the screen holds the whole line), with wrong colours (palette
  index = two packed pixels). There is no hang and no bus error.

### C++ model (`sim/ragepro/`)

- `RagePro::disp_bpp()` knows 8/15/16/24/32 and returns 8 for any other width. `dump_ppm` therefore behaves like
  the RTL. `engine_bpb()` is the same as the RTL (`DP_PIX_WIDTH` 2–6, else the display depth). The header comment
  already lists "4 bpp/mono destinations" as not modelled.

### What the guest offers: board check, MiSTer1, Mac OS 9.2.2

Run: own folder `/media/fat/macg3/bw` (kit run_main 38a0e53f, JIT v7 b020ecd6, core be35ffd), on a copy of the 9.2.2 image
(`macos922_bw.img`, copied from `macos922.img.pre_speedometer`), 13" RGB sense (640×480 @ 67). It ran under
`board.lock` with `MMIDLE=0` (the shimmed Main_MiSTer no longer starts now that the OSD work has replaced Main
on MiSTer1; the first try aborted there). Finder came up at 102 s. ADB input came from `macg3_mouse.py`. Clean
Shut Down at 304 s (Cuda POWER_DOWN, NVRAM saved, AXI errors 0).

- **Control Strip "Monitor BitDepth"**: `256 Grays`, `256 Colors`, `Thousands of Colors`, `Millions of Colors`
  (`docs/ragepro_bw/922_controlstrip_depths.png`).
- **Monitors control panel**: Color Depth list `256`, `Thousands`, `Millions`, with the Grays/Colors radio enabled
  only at 256 (`docs/ragepro_bw/922_monitors_depths.png`).
- **No Black & White, 4 or 16 entries.** The depth list comes from the display driver (the ROM's
  `ATY,mach64_3DUPro` `ndrv`, PEF at ROM 0x298BD0, `.Display_ATImach64_3DR3`). It reports depth modes for
  8/16/32 bpp only. OS X 10.1 (MiSTer2) offers 256/Thousands/Millions with the same `ndrv` and greys out 256
  (`docs/hires.md` §6). Mac OS 8.6 on MiSTer2 has no Monitors panel on its image.
- Registers at the Finder (Thousands; `devmem 0xC27FFC00+off`, byte-swapped as read):
  `CRTC_GEN_CNTL` 0x03000300 (CRTC_EN, ext disp, PIX_WIDTH 3 = 15 bpp, bit 11 = 0),
  `CRTC_OFF_PITCH` 0x141000E0, `DAC_CNTL` 0x82010102 (8-bit DAC), `DP_PIX_WIDTH` 0x00030303 (dst/src/host 15 bpp).
  The card register log (`G3MB_CFG_CARDLOG`, tag `archive/ragepro-3d-a11bcf`) was not needed: no depth below
  8 bpp can be selected, so the driver never writes one.

So today the guest cannot reach 1/2/4 bpp, and nothing is broken: the core does everything the OS can ask
for.

## 2. Real mach64 / Rage Pro hardware

Sources: 3D RAGE LT PRO Register Reference (RRG-G03300, as cited in `sim/ragepro`) and Linux
`include/video/mach64.h`.

- **CRTC_PIX_WIDTH** (`CRTC_GEN_CNTL[10:8]`): 1 = 4 bpp, 2 = 8, 3 = 15, 4 = 16, 5 = 24, 6 = 32. **There is no 1 bpp
  or 2 bpp scan-out mode** (0 and 7 are reserved; VGA planar modes go through the VGA path, which this card in
  the Beige never uses). Linux atyfb rounds every `bits_per_pixel <= 8` up to 8 bpp for the same reason.
- **4 bpp**: two pixels a byte, through the palette (index = nibble; `DAC_MASK` applies). Nibble order is
  `CRTC_BYTE_PIX_ORDER` (bit 11): 0 = `MSN_LSN` (pixel 0 in bits 7:4, the order QuickDraw and the Mac use),
  1 = `LSN_MSN`. Bytes are not swapped at 4 or 8 bpp (the BE aperture swap in `MEM_CNTL` matters only at 16/32 bpp),
  so a big-endian host needs no extra swap.
- **2D engine**: `DP_DST_PIX_WIDTH`/`SRC`/`HOST` take 0 = 1 bpp (mono) and 1 = 4 bpp as well as 8–32, with
  `DP_BYTE_PIX_ORDER` (bit 24) for sub-byte order. So the hardware can accelerate at 4 bpp and into a mono
  bitmap.
- **Drivers**: the Mac `ndrv` here (and ATI's later Rage drivers) offer 8/16/32 only, so QuickDraw at 1/2/4 bpp
  on this card is not something the OS ever does. If a driver did offer low depths, QuickDraw would draw in
  software (it handles any depth in the frame buffer itself), but the ATI accelerator (the driver's own
  blits/fills, e.g. the 15 bpp host blit for the menu bar, `docs/phase5.md`) would then also run at that depth
  unless it switched itself off.

## 3. What adding it would take

### Option 0: nothing (recommended)

The core already matches what the Beige G3 offers: 256 Colors/Grays, Thousands and Millions. B&W, 4 and 16 were never
choices on this machine with its built-in video.

### Option A: 4 bpp scan-out only (hardware-faithful, no OS uses it)

| Piece | Change | ALMs (est.) |
|---|---|---|
| `ragepro_crtc.v` | `f_nib` frame flag for PIX_WIDTH 1; bytes a line = ceil(h_disp/2), pitch bytes = ppx/2; unpacker takes a byte every second pixel and selects the nibble by `f_order` (GEN_CNTL[11]); palette index = nibble & DAC_MASK | 60–120 |
| `ragepro.v` | `g_crtc_bpb` for PIX_WIDTH 1 (engine default depth): keep it at 1 byte or flag it unsupported | ~5 |
| `sim/ragepro` | `disp_bpp()` 4, `dump_ppm` nibble path with the order bit, tests in `test_ragepro.cc` | — |
| `sim/tb/tb_ragepro.cpp` | a 4 bpp mode in the RTL-vs-model frame compare (both nibble orders, DAC_MASK 0x0F/0xFF) | — |

Risk: low (the fetch path and FIFO are unchanged, and a 4 bpp line takes half the words of 8 bpp). Fit: about 29.6k
→ 29.7k ALMs of ~41.9k, so timing is the only concern (clk_sys slack is +0.376 ns on seed 1, and any change
means a new seed sweep).
Board test: no OS selects it, so the test has to poke it at the 256-colour desktop: write `CRTC_GEN_CNTL` with
PIX_WIDTH 1 through devmem, take a screenshot, and compare with the frame buffer decoded on the Mac
(`memdump` + a 4 bpp decoder), then restore the register. Linux/NetBSD on the core would not use it either
(atyfb rounds up to 8 bpp).
Effort: **1 session** (RTL + model + tb, ~0.5 day) **+ ~0.5 day** for a Quartus build/seed and the board poke.
Value: completeness only.

### Option B: 4 bpp (and mono) destinations in the 2D engine

Nibble/bit read-modify-write in `ragepro_2d.v` (the word path and pixel path both assume ≥ 1 byte per pixel),
`DP_BYTE_PIX_ORDER`, model `ragepro_2d.cc` to match, and the random-op tb compare at the new depths. **300–700 ALMs,
1.5–2 sessions plus a build**, medium risk (the engine was the hardest part of Phase 5 to get right). No driver
we run issues those operations, so there is nothing to test it with on the board. **Not recommended.**

### Option C: Black & White / 4 grays (1 and 2 bpp) in Mac OS

Needs all of:
1. A **non-ATI scan-out mode**: give the reserved PIX_WIDTH 0 (or 7) a 1 bpp meaning, plus a 2 bpp one (a
   GEN_CNTL bit we invent), bit/2-bit unpack MSB-first, palette 0/1 or 0–3. About 100–150 ALMs on top of option A.
   That is easy, but it is no longer a Rage Pro.
2. **A driver that offers the depths**: the ROM `ndrv` is ~78 KB of PowerPC code with no symbols. Its depth
   tables (`cscGetNextResolution` / `cscGetVideoParameters` VPBlocks, `cscSwitchMode`, `cscSetEntries` and the
   gamma code) and its CRTC/engine programming would need reverse engineering and patching in the ROM image (the
   JIT ROM overlay or `rom` flavour), or a small replacement `ndrv` written from scratch and swapped in through
   the device tree. Display Manager, the Monitors panel and QuickDraw would then do the rest in software. The
   driver's own accelerator calls would have to be off at those depths (option B otherwise).
3. Testing in 8.6, 9.2.2 and OS X 10.1 (OS X still has to keep refusing < 8 bpp cleanly).

Effort: **5–10 sessions**, high risk. Most of it is item 2, an open-ended reverse-engineering job, plus a
ROM/driver patch to keep in step with every kit. Only item 1 is RTL.

### Higher resolutions (hires OSD monitor modes)

The pixel clock, PLL and timing path do not depend on depth. A 4 bpp (or 1 bpp) scan-out line is ½ (⅛) of the 8 bpp
fetch, far below the bandwidth that 8/16 bpp already uses at 66.67 MHz (`docs/hires.md` §3). So any low depth
built for 640×480 works at 832×624 … 1280×1024 with no extra RTL. Whether the OS offers it is still the driver's
choice (point 2 above), mode by mode.

## 4. Estimate

| Option | What you get | ALMs | Effort | Risk |
|---|---|---|---|---|
| 0 | as now: 256 Colors/Grays, Thousands, Millions (what the real Beige G3 offers) | 0 | 0 | — |
| A | hardware 4 bpp scan-out, reachable only by register poke | +60–120 | ~1 day (1 session + build/board) | low |
| A+B | plus 4 bpp/mono 2D engine | +400–800 | ~3 days | medium |
| C | B&W / 4 / 16 in the Monitors panel | +150–250 (+B if accelerated) | 5–10 sessions | high (ndrv RE) |

Recommendation: **option 0**. Mac OS on this machine never offers B&W/2/4 bpp, because the Rage Pro cannot scan out 1/2 bpp
and its driver lists 8/16/32 only. Option A is cheap if hardware completeness for 4 bpp is wanted, but nothing
would use it. Option C is a custom-driver project, not a card feature.
