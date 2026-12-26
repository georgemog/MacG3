# Rage Pro 3D / OpenGL on MacG3: findings and plan (2026-12-26)

Branch `claude/ragepro-3d-gl` (from main 49237b7). Investigation only: no RTL or firmware change. Question: what
would it take for OpenGL / 3D to use the emulated ATI Rage Pro (`rtl/ragepro.v`) under Mac OS X 10.2 Jaguar
(`ATIRagePro.kext` 1.2 now loads and drives 2D, docs/jaguar.md) and, where relevant, Mac OS 8.6/9 RAVE/OpenGL.

## 0. Summary and recommendation

- **Jaguar has no hardware OpenGL path for a Rage Pro.** `ATIRagePro.kext`'s personality names
  `IOGLBundleName = ATIRageProGLDriver`, but **no `ATIRageProGLDriver.bundle` exists** on the installed 10.2 disk
  (Rage 128, Radeon, Radeon 8500, GeForce2 MX and GeForce3 GL driver bundles are there), and the kernel side of the
  GL path is a shell: `ATIR3GLContext::process_command_buffer()` is `li r3,0; blr`. The kext maps only register
  block 0 and touches no 3D, setup-engine or bus-master register by constant offset. Mac OS X 10.1 has no such
  bundle either (docs/phase5b.md §0). So on any OS X we can boot, every OpenGL client (Chess, Flurry, the
  OpenGL screen savers, games) gets Apple's software renderer (`OpenGL.framework/Resources/GLDriver.bundle`,
  "Generic", with the `GLRaster*` bundles), drawing into a window that WindowServer then blits with our 2D engine.
  **A 3D pipeline in the RTL would not be used by any shipped OS X software.** (Board check, § 3.)
- **Mac OS 8.6/9 is the only client**: `ATI 3D Accelerator` (RAVE engine) is what QuickDraw 3D and ATI's Mac OS 9
  OpenGL (`OpenGLRendererATI`, a RAVE client) drive. It never engages on our disks: it hard-imports
  `ATISmartMemory` (`ATI Resource Manager`, not installed by a QEMU-made install) and needs 16/32 bpp; adding the
  library makes 8.6 drop into the NanoKernel debugger at start-up on this core, cause unknown (Phase 5b §9,
  branch `claude/ragepro-3d-rave-a4edad`). That crash is the gate for **all** further 3D work.
- **Cost** of a useful pipeline (Phase 5b §5/§9.5, re-based on today's core, § 5): Gouraud + 16-bit Z first cut
  ~6-8k ALMs, textured ~8-10k, full ~10-13k, against **11.6k free** (30,285 / 41,910) with setup slack only
  +0.221 ns on clk_sys. The full pipe does not fit next to the rest; the first cut fits with timing risk. An HPS
  rasteriser (VRAM is plain DDR at 0x3C000000, visible to the ARM) costs < 1k ALMs.
- **Update (user decision): the HPS draws.** § 8: rasteriser + register-stream engine in portable C++ (model tests
  146/146, exact coverage), measured on MiSTer2 HPS core 0 into the card's VRAM: 8-15 Mpixel/s Gouraud, 4-8 with
  16-bit Z, 50-110k small triangles/s; triangles drawn by the HPS shown on the live Jaguar desktop. Remaining: the
  Mac OS 9 gate (§ 6 step 1) before any real guest driver uses it.
- **Update: capture path implemented and checked end to end (§ 8.2, § 8.4).** The core-1 firmware forwards the
  guest's 3D register writes through a DDR ring to `r3dd` on the HPS, with drain-before-blit / page-flip /
  framebuffer access and busy status reads. Board run c2 (MiSTer2): 1001 triangles written by the guest CPU from
  Open Firmware drawn by the HPS, VRAM identical to the model reference. Cost for a 2D-only guest (§ 8.5, run
  ab1): ~0.2 us per card register store, Mac OS 8.6 boot to the Finder unchanged (25.70 s mean both firmwares).
- **Recommendation: no-go for OpenGL under Jaguar** (nothing to accelerate; would need a new user-space
  CGL renderer bundle written against private, undocumented Apple interfaces). **Conditional go for Mac OS 9
  RAVE**, only as the staged plan in § 6, starting with the zero-ALM step: find and fix the `ATISmartMemory`
  start-up crash and capture a real vertex stream. Stop there if the crash fix is not small.

## 1. What Jaguar's OpenGL path needs from the card

### 1.1 The pieces (10.2, `MacOSJaguar_ati.img`, read-only)

The board kernel has no HFS+ driver, so the files were read with a small read-only HFS+ reader (APM ->
HFS wrapper `BD` -> embedded `H+` volume -> catalog B-tree -> data forks; scratch `hfsx.py`, run on MiSTer2 with
`python3` against the scratch image, nothing written).

| Item | On the disk | Role |
|---|---|---|
| `ATIRagePro.kext` 1.2.0 (`ATIRagePro 1.2.0.31.0`, built 07/27/02) | yes | IOAccelerator: classes `ATIRagePro`, `ATIR32DContext`, `ATIR3GLContext`, `ATIR3Surface`, `IOATIRProShared`, `ATIRProMemory`; personality `IOCFPlugInTypes` -> `ATIRageProGA.plugin`, **`IOGLBundleName = ATIRageProGLDriver`**, `IOPCIMatch 0x47491002 0x47501002 0x4c4e1002` |
| `ATIRageProGA.plugin` (18,640 B) | yes | WindowServer 2D (Quartz) acceleration client: drives our 2D engine today |
| `ATIRageProGLDriver.bundle` | **no** | the OpenGL renderer the kext asks for; nowhere on the volume (catalog search for `ragepro`: only the kext and the GA plugin) |
| `ATIRage128GLDriver`, `ATIRadeonGLDriver`, `ATIRadeon8500GLDriver`, `GeForce2MXGLDriver`, `GeForce3GLDriver` `.bundle` | yes | hardware GL renderers for the other cards (the Rage 128 one is the nearest relative) |
| `OpenGL.framework/Resources/GLDriver.bundle` ("Generic"), `GLEngine`, `GLRasterARGB8888D16/D32`, `GLRasterRGB555A8D16/D32` | yes | Apple's software renderer: the only renderer a GL client can get on a Rage Pro |
| GL clients | `Chess.app` (3D board), `Flurry.saver`; no `/Developer` | test candidates (§ 3) |
| `Classic RAVE`, `QuickDraw 3D RAVE` (Classic Startup) | yes | Classic's RAVE: no ATI engine, and Classic has no access to the card |

10.1 (`MacOSPuma2.img`, Phase 5b §1) has the same picture: kext with `IOATIRProGLContext`, no Rage Pro GL bundle.
As far as is known Apple never shipped a Rage Pro GL renderer for OS X (Rage Pro / Rage II Macs ran OS X OpenGL in
software); not checked against 10.2.x updates.

### 1.2 The kernel side (disassembly of the 10.2 kext, capstone, Mach-O relocations resolved)

- **GL command path is a stub.** `ATIR3GLContext::process_command_buffer()` (0xFFE0) = `li r3,0; blr`;
  `discard_command_buffer` is a bare `blr`. `submit_context_buffer` (0x1007C) calls the accelerator's vtable slot
  0x554 (`submit_buffer`). The class skeleton (user client `IOATIRProGLContext`: `clientMemoryForType`, `get_config`,
  `set_surface`, `read_buffer`, swap rect/interval, `wait_for_stamp`) is the generic Apple IOGL user client shared
  with the Rage 128 driver.
- **Command submission is CPU PIO, not bus mastering.** `ATIRagePro::submit_buffer(pairs, ?, n)` (0xEDF0):
  `n <= 0x4000` (offset, value) pairs; in chunks of 8, wait until `FIFO_STAT[15:0]` has enough free entries
  (`thread_block` loop), then `stwbrx value -> [block0_base + offset]` with `eieio`. The register base is the 1 KB
  map of BAR0 + 0x7FFC00 (block 0, `this+0x43C`). The map is page-granular in the MMU, so a negative offset would
  reach block 1 (BAR0 + 0x7FF800) through the same page, but nothing in the kext does that.
- **Constant-offset register use of the whole kext** (scan of every `stwbrx`/`lwbrx` whose index register comes
  from an `li`): reads/writes only block-0 registers of the CRTC/mode and 2D reset set (`CRTC_*`, `BUS_CNTL` 0x0A0,
  `MEM_CNTL` 0x0B0, `GEN_TEST_CNTL` 0x0D0, `CONFIG_CNTL` 0x0DC, `CHIP_ID` 0x0E0, `DST_OFF_PITCH` 0x100,
  `DST_CNTL` 0x130, `SRC_OFF_PITCH` 0x180, `SRC_CNTL` 0x1B4, `SC_*` 0x2A0-0x2B0, `DP_WRITE_MASK` 0x2C8,
  `DP_PIX_WIDTH` 0x2D0, `CLR_CMP_*` 0x300-0x308, `FIFO_STAT` 0x310, `GUI_STAT` 0x338). **No** `SCALE_3D_CNTL`,
  `TEX_*`, `Z_*`, `ALPHA_TST_CNTL`, setup-engine (`VERTEX_*`, `ONE_OVER_AREA_UC`, `SETUP_CNTL`) or bus-master
  (`BM_*`) access. Everything else goes through `submit_buffer` / `ATIR32DContext::write_regs` with offsets
  supplied by the user-space client (today: the GA plugin, 2D registers).
- **"GART"** in this kext is a software page table (`this+0x430`, size `this+0x420`) over wired system memory for
  transfer buffers and "AGP" textures (`IOATIRProShared::new_agp_texture`, `addToMinMaxGART`); on a PCI Rage Pro it
  would back the GUI-master DMA descriptors (`BM_GUI_TABLE`) or host blits. With no GL bundle nothing allocates one.
- VRAM descriptor for GL / full-screen surfaces: `CONFIG_CNTL[13:4] << 22` (fixed in core 04089f83).

### 1.3 What a Rage Pro GL renderer would need from the card (if one existed)

From the Rage Pro register set (Phase 5b §2, Mesa/XFree86 mach64 sources) and the kext's contract:
setup engine (block 1: three 8-dword vertex windows of IEEE-float S/T/W/1/area, 14.2 X_Y, 16.15 Z, ARGB; trigger
`ONE_OVER_AREA_UC`; `SETUP_CNTL`), pixel pipe (`SCALE_3D_CNTL` shading/blend/texture-light, `TEX_CNTL`,
`TEX_SIZE_PITCH`, `TEX_n_OFF` mip chain, `Z_CNTL`/`Z_OFF_PITCH` 16-bit Z, `ALPHA_TST_CNTL`, fog colour), texel
formats ARGB1555/RGB565/ARGB4444/ARGB8888/RGB332/CI8 (+ palette)/YUV, and for system-memory textures and command
streams the GUI-master DMA (`BM_GUI_TABLE` descriptor ring, `BM_*`), PCI master into guest RAM. The kext's
`submit_buffer` would carry the register stream by PIO, so the DMA is only needed for AGP-style textures. None of
this is reachable from shipped 10.2 software (§ 1.1).

## 2. What the RTL / model have today, and what Phase 5b left

| Area | `rtl/ragepro.v` + submodules (main) | C++ model `sim/ragepro/` (main) | Phase 5b branch `claude/ragepro-3d-rave-a4edad` |
|---|---|---|---|
| PCI target, BAR0/1/2, config | yes (BAR2 4 KB: [0,0x3FF] block 1, [0x400,0x7FF] block 0) | yes | — |
| Register file | 512 dwords in RAM; 3D / block-1 registers are **plain storage** (writes go through the 16-entry FIFO, reads wait for idle) | same | `ragepro_3d.{h,cc}`: decoder of the 3D registers, `Tri3D` record per trigger (no drawing), 30 unit checks (100/100) |
| CRTC, cursor, DAC, PLL, interrupts | yes (`ragepro_crtc.v`, hi-res PLL) | yes | — |
| 2D engine | rectangles: fill/blit/pattern/host data, mixes, scissor, word path (`ragepro_2d.v`, 748 lines) | yes | — |
| VRAM port | one command at a time, reads 1-32-word bursts (two in flight), **writes single words** (`ragepro_vram.v`, Avalon to DDR at 0x3C000000) | — | proposes burst writes |
| Setup engine, rasteriser, texture, Z, blend | **none** | none | design + sizing only (§4/§5 of phase5b.md) |
| Bus master (`BM_*`, GUI DMA) | **none** (no PCI master on the card) | none | — |
| `CONFIG_CNTL` AP_LOC | yes (04089f83) | yes | — |
| Card-access log firmware | not on main | — | `G3MB_CFG_CARDLOG` in `bus_bm.cc` (`--cfg 0xb0=1/2`), `sim/tools/cardlog.py`, `r3d_trace.sh`; built for kit j5 (`jitrom_r3d*.bin`), not for today's firmware |

Reusable from Phase 5b: the register survey and field tables (§2), the sim decoder and its tests (golden-vector
recorder), the card-log firmware option (needs a re-port onto today's `bus_bm.cc`: the branch diff is ~120 lines,
self-contained), `cardlog.py`/`pefregs.py`, the RTL block diagram and sizing (§4/§5), and the M0-M8 plan. Its M1
finding stands: on 8.6 the ATI RAVE engine does not engage without `ATI Resource Manager`, and with it the guest
crashes before the Extensions load.

## 3. Board test: what a GL application does on our card today

### 3.1 Method (MiSTer2, 2026-12-26, run g1)

No firmware change (the card-log option is not in today's firmware, § 2). Instead a **sentinel test** on the
register RAM, which keeps the last value written: through BAR2 from the HPS (`devmem 0xC3000000 + Mesa offset`;
BAR2 0x83000000 is the HPS H2F 0xC3000000) write a distinct sentinel `0x5A5A00nn` into 18 block-1 registers that
are plain storage in the RTL, then run a GL client, then read them back. Any guest write (even of 0) replaces a
sentinel. Block-0 3D state registers (`SCALE_3D_CNTL`, `TEX_*`, `Z_*`, `ALPHA_TST_CNTL`) were only read (0 =
never written with a non-zero value).

- Runner `macg3/gl3d/grun.sh` (own folder): holds `board.lock`, loads the kit core (`_Computer/MacG3.rbf`
  04089f83), `run_main.sh` OS X from IDE 0 on the scratch **`MacOSJaguar_ati.img`** (kext enabled; never the working
  `MacOSJaguar.img`), `BOOT=hd`, private copies of the BAR2 NVRAM (`nvram_jag.master` 250627b1) and PRAM, `NET=0`,
  then the Menu core. `regs.sh [sent]` reads (or first sets sentinels in) the registers below.
- GUI by keyboard (`g3core adb`): Finder Cmd-Shift-A (Applications), type-select "chess", Cmd-O.
- Sentinel registers (Mesa/BAR2 offsets): `VERTEX_1_S/T/W/SPEC_ARGB/Z/ARGB/X_Y/ONE_OVER_AREA` 0x240-0x25C,
  `VERTEX_2_X_Y` 0x278, `VERTEX_3_X_Y` 0x298, `ONE_OVER_AREA_UC` 0x300, `SETUP_CNTL` 0x304, `BM_FRAME_BUF_OFFSET`
  0x180, `BM_SYSTEM_MEM_ADDR` 0x184, `BM_COMMAND` 0x188, `BM_STATUS` 0x18C, `BM_GUI_TABLE` 0x1B8,
  `BM_GUI_TABLE_CMD` 0x1BC.

### 3.2 Result

| Time | Event / reading |
|---|---|
| ~300 s | Finder + Dock (the CD in the OSD slot mounted, not booted) |
| desktop, before | all 18 block-1 registers 0; `SCALE_3D_CNTL`, `TEX_CNTL`, `TEX_SIZE_PITCH`, `TEX_0_OFF`, `Z_OFF_PITCH`, `Z_CNTL`, `ALPHA_TST_CNTL` 0; `DP_PIX_WIDTH` 0x00060606 (32 bpp), `DP_SRC` 0x00000300, `GUI_STAT` idle (devmem shows the bytes reversed) |
| sentinels set | 18/18 read back |
| Chess open, 45 s | **Chess draws its 3D board** (perspective, textured wood and pieces, lighting) in a 580x500 window: Apple's software OpenGL, then WindowServer's blit |
| after Chess | **18/18 sentinels intact, all 3D state registers still 0**: no setup-engine, trigger, bus-master or 3D-state write by the kext, the GA plugin or the GL stack |
| 539 s | scripted Shut Down (TERM -> power key + Return): Cuda POWER_DOWN after 56 s, AXI errors 0, exit 143 (TERM, expected) |

![Chess under Jaguar on MacG3 (software OpenGL)](img/jaguar_chess_softgl.png)

So the answer to "where does it stop" is: **it does not stop**. GL applications run, in software, and the card
sees only 2D traffic. No hang, no panic, no fallback dialog. After the run the board was on the Menu core, lock
free, and `MiSTer.ini`, `config/MacG3*`, the kit `pram.bin`, every kit `nvram_*.bin`, the kit core, `MiSTer_MacG3`
and `jitrom.bin` matched their md5s from before the run.

Not tested: Flurry (needs System Preferences navigation; it is the same software renderer); frame rates
(no benchmark app on the disk); Mac OS 9 (the RAVE gate of Phase 5b §9 is unchanged).

### 3.3 Test plan for a deeper trace (if ever needed)

1. Re-port the Phase 5b card-log option (`--cfg 0xb0=1`) onto today's `bus_bm.cc` (~120 lines, owner of the JIT
   firmware to agree; private firmware build, not the kit's), run the same g1 script, and count block-0 2D vs
   anything else. Expected: identical conclusion; it would add per-register counts and the GA plugin's write mix.
2. For Mac OS 9 (the only real client): the same log during an 8.6 QD3D teapot / RAVE sample once `ATI Resource
   Manager` no longer crashes start-up (§ 6 step 1). That log is the golden vector set.

## 4. Why OS X cannot use a 3D block even if we build one

- The renderer selection is by the IOAccelerator's `IOGLBundleName`; with the bundle missing, CGL offers only the
  generic software renderer. A hardware renderer would mean **writing a new `ATIRageProGLDriver.bundle`**: an
  OpenGL engine plugin against the private 10.2 GLEngine/GLDriver plugin interface (undocumented, PowerPC Mach-O,
  no SDK), plus a working kernel GL command path (today a stub returning 0: the kext would also have to be
  patched or replaced). That is a driver-development project, not emulation, and is out of scope.
- Even then the Rage Pro's fill rate (~45-75 Mpixel/s on real hardware) against our JIT-driven software GL is the
  only gain; Quartz itself (the visible speed of the desktop) does not use 3D on Jaguar (Quartz Extreme needs a
  Radeon/GeForce-class GPU with AGP).

## 5. Size and cost in the FPGA

Fit of core 04089f83 (box `~/Development/MacG3-jagati`, Quartus 17.0, seed 9): **30,285 / 41,910 ALMs (72 %)**,
176 / 553 RAM blocks, 1.24 Mbit, 44 / 112 DSP; setup slack +0.221 ns, hold +0.208 ns on clk_sys. Free:
**~11.6k ALMs**, 377 M10K, 68 DSP. The whole Rage Pro today (`ragepro_sys:u_ragepro`) is **4,507 ALMs**:
`ragepro` top/register file/FIFO 1,596, `ragepro_2d` 2,132, `ragepro_crtc` 675, `ragepro_vram` 89.

Phase 5b's estimate (§5/§9.5), unchanged in substance:

| Cut | Content | ALMs | Fits? |
|---|---|---|---|
| A | setup engine (float -> fixed, gradients, 1-2 DSP MAC sequencer), edge walker, Gouraud, 16-bit Z, dither, scissor, burst writes in `ragepro_vram.v` | 6-8k | yes, leaves 3.6-5.6k; timing risk at +0.22 ns slack (a second clk_sys-heavy block next to the 2D engine) |
| B | A + nearest textures (1555/565/4444/8888/CI8), wrap/clamp, 4 KB texel cache, per-sub-span perspective | 8-10k | marginal: 1.6-3.6k left for everything else; likely needs a seed sweep or a slower 3D clock |
| C | B + bilinear, mip-mapping, fog, alpha blend | 10-13k | **no** |
| + | bus-master GUI DMA (`BM_GUI_TABLE` walker, F2H master into guest RAM) | +1.5k | only if the RAVE engine needs it (unknown until a trace) |

What could run on the HPS instead (VRAM is DDR at 0x3C000000, visible to the ARM; the card already orders CPU,
2D and scanout through one VRAM port):

- **HPS rasteriser ("soft 3D engine")**: the FPGA captures block-1 setup writes and the `ONE_OVER_AREA_UC` trigger
  into a small FIFO (or the JIT firmware, which already sees every guest MMIO store in `bus_bm.cc`, forwards them),
  `GUI_STAT` stays busy while the ARM draws, and a NEON rasteriser on HPS core 0 (in `MiSTer_MacG3`) writes VRAM
  with uncached/flushed stores. FPGA cost **< 1k ALMs** (capture FIFO, busy flag, cache-flush handshake). Speed:
  a Cortex-A9 at 800 MHz doing Gouraud + Z at 16 bpp is in the 10-25 Mpixel/s range, textured less; core 0 also
  runs Linux, the MiSTer main loop and g3disk, so it competes with disk and video. Coherency (2D engine and
  scanout read the same DDR) needs a flush + fence before `GUI_STAT` goes idle.
- **Split**: setup on the HPS (floats, gradients: the expensive ALM part, ~2.5-3.5k), span fill in the FPGA
  (fixed-point accumulators + Z + VRAM client, ~3-4k). Halves cut A's ALMs but needs a command path from HPS to
  card; more design work than either pure option.

## 6. Staged plan (smallest useful step first) and go/no-go

| Step | Content | Cost | Done when |
|---|---|---|---|
| 0 | (this doc) OS X has no client: drop OS X OpenGL as a goal; keep `ATIRagePro.kext` 2D as is | 0 | — |
| 1 | **Mac OS 9 gate**: find why `ATI Resource Manager` (`ATISmartMemory`) makes 8.6 fall into the NanoKernel debugger at start-up (Phase 5b §9.4): an exception logger (SRR0/SRR1/DAR/LR on fatal exceptions) in the JIT firmware, 1-2 board runs, fix the missing device behaviour | firmware only (JIT owner), 0 ALMs | 8.6 boots with the library at 16 bpp; card log shows `QARegisterEngine` and the engine's init |
| 2 | Card-log firmware on today's tree (§ 3.3) + a QD3D teapot / RAVE sample at 16 bpp | firmware only | log has vertex windows + `ONE_OVER_AREA_UC` writes (golden vectors); bus-master DMA yes/no settled. **Until step 4 lands the library must stay off kit disks**: with it, RAVE apps pick the ATI engine and draw nothing |
| 3 | C++ reference rasteriser behind `set_3d` (Phase 5b `ragepro_3d.cc` + draw), replay of the step-2 logs | 0 ALMs | model frames match the software-rendered screenshots |
| 4 | **Engine: the HPS draws** (decided 2026-12-26, § 8): firmware forwards the 3D register stream to a DDR ring, `R3DEngine` on HPS core 0 draws into VRAM | 0-1k ALMs | teapot drawn by "the card" on the board; no 2D/scanout regression (kit smokes) |
| 5 | Textures (cut B) only if step 4 shows real apps (Mac OS 9 OpenGL games) need them and the fit allows | +2-3k | — |

**Go / no-go**

- **OS X (Jaguar / Puma) OpenGL: no-go.** No shipped software would use the hardware; the only route is writing a
  GL renderer bundle and fixing the kext's stub, which is outside this project. Nothing to do in the RTL for OS X.
- **Mac OS 9 RAVE / OpenGL: no-go for RTL now; go only for step 1**, which is cheap (firmware diagnostics, no
  ALMs) and is needed to learn anything more. Decide on steps 2-4 after step 1; if the crash fix is not small,
  stop. Any engine should start on the HPS (cut A in RTL costs 6-8k ALMs of the 11.6k left and squeezes a
  +0.22 ns timing margin for a feature only 8.6/9.x RAVE apps would use).

## 7. Evidence and tools (scratch, not in the repo)

- Kext: `com.apple.ATIRagePro` 1.2.0 from the 10.2 `Extensions.mkext` (earlier Jaguar session's scratchpad);
  symbol table demangled with `c++filt`; disassembly with capstone (`kdis.py`); constant-offset register scan
  `regscan.py` (all `stwbrx`/`lwbrx` with an `li` index). Copies of `hfsx.py` / `regscan.py` in the session
  notes folder.
- Disk: `hfsx.py` read-only HFS+ lister/extractor (APM, HFS wrapper, catalog leaf walk, data forks, no extents
  overflow) run on MiSTer2 against `MacOSJaguar_ati.img`; extracted kext `Info.plist`, `ATIRageProGA.plugin`,
  `ATIRage128GLDriver` `Info.plist`, `GLDriver.bundle` (string "Generic").
- Board run g1: `macg3/gl3d/res/g1/` on MiSTer2 (`regs0/1/2.txt`, `run_main.out`, `progress.txt`, logs).

## 8. Decision: the HPS draws (2026-12-26)

User decision: the 3D engine runs on the HPS, not in the RTL. What exists now (branch `claude/ragepro-3d-gl`):

### 8.1 Code (portable C++, model and HPS build from the same files)

| File | What |
|---|---|
| `sim/ragepro/ragepro_3d.{h,cc}` | Phase 5b's setup-engine decoder (from `claude/ragepro-3d-rave-a4edad`), scissor latch fixed to the four edge registers (`SC_LEFT_RIGHT` / `SC_TOP_BOTTOM` are write aliases) |
| `sim/ragepro/ragepro_3d_draw.{h,cc}` | `r3d_draw_tri`: integer edge functions on the 14.2 vertex grid, pixel centres, top-left fill rule (shared edges drawn once, either winding), Gouraud or flat (`SETUP_CNTL[4:3]`) in 16.16, 16-bit Z (`Z_CNTL` enable, 8 tests, write enable; `Z_OFF_PITCH`), RGB332 / ARGB1555 / RGB565 / ARGB8888 at `DST_OFF_PITCH`, scissor, VRAM bounds. Not yet: textures, blend, alpha test, fog, specular, dither |
| `sim/ragepro/ragepro_3d_engine.{h,cc}` | `R3DEngine`: the consumer of the forwarded register stream (offset, value): keeps the 2D state a triangle uses (`DST_OFF_PITCH`, `DP_PIX_WIDTH`, scissors with the alias split, fog colour), feeds the decoder, draws each started triangle. `forwarded(off)` is the set the capture path must send |
| `sim/ragepro/hps/r3dbench.cc` | ARM benchmark / demo (Linaro 6.5, `-O3 -mcpu=cortex-a9 -mfpu=neon`, static): random triangles into a cached buffer or the VRAM DDR via `/dev/mem`, and a Gouraud + Z demo scene |
| `sim/ragepro/test_ragepro.cc` | +46 checks (146/146): 300 random triangles match the per-pixel definition exactly; diagonal split and an off-grid fan cover each pixel once with no gaps; Gouraud end points; flat shading; 1555/565/332/8888 packing; Z LESS/ALWAYS/NEVER and write enable; scissor; winding; zero area; VRAM bound; engine: alias split, trigger draws, strip via the duplicate window, `DONT_START_TRI` |

The arithmetic is a clean-room approximation (no golden vectors yet, § 6 step 2): coverage is exact for the stated
rule; colour/Z rounding, `LOG_MAX_INC_ADJ` and the Rage Pro's sub-pixel conventions are to be matched against real
driver streams later.

### 8.2 Capture path (implemented, branch `claude/ragepro-3d-gl`)

Every guest access to the card's PCI window (0x80000000-0x83FFFFFF) already goes through the core-1 firmware's
MMIO path (`bus_bm.cc`, H2F at PA + 0x40000000), so the capture needs **no RTL**. The logic is one header-only file,
`sw/g3cpu/platform/baremetal/r3d_capture.h`, shared by the firmware, the HPS daemon and the model test; the
firmware change itself is a few hooks in `bm_mister_read` / `bm_mister_write`, one 1 MB section in `mmu.c` and one
define in `memmap.h`.

| Piece | What it does |
|---|---|
| Ring | 1 MB at PA **0x3A100000** (after `G3_DISKBUF`, below the VRAM), Normal non-cacheable in the firmware, `/dev/mem` on Linux. LE words: firmware header (magic `R3DF`, epoch, size, write index, drops, waits, busy reads, active, snooped BAR0/BAR2), consumer header on its own line (magic `R3DH`, acked epoch, read index, heartbeat, tris, pixels), then 65,536 entries of {model offset, register value} |
| BAR decode | The firmware snoops the guest's Grackle `CONFIG_ADDR` / `CONFIG_DATA` writes to device 0x12 and keeps BAR0[31:24] and BAR2[31:12]. Register accesses: the top 2 KB of either BAR0 aperture or BAR2; model offset = `(pa & 0x7FF) ^ 0x400`. Value = `bswap32(bus data)` (bus data has the lowest byte most significant, `rtl/ragepro.v`); sub-dword writes merge into the shadow by lane |
| Forwarding | Every 3D register write (`is_3d`, = `RagePro3D::is_3d_reg`) goes into the ring. The 2D state a triangle uses (`CRTC_H_TOTAL_DISP`, `DST_OFF_PITCH`, the four scissors with the alias split, `DP_FRGD_CLR`, `DP_PIX_WIDTH`) is only kept in a shadow and pushed, if changed, right before the next 3D write: **a 2D-only guest (OS X) never writes the ring and never waits** |
| Hand-shake | Nothing is forwarded until a consumer has acked the firmware's epoch. At the first 3D write after the ack the firmware replays its shadow of every forwarded register written so far (no triggers, no duplicate windows), so a consumer that starts late or restarts gets the full state |
| Ordering | While entries are pending: writes that start a 2D operation or show VRAM (`DST_WIDTH`, `DST_HEIGHT_WIDTH`, `DST_X_WIDTH`, `DST_X_Y`, `DST_WIDTH_HEIGHT`, `DP_SET_GUI_ENGINE`, `HOST_DATA0-F`, `CRTC_OFF_PITCH`) and every framebuffer read or write wait until the ring is drained: blits, buffer swaps and CPU pixel accesses see the triangles |
| Busy | While pending, `GUI_STAT` reads engine active (bit 0) with the free FIFO entries [23:16] reduced by the ring fill, `FIFO_STAT` one used slot per 1/16 of the ring (bits 15 down): driver idle waits spin with interrupts on instead of blocking in the firmware |
| Failure | A consumer that makes no progress for 1 s while entries are pending, or clears its magic (`r3dd` on exit), is dropped: new epoch, ring emptied, `drops`++; the guest goes on without 3D (lost triangles, as on a hung card) until a consumer acks again |
| Consumer | `sim/ragepro/hps/r3dd`: maps the ring and the 6 MB VRAM, acks, runs `R3DEngine::write` per entry (up to 4096 a pass), `dsb`, stores the read index; polls while busy, sleeps 100 us-2 ms when idle; `-v` stats every 5 s |

Cost when no 3D is used: an inline PCI-window compare and, for card register writes, the decode and a shadow
store; no ring, no uncached access. Model test (`test_ragepro`, fake ring, consumer run from the firmware's wait
loop): late consumer and replay, barrier at a blit, busy reads, byte write merge, 2D state pushed before the next
3D write, ring wrap past 80k entries with the consumer only draining when the firmware waits, dead / returning /
quitting consumer. Every case compares the VRAM with the engine fed directly: identical.

**End-to-end test from Open Firmware** (`sim/ragepro/hps/r3dof.cc` prints the Forth and computes the expected
VRAM; board script `ctest.sh`): at the OF `ok` prompt the guest CPU maps the register page and writes the 3D
registers with `l!`: one large Gouraud triangle and a 1000-triangle loop into a 256 x 256 ARGB8888 target at VRAM
+ 4 MB. Results: § 8.4.

### 8.4 Board result (MiSTer2, 2026-12-26, run c2)

Test firmware = this branch's `jitrom` (box `~/w/r3dcap`), kit core 04089f83, OS X profile of `run_main.sh` stopped
at the OF prompt (`OFCMD`, `BOOT=hd`, private NVRAM and PRAM, the scratch `MacOSJaguar_ati.img` attached but not
read), `r3dd -v` on the HPS, `ctest.sh` typing `r3dof forth` over the OF serial console.

- The firmware snooped BAR0 = 0x82000000 from OF's PCI assignment (BAR2 is not assigned by OF); `r3dd` acked
  epoch 1 within a second of starting.
- **10,021 ring entries** (7 replayed / 2D state + 10 per triangle + the pushes) -> **1001 triangles, 161,808
  pixels**; the 256 KB VRAM dump equals `r3dof ref` (the same stream fed to `R3DEngine` on the Mac): **0 pixels
  differ**. No drops; one busy `GUI_STAT` read seen right after the loop (`-F0001` = active, FIFO free reduced).
- Guest side: OF's interpreted Forth issued the 1000-triangle loop (10,000 register writes) in **30 ms**.
- OF has no translation for PCI memory: the test maps the register page 1:1 first (`" map" mmuih $call-method`,
  WIMG I+G); without it every `l!` takes a DSI (run c1). The card itself master-aborts at the prompt (memory
  decode off, reads -1); the capture does not depend on it.
- Board hygiene: run c1 hung MiSTer2 at the Menu core load after the test (the script killed `run_main.sh` and
  loaded the core 5 s later while its readers were still exiting; power cycle). `ctest.sh` now waits for
  `run_main.sh` and checks no `g3disk` / `g3core` / `r3dd` is left before a core load; c2 came back to the Menu core
  cleanly. Kit files, OSD slots, CFG, MiSTer.ini and pram.bin md5s unchanged (checked before and after).
- Not measured yet: a real guest driver's stream (Mac OS 9 gate). The cost for a 2D-only guest: § 8.5.

### 8.5 Cost for a guest that never uses 3D (MiSTer2, 2026-12-26, run ab1)

Base firmware = the same tree without the hooks (box `~/w/r3dbase`, ad03acb2) against the capture firmware
(`~/w/r3dcap`, 2bde2044), kit core 04089f83, no `r3dd` running, alternating runs. Script `sim/ragepro/hps/abtest.sh`
(private kit folder `/media/fat/macg3/abkit` next to `p1/`, `NVSAVE=0`, private PRAM, copy-on-write disk: no kit
file, NVRAM or image written).

Open Firmware micro-benchmark (`bench.fs`): ms per 100,000 guest accesses from a Forth loop (the loop itself
included), 2 runs x 3 rounds per firmware:

| Access | Base | Capture | Hook cost |
|---|---|---|---|
| RAM store (loop cost) | 56-59 | 54-56 | none |
| 2D register store (DP_FRGD_CLR) | 150-151 | 167-173 | ~0.2 us per store (+11-15 %) |
| GUI_STAT load | 123-124 | 124-129 | 0-0.05 us |
| Framebuffer store | 74-75 | 77-81 | 0.03-0.07 us |

Mac OS 8.6 boot (`macos86_scsi.img.pristine`, copy-on-write), Finder seen by a 0.5 s low-memory poll, timed from
`bye`: base 26.3 / 25.6 / 25.3 / 25.6 s, capture 25.4 / 25.7 / 25.8 / 25.9 s, **mean 25.70 s both**. The
register-write cost is real but small next to the MMIO trap itself (~1.5 us per card register store) and does not
show at boot. With no consumer the firmware forwards nothing (ring `wr` 0, `drops` 0: the counter-zeroing fix holds
on the board).

### 8.3 HPS fill rate (MiSTer2, measured)

`r3dbench` on HPS core 0 (Linux sees one Cortex-A9 core; core 1 is the JIT), kit core 04089f83 loaded, no guest
running, board.lock held (`macg3/gl3d/hbench.sh`). Random right triangles with legs 8/32/128 px (28/496/8128
pixels), Gouraud, `vram` = the card's VRAM DDR at 0x3C000000 through `/dev/mem` (Linux maps it strongly-ordered
uncached), `mem` = a cached malloc buffer. Z = 16-bit Z read + test + write. Mpixel/s written, triangles/s:

| Target, format | no Z: 8 / 32 / 128 px legs | 16-bit Z: 8 / 32 / 128 px legs |
|---|---|---|
| VRAM, RGB565 | 2.5 / 8.1 / 15.5 Mpix/s (90k / 16k / 1.9k tri/s) | 1.4 / 4.0 / 7.7 Mpix/s (51k / 8.0k / 950 tri/s) |
| VRAM, ARGB8888 | 3.0 / 8.5 / 13.7 (108k / 17k / 1.7k) | 1.6 / 4.0 / 6.8 (55k / 8.0k / 835) |
| cached RAM, RGB565 | 3.6 / 8.3 / 14.0 | 3.0 / 10.3 / 16.6 |
| cached RAM, ARGB8888 | 3.5 / 11.8 / 24.7 | 2.9 / 9.3 / 14.9 |

How it got there (same machine, same scene): the first version (edge tests over the bounding box, 64-bit
accumulators, byte stores) gave 2-3.7 Mpix/s to cached RAM and 0.9-2.5 to VRAM; per-row exact spans with 32-bit
accumulators and one loop instance per format/Z mode gave 3-29 to cached RAM; drawing each span in a cached
buffer and moving it with `memcpy` (the Z span in, passing runs and the Z span out) brought VRAM up to the cached
figures without Z and to about half with Z (the Z read is the remaining uncached cost). A randomized test checks
the span solver against the per-pixel edge-function definition (300 triangles, slivers, scissors: 0 differences).

Reading: small triangles are bound by per-triangle setup (~10 us: doubles for 5 planes, three divisions per row),
big ones by fill. For comparison a real Rage Pro fills ~45-75 Mpixel/s and sets up roughly 1M triangles/s, so the
HPS engine is ~5-10x slower on fill and ~10-20x on setup. For the Mac OS 9 clients that is still useful: a QD3D
model of 1-3k triangles at 16 bpp with Z in a 640x480 window (~0.3 Mpixel of depth complexity 1) is ~20-60 ms a
frame. While a guest runs, core 0 is shared with `g3disk` and `MiSTer_MacG3` (g3disk polls: ~60 % of the core in a
busy 8.6 session), so expect less during disk activity.

**On-screen check (run g2, MiSTer2)**: Jaguar on the scratch `MacOSJaguar_ati.img` (as g1), at the desktop the
CRTC reads base 0x1400, pitch 1152, 32 bpp; `r3dbench demo 6 1 0 0 0x2347E0 1152` on the HPS drew a Gouraud
background quad and two Z-tested Gouraud triangles (16-bit Z, LESS) at (760, 500) straight into the live
framebuffer: 99,170 pixels, shown by the card's scanout next to the Finder (VRAM read back with `memdump`; the
Main_MiSTer screenshot command did not answer in this run). Scripted Shut Down 41 s, AXI errors 0; board back on
the Menu core, all kit/config md5s unchanged.

![HPS-drawn triangles on the Jaguar desktop](img/jaguar_hps_r3d_demo.png)

Headroom left (not done): fixed-point setup instead of doubles; NEON for 4 pixels at a time (colour planes and
packing); a cached VRAM mapping (a small kernel driver or `memremap` with explicit cache cleans before the
"drained" handshake) would remove the uncached Z read; a dedicated core is not available (core 1 runs the JIT).
