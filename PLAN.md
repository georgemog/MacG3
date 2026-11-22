# MacG3 — MiSTer Power Macintosh G3 (Beige, "Gossamer") core

**Approach:** the PowerPC 750 CPU is emulated in software on the DE10-Nano's ARM HPS, using PearPC's CPU core.
Everything else (memory controller/PCI host, I/O ASIC, interrupt controller, ADB/PRAM microcontroller, storage, video, sound)
is real hardware in the Cyclone V fabric. The Mac runs Apple's own ROM; no high-level emulated firmware. Graphics: ATI 3D Rage Pro
(the Beige G3's onboard chip) with up to 6 MB VRAM.

Reviewed: `github.com/sebastianbiallas/pearpc` @ `2e27a1f` (Jul 2026, PearPC 0.6pre, ~33 kLoC of CPU + device code
plus ~19 kLoC aarch64 JIT).

**Picking this up in a new session:** start with `docs/HANDOFF.md` (status, rules, ready-to-start briefs).

---

## 1. What PearPC gives us (and what it doesn't)

| PearPC part | Files | Use in this project |
|---|---|---|
| Generic PPC interpreter (G3/G4, FPU, AltiVec, MMU w/ BATs + hashed page table, TB/DEC) | `src/cpu/cpu_generic/*` (ppc_mmu 2.2k, ppc_fpu 1.4k, ppc_opc/alu/dec) | **Keep — this is the CPU.** Builds for ARMv7 as-is (portable C++). Disable AltiVec (750 has none). |
| aarch64 JIT | `src/cpu/cpu_jitc_aarch64` | Reference only. HPS is Cortex-A9 = **ARMv7 (32-bit)**, so this can't run there. **Basis for the ARMv7 JIT** (Track C, starts early): reuse translation-cache/dispatcher design and the lock-step validator. |
| x86/x86_64 JITs | `cpu_jitc_x86*` | Not used. |
| CPU→bus seam | `io/io.h` `io_mem_read/write{,64,128}`, `ppc_mmu.cc` (`gMemory`, `gMemorySize`) | **The cut line.** Everything below `io_mem_*` gets replaced by FPGA. |
| Interrupt seam | `ppc_cpu_raise_ext_exception()` / `cancel` called from `io/pic/pic.cc` | Replaced by FPGA IRQ line state. |
| HLE Open Firmware (C++ Forth/FCode, device tree, BootX/yaboot loader) | `io/prom/*` (~8k lines) | **Drop.** Runs firmware in host code, violates "only CPU emulated". Real Apple ROM replaces it. Keep only for bare-metal test ELFs during bring-up. |
| Magic opcodes (`0x00333301..04`, PROM trap, `sc` gcard OSI hook) | `ppc_dec.cc`, `ppc_opc.cc:770` | Drop from production build; keep `0x00333303/04` for test ELFs. |
| Devices: Heathrow PIC, Cuda/ADB, NVRAM, MacIO DBDMA (partial), CMD646 IDE, gcard, RTL8139/3c90x, USB stub | `io/pic`, `io/cuda`, `io/nvram`, `io/macio`, `io/ide`, ... | **Behavioural spec only** for RTL. PearPC's machine is a *virtual* Mac (fake framebuffer card, CMD646 IDE, HLE OF) — it cannot boot a real ROM, so its device set is incomplete. Its ATA/ATAPI command state machine is reusable for Heathrow ATA; its CMD646 PCI/PRD DMA front end is not. |
| Test ELFs + lock-step validation hooks (`gIOReadReplay`, `test/`) | `test/` | Reuse for CPU regression on ARM and in co-sim. |

Useful coincidence: PearPC's address map is already Grackle-era Mac shaped — Grackle-style PCI config at `0xFEC00000/0xFEE00000`,
Heathrow-class MacIO (PIC `+0x00`, Cuda `+0x16000`), PCI mem at `0x80000000`. The real Beige G3 ROM programs Heathrow's
BAR to `0xF3000000` (Phase 1 trace, `docs/phase1.md` §4b).

## 2. Target machine

**Power Macintosh G3 desktop/minitower (Beige, "Gossamer", 1997–99)**, with its onboard **ATI 3D Rage Pro**.

**Decision (2026-11-11): Beige G3 + Rage Pro**, replacing the B&W G3 + Rage 128 choice of 2026-11-10. Reasons:

| | **Beige G3 — CHOSEN** | Blue & White G3 (was chosen) |
|---|---|---|
| Firmware | **Old World 4 MB ROM**: Toolbox + OF 2.0f1 in ROM. Boots Mac OS straight from ROM | New World: 1 MB boot ROM (OF 3) must drive ATA, read HFS+ and load the "Mac OS ROM" file before any Toolbox runs |
| ROM in hand | **Yes**: `79D68D63` (user-supplied, never committed). Already runs on the board to Cuda/AWACS (Phase 1) | No dump available |
| Chipset | Grackle + **Heathrow** (PIC, DBDMA, ESCC, **ATA**, MESH SCSI, SWIM3, AWACS-interface sound) + Cuda/ADB | Grackle + Paddington + CMD646 ATA + OHCI USB + FireWire |
| Input | **ADB** keyboard/mouse via Cuda: MiSTer USB HID → ADB on the HPS side | USB expected (one ADB port) |
| Video | **ATI 3D Rage Pro** (Rev B/C onboard; Rev A had Rage II+), 2 MB SGRAM, 6 MB max. FCode/driver support in the ROM (`ATY,mach64_3DUPro`, `ATY,mach64_3DU`) | Rage 128 GL, 16 MB |
| Bus / timebase | 66.8 MHz → TB 16.7 MHz | 100 MHz → TB 25 MHz |
| OS range | Mac OS 8.0–9.2.2; Mac OS X 10.0–10.2.8 officially | Mac OS 8.5.1–9.2.2, Mac OS X 10.0–10.4 |
| RTL size | Smaller: no USB/FireWire/CMD646, Rage Pro 2D is simpler than Rage 128 | Larger |

What is given up: Mac OS X 10.3/10.4, USB and FireWire. Firmware and OS stay user-supplied (ROM image + Mac OS install
media). One ROM (`$77D` family) covers all three Beige revisions; the RTL models the Rage Pro (Rev B/C) board.

Hardware to build in RTL:

| Block | Real part | Function |
|---|---|---|
| Host bridge / memory ctrl | Motorola MPC106 **Grackle** | PCI config space (Map B, `0xFEC00000/0xFEE00000`), PICR1/PICR2, MCCR memory-config regs the ROM probes for RAM sizing, ROM decode `0xFFC00000–0xFFFFFFFF`, PCI arbitration |
| I/O ASIC | Apple **Heathrow** (PCI dev 0x10, BAR `0xF3000000`) | PIC (2×32 sources, mask/clear at `+0x24/+0x28`), feature control (`+0x38`), **DBDMA** engine, ESCC serial (Z85C30, `+0x13000`), sound DMA, NVRAM, VIA (`+0x16000`) |
| ATA | **Heathrow ATA** (`/pci/mac-io/ide@20000`) | ATA/ATAPI taskfile, PIO + multiword DMA through a DBDMA channel; HDD + CD-ROM. Command state machine from PearPC `ide.cc`/`cd.cc` |
| ADB/PRAM/RTC/power | **Cuda** (68HC05) via 6522 VIA | ADB kbd/mouse, PRAM, RTC, power/reset, I²C. Do behaviourally from PearPC `cuda.cc` + Linux `via-cuda.c`; option later: real HC05 core + dumped firmware |
| Video | **ATI 3D Rage Pro**, 6 MB VRAM | See §2a |
| Sound | AWACS-interface codec at Heathrow `+0x14000` (Burgundy/Screamer class: confirm part from ROM device tree) + sound DBDMA | 16-bit stereo out → MiSTer audio; input optional |
| Stubs | MESH SCSI (`/pci/mac-io/mesh`), SWIM3 floppy, Ethernet (none onboard) | "No device" behaviour so ROM/OS probes finish |

### 2a. ATI 3D Rage Pro, 6 MB VRAM

- **PCI function:** vendor `0x1002`, Rage Pro device ID/revision as the Beige board reports them (take from the ROM's
  device tree / FCode match, `ATY,mach64_3DUPro`). Mach64-family layout: BAR0 = 16 MB aperture (two 8 MB halves,
  little- and big-endian views of the framebuffer, with the register block at the top of each half), BAR1 = I/O,
  BAR2 = register block. Exact offsets from Linux `atyfb` and the Rage Pro register reference.
- **Register model** (ref: Linux `atyfb` (mach64), XFree86 `ati`/`mach64` driver, DingusPPC `atirage` model):
  CRTC_H/V_TOTAL_DISP, SYNC_STRT_WID, CRTC_OFF_PITCH, CRTC_GEN_CNTL (pixel depth), DAC (DAC_W_INDEX/DAC_DATA/DAC_CNTL,
  256-entry palette), PLL via CLOCK_CNTL indirect registers, MEM_CNTL + CONFIG_STAT0 (report SGRAM, 6 MB), GEN_TEST_CNTL,
  BUS_CNTL, hardware cursor (CUR_*), CRTC_INT_CNTL (VBLANK IRQ → PIC), DDC/monitor sense (fake), scratch registers.
- **2D GUI engine** (Mac OS ATI driver accelerates QuickDraw): solid fill, screen→screen blit with ROP (DP_MIX),
  host-data blits via HOST_DATA (mono expand, colour), clipping (SC_*), FIFO_STAT/GUI_STAT idle. Trace which engine
  paths the Mac OS driver issues before building them.
- **3D setup engine, texturing, Z, scaler/overlay:** post-v1 (Phase 5b). In v1, report idle/absent cleanly so
  RAVE/QuickTime fall back to software. Identity must still be exact: drivers read `CONFIG_CHIP_ID`, the ASIC
  revision (DingusPPC uses `0x5C`, R3B/D/P-A4 UMC) and `CONFIG_STAT0`/memory config before they enable 3D, and wrong
  values cause a silent software fallback.
- **Method: software model first, RTL second.** A C++ Rage Pro model (`sim/ragepro/`) is the golden reference.
  It backs the `pearpc_legacy`/`verilator` test benches before the RTL exists, and the RTL is checked against it
  register-for-register and pixel-for-pixel in Verilator. Start from DingusPPC `devices/video/atirage.cpp`
  (PCI identity, ASIC ID, PLLs, CRTC, start of the 2D engine; ~1.5k lines) as behaviour reference. Register map
  from Linux `include/video/mach64.h` and Xorg `atiregs.h`. **Licence:** DingusPPC is GPL-3.0, while PearPC is
  GPL-2.0, so DingusPPC code is not linked into g3cpu. The model is written fresh, with DingusPPC as reference and
  as a separate trace-diff emulator (see §7).
- **FIFO and status:** `FIFO_STAT` (128-entry command FIFO on the Rage Pro) and `GUI_STAT` busy/idle must behave
  plausibly in both the model and the RTL, because every driver polls them; wrong timing hangs drivers or corrupts their state.
- **VRAM backing = DDR3** (decided 2026-11-22, `docs/phase5.md` "VRAM backing"): 6 MB at DDR PA `0x3C000000`
  on the f2sdram `DDRAM_*` port, no SDRAM board needed. The SDRAM-board text below was the original plan.
- *(original plan)* VRAM backing = MiSTer SDRAM add-on board (dedicated, no DDR3 contention, deterministic scanout). 6 MB is the
  Beige maximum; the controller is sized for 8 MB (Rage Pro limit) so the size is a build/config option.
  - Bandwidth: 16-bit SDRAM @ ~133 MHz ≈ 266 MB/s peak. 1024×768×16bpp@60 = ~94 MB/s scanout → fine;
    1024×768×32bpp ≈ 189 MB/s → too tight with 2D engine and CPU traffic. v1: 32 bpp up to 800×600, 16 bpp up to
    1024×768 (filter the mode list via monitor sense/DDC).
  - Option: DDR3-backed VRAM (FPGA DDR region) for higher 32 bpp modes, selectable at synthesis.
  - CPU access path: ARM writes go over H2F full bridge as posted 64-bit writes (fast enough); ARM reads are slow
    (~µs). The Rage Pro driver uses the 2D engine for most QuickDraw work; measure framebuffer-read hot spots.

## 3. System architecture on DE10-Nano

**Two run configurations (decided 2026-11-10 after `docs/baseline.md` "Bare-metal option"):**

| | **Product: bare-metal on core #1** | **Development/test: Linux process** |
|---|---|---|
| How it runs | Core's `MacG3.txt` boots Linux with `maxcpus=1` (one board restart on core load); a Main_MiSTer support module loads the `g3cpu` firmware image and starts it on core #1 (system-manager CPU1 start address + reset manager), as BigMig/Emu68-A964 does | `g3cpu` userland process pinned to CPU0 (Main_MiSTer pins itself to CPU1) |
| Guest RAM | DDR carve-out mapped write-back cacheable in g3cpu's own MMU tables | `g3mem` kernel module (`remap_pfn_range`, cacheable) or `malloc` |
| Host endianness | **BE8** candidate: big-endian guest RAM needs no `REV` (decide after Phase 1b measurement) | little-endian, `LDR+REV` |
| Scheduler/tick | none: core #1 runs only g3cpu | Linux tick on the CPU (no `isolcpus` on the stock cmdline) |
| Console/debug | UART, JTAG | gdb, `perf`, qemu-arm CI, lock-step validator, `pearpc_legacy` test bench |

Both share the CPU core, the JIT and the `BusBackend` (`mister` backend). Everything that needs an OS (RAM mapping,
ROM loading, console, start-up) sits behind a small **platform layer** (`platform/linux`, `platform/baremetal`); the CPU
core and the JIT hot path contain no syscalls, `mmap` or `/dev/mem`.

```
  HPS (Cortex-A9 ×2, 800 MHz, Linux)                      FPGA fabric (Cyclone V 5CSEBA6)
 ┌───────────────────────────────────────┐               ┌───────────────────────────────────────┐
 │ core1 (bare-metal g3cpu firmware;      │  H2F AXI      │ bus bridge: AXI slave → PPC 60x-like   │
 │   dev build: Linux process on CPU0)    │  seam         │ internal bus (BE byte lanes)           │
 │   ppc750 emulator (PearPC CPU + JIT)   │──────────────▶│                                        │
 │   - RAM/ROM: direct pointers           │  MMIO for     │   Grackle │ Heathrow (PIC, DBDMA, ATA,  │
 │   - MMIO: volatile bridge loads/stores │  all I/O +    │   ESCC, sound, NVRAM) │ Cuda+VIA        │
 │   - IRQ: polls cached shared word      │  VRAM aperture│   Rage Pro (regs, CRTC, 2D engine)      │
 │ core0: Linux (maxcpus=1) + Main_MiSTer │◀──────────────│ IRQ mirror → writes line state to DDR   │
 │   ⇄ core1 via shared uncached mailbox  │               │                                        │
 └──────────────┬────────────────────────┘  F2H→ACP      │ DMA masters (DBDMA: ATA, sound, SCC;    │
                │ L1/L2 (SCU)               (coherent)    │   Rage host-data) via F2H AXI → ACP     │
        ┌───────▼──────────────────────────────────────┐ │ Rage Pro ⇄ SDRAM board: 6 MB VRAM       │
        │ DDR3 1 GB: guest RAM (BE), ROM copy          │◀┤ hps_io: disk images, OSD, input, ROM    │
        └──────────────────────────────────────────────┘ └───────────────────────────────────────┘
```

Key decisions:

1. **Guest RAM lives in HPS DDR3, cacheable for the ARM.** RAM access is the emulator's hot path; anything slower than
   a cached load kills performance. Reserve 64–256 MB in the MiSTer FPGA DDR region. Product: map it write-back
   cacheable in the bare-metal firmware's own page tables. Dev build: map it through the `g3mem` kernel module
   (plain `/dev/mem` is uncached on ARM: 2.7 vs 6.8 MIPS, Phase 0). Point `gMemory` at it. Byte order stays
   big-endian in memory (PearPC already does this), so FPGA DMA sees native Mac byte order; on a BE8 host the
   emulator then needs no byte swaps at all.
2. **All DMA masters go through the ACP** (F2H AXI → Accelerator Coherency Port) so DBDMA descriptor fetches, ATA
   buffers, sound and 2D-engine reads/writes are coherent with the A9 caches. No software cache maintenance.
3. **6 MB VRAM in DDR3** (PA `0x3C000000`, f2sdram `DDRAM_*` port; decided 2026-11-22, was the SDRAM module),
   owned by the Rage Pro block (scanout, 2D engine, CPU aperture). ARM reaches it through the H2F bridge and the
   card (posted writes); the HPS can also read the region directly (VRAM dumps).
4. **ROM copied to DDR at boot** and fetched directly by the emulator (ROM code is hot): 4 MB at `0xFFC00000`.
   Grackle still decodes ROM space for completeness; writes go to FPGA.
5. **Everything else is MMIO over the H2F bridge.** A single `bus_read/bus_write(pa, size)` replaces
   `io_mem_read/write`: a translation table maps guest PA windows (PCI mem `0x80000000+`, MacIO `0xF3000000+`,
   Grackle config `0xFEC00000/0xFEE00000`) into the bridge window; strongly ordered, sized accesses, byte lanes
   presented in PPC order. Unmapped/ master-abort → FPGA returns error → emulator raises machine check (matches
   PearPC's `ppc_machine_check_exception`).
6. **Interrupts without syscalls:** Heathrow PIC output (and Cuda/NMI) is mirrored by the FPGA into a 32-bit word in
   coherent DDR via ACP. The emulator polls it once per dispatch block (a cached load) and calls
   `ppc_cpu_raise/cancel_ext_exception`. No Linux IRQ path, and it works the same bare-metal (no GIC routing needed;
   Linux owns the GIC distributor).
7. **Timebase/decrementer stay in the CPU emulator** (they are CPU-internal on a 750), paced to ARM wall clock at
   bus/4 (Beige G3: 66.8 MHz bus → 16.7 MHz TB). Source: the Cortex-A9 **global timer** (MMIO in the SCU private region,
   readable with plain loads bare-metal; dev build reads it via a mapping or falls back to `clock_gettime`). The A9
   has no `CNTVCT`. A free-running FPGA counter exported via MMIO is the fallback if drift shows up.
8. **Disk images via standard MiSTer `hps_io` sector interface**, serviced by Main_MiSTer — FPGA ATA controller
   requests sectors like every other MiSTer core. The emulator does no file I/O.
9. **Launch:** a small Main_MiSTer support module (`sw/main_support`) loads the boot ROM into the carve-out, loads the
   `g3cpu` firmware image and starts core #1 when the core loads (product), or spawns the `g3cpu` process on CPU0
   (dev). Core 0 keeps Linux + Main_MiSTer for OSD, input, disk I/O. Core 0 ⇄ core 1 talk through a few shared
   uncached mailbox pages (settings, status, doorbells, log ring), as BigMig does.
10. **FPGA seam:** start from BigMig's `sys/` changes that enable the H2F AXI bridge at 0xC0000000 (stock MiSTer
   leaves it unused) and its `seam.sdc`. Avoid ARM clock changes while running: BigMig reports the 6.18 kernel's
   CPU-frequency driver gates the bridge clock (fine on the current 5.15.1).

## 4. Repository layout

```
MacG3/
  rtl/            grackle, heathrow (pic, dbdma, escc, ata, sound, nvram, mesh/swim3 stubs), cuda_via, rage_pro (+ sdram vram ctrl), bus_bridge, irq_mirror
  sys/            MiSTer framework (from Template_MiSTer)
  MacG3.qpf/.qsf  Quartus 17.0 project (built on build box)
  sw/g3cpu/       Emulator: PearPC fork (git submodule) + bus backends + cpu_jitc_armv7 + platform/{linux,baremetal}
  sw/kernel/g3mem/ Linux module: cacheable mapping of the guest-RAM carve-out (dev build)
  sw/main_support/ Main_MiSTer patch (launch g3cpu, ROM/disk mounting)
  sim/            Verilator co-sim: PearPC CPU + Verilated FPGA peripherals in one process
  tests/          PPC test ELFs, ROM boot milestones, trace compares
  docs/           register maps, memory map, references
```

## 5. Phased plan

**Assumption (2026-11-10): the PearPC interpreter on a Cortex-A9 is too slow for a usable Mac, so an ARMv7 JIT is
on the critical path from the start.** Work runs in two parallel tracks once the bus seam (Phase 1) exists:

- **Track C (CPU, software):** Phase 1b bare-metal firmware, then ARMv7 JIT, Phase J1–J5. Developed and tested against PearPC's own legacy device
  models (used only as a test bench, never in the product), so it does not wait for any RTL.
- **Track H (hardware, RTL):** Phases 2–6, developed in Verilator co-sim with the interpreter, then on MiSTer.

The interpreter stays as the reference model: lock-step validation of the JIT, fallback for not-yet-translated
opcodes, and the CPU used in Verilator co-sim (deterministic, easy to debug). The JIT is required by the Phase 4 exit
(Mac OS boot on hardware).

```
wk:      0    4    8    12   16   20   24   28   32   36   40
Phase 0  ██
Phase 1    ██
Phase 1b      ███ (bare-metal core #1, parallel with J1)
Track C       J1──J2────J3────J4──────J5 (tuning, ongoing) ───────▶
Track H       2 co-sim/chipset ──────3 HW──4 storage──5 Rage Pro ─────6 input/sound
                                                 ▲ JIT required here (Mac OS boot)
```

### Phase 0 — Baselines & JIT feasibility (1–2 wks)
- Fork PearPC as submodule. Build generic CPU core for `arm-linux-gnueabihf` (MiSTer toolchain), `--enable-cpu=generic`,
  headless (strip SDL UI).
- Run `test/` ELFs and a CPU benchmark on DE10-Nano with guest RAM in an `mmap`'d `/dev/mem` DDR region.
- Measure: interpreter guest MIPS on A9 (baseline the JIT must beat); H2F MMIO read/write latency; ACP DMA throughput.
- JIT feasibility micro-benchmarks on A9: cost of `__clear_cache` after code emit, branch-to-generated-code overhead,
  `REV`/`REV16` byte-swap load/store sequences, VFP double throughput, executable `mmap` (W^X handling) on MiSTer kernel.
- **Exit:** numbers in `docs/baseline.md`; JIT performance target fixed (see J5).
- **Result (done 2026-11-10, `5847560`):** interpreter **6.83 guest MIPS** (≈1/40–1/60 of a real 750); `/dev/mem` mapping of
  reserved DDR is **uncached** (2.7 MIPS, ~150 ns/access) → needs a kernel driver; Main_MiSTer pins itself to CPU1;
  `__clear_cache` ≈3.1 µs/KB + 2.4 µs/call; C dispatcher ≈28 cyc/block vs ≈11 linked; `REV` cheap; no FMA confirmed.
  H2F latency and ACP throughput not measured (need test core → Phase 3). See `docs/baseline.md`.

### Phase 1 — Emulator refactor: cut at the bus, JIT-ready (1–2 wks)
- Introduce `BusBackend` interface: `read(pa,size)`, `write(pa,data,size)`, `write_burst()` (posted VRAM aperture
  writes), `poll_irq()`, `ram_ptr`, `rom_ptr`.
  Backends: `pearpc_legacy` (existing devices — JIT test bench + regression), `verilator`, `mister`.
- Route `io_mem_*`, `gMemory`, PIC raise/cancel through it. Fast path for RAM unchanged.
- **No Linux assumptions** in the CPU core, `BusBackend` MMIO paths or JIT ABI: no syscalls in the hot path, no
  `mmap`/`/dev/mem` in the core; RAM/ROM providers and start-up behind the platform layer (Linux implementation now,
  bare-metal in Phase 1b). Endianness-neutral memory access macros so a BE8 host build drops the swaps.
- **`g3mem` kernel module** (from Phase 0 finding; dev/test configuration — the product maps the carve-out itself): maps the FPGA-reserved DDR guest-RAM region into `g3cpu` as normal
  write-back cacheable memory (`remap_pfn_range`), exposes its PA for the FPGA's ACP master. Built against the MiSTer
  kernel (5.15.1, Arm GNU 10.2). Fallback: CMA-backed buffer after raising `mem=`. Exit check: interpreter on the
  mapping matches `malloc` speed (≈6.8 MIPS).
- **CPU core placement (dev build):** Main_MiSTer pins itself to CPU1; run `g3cpu` on CPU0. Record
  `isolcpus`/`nohz_full` findings for the dev build only — the product sidesteps them (`maxcpus=1`, bare-metal core #1).
- **Define the JIT ABI up front** so both CPU cores and both run configurations share it: soft-TLB layout (EA page →
  host pointer, separate R/W/X, IO marker bit), C slow-path helpers (`mmu_walk`, `bus_read/write`, `raise_exception`),
  IRQ poll word address, timebase source (A9 global timer), host byte order (LE+`REV` or BE8 plain loads).
- Remove HLE PROM / OSI / gcard paths from the production build (HLE PROM stays in `pearpc_legacy` test bench only);
  reset vector `0xFFF00100` into real ROM; PVR = real 750 (`0x00080202`); HID0/HID1/L2CR/ICTC/THRM as the ROM expects
  (L2CR probe must succeed or be faked sensibly).
- **Exit:** test ELFs pass on `pearpc_legacy`; emulator starts executing the boot ROM and logs first MMIO accesses.
- **Result (done 2026-11-11, `docs/phase1.md`):** 11/11 test ELFs; Beige G3 ROM `79D68D63` runs from `0xFFF00100`
  through Grackle, Heathrow and Cuda set-up on the `null` backend; g3mem = malloc = 6.83 MIPS.

### Phase 1b — Bare-metal g3cpu on core #1 (2–4 wks, Track C, parallel with J1)
Product configuration from `docs/baseline.md` "Bare-metal option" (after Emu68-A964 / BigMig).
Task-level plan, core-reservation mechanism, carve-out map and mailbox protocol: `docs/phase1b_plan.md`.
- **Freestanding CPU core build:** replace `String`, `gConfig`, `ht_printf`, `sys_mutex`, C++ exceptions and libc
  file/thread use in the CPU core + `mister` backend (tiny-stl / tlsf-style allocator, as Emu68). The Linux build
  stays the development, CI, lock-step and `pearpc_legacy` target.
- **`platform/baremetal`:** start-up on core #1, own MMU tables (carve-out write-back cacheable, H2F seam at
  0xC0000000 strongly ordered, mailbox pages uncached, everything else trap), L1/L2 maintenance, UART console,
  A9 global timer, exception vectors for aborts.
- **Big-endian (BE8) host build** of the interpreter: `sysendian.h` has the hooks but is untested on BE. Keep an LE
  bare-metal build too, to compare.
- **Boot path:** `MacG3.txt` with `maxcpus=1`; Main_MiSTer support module loads ROM + firmware image into the
  carve-out and releases core #1; mailbox protocol (status, log ring, stop/reset doorbell).
- **Exit:** `test_bench.elf` runs bare-metal on core #1 with cached carve-out RAM and reports MIPS over UART/mailbox:
  **≥ 6.83 MIPS** (the Linux `malloc` figure), LE and BE8 numbers recorded; 11 `test/` ELFs pass bare-metal.
  Decide BE8 vs LE for the JIT (open decision 4).
- **Result (done 2026-11-12, `docs/phase1b.md`; hotplug dev path and product boot with `maxcpus=1` via `MacG3.txt`):** `test_bench.elf`
  bare-metal on core #1 **7.54 MIPS LE, 7.79 MIPS BE8** (Linux process 6.83); **11/11 test ELFs bare-metal, LE and
  BE8**; Beige ROM MMIO trace identical to the Linux build. PearPC core freestanding via patches 0012–0017; BE8 needed
  no core patch. Decisions: **BE8 for the product firmware** (LE for the Linux dev build, one emitter macro);
  **bare-metal core #1 confirmed**. The MiSTer Menu core zero-fills DDR 0x24000000–0x3FFFFFFF, so it must never run
  with the firmware (no Menu-core placeholder `MacG3.rbf`).

### Track C — ARMv7 JIT (`cpu_jitc_armv7`), 12–16 wks, starts after Phase 1

Basis: PearPC `src/cpu/cpu_jitc_aarch64` (~19k lines: `jitc.cc` translation cache/dispatcher, `aarch64asm.cc` emitter,
`jitc_mmu.S`, `jitc_debug.cc` lock-step validator, per-group `ppc_*.cc` translators). Keep its structure and
translation-cache design; rewrite the emitter and register model for 32-bit ARM.

**Before J1 (≤ 1 wk): evaluate Emu68-A964's approach** — it keeps Emu68's translator written against an A64 encoder
interface and implements that interface in A32 (`shims/` single instructions, `emit/` sequences, `superinc/`
encoder headers). Applied to `cpu_jitc_aarch64` this could replace "rewrite the emitter" with "implement the encoder
interface in A32", leaving the 31→16 register mapping as the hard part (their allocator is one solution). Only
MPL-2.0 files may be reused; Emu68-A964's GPL-3.0-or-later files (ZZ9000, uaesnd, `a3d_be_soft.c`) stay out.

Design:
- **ISA mode:** ARM (A32) encodings first — simpler emitter, A9 runs them well. Thumb-2 later only if I-cache pressure
  shows up in profiles.
- **Registers:** 16 ARM GPRs vs 32 PPC GPRs. Pin `r11` = `&gCPU`, `r10` = soft-TLB base; block-local allocator caches
  the hot PPC GPRs in `r4–r9`, spills at block exits/helper calls. PPC CR field compares map onto ARM NZCV for
  cmp+branch fusion; XER[CA] onto ARM C flag where it stays live.
- **Translation unit:** per guest 4 KB physical page, basic blocks within it, direct block linking (patched branches),
  indirect branches (`bclr`/`bcctr`) via small hash lookup.
- **Memory fast path:** inline soft-TLB probe → host pointer → `LDR`+`REV` on an LE host, plain `LDR` on a BE8 host
  (guest RAM stays big-endian). Miss, IO, or unaligned-cross-page → C helper (BAT/page-table walk, bus backend for
  MMIO). Guarded/IO pages never cached in TLB.
- **Self-modifying code:** write-protect translated pages in the soft-TLB (store path checks a "has code" bit),
  invalidate page translations on hit; `icbi`/`isync` also invalidate. `__clear_cache` after each emit batch.
- **FPU:** PPC FPRs held in memory with VFPv3-D32 (32 × double regs) used as a block-local cache. Cortex-A9 has
  **no fused multiply-add** (VFPv3, not VFPv4): `fmadd`/`fmsub` emitted as mul+add by default (rounding differs by
  ≤1 ulp), with an optional precise mode calling a soft-float helper. FPSCR flags computed lazily; rounding mode
  mirrored into ARM FPSCR. No paired-single, no AltiVec (750).
- **Exceptions/timers:** precise exceptions via PC reconstruction tables per block; IRQ word and DEC/TB checked at
  block exits and backward branches; TB/DEC from ARM global timer.
- **Supervisor ops:** `mtmsr`, `rfi`, `mtsr`, `mtsdr1`, BAT writes, `tlbie`, `sync` → flush soft-TLB / translation
  context as needed (translations keyed by MSR[IR/DR/PR] context).
- **Fallback:** any untranslated opcode emits a call to the interpreter's handler for that instruction, so the JIT
  can grow incrementally while always running full workloads.

**Translation offload options (evaluated 2026-11-16; baseline stays the soft-TLB above):**
- **Rejected — FPGA as TLB/page-table walker.** Every lookup would be a strongly-ordered H2F read (est. 150–300 ns ≈
  120–250 A9 cycles, CPU stalled) against a ~7–9 cycle inline soft-TLB hit. A miss-only walker also loses: guest
  PTEs live in A9-cached DDR (F2SDRAM not coherent; ACP or flushes on every PTE write needed), R/C-bit updates have
  the same problem, the ARM waits anyway, and a warm software walk is ~50–200 cycles on rare misses.
- **Option A (J5) — A9 MMU "fastmem" (Dolphin-style), bare-metal only.** Core #1 owns its page tables: map guest EA
  pages directly into a host VA window with ARM 4 KB descriptors, so loads/stores become plain `LDR`/`STR` (+`REV` on
  LE) with no inline probe. Miss → data abort → handler walks BAT/hashed page table, installs the descriptor,
  retries. Translated-code pages mapped read-only give SMC detection via permission faults (replaces the per-store
  "has code" check). MMIO/guarded pages left unmapped → fault to the bus slow path. Costs: guest uses all 4 GB of EA,
  so only a partial window fits (soft-TLB fallback outside it, or LPAE); abort ≈ few hundred cycles, so miss-heavy
  pages hurt; `mtsr`/`mtsdr1`/`tlbie`/BAT writes need ARM TLB maintenance (use ASIDs per MSR context). Not usable in
  the Linux-process build. Measure against the J2 soft-TLB before committing.
- **Option B (with DBDMA, Phase 3/4) — FPGA DMA dirty-page tracking.** Emulated devices (DBDMA → disk, ethernet,
  audio) write guest RAM from the fabric (ACP), invisible to the JIT's store-path SMC check. The FPGA keeps a
  per-4 KB-page written bitmap (plus a "has code" mask the JIT sets) and raises an IRQ when DMA lands on a code page;
  the JIT invalidates only those translations. CPU stores still never pass through the fabric, so CPU-side SMC
  detection stays on the ARM.

Test bench: `pearpc_legacy` backend running headless on the DE10-Nano as a Linux process (serial console, no UI),
plus `qemu-arm` on the Quartus/Linux box for fast CI of correctness (not performance). Lock-step mode (adapted
`jitc_debug.cc`) compares JIT state with the interpreter after every block. Performance gates (J2, J5) are measured
in the product configuration (bare-metal core #1) once Phase 1b exits; Linux-process numbers are recorded alongside.

| Stage | Content | Exit |
|---|---|---|
| **J1** (3 wks) | ARM emitter, dispatcher, translation cache, integer ALU/logic/rotate, branches, CR ops; everything else via interpreter fallback | `test/` ELFs pass; lock-step clean over 10⁹ instructions |
| **J2** (3 wks) | Load/store fast path + soft-TLB, string/multiple ops, `lwarx/stwcx.`, SMC invalidation, direct block linking + inline indirect-branch hash (no C dispatcher round trip), batched `__clear_cache` | Linux PPC (PearPC legacy) boots to shell over serial on DE10-Nano; **≥ 25 MIPS** on `test_bench.elf` |
| **J3** (3 wks) | VFP FPU translation, lazy FPSCR, precise-FMA option; CR/XER flag fusion | FP test suite (e.g. TestFloat-style vectors, PearPC `test/`) matches interpreter |
| **J4** (3 wks) | Supervisor/MMU completeness, precise exceptions, DEC/IRQ timing, MMIO helper path through `BusBackend` | Mac OS X 10.2 / Darwin boot in `pearpc_legacy`; 24 h lock-step soak without divergence |
| **J5** (ongoing) | Register caching, hot-path tuning with `perf` (Linux build), Thumb-2 evaluation, MMIO shadow-page integration, PL310 L2 way lock for the translation cache (bare-metal; BigMig reports ≈18%), evaluate A9-MMU fastmem (Option A above) | **≥ 60 guest MIPS** on `test_bench.elf` (≈9× interpreter), stretch 100 MIPS (set by Phase 0) |

Integration: Phase 3 hardware bring-up may start on the interpreter; JIT (J4 level) switched in for Phase 4 so
Mac OS boots on real hardware at usable speed. Interpreter remains selectable from the OSD for debugging.

### Phase 2 — Co-sim + core chipset RTL → ROM POST and boot-device search — POST + OF `ok`/`printenv` on ESCC in sim; boot-device search blocked (Mac OS low memory unmapped after `bye`, see `docs/phase2.md` §6)
- `sim/`: Verilator model of the FPGA top (bus bridge + peripherals), linked into the emulator via `verilator` backend
  (interpreter CPU for determinism). DMA masters write a C++ RAM model shared with the CPU. Trace logging of every MMIO access.
- RTL, in the order the Beige ROM touches them (Phase 1 trace): Grackle (config regs, PICR1/2, power management,
  MCCR memory-config, error regs) → ROM decode → Heathrow config/BAR, feature control + **PIC** (spec: PearPC `pic.cc`)
  → **Cuda/VIA** (spec: PearPC `cuda.cc`: VIA shift-register handshake, ADB, PRAM, RTC, autopoll) → AWACS codec
  register ready/busy → NVRAM → **ESCC** (polling mode minimum) → **DBDMA** core → stubs for MESH, SWIM3 and the Rage
  Pro PCI config so the probes finish.
- Diff MMIO traces against a reference emulator running the same ROM to find where behaviour diverges: DingusPPC
  (`machines/machinegossamer.cpp`, which runs the Beige ROM with Grackle, Heathrow, `viacuda`, `dbdma`, `awacs`,
  `mesh`, `swim3`, `atirage`; its `zdocs/developers/*.md` notes are per-device references). Run it as a separate
  program (GPL-3.0, so it is not linked into g3cpu).
- **Exit:** in sim, the ROM passes POST (no error beep), the Toolbox starts and searches for a boot device; OF 2 `ok`
  prompt on ESCC serial with NVRAM `auto-boot? false`; PRAM/RTC work.

### Phase 3 — Hardware bring-up on MiSTer (2–4 wks, Track H)
- Template_MiSTer integration: H2F AXI slave bridge (start from BigMig's `sys/` seam + `seam.sdc`), F2H→ACP master
  port + arbiter, IRQ mirror, SDRAM-board controller (VRAM) with arbitration: scanout > 2D engine > CPU aperture.
- HPS side: carve-out reserved, `g3cpu` with `mister` backend — first as a Linux process on CPU0 (g3mem RAM, easy
  debugging), then bare-metal on core #1 (Phase 1b firmware, `maxcpus=1`); Main_MiSTer launcher + ROM load from OSD.
  CPU core selectable: interpreter / JIT.
- ESCC routed to MiSTer UART (USER port) and/or a virtual tty for the OF console.
- Build on Quartus box (`quartus_sh --flow compile MacG3`), track ALMs and slack (target fabric clock ~66–100 MHz).
- **Exit:** same POST/boot-device search and OF prompt on real hardware, over serial.

### Phase 4 — Storage (3–5 wks, Track H; needs JIT ≥ J4)
- **Heathrow ATA**: taskfile registers, ATA + ATAPI state machine (PearPC `ide.cc`/`cd.cc` as the command-level spec),
  PIO first, then multiword DMA through its DBDMA channel (descriptors in RAM via ACP). Backed by `hps_io` sector
  requests; HDD image + CD ISO.
- Old World boot: the Toolbox in ROM loads the System file from the HFS/HFS+ volume. No OF disk path needed.
- **Exit:** Mac OS 9 (and 8.x) boot starts from an HDD image or CD (happy Mac) on the JIT — screen via serial/trace until video.

### Phase 5 — Video: ATI 3D Rage Pro, 6 MB VRAM (6–9 wks, Track H, biggest RTL block)
Spec and method in §2a: the software model comes first, then RTL checked against the model; 2D and the register
file come before any 3D work.

**5a — register file, display, 2D (v1):**
- Software model (`sim/ragepro/`, C++): PCI config + BARs → register file (both aperture views, exact
  `CONFIG_CHIP_ID`/ASIC revision/`CONFIG_STAT0`) → PLL/CRTC/DAC → `FIFO_STAT`/`GUI_STAT` → 2D engine. Can start
  in Phase 2 alongside the chipset, since it runs in the `pearpc_legacy`/`verilator` benches with no RTL.
- RTL in the same order, compared with the model in Verilator: scanout from SDRAM-board VRAM into MiSTer `ascal`
  → ROM's ATI driver brings up the screen (grey/happy Mac) → Mac OS ATI accelerator extension.
- 8/16/32 bpp + CLUT, hardware cursor, monitor sense/DDC (mode list limited by VRAM bandwidth), VBLANK IRQ.
- 2D GUI engine after pixels: solid fill, screen→screen blit + ROP, host-data mono/colour expand, clipping,
  FIFO/GUI_STAT. Trace which engine paths the Mac OS driver issues and build only those.
- 3D engine: absent/idle so RAVE/QuickTime fall back to software.
- **Exit:** Mac OS 9 Finder at 640×480 → 1024×768 (16 bpp) / 800×600 (32 bpp); depth switching in Monitors control
  panel; accelerated window drags; RTL and model agree on register reads and framebuffer contents on the trace set.

**5b — 3D engine (post-v1; only Mac OS 9 RAVE/OpenGL and Linux guests benefit; Mac OS X up to 10.2.8 does not use it):**
1. Bus-master DMA (`BM_*` descriptor tables, through the ACP), as documented by the old mach64 DRM `mach64_dma.c`.
   Mac OS 9 drivers feed the 3D engine this way.
2. 3D engine as a plain-C software rasteriser in the model, correctness first: triangle setup
   (`VERTEX_1..3_*`, `ONE_OVER_AREA`, the register write that starts a draw), texture formats, Z, blend, fog,
   perspective-correct texturing, fill rules, 16-bit dithering. Reference: Mesa 7.x mach64 DRI driver.
3. Test with open drivers first: a Linux PPC guest with Mesa 7.x mach64 DRI (every line readable). Then closed
   ones (Mac OS 9 RAVE / ATI OpenGL), with MMIO traces logged alongside the API calls that produce them.
4. Real-hardware check, if a Beige G3 Rev B/C becomes available: render the same scenes and compare VRAM read
   back directly (not screen captures). This is the only source for rasterisation precision and undocumented quirks.
5. RTL rasteriser only once the model is right (it is the "optimise last" step here). It must fit the remaining
   fabric (§6), or be a reduced feature set.
- Coordinate with DingusPPC upstream, whose developers are working on Rage 3D: share register findings and
  test traces rather than starting alone.

### Phase 6 — Input & sound (3–4 wks, Track H)
- ADB keyboard + mouse from MiSTer USB HID → Cuda ADB devices (keymap table, mouse deltas, autopoll).
- Sound: Heathrow sound DBDMA channels + AWACS-interface codec register model (confirm the Beige codec part from the
  ROM device tree) → MiSTer audio.
- **Exit:** startup chime; usable desktop; alert sounds and game audio.

### Phase 7 — System performance tuning (ongoing)
- JIT J5 work continues against real Mac OS workloads on hardware (profile with `perf` on core 1).
- MMIO latency mitigations: shadow read-only/idempotent registers in RAM-mapped status pages written by the FPGA
  (e.g. VIA timers, PIC status, ATA status, AWACS status, Rage Pro GUI_STAT), so hot polling loops don't hit the bridge; JIT emits
  direct loads for shadowed registers.
- DDR3 contention tuning (ACP burst sizes, scanout priority).
- **Exit targets:** Mac OS 8/9 interactive; OS X 10.2 boots (slow is acceptable).

### Phase 8 — Extras
- MESH SCSI (CD/Zip images), SWIM3 floppy, Ethernet (PCI card model), Rage Pro 3D, Mac OS X/Linux validation;
  save/restore of NVRAM/PRAM to SD; other Beige board/ROM revisions (Rev A Rage II+).

## 6. Resource estimate (Cyclone V 5CSEBA6: 41,910 ALMs, 553 M10K)

| Block | ALMs (rough) |
|---|---|
| MiSTer `sys` (ascal, hps_io, audio) | 8–10k |
| AXI bridges, ACP arbiter, IRQ mirror | 2–3k |
| Grackle | 1.5k |
| Heathrow: PIC, DBDMA (≈8 ch), ESCC, sound, NVRAM, MESH/SWIM3 stubs | 5–7k |
| Heathrow ATA (PIO + DBDMA) | 1.5k |
| Cuda/VIA | 1–1.5k |
| ATI Rage Pro (regs, CRTC, PLL, cursor, 2D GUI engine, SDRAM ctrl) | 7–10k |
| *(Rage Pro 3D setup/texture/Z — Phase 5b, post-v1; software model first)* | *10k+, probably does not fit in full; reduced set possible* |
| **Total** | **≈26–34k** — fits without the 3D engine, with more margin than the B&W/Rage 128 plan |

No CPU in fabric, so timing pressure is moderate; the risk is DDR3 contention (ARM RAM traffic + scanout + DMA).

## 7. Risks

| Risk | Impact | Mitigation |
|---|---|---|
| **CPU speed** (real G3 is 233–300 MHz; measured interpreter 6.8 MIPS ≈ 1/40–1/60 of that) | OS usable or not | ARMv7 JIT on the critical path from week ~3 (Track C); isolated core; RAM fast path |
| JIT correctness (SMC, precise exceptions, MMU context switches) | Random crashes in Mac OS | Lock-step vs interpreter, 24 h soak gates, interpreter fallback per opcode, OSD switch to interpreter |
| No FMA on Cortex-A9 (VFPv3) | ≤1 ulp differences in `fmadd` family | Default fast mode; precise soft-float helper mode selectable |
| ARMv7 register pressure (16 GPRs) | JIT slower than aarch64 design | Block-local allocation, flag fusion, profile-driven tuning (J5) |
| MMIO round-trip on H2F (~sub-µs reads) in ROM/driver polling loops | Slowdown | Shadow status pages in coherent DDR; posted writes; profile hottest registers |
| Undocumented hardware behaviour the ROM depends on | Hangs during POST/boot | Co-sim trace diff vs DingusPPC/QEMU `g3beige`; Linux drivers (`via-cuda.c`, `pmac` PIC, `atyfb`, `dbdma`, `pata_macio`) as ground truth |
| Rage Pro chip identity or FIFO/GUI_STAT behaviour wrong | Drivers silently fall back to software, or hang | Exact `CONFIG_CHIP_ID`/ASIC rev/`CONFIG_STAT0` from DingusPPC and Linux `mach64.h`; plausible 128-entry FIFO and busy/idle timing in the model, RTL matched to it |
| DingusPPC is GPL-3.0, PearPC GPL-2.0-only | Licence conflict if linked | DingusPPC used as reference and separate trace-diff emulator only; models written fresh |
| Mesa mach64 DRI is x86-oriented; big-endian PPC guest support unproven | Open-driver 3D test path (5b) may need driver fixes | Fix in the guest driver, or use the model's own register-level tests; Mac OS 9 traces as the second source |
| Rage Pro 2D engine coverage | Schedule | Unaccelerated framebuffer first; implement only engine ops the Mac OS driver issues (trace them in an emulator) |
| SDRAM-board VRAM bandwidth | 32 bpp limited to ≤800×600 | Mode filtering; DDR3-backed VRAM build option |
| Beige OF 2.0f1 is weak; ROM revision differences (Rev A Rage II+ vs Rev B/C Rage Pro) | ROM may expect the other video chip | Match the device ID the ROM's Rev B/C path expects; Rage II+ is a later option |
| Mac OS X limited to 10.2.8 on Beige | Smaller OS X range | Accepted (2026-11-11); Mac OS 8/9 is the target |
| ACP bandwidth/coherency corner cases | DMA corruption | Single ACP arbiter, 64-bit bursts, stress tests in Phase 3 |
| ROM licensing | Distribution | User-supplied ROM, never shipped |
| Freestanding/bare-metal port of PearPC core (String, gConfig, printf, mutexes, exceptions) | Phase 1b slips | Keep Linux build as fallback product; port only CPU core + `mister` backend, not devices/PROM |
| BE8 host build untested in PearPC | Subtle endian bugs | LE bare-metal build kept; lock-step BE8 vs LE interpreter on test ELFs |
| Bare-metal debugging (UART/JTAG only, no gdb/`perf`) | Slow bring-up | Correctness work stays on the Linux build; mailbox log ring; same binary logic in both configurations |
| Kernel CPU-frequency driver gating the H2F bridge clock (reported on 6.18) | Hangs on newer kernels | Stay on 5.15.1; no clock changes while running |
| Third-party licences (Emu68 MPL-2.0 ok with GPL-2; Emu68-A964 has GPL-3.0+ files) | Licence conflict | Reuse MPL-2.0 parts only; record provenance per file |

## 8. References
- PearPC (CPU core, device behaviour): github.com/sebastianbiallas/pearpc
- DingusPPC — runs real Old World ROMs incl. the Beige G3; Grackle, Heathrow, ATI Rage family, Cuda, AWACS (device behaviour reference)
- QEMU `g3beige` (Grackle, Heathrow, Cuda, MacIO IDE); MAME Mac PCI drivers
- Linux `atyfb` (mach64/Rage Pro), `include/video/mach64.h`; XFree86/Xorg `ati`/`mach64` driver, `atiregs.h`; ATI Rage Pro register reference
- Rage Pro 3D: old mach64 DRM `mach64_dma.c` (bus-master DMA), Mesa 7.x mach64 DRI driver (setup engine, texture, Z/blend/fog state);
  86Box Mach64 VT2 (same 2D core) and its Voodoo threaded/JIT rasteriser (optimisation reference)
- DingusPPC (github.com/dingusdev/dingusppc, GPL-3.0): `devices/video/atirage.cpp`, `machines/machinegossamer.cpp`, `zdocs/developers/`
- Linux: `drivers/macintosh/via-cuda.c`, `arch/powerpc/platforms/powermac/`, `drivers/ata/pata_macio.c`, `sound/ppc/awacs.c`
- Motorola MPC106 user manual; PowerPC 750 user manual; Zilog Z85C30 manual; Apple DBDMA docs
- MiSTer Template_MiSTer, Main_MiSTer (support modules, hps_io)
- Emu68-A964 (github.com/raparici/Emu68-A964) and BigMig-Emu68A9 (github.com/raparici/BigMig-Emu68A9): bare-metal
  ARMv7 JIT on DE10-Nano core #1, `maxcpus=1` boot, H2F seam, BE8, A64-encoder-on-A32 shims (see `docs/baseline.md`)

## 9. Open decisions
~~Machine~~ — decided: Beige G3 + ATI Rage Pro (2026-11-11; was B&W G3 + Rage 128, 2026-11-10).
~~JIT timing~~ — decided: ARMv7 JIT early, parallel Track C (2026-11-10).

1. RAM size default (64 MB vs 256 MB — ACP/DDR region sizing).
2. ~~JIT FP mode default~~ — decided 2026-11-22 (J3, `docs/jit_j3.md`): **exact** (IEEE results, full FPSCR
   model, fused fmadd via an exact integer FMA when the product is inexact); fast mode (vmul + vadd, no FPSCR status)
   stays an opt-in (`MACG3_JIT_FP=fast`, Linux build).
3. ~~VRAM backing~~ — decided 2026-11-22 (`docs/phase5.md` "VRAM backing"): **DDR3** through the f2sdram
   `DDRAM_*` port, 6 MB at PA `0x3C000000` (works on every DE10-Nano, HPS-readable for dumps, 64-bit bursts);
   the SDRAM board is not used.
4. ~~Bare-metal host byte order~~ — decided 2026-11-12 (Phase 1b exit, `docs/phase1b.md`): **BE8 for the product
   firmware** (+3.3 % over LE, no PearPC changes), LE for the Linux dev build; the JIT emitter supports both through
   one load/store macro and stores BE8 opcodes byte-swapped.
5. ~~Product configuration~~ — decided 2026-11-12 (Phase 1b exit): **bare-metal core #1 confirmed** (+10 % LE /
   +14 % BE8 over the Linux process, no jitter, ~10× cheaper I-cache sync), core reserved with `maxcpus=1`; the Linux
   process remains the dev/CI/lock-step build and the fallback.
